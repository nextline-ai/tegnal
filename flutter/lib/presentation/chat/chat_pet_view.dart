import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/services.dart';

import '../../core/censor/censor_models.dart';
import '../../core/censor/censor_settings.dart';
import '../../core/chat/chat_capabilities.dart';
import '../../core/chat/chat_exercise_run.dart';
import '../../core/chat/chat_models.dart';
import '../../core/chat/chat_store.dart';
import '../../core/support/l10n.dart';
import '../../core/support/preferences.dart';
import '../design/glass.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import 'chat_conversation_view.dart' show ChatTypingIndicator;
import 'chat_kit.dart';
import 'chat_rich_text.dart';

// The character who holds the censor, sitting on the screen while her task plays in Image Mode (iOS `ChatPet`). Folded, she
// is a round portrait of her face with the task's ring and time; she rests against either side and can be dragged or thrown
// there, at the same place on every screen. A new line from her peeks out beside the portrait. Tapped, a panel opens with
// her line, the task, the answers to pick after Done or Skip, her choices, and a field to talk.

/// The surface she sits over. Only the room kept clear at the bottom and where she first rests differ.
enum ChatPetPlace {
  library,
  viewer,
  chat;

  /// Room kept clear at the bottom: the dock, or the viewer's menu.
  double get bottomInset => this == viewer ? 64 : 84;

  /// Where she first rests, before she is ever moved: a share of the surface's height.
  double get firstHeight => this == library ? 0.7 : 0.3;
}

/// Where she rests, the same on every screen: the side, and her centre's height on the device's screen. Whether her panel is
/// open.
class ChatPetSession extends ChangeNotifier {
  ChatPetSession._();
  static final shared = ChatPetSession._();

  /// Where the place is kept; set once the app's preferences are open. Without it it lasts for this launch.
  Preferences? defaults;
  ({bool trailing, double screenY})? _anchor;

  ({bool trailing, double screenY})? get anchor {
    if (_anchor case final anchor?) return anchor;
    final y = defaults?.object('chat.pet.screenY'), trailing = defaults?.object('chat.pet.trailing');
    return y is num ? (trailing: trailing is bool ? trailing : true, screenY: y.toDouble()) : null;
  }

  void move({required bool trailing, required double screenY}) {
    _anchor = (trailing: trailing, screenY: screenY);
    defaults?.set('chat.pet.trailing', trailing);
    defaults?.set('chat.pet.screenY', screenY);
    notifyListeners();
  }

  bool _open = false;
  bool get open => _open;
  set open(bool value) {
    if (value == _open) return;
    _open = value;
    if (!value) {
      _composing = false;
    } else {
      _cancelPeek();
    }
    notifyListeners();
  }

  /// The field is up over the keyboard, apart from her panel, which stays where it is.
  bool _composing = false;
  bool get composing => _composing;
  set composing(bool value) {
    if (value == _composing) return;
    _composing = value;
    notifyListeners();
  }

  /// What the person is writing to her; kept while the field is down.
  String _draft = '';
  String get draft => _draft;
  set draft(String value) {
    if (value == _draft) return;
    _draft = value;
    notifyListeners();
  }

  /// Her newest line beside the portrait, on whichever surface she sits: it follows her from the chat into the viewer.
  String? _peek;
  String? get peek => _peek;

  /// The answer whose line has peeked out, so another surface does not show it again.
  String? _peeked;
  Timer? _peekTimer;

  /// Shows an answer's line once, for long enough to read it: about 4 s plus a little per character, 5 to 16 s.
  void showPeek(String text, {required String answer}) {
    if (answer == _peeked) return;
    _peeked = answer;
    if (_open || text.isEmpty) return;
    final seconds = (4 + text.characters.length * 0.09).clamp(5.0, 16.0);
    _peekTimer?.cancel();
    _peekTimer = Timer(Duration(milliseconds: (seconds * 1000).round()), hidePeek);
    _peek = text;
    notifyListeners();
  }

  void hidePeek() {
    if (_peek == null && _peekTimer == null) return;
    _cancelPeek();
    notifyListeners();
  }

  void _cancelPeek() {
    _peekTimer?.cancel();
    _peekTimer = null;
    _peek = null;
  }
}

/// She sits over a whole surface (`Positioned.fill(child: ChatPet(place:))`) while a conversation's character is playing
/// (`ChatStore.playThread`). Only her portrait, her peek and her open panel take touches.
class ChatPet extends StatefulWidget {
  const ChatPet({super.key, required this.place});
  final ChatPetPlace place;

  static const portrait = 60.0;
  static const head = portrait + 12;
  static const margin = 8.0;

  @override
  State<ChatPet> createState() => _ChatPetState();
}

class _ChatPetState extends State<ChatPet> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// The keyboard moved. A surface that does not resize for it (the viewer) would not rebuild her, and the field over the
  /// keyboard reads the keyboard's height from the window, so it is drawn again here.
  @override
  void didChangeMetrics() {
    if (mounted && _session.composing) setState(() {});
  }

  /// The finger's travel while she is dragged.
  Offset? _drag;
  String? _finishingSeen;
  bool _goalSeen = false;

  /// This surface's top on the screen, so the stored height means the same place on every surface.
  double _top = 0;

  ChatPetSession get _session => ChatPetSession.shared;
  ChatPetPlace get _place => widget.place;
  bool get _reduceMotion => MediaQuery.disableAnimationsOf(context);

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<ChatStore?>(
    valueListenable: ChatStore.live,
    builder: (context, chat, _) {
      if (chat == null) return const SizedBox.shrink();
      return ListenableBuilder(
        listenable: Listenable.merge([chat, _session, ?CensorState.shared, ?CensorModelStore.shared]),
        builder: (context, _) {
          final thread = chat.playThread;
          final bot = thread == null ? null : chat.botOf(thread);
          if (thread == null || bot == null) return const SizedBox.shrink();
          final run = chat.run;
          final playing = run != null && run.resident && run.threadID == thread ? run : null;
          // The clock ticks on the run itself.
          if (playing == null) return _body(chat, thread, bot, null);
          return ListenableBuilder(listenable: playing, builder: (context, _) => _body(chat, thread, bot, playing));
        },
      );
    },
  );

  Widget _body(ChatStore chat, String thread, ChatBot bot, ChatExerciseRun? run) {
    final tint = ChatColors.of(bot);
    _notice(chat, thread, bot, run);
    final moments = <String>{
      if (CensorState.shared?.broken == true) 'unlocked',
      if (_session.open || chat.isSending(thread)) 'speaking',
      if (run?.goalReached == true) 'finished',
      if (run?.paused == true) 'paused',
      run == null ? 'staying' : 'playing',
    };
    final face = bot.poseFace(moments);
    return LayoutBuilder(
      builder: (context, constraints) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _measureTop());
        final media = MediaQuery.of(context);
        // The keyboard does not push her or her panel; only the field rides on it. A surface that a scaffold shrank for the
        // keyboard is measured as it was, and she is laid out over its old height.
        final window = MediaQueryData.fromView(View.of(context));
        final keyboard = window.viewInsets.bottom;
        final shrunk = keyboard > 0 && media.viewInsets.bottom == 0 && (_top + constraints.maxHeight - (window.size.height - keyboard)).abs() < 1;
        final size = Size(constraints.maxWidth, constraints.maxHeight + (shrunk ? keyboard : 0));
        final center = _center(size, media.padding);
        final open = _session.open;
        final peek = _session.peek;
        return OverflowBox(
          alignment: Alignment.topCenter,
          minHeight: size.height,
          maxHeight: size.height,
          child: _layers(chat, thread, bot, run, tint, face, center, size, media.padding, open, peek),
        );
      },
    );
  }

  Widget _layers(ChatStore chat, String thread, ChatBot bot, ChatExerciseRun? run, Color tint, ({Uri url, bool closeUp})? face,
      Offset center, Size size, EdgeInsets padding, bool open, String? peek) {
    return Stack(
      clipBehavior: Clip.none,
      children: [
        if (open)
          // A tap outside folds her panel, as a popover does.
          Positioned.fill(
            child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => _setOpen(false), child: const SizedBox.expand()),
          ),
        if (open) _panel(chat, thread, bot, run, tint, face, center, size, padding, size.height),
        if (!open && peek != null) _peekBubble(peek, tint, center, size),
        AnimatedPositioned(
          duration: _drag != null || _reduceMotion ? Duration.zero : const Duration(milliseconds: 420),
          curve: Curves.easeOutBack,
          left: center.dx - ChatPet.head / 2,
          top: center.dy - ChatPet.head / 2,
          width: ChatPet.head,
          height: ChatPet.head,
          child: _portrait(chat, thread, bot, run, tint, face, size, padding),
        ),
        if (open && _session.composing) _composer(chat, thread, tint, size),
      ],
    );
  }

  void _measureTop() {
    if (!mounted) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final top = box.localToGlobal(Offset.zero).dy;
    if ((top - _top).abs() > 0.5) setState(() => _top = top);
  }

  bool get _trailing => _session.anchor?.trailing ?? true;

  Offset _center(Size size, EdgeInsets padding) {
    const half = ChatPet.head / 2;
    final x = _trailing ? size.width - ChatPet.margin - half : ChatPet.margin + half;
    final low = padding.top + half + 6;
    final high = math.max(low, size.height - padding.bottom - _place.bottomInset - half);
    final y = _session.anchor == null ? _place.firstHeight * size.height : _session.anchor!.screenY - _top;
    var center = Offset(x, y.clamp(low, high));
    if (_drag case final drag?) {
      center = Offset((center.dx + drag.dx).clamp(half, size.width - half), (center.dy + drag.dy).clamp(low, high));
    }
    return center;
  }

  /// A new answer peeks out while the panel is folded; the answers after Done or Skip open it; reaching the goal buzzes.
  void _notice(ChatStore chat, String thread, ChatBot bot, ChatExerciseRun? run) {
    final finishing = chat.finishReplies(thread)?.tool;
    final goal = run?.goalReached == true;
    final newFinish = finishing != null && finishing != _finishingSeen;
    final newGoal = goal && !_goalSeen;
    _finishingSeen = finishing;
    _goalSeen = goal;
    final answer = _recentAnswer(chat, thread);
    if (!newFinish && !newGoal && answer == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (newGoal) HapticFeedback.mediumImpact();
      if (newFinish) _setOpen(true);
      if (answer != null) {
        _session.showPeek(ChatPetText.plain(ChatPetText.spoken(answer, (text) => chat.display(text, bot))), answer: answer.id);
      }
    });
  }

  /// A finished answer that arrived in the last minute peeks out once, here or on the surface she moves to next.
  ChatMessage? _recentAnswer(ChatStore chat, String thread) {
    if (chat.isSending(thread)) return null;
    final answer = chat.messages(thread).where((message) => message.role == ChatRole.assistant).lastOrNull;
    if (answer == null || DateTime.now().difference(answer.date) > const Duration(seconds: 60)) return null;
    return answer;
  }

  void _setOpen(bool open) {
    if (open == _session.open) return;
    HapticFeedback.lightImpact();
    _session.open = open;
  }

  /// The field over the keyboard, on the keyboard's top wherever this surface is on the screen.
  Widget _composer(ChatStore chat, String thread, Color tint, Size size) {
    final window = MediaQueryData.fromView(View.of(context));
    final keyboard = window.viewInsets.bottom;
    final above = keyboard > 0 ? math.max(0.0, size.height - (window.size.height - keyboard - _top)) : 0.0;
    return Positioned(
      left: 0,
      right: 0,
      bottom: above + 8,
      child: Center(
        child: SizedBox(
          width: math.min(size.width - 16, 500),
          child: Opacity(
            opacity: keyboard > 0 ? 1 : 0,
            child: _ChatPetComposer(session: _session, chat: chat, thread: thread, tint: tint),
          ),
        ),
      ),
    );
  }

  Widget _portrait(ChatStore chat, String thread, ChatBot bot, ChatExerciseRun? run, Color tint, ({Uri url, bool closeUp})? face,
      Size size, EdgeInsets padding) {
    final dragging = _drag != null;
    final speaking = chat.isSending(thread) && !_session.open;
    return Semantics(
      button: true,
      label: bot.name.text,
      value: ChatPetText.status(run: run, speaking: chat.isSending(thread), finishing: chat.finishReplies(thread) != null),
      hint: L10n.text(_session.open ? 'chat.pet.fold' : 'chat.pet.unfold'),
      onTap: () => _setOpen(!_session.open),
      child: GestureDetector(
        key: const Key('chat.pet'),
        behavior: HitTestBehavior.opaque,
        onTap: () => _setOpen(!_session.open),
        // Counted from where the finger came down, so she stays under it.
        dragStartBehavior: DragStartBehavior.down,
        onPanStart: (_) {
          setState(() => _drag = Offset.zero);
          _session.hidePeek();
        },
        onPanUpdate: (details) => setState(() => _drag = (_drag ?? Offset.zero) + details.delta),
        onPanEnd: (details) {
          final end = _center(size, padding);
          var trailing = end.dx > size.width / 2;
          // Thrown towards a side, she lands there.
          final thrown = details.velocity.pixelsPerSecond.dx;
          if (thrown.abs() > 700) trailing = thrown > 0;
          if (trailing != _trailing) HapticFeedback.selectionClick();
          setState(() => _drag = null);
          _session.move(trailing: trailing, screenY: end.dy + _top);
        },
        onPanCancel: () => setState(() => _drag = null),
        child: AnimatedScale(
          scale: dragging ? 1.08 : 1,
          duration: const Duration(milliseconds: 150),
          child: Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.center,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: const Color(0xFF000000).withValues(alpha: dragging ? 0.38 : 0.28),
                      blurRadius: dragging ? 16 : 10,
                      offset: Offset(0, dragging ? 8 : 4),
                    ),
                  ],
                ),
                child: SizedBox.square(dimension: ChatPet.head, child: _ChatPetRing(run: run, tint: tint)),
              ),
              Container(
                width: ChatPet.portrait,
                height: ChatPet.portrait,
                foregroundDecoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: const Color(0xFFFFFFFF).withValues(alpha: 0.92), width: 2),
                ),
                child: ChatPetPortrait(bot: bot, face: face, tint: tint),
              ),
              if (run != null) Positioned(bottom: -9, child: _ChatPetClock(run: run, tint: tint)),
              if (speaking) Positioned(left: -6, top: -4, child: _ChatPetTyping(tint: tint)),
            ],
          ),
        ),
      ),
    );
  }

  /// Her new line, beside the portrait towards the middle of the screen. A tap opens the panel.
  Widget _peekBubble(String text, Color tint, Offset center, Size size) {
    final width = (size.width - ChatPet.head - ChatPet.margin * 4).clamp(120.0, 270.0);
    final label = TegnalColors.label.resolveFrom(context);
    final bubble = GestureDetector(
      key: const Key('chat.pet.peek'),
      onTap: () => _setOpen(true),
      child: Container(
        constraints: BoxConstraints(maxWidth: width),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: ShapeDecoration(
          color: TegnalColors.elevatedGlassFill.resolveFrom(context),
          shape: RoundedSuperellipseBorder(
            borderRadius: const BorderRadius.all(Radius.circular(16)),
            side: BorderSide(color: tint.withValues(alpha: 0.35)),
          ),
          shadows: [BoxShadow(color: const Color(0xFF000000).withValues(alpha: 0.18), blurRadius: 8, offset: const Offset(0, 3))],
        ),
        child: Text(
          ChatPetText.tail(text),
          maxLines: 5,
          overflow: TextOverflow.ellipsis,
          style: TegnalType.style(15, color: label),
        ),
      ),
    );
    const gap = ChatPet.head / 2 + 8;
    // Kept on the screen when she sits near the top or the bottom.
    final y = math.min(math.max(center.dy, 70.0), size.height - 70);
    return Positioned(
      top: y - 70,
      height: 140,
      left: _trailing ? null : center.dx + gap,
      right: _trailing ? size.width - center.dx + gap : null,
      child: Semantics(
        button: true,
        hint: L10n.text('chat.pet.unfold'),
        child: Align(alignment: _trailing ? Alignment.centerRight : Alignment.centerLeft, child: bubble),
      ),
    );
  }

  /// The panel opens above her when she sits low, below her when she sits high, against her side.
  Widget _panel(ChatStore chat, String thread, ChatBot bot, ChatExerciseRun? run, Color tint, ({Uri url, bool closeUp})? face,
      Offset center, Size size, EdgeInsets padding, double fullHeight) {
    final width = math.min(size.width - 16, 380.0);
    final above = center.dy > size.height * 0.55;
    const gap = ChatPet.head / 2 + 14;
    final room = above ? center.dy - gap - padding.top - 8 : size.height - center.dy - gap - padding.bottom - 8;
    return Positioned(
      left: _trailing ? null : 8,
      right: _trailing ? 8 : null,
      top: above ? null : center.dy + gap,
      bottom: above ? fullHeight - (center.dy - gap) : null,
      width: width,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: math.max(200, room)),
        child: _ChatPetPanel(
          place: _place,
          chat: chat,
          thread: thread,
          bot: bot,
          run: run,
          tint: tint,
          face: face,
          close: () => _setOpen(false),
          talk: () => _talk(chat, thread),
        ),
      ),
    );
  }

  void _talk(ChatStore chat, String thread) {
    _setOpen(false);
    switch (_place) {
      case ChatPetPlace.chat:
        chat.returnToPictures();
      case ChatPetPlace.library:
        chat.present(thread);
      case ChatPetPlace.viewer:
        // The conversation opens over the app once the picture viewer has closed.
        Navigator.of(context).maybePop();
        Future<void>.delayed(const Duration(milliseconds: 450), () => chat.present(thread));
    }
  }
}

/// Her words outside the panel: the status line and a plain line for the peek.
abstract final class ChatPetText {
  static String status({required ChatExerciseRun? run, required bool speaking, required bool finishing}) {
    if (speaking) return L10n.text('chat.typing');
    if (run == null) return L10n.text(finishing ? 'chat.pet.status.answer' : 'chat.pet.status.staying');
    if (run.goalReached) return L10n.text('chat.pet.status.finished');
    if (run.paused) return L10n.text('chat.pet.status.paused');
    if (run.isTime) return L10n.text('chat.pet.status.left', [ChatExerciseText.clock(run.remaining())]);
    return L10n.text('chat.pet.status.count', ['${run.count}', '${run.exercise.goalValue}']);
  }

  /// What she says in an answer. An answer of tools alone says its task's command, so her line is never blank.
  static String spoken(ChatMessage answer, String Function(String) display) {
    final text = display(answer.text);
    if (text.trim().isNotEmpty) return text;
    final tool = answer.tools.where((tool) => tool.name == ChatCapability.exercise.name).lastOrNull;
    final task = tool == null ? null : ChatExercise.parse(tool.input);
    if (task == null) return '';
    return [task.title, task.instruction].where((part) => part.isNotEmpty).join(' ');
  }

  /// The end of a long line: the bubble shows what she said last, with the start cut.
  static String tail(String text, {int limit = 110}) {
    final characters = text.characters;
    if (characters.length <= limit) return text;
    final cut = characters.skip(characters.length - limit).toList();
    final space = cut.indexWhere((character) => character.trim().isEmpty);
    return '…${cut.skip(space < 0 ? 0 : space + 1).join()}';
  }

  /// One plain line: pictures and Markdown marks dropped.
  static String plain(String text) {
    var out = text.replaceAll(RegExp(r'<img[^>]*>'), '').replaceAll(RegExp(r'!\[[^\]]*\]\([^)]*\)'), '');
    for (final mark in ['**', '__', '`', '#', '> ']) {
      out = out.replaceAll(mark, '');
    }
    return out.split('\n').map((line) => line.trim()).where((line) => line.isNotEmpty).join(' ');
  }

  static double progress(ChatExerciseRun run) {
    if (run.goalReached) return 1;
    final goal = math.max(1, run.exercise.goalValue).toDouble();
    if (run.isTime) return (1 - run.remaining() / goal).clamp(0.0, 1.0);
    return (run.count / goal).clamp(0.0, 1.0);
  }
}

/// The open panel: who she is and how the task stands, her line, the task's controls, the answers to pick, and the field.
class _ChatPetPanel extends StatefulWidget {
  const _ChatPetPanel({
    required this.place,
    required this.chat,
    required this.thread,
    required this.bot,
    required this.run,
    required this.tint,
    required this.face,
    required this.close,
    required this.talk,
  });
  final ChatPetPlace place;
  final ChatStore chat;
  final String thread;
  final ChatBot bot;
  final ChatExerciseRun? run;
  final Color tint;
  final ({Uri url, bool closeUp})? face;
  final VoidCallback close;
  final VoidCallback talk;

  @override
  State<_ChatPetPanel> createState() => _ChatPetPanelState();
}

class _ChatPetPanelState extends State<_ChatPetPanel> {
  ChatStore get _chat => widget.chat;
  String get _thread => widget.thread;
  Color get _tint => widget.tint;
  bool get _sending => _chat.isSending(_thread);
  ChatPetSession get _session => ChatPetSession.shared;

  @override
  Widget build(BuildContext context) {
    final finishing = _chat.finishReplies(_thread);
    final failure = _chat.failure(_thread);
    final models = CensorModelStore.shared;
    final run = widget.run;
    final offered = finishing == null ? _offered() : null;
    return Glass.surface(
      key: const Key('chat.pet.panel'),
      cornerRadius: 26,
      elevated: true,
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: ShapeDecoration(
          shape: RoundedSuperellipseBorder(
            borderRadius: const BorderRadius.all(Radius.circular(26)),
            side: BorderSide(color: const Color(0xFFFFFFFF).withValues(alpha: 0.14)),
          ),
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _header(finishing != null),
              const SizedBox(height: 12),
              _message(),
              if (failure != null) ...[const SizedBox(height: 12), _failureRow(failure)],
              if (models != null && models.installed.isEmpty) ...[const SizedBox(height: 12), _modelRow(models)],
              if (run != null) ...[const SizedBox(height: 12), _ChatPetTaskCard(run: run, tint: _tint, finish: _finish)],
              if (finishing != null) ...[const SizedBox(height: 12), _replies(finishing)],
              if (offered != null) ...[const SizedBox(height: 12), offered],
              const SizedBox(height: 12),
              _field(),
              if (run == null && finishing == null && !_sending) ...[const SizedBox(height: 6), _away()],
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(bool finishing) {
    final label = TegnalColors.label.resolveFrom(context), secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final chat = widget.place == ChatPetPlace.chat;
    return Row(
      children: [
        Container(
          width: 42,
          height: 42,
          foregroundDecoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: _tint.withValues(alpha: 0.7), width: 1.5)),
          child: ChatPetPortrait(bot: widget.bot, face: widget.face, tint: _tint),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(widget.bot.name.text, maxLines: 1, overflow: TextOverflow.ellipsis, style: TegnalType.style(17, weight: FontWeight.w600, color: label)),
              Text(
                ChatPetText.status(run: widget.run, speaking: _sending, finishing: finishing),
                key: const Key('chat.pet.status'),
                maxLines: 1,
                style: TegnalType.style(12, color: _sending ? _tint : secondary).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        _roundButton(
          key: Key(chat ? 'chat.pet.pictures' : 'chat.pet.talk'),
          icon: chat ? CupertinoIcons.photo_on_rectangle : CupertinoIcons.chat_bubble_2,
          label: L10n.text(chat ? 'chat.play.pictures' : 'chat.play.talk'),
          onTap: widget.talk,
        ),
        const SizedBox(width: 8),
        _roundButton(key: const Key('chat.pet.fold'), icon: CupertinoIcons.chevron_down, label: L10n.text('chat.pet.fold'), onTap: widget.close),
      ],
    );
  }

  Widget _roundButton({required Key key, required IconData icon, required String label, required VoidCallback onTap}) {
    final color = TegnalColors.label.resolveFrom(context);
    return Semantics(
      button: true,
      label: label,
      child: _Pressable(
        key: key,
        onTap: onTap,
        child: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(shape: BoxShape.circle, color: color.withValues(alpha: 0.08)),
          child: Icon(icon, size: 16, color: color),
        ),
      ),
    );
  }

  /// Her latest line in a speech bubble that grows up to a few lines, then scrolls; dots while she starts writing.
  Widget _message() {
    final label = TegnalColors.label.resolveFrom(context);
    final text = _line();
    final Widget content = _sending && text.trim().isEmpty
        ? Padding(padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12), child: Align(alignment: Alignment.centerLeft, child: ChatTypingIndicator(tint: _tint, bare: true)))
        : ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44, maxHeight: 210),
            child: SingleChildScrollView(
              reverse: _sending,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              child: ChatRichText(text: text, images: widget.bot.images, tint: _tint, size: 16),
            ),
          );
    return Container(
      key: const Key('chat.pet.line'),
      decoration: ShapeDecoration(
        color: label.withValues(alpha: 0.06),
        shape: const RoundedSuperellipseBorder(borderRadius: BorderRadius.all(Radius.circular(16))),
      ),
      child: content,
    );
  }

  String _line() {
    if (_sending) return _chat.display(_chat.streaming?.text ?? '', widget.bot);
    final last = _chat.messages(_thread).where((message) => message.role == ChatRole.assistant).lastOrNull;
    return last == null ? '' : ChatPetText.spoken(last, (text) => _chat.display(text, widget.bot));
  }

  Widget _failureRow(ChatError failure) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return Row(
      children: [
        Icon(CupertinoIcons.exclamationmark_triangle_fill, size: 16, color: SystemColors.orange.resolveFrom(context)),
        const SizedBox(width: 8),
        Expanded(child: Text(failure.message, maxLines: 3, style: TegnalType.style(12, color: secondary))),
        if (failure.retryable) ...[
          const SizedBox(width: 6),
          ChatButton(title: L10n.text('Try Again'), tint: _tint, small: true, onPressed: _sending ? null : () => _chat.retry(_thread)),
        ],
      ],
    );
  }

  /// Without a detection model the window covers nothing: the download, then the censor turns on.
  Widget _modelRow(CensorModelStore models) {
    final label = TegnalColors.label.resolveFrom(context), secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final orange = SystemColors.orange.resolveFrom(context);
    final progress = models.progressText((id) => models.models.where((listing) => listing.id == id).firstOrNull?.title ?? id);
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: ShapeDecoration(
        color: orange.withValues(alpha: 0.12),
        shape: const RoundedSuperellipseBorder(borderRadius: BorderRadius.all(Radius.circular(14))),
      ),
      child: Row(
        children: [
          Icon(CupertinoIcons.eye_slash_fill, size: 18, color: orange),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(L10n.text('chat.censor.needsModels'), style: TegnalType.style(12, color: label)),
                if (progress != null) Text(progress, style: TegnalType.style(11, color: secondary)),
                if (progress == null && models.failure != null) Text(models.failure!, style: TegnalType.style(11, color: secondary)),
              ],
            ),
          ),
          const SizedBox(width: 6),
          if (progress == null)
            ChatButton(
              key: const Key('chat.pet.download'),
              title: L10n.text('chat.censor.download'),
              tint: _tint,
              small: true,
              prominent: true,
              onPressed: models.isBusy ? null : () => models.download(const [], thenEnable: true),
            )
          else
            const CupertinoActivityIndicator(radius: 8),
        ],
      ),
    );
  }

  /// Done or Skip was pressed: one of these goes with the result. Typing below works too.
  Widget _replies(ChatFinishReplies finishing) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return Column(
      key: const Key('chat.pet.replies'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          L10n.text(finishing.completed ? 'chat.finish.prompt.done' : 'chat.finish.prompt.skip'),
          style: TegnalType.style(12, weight: FontWeight.w600, color: secondary),
        ),
        for (final (index, reply) in finishing.replies.indexed) ...[
          const SizedBox(height: 8),
          Semantics(
            button: true,
            enabled: !_chat.closed && !_sending,
            child: _Pressable(
              key: Key('chat.pet.reply.$index'),
              onTap: _chat.closed || _sending ? null : () => _chat.answerFinish(reply, thread: _thread),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                decoration: ShapeDecoration(
                  color: _tint.withValues(alpha: 0.12),
                  shape: RoundedSuperellipseBorder(
                    borderRadius: const BorderRadius.all(Radius.circular(14)),
                    side: BorderSide(color: _tint.withValues(alpha: 0.3)),
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(child: Text(reply, style: TegnalType.style(15, weight: FontWeight.w600, color: _tint))),
                    const SizedBox(width: 8),
                    Icon(CupertinoIcons.arrow_up_circle_fill, size: 20, color: _tint),
                  ],
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  /// The choices her latest answer offers, as under it in the conversation, until one is picked.
  Widget? _offered() {
    if (_sending) return null;
    final answer = _chat.messages(_thread).lastOrNull;
    if (answer == null || answer.role != ChatRole.assistant) return null;
    final tool = answer.tools.where((tool) => tool.name == 'choices' && tool.result == null).lastOrNull;
    final choices = tool == null ? null : ChatChoices.parse(tool.input);
    if (tool == null || choices == null) return null;
    return Wrap(
      key: const Key('chat.pet.choices'),
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final (index, option) in choices.options.indexed)
          ChatChip(
            key: Key('chat.pet.choice.$index'),
            text: option,
            tint: _tint,
            enabled: !_chat.closed,
            onPressed: () => _chat.choose(option, tool: tool.id, message: answer.id, thread: _thread),
          ),
      ],
    );
  }

  /// Looks like a field; a tap brings the real one up over the keyboard, so a tall panel never hides it.
  Widget _field() {
    final label = TegnalColors.label.resolveFrom(context), tertiary = TegnalColors.tertiaryLabel.resolveFrom(context);
    final draft = _session.draft;
    final canSend = _ChatPetComposer.canSend(_session, _chat, _thread);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Semantics(
            button: true,
            enabled: !_chat.closed,
            label: L10n.text('chat.pet.say'),
            value: draft,
            child: GestureDetector(
              key: const Key('chat.pet.field'),
              behavior: HitTestBehavior.opaque,
              onTap: _chat.closed ? null : () => _session.composing = true,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                decoration: BoxDecoration(color: label.withValues(alpha: 0.07), borderRadius: BorderRadius.circular(19)),
                child: Text(
                  draft.isEmpty ? L10n.text('chat.pet.say') : draft,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TegnalType.style(16, color: draft.isEmpty ? tertiary : label),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Semantics(
          button: true,
          enabled: canSend,
          label: L10n.text('chat.pet.send'),
          child: _Pressable(
            key: const Key('chat.pet.send'),
            onTap: canSend ? () => _ChatPetComposer.send(_session, _chat, _thread) : null,
            child: _ChatPetSendLabel(enabled: canSend, tint: _tint),
          ),
        ),
      ],
    );
  }

  Widget _away() {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return Semantics(
      button: true,
      child: GestureDetector(
        key: const Key('chat.pet.away'),
        behavior: HitTestBehavior.opaque,
        onTap: _chat.putPetAway,
        child: SizedBox(
          height: 32,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(CupertinoIcons.xmark_circle, size: 16, color: secondary),
              const SizedBox(width: 6),
              Text(L10n.text('chat.pet.away'), style: TegnalType.style(13, weight: FontWeight.w600, color: secondary)),
            ],
          ),
        ),
      ),
    );
  }

  /// Done or Skip stays here: the panel offers the answers, the one picked goes with the result, and her answer arrives here.
  void _finish(bool completed) {
    _session.composing = false;
    _chat.finishRun(completed: completed);
  }
}

/// The field over the keyboard: what she is told goes from here, and the keyboard folds once it is sent. It folds with the
/// keyboard too, and the draft stays in the session for the panel's field.
class _ChatPetComposer extends StatefulWidget {
  const _ChatPetComposer({required this.session, required this.chat, required this.thread, required this.tint});
  final ChatPetSession session;
  final ChatStore chat;
  final String thread;
  final Color tint;

  /// One line is as tall as the send button beside it.
  static const height = 40.0;

  static bool canSend(ChatPetSession session, ChatStore chat, String thread) => !chat.closed && !chat.isSending(thread) && session.draft.trim().isNotEmpty;

  static void send(ChatPetSession session, ChatStore chat, String thread) {
    if (!canSend(session, chat, thread)) return;
    final text = session.draft;
    session.draft = '';
    session.composing = false;
    chat.send(text, thread: thread);
  }

  @override
  State<_ChatPetComposer> createState() => _ChatPetComposerState();
}

class _ChatPetComposerState extends State<_ChatPetComposer> with WidgetsBindingObserver {
  late final _text = TextEditingController(text: widget.session.draft);
  final _focus = FocusNode();

  /// The keyboard came up for this field, so its going down folds the field.
  bool _keyboardSeen = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _text.addListener(() => widget.session.draft = _text.text);
    // The keyboard went down (a tap elsewhere, or the system): the field goes with it.
    _focus.addListener(() {
      if (!_focus.hasFocus) widget.session.composing = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void didChangeMetrics() {
    if (!mounted) return;
    final keyboard = View.of(context).viewInsets.bottom;
    if (keyboard > 0) {
      _keyboardSeen = true;
    } else if (_keyboardSeen) {
      // Android's back closes the keyboard without taking the focus away.
      widget.session.composing = false;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _send() => _ChatPetComposer.send(widget.session, widget.chat, widget.thread);

  @override
  Widget build(BuildContext context) {
    final label = TegnalColors.label.resolveFrom(context);
    // Sent from elsewhere (the panel's own button): the field shows what is left.
    if (_text.text != widget.session.draft) _text.text = widget.session.draft;
    final canSend = _ChatPetComposer.canSend(widget.session, widget.chat, widget.thread);
    const height = _ChatPetComposer.height;
    return Glass.surface(
      cornerRadius: 26,
      elevated: true,
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: ShapeDecoration(
          shape: RoundedSuperellipseBorder(
            borderRadius: const BorderRadius.all(Radius.circular(26)),
            side: BorderSide(color: const Color(0xFFFFFFFF).withValues(alpha: 0.16)),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: height),
                  child: CupertinoTextField(
                    key: const Key('chat.pet.composer'),
                    controller: _text,
                    focusNode: _focus,
                    placeholder: L10n.text('chat.pet.say'),
                    minLines: 1,
                    maxLines: 5,
                    textInputAction: TextInputAction.send,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    style: TegnalType.style(16, color: label),
                    decoration: BoxDecoration(color: label.withValues(alpha: 0.07), borderRadius: BorderRadius.circular(height / 2)),
                    onSubmitted: (_) => _send(),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Semantics(
                button: true,
                enabled: canSend,
                label: L10n.text('chat.pet.send'),
                child: _Pressable(
                  key: const Key('chat.pet.composer.send'),
                  onTap: canSend ? _send : null,
                  child: _ChatPetSendLabel(enabled: canSend, tint: widget.tint, size: height),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ChatPetSendLabel extends StatelessWidget {
  const _ChatPetSendLabel({required this.enabled, required this.tint, this.size = 37});
  final bool enabled;
  final Color tint;
  final double size;

  @override
  Widget build(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(shape: BoxShape.circle, color: enabled ? tint : secondary.withValues(alpha: 0.35)),
      child: const Icon(CupertinoIcons.arrow_up, size: 17, color: Color(0xFFFFFFFF)),
    );
  }
}

/// The task as it stands: its title, the time left or the count, a bar, and Done and Skip.
class _ChatPetTaskCard extends StatelessWidget {
  const _ChatPetTaskCard({required this.run, required this.tint, required this.finish});
  final ChatExerciseRun run;
  final Color tint;
  final void Function(bool completed) finish;

  @override
  Widget build(BuildContext context) {
    final label = TegnalColors.label.resolveFrom(context), secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final green = SystemColors.green.resolveFrom(context);
    final accent = run.goalReached ? green : tint;
    final progress = ChatPetText.progress(run);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: ShapeDecoration(
        color: accent.withValues(alpha: 0.1),
        shape: const RoundedSuperellipseBorder(borderRadius: BorderRadius.all(Radius.circular(18))),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(L10n.text('chat.pet.task'), style: TegnalType.style(11, weight: FontWeight.w800, color: accent)),
              const SizedBox(width: 6),
              Expanded(
                child: Text(run.exercise.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TegnalType.style(12, weight: FontWeight.w600, color: secondary)),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Text(
                run.isTime ? ChatExerciseText.clock(run.remaining()) : '${run.count} / ${run.exercise.goalValue}',
                key: const Key('chat.pet.panelTimer'),
                style: TegnalType.style(30, weight: FontWeight.w700, color: run.paused ? secondary : label)
                    .copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
              ),
              if (run.goalReached) ...[const SizedBox(width: 10), Icon(CupertinoIcons.checkmark_seal_fill, size: 22, color: green)],
              const Spacer(),
              if (run.isTime)
                _circle(
                  run.paused ? CupertinoIcons.play_fill : CupertinoIcons.pause_fill,
                  L10n.text(run.paused ? 'chat.exercise.resume' : 'chat.exercise.pause'),
                  run.goalReached ? null : run.togglePause,
                )
              else
                _circle(CupertinoIcons.plus, L10n.text('Increase Count'), () => run.adjust(1)),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: SizedBox(
              height: 5,
              child: Stack(
                children: [
                  Positioned.fill(child: ColoredBox(color: label.withValues(alpha: 0.12))),
                  FractionallySizedBox(widthFactor: progress, child: ColoredBox(color: accent)),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Semantics(
                  button: true,
                  child: _Pressable(
                    key: const Key('chat.pet.done'),
                    onTap: () => finish(true),
                    child: Container(
                      height: 42,
                      decoration: ShapeDecoration(color: accent, shape: const StadiumBorder()),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Icon(CupertinoIcons.checkmark, size: 16, color: Color(0xFFFFFFFF)),
                          const SizedBox(width: 6),
                          Text(L10n.text('chat.exercise.done'), style: TegnalType.style(15, weight: FontWeight.w700, color: const Color(0xFFFFFFFF))),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Semantics(
                button: true,
                child: _Pressable(
                  key: const Key('chat.pet.skip'),
                  onTap: () => finish(false),
                  child: Container(
                    height: 42,
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    alignment: Alignment.center,
                    decoration: ShapeDecoration(color: label.withValues(alpha: 0.07), shape: const StadiumBorder()),
                    child: Text(L10n.text('chat.exercise.skip'), style: TegnalType.style(15, weight: FontWeight.w600, color: secondary)),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _circle(IconData icon, String label, VoidCallback? onTap) => Semantics(
    button: true,
    label: label,
    enabled: onTap != null,
    child: _Pressable(
      onTap: onTap,
      child: Opacity(
        opacity: onTap == null ? 0.35 : 1,
        child: Container(
          width: 42,
          height: 42,
          decoration: BoxDecoration(shape: BoxShape.circle, color: tint.withValues(alpha: 0.16)),
          child: Icon(icon, size: 17, color: tint),
        ),
      ),
    ),
  );
}

/// Shrinks a little under the finger.
class _Pressable extends StatefulWidget {
  const _Pressable({super.key, required this.child, this.onTap});
  final Widget child;
  final VoidCallback? onTap;

  @override
  State<_Pressable> createState() => _PressableState();
}

class _PressableState extends State<_Pressable> {
  bool _down = false;

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: widget.onTap,
    onTapDown: widget.onTap == null ? null : (_) => setState(() => _down = true),
    onTapUp: (_) => setState(() => _down = false),
    onTapCancel: () => setState(() => _down = false),
    child: AnimatedScale(scale: _down ? 0.94 : 1, duration: const Duration(milliseconds: 120), child: widget.child),
  );
}

/// The ring around her portrait: how much of the task is done, green once the goal is reached.
class _ChatPetRing extends StatelessWidget {
  const _ChatPetRing({required this.run, required this.tint});
  final ChatExerciseRun? run;
  final Color tint;

  @override
  Widget build(BuildContext context) {
    final run = this.run;
    final green = SystemColors.green.resolveFrom(context);
    return CustomPaint(
      painter: _RingPainter(
        fill: TegnalColors.elevatedGlassFill.resolveFrom(context),
        track: TegnalColors.label.resolveFrom(context).withValues(alpha: 0.16),
        color: run?.goalReached == true ? green : tint,
        progress: run == null ? null : ChatPetText.progress(run),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  const _RingPainter({required this.fill, required this.track, required this.color, required this.progress});
  final Color fill;
  final Color track;
  final Color color;
  final double? progress;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2;
    canvas.drawCircle(center, radius, Paint()..color = fill);
    final progress = this.progress;
    if (progress == null) {
      canvas.drawCircle(center, radius - 1.5, Paint()..style = PaintingStyle.stroke..strokeWidth = 3..color = color.withValues(alpha: 0.75));
      return;
    }
    final rect = Rect.fromCircle(center: center, radius: radius - 2.5);
    canvas.drawCircle(center, radius - 2.5, Paint()..style = PaintingStyle.stroke..strokeWidth = 5..color = track);
    if (progress > 0) {
      canvas.drawArc(rect, -math.pi / 2, 2 * math.pi * progress, false,
          Paint()..style = PaintingStyle.stroke..strokeWidth = 5..strokeCap = StrokeCap.round..color = color);
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.progress != progress || old.color != color || old.fill != fill || old.track != track;
}

/// Time left (or the count) on a small capsule under the portrait.
class _ChatPetClock extends StatelessWidget {
  const _ChatPetClock({required this.run, required this.tint});
  final ChatExerciseRun run;
  final Color tint;

  @override
  Widget build(BuildContext context) {
    final color = run.goalReached ? SystemColors.green.resolveFrom(context) : run.paused ? const Color(0xFF8E8E93) : tint;
    const white = Color(0xFFFFFFFF);
    return ExcludeSemantics(
      child: Container(
        key: const Key('chat.pet.timer'),
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: ShapeDecoration(
          color: color,
          shape: StadiumBorder(side: BorderSide(color: white.withValues(alpha: 0.9), width: 1.5)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (run.goalReached) ...[const Icon(CupertinoIcons.checkmark, size: 10, color: white), const SizedBox(width: 3)]
            else if (run.paused) ...[const Icon(CupertinoIcons.pause_fill, size: 9, color: white), const SizedBox(width: 3)],
            Text(
              run.isTime ? ChatExerciseText.clock(run.remaining()) : '${run.count}/${run.exercise.goalValue}',
              style: TegnalType.style(11, weight: FontWeight.w700, color: white).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
            ),
          ],
        ),
      ),
    );
  }
}

/// Three dots on her portrait while she writes.
class _ChatPetTyping extends StatelessWidget {
  const _ChatPetTyping({required this.tint});
  final Color tint;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      decoration: ShapeDecoration(color: TegnalColors.elevatedGlassFill.resolveFrom(context), shape: const StadiumBorder()),
      child: SizedBox(height: 10, child: ChatTypingIndicator(tint: tint, bare: true)),
    ),
  );
}

/// Her face in a circle: the pose's close-up, or the pose cropped to her face. Her colour and initial until it arrives; the
/// last face stays while the next one loads.
class ChatPetPortrait extends StatefulWidget {
  const ChatPetPortrait({super.key, required this.bot, required this.face, required this.tint});
  final ChatBot bot;
  final ({Uri url, bool closeUp})? face;
  final Color tint;

  @override
  State<ChatPetPortrait> createState() => _ChatPetPortraitState();
}

class _ChatPetPortraitState extends State<ChatPetPortrait> {
  ui.Image? _image;
  bool _closeUp = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(ChatPetPortrait old) {
    super.didUpdateWidget(old);
    if (old.face?.url != widget.face?.url) _load();
  }

  Future<void> _load() async {
    final face = widget.face;
    if (face == null || face.url.host == ChatFixtureHost.name) return;
    final image = await ChatPetFace.fetch(face.url);
    if (!mounted || widget.face?.url != face.url || image == null) return;
    setState(() {
      _image = image;
      _closeUp = face.closeUp;
    });
  }

  @override
  Widget build(BuildContext context) {
    final face = widget.face;
    final image = _image;
    final Widget picture;
    if (face != null && face.url.host == ChatFixtureHost.name) {
      picture = ChatFixturePicture(name: face.url.pathSegments.lastOrNull ?? '', aspectRatio: 1);
    } else if (image != null) {
      final full = Size(image.width.toDouble(), image.height.toDouble());
      final source = _closeUp ? Offset.zero & full : ChatPetFace.crop(full);
      picture = CustomPaint(key: ValueKey(image), painter: _FacePainter(image, source), child: const SizedBox.expand());
    } else {
      picture = Center(
        child: Text(
          widget.bot.name.text.characters.take(1).toString(),
          style: TegnalType.style(24, weight: FontWeight.w700, color: const Color(0xFFFFFFFF)),
        ),
      );
    }
    return ExcludeSemantics(
      child: ClipOval(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [widget.tint.withValues(alpha: 0.7), widget.tint],
            ),
          ),
          child: AnimatedSwitcher(duration: const Duration(milliseconds: 300), child: picture),
        ),
      ),
    );
  }
}

class _FacePainter extends CustomPainter {
  const _FacePainter(this.image, this.source);
  final ui.Image image;
  final Rect source;

  @override
  void paint(Canvas canvas, Size size) {
    // Fills the circle as `cover` would, from the square kept.
    final scale = math.max(size.width / source.width, size.height / source.height);
    final width = size.width / scale, height = size.height / scale;
    final src = Rect.fromCenter(center: source.center, width: width, height: height);
    canvas.drawImageRect(image, src, Offset.zero & size, Paint()..filterQuality = FilterQuality.medium);
  }

  @override
  bool shouldRepaint(_FacePainter old) => old.image != image || old.source != source;
}

/// Her face from a pose. A close-up (`poses[].face`) is shown as it is; a full pose is cropped to a square around where a
/// standing figure's face is, the upper middle. Nothing is stored beyond this launch.
abstract final class ChatPetFace {
  static final _cache = <Uri, ui.Image>{};

  /// The square kept from a full pose of this size: centred across, a little below the top, 38% of the width wide.
  static Rect crop(Size size) {
    final side = math.min(size.width * 0.38, size.height);
    final top = math.max(0.0, math.min(size.height * 0.06, size.height - side));
    return Rect.fromLTWH((size.width - side) / 2, top, side, side);
  }

  static Future<ui.Image?> fetch(Uri url) async {
    if (_cache[url] case final cached?) return cached;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 30);
    try {
      final request = await client.getUrl(url);
      final response = await request.close().timeout(const Duration(seconds: 30));
      if (response.statusCode < 200 || response.statusCode >= 300) return null;
      final builder = BytesBuilder(copy: false);
      await response.forEach(builder.add);
      final codec = await ui.instantiateImageCodec(builder.takeBytes());
      final frame = await codec.getNextFrame();
      return _cache[url] = frame.image;
    } on Object {
      return null;
    } finally {
      client.close();
    }
  }
}

/// Closes the screen it is in when a character's task sends the person to Image Mode, as iOS dismisses the conversation and
/// the picture viewer. A handoff made before the screen opened does not count.
class ChatHandoffCloser extends StatefulWidget {
  const ChatHandoffCloser({super.key, required this.child});
  final Widget child;

  @override
  State<ChatHandoffCloser> createState() => _ChatHandoffCloserState();
}

class _ChatHandoffCloserState extends State<ChatHandoffCloser> {
  ChatStore? _store;
  int? _token;

  @override
  void initState() {
    super.initState();
    ChatStore.live.addListener(_attach);
    _attach();
  }

  @override
  void dispose() {
    ChatStore.live.removeListener(_attach);
    _store?.removeListener(_check);
    super.dispose();
  }

  void _attach() {
    final store = ChatStore.live.value;
    if (store == _store) return;
    _store?.removeListener(_check);
    _store = store?..addListener(_check);
    _token = store?.handoff?.token;
  }

  void _check() {
    final token = _store?.handoff?.token;
    if (token == null || token == _token) return;
    _token = token;
    final route = ModalRoute.of(context);
    final navigator = route?.navigator;
    if (route == null || navigator == null) return;
    if (route.isCurrent) {
      navigator.pop();
    } else if (route.isActive) {
      navigator.removeRoute(route);
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
