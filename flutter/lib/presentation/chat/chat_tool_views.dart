import '../design/system_colors.dart';
import '../settings/settings_rows.dart';
import '../booru/censor_settings_view.dart';
import '../../core/censor/censor_settings.dart';
import '../../core/censor/censor_models.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';

import '../../core/booru/booru_models.dart';
import '../../core/booru/booru_support.dart';
import '../../core/challenge/challenge_models.dart';
import '../../core/chat/chat_capabilities.dart';
import '../../core/chat/chat_exercise_run.dart';
import '../../core/chat/chat_models.dart';
import '../../core/chat/chat_store.dart';
import '../../core/support/app_platform.dart';
import '../../core/support/l10n.dart';
import '../../core/taste/taste_models.dart';
import '../booru/booru_common.dart';
import '../booru/booru_post_view.dart';
import '../challenge/challenge_editor_view.dart' show ChallengePickerRow;
import '../design/alert_dialog.dart';
import '../design/app_sheet.dart';
import '../design/grouped_form.dart';
import '../design/ios_controls.dart';
import '../design/tegnal_theme.dart';
import 'chat_kit.dart';
import 'chat_video_views.dart';

/// The references an exercise with both kinds shows.
enum ChatReferenceKind { images, videos }

/// A tool under an answer. A tool this app does not know, or whose input does not read, shows nothing.
class ChatToolView extends StatelessWidget {
  const ChatToolView({
    super.key,
    required this.chat,
    required this.thread,
    required this.message,
    required this.tool,
    required this.latest,
    required this.booru,
    required this.tint,
  });
  final ChatStore chat;

  /// The conversation this belongs to.
  final String thread;
  final ChatMessage message;
  final ChatToolCall tool;

  /// Only the latest answer's buttons act on the conversation.
  final bool latest;
  final BooruContext booru;
  final Color tint;

  @override
  Widget build(BuildContext context) {
    switch (tool.name) {
      case 'exercise':
        final exercise = ChatExercise.parse(tool.input);
        if (exercise == null) return const SizedBox.shrink();
        return ChatExerciseMarker(exercise: exercise, tool: tool, messageID: message.id, thread: thread, chat: chat, booru: booru, tint: tint);
      case 'images':
        final images = ChatImages.parse(tool.input);
        if (images == null) return const SizedBox.shrink();
        return ChatImagesStrip(images: images, chat: chat, booru: booru);
      case 'videos':
        final videos = ChatVideos.parse(tool.input);
        if (videos == null) return const SizedBox.shrink();
        return ChatVideosStrip(videos: videos, chat: chat, booru: booru, tint: tint);
      case 'censor':
        if (ChatCensor.parse(tool.input) == null) return const SizedBox.shrink();
        return ChatCensorCard(chat: chat, thread: thread, messageID: message.id, tool: tool, tint: tint);
      case 'censor_preset':
        if (ChatCensorPreset.parse(tool.input) == null) return const SizedBox.shrink();
        return ChatCensorCard(chat: chat, thread: thread, messageID: message.id, tool: tool, tint: tint);
      case 'censor_lock':
        if (ChatCensorLock.parse(tool.input) == null) return const SizedBox.shrink();
        return ChatCensorCard(chat: chat, thread: thread, messageID: message.id, tool: tool, tint: tint);
      case 'choices':
        final choices = ChatChoices.parse(tool.input);
        if (choices == null) return const SizedBox.shrink();
        final enabled = latest && !chat.isSending(thread) && !chat.closed;
        return Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (index, option) in choices.options.indexed)
              ChatChip(
                key: Key('chat.choice.$index'),
                text: option,
                tint: tint,
                selected: tool.result == option,
                enabled: enabled,
                onPressed: () => chat.choose(option, tool: tool.id, message: message.id, thread: thread),
              ),
          ],
        );
      default:
        return const SizedBox.shrink();
    }
  }
}

// MARK: - exercise

/// An exercise's light trace in the transcript: icon, title and its state (시작 전 · 진행 중 4:12 · 완료 · 건너뜀). The exercise
/// itself lives in the panel over the conversation; tapping the row raises it, or offers Do it again once finished.
class ChatExerciseMarker extends StatelessWidget {
  const ChatExerciseMarker({
    super.key,
    required this.exercise,
    required this.tool,
    required this.messageID,
    required this.thread,
    required this.chat,
    required this.booru,
    required this.tint,
  });
  final ChatExercise exercise;
  final ChatToolCall tool;
  final String messageID;

  /// The conversation this belongs to.
  final String thread;
  final ChatStore chat;
  final BooruContext booru;
  final Color tint;

  ChatExerciseRun? get _running => chat.run?.toolID == tool.id ? chat.run : null;
  bool get _finished => _running == null && (tool.outcome != null || tool.result == 'completed' || tool.result == 'skipped');

  @override
  Widget build(BuildContext context) {
    final running = _running;
    if (running == null) return _row(context, null);
    return ListenableBuilder(listenable: running, builder: (context, _) => _row(context, running));
  }

  Widget _row(BuildContext context, ChatExerciseRun? running) {
    final finished = _finished;
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final skipped = finished && (tool.outcome?.completed == false || (tool.outcome == null && tool.result == 'skipped'));
    final icon = running != null
        ? CupertinoIcons.timer
        : finished
        ? (skipped ? CupertinoIcons.forward_end : CupertinoIcons.checkmark)
        : exercise.hasVideos && exercise.tags.isEmpty
        ? CupertinoIcons.play_rectangle
        : CupertinoIcons.pencil;
    final String state;
    if (running != null) {
      state = L10n.text('chat.exercise.running', [
        running.isTime ? ChatExerciseText.clock(running.remaining()) : L10n.text('chat.count.of', ['${running.count}', '${exercise.goalValue}']),
      ]);
    } else if (finished) {
      state = tool.outcome != null
          ? ChatExerciseText.summary(tool.outcome!)
          : L10n.text(tool.result == 'completed' ? 'chat.exercise.doneShort' : 'chat.exercise.skippedShort');
    } else {
      state = L10n.text('chat.exercise.proposed', [ChatExerciseText.goal(exercise)]);
    }
    return Semantics(
      button: !finished,
      label: '${exercise.title}, $state',
      child: GestureDetector(
        key: const Key('chat.exercise.marker'),
        behavior: HitTestBehavior.opaque,
        onTap: finished ? null : () => chat.showExercise(tool.id, thread: thread),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: ShapeDecoration(
            color: ChatColors.surface.resolveFrom(context),
            shape: StadiumBorder(
              side: BorderSide(color: tint.withValues(alpha: running == null ? 0.15 : 0.5)),
            ),
          ),
          child: Row(
            children: [
              ExcludeSemantics(
                child: Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(color: tint.withValues(alpha: 0.12), shape: BoxShape.circle),
                  child: Icon(icon, size: 16, color: skipped ? secondary : tint, fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ExcludeSemantics(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        exercise.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TegnalType.style(15, weight: FontWeight.w600, color: TegnalColors.label.resolveFrom(context)),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        state,
                        style: TegnalType.style(12, color: secondary).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              if (finished)
                ChatButton(
                  key: const Key('chat.exercise.again'),
                  title: L10n.text('chat.exercise.again'),
                  tint: tint,
                  small: true,
                  onPressed: () => chat.startExercise(
                    exercise,
                    tool: tool.id,
                    message: messageID,
                    thread: thread,
                    booru: booru.store,
                    source: booru.source,
                    videos: chatExerciseVideos(booru, exercise),
                  ),
                )
              else
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Icon(
                    running?.resident == true ? CupertinoIcons.photo : CupertinoIcons.chevron_up,
                    size: 13,
                    color: TegnalColors.tertiaryLabel.resolveFrom(context),
                    fontWeight: FontWeight.w700,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// How far the exercise panel is pulled up.
enum ChatPanelDetent { peek, full }

/// The exercise, as a panel with a grabber sitting right above the input bar, resting at two heights: peek (title, goal
/// and Start — or, running, the time left, pause and Done) and full, which reaches from the input bar up to the window's
/// top inset (the big clock or counter and its controls first, then the instruction, the reference pictures' source and
/// tags, and every reference picture). It stays at least at peek while the exercise is proposed or running; the chat
/// above stays usable.
class ChatExercisePanel extends StatefulWidget {
  const ChatExercisePanel({
    super.key,
    required this.exercise,
    required this.toolID,
    required this.messageID,
    required this.thread,
    required this.chat,
    required this.booru,
    required this.tint,
    required this.detent,
    required this.onDetent,
    required this.available,
  });
  final ChatExercise exercise;
  final String toolID;
  final String messageID;

  /// The conversation this belongs to.
  final String thread;
  final ChatStore chat;
  final BooruContext booru;
  final Color tint;
  final ChatPanelDetent detent;
  final ValueChanged<ChatPanelDetent> onDetent;

  /// The height from the input bar up to the window's top inset: what full fills.
  final double available;

  static double peekHeight(BuildContext context) => MediaQuery.textScalerOf(context).scale(80).clamp(80, 140);

  @override
  State<ChatExercisePanel> createState() => _ChatExercisePanelState();
}

class _ChatExercisePanelState extends State<ChatExercisePanel> {
  double _drag = 0;
  bool _dragging = false;

  /// Which references show when the exercise has both (§11.2).
  ChatReferenceKind _referenceKind = ChatReferenceKind.images;

  ChatStore get chat => widget.chat;
  ChatExercise get exercise => widget.exercise;
  Color get tint => widget.tint;
  ChatExerciseRun? get _run => chat.run?.toolID == widget.toolID ? chat.run : null;

  double _height(ChatPanelDetent detent) {
    final peek = ChatExercisePanel.peekHeight(context);
    return detent == ChatPanelDetent.peek ? peek : math.max(peek + 120, widget.available);
  }

  void _dragUpdate(DragUpdateDetails details) => setState(() {
    _dragging = true;
    _drag += details.delta.dy;
  });

  void _dragEnd(DragEndDetails details) {
    // Nearer resting height, with the flick's speed counted in.
    final target = _height(widget.detent) - (_drag + (details.primaryVelocity ?? 0) * 0.2);
    final next = (_height(ChatPanelDetent.full) - target).abs() < (_height(ChatPanelDetent.peek) - target).abs() ? ChatPanelDetent.full : ChatPanelDetent.peek;
    setState(() {
      _dragging = false;
      _drag = 0;
    });
    widget.onDetent(next);
  }

  @override
  Widget build(BuildContext context) {
    final run = _run;
    if (run == null) return _panel(context, null);
    return ListenableBuilder(listenable: run, builder: (context, _) => _panel(context, run));
  }

  Widget _panel(BuildContext context, ChatExerciseRun? run) {
    final peek = ChatExercisePanel.peekHeight(context);
    final full = _height(ChatPanelDetent.full);
    final current = (_height(widget.detent) - _drag).clamp(peek, full);
    final surface = ChatColors.surface.resolveFrom(context);
    const radius = BorderRadius.vertical(top: Radius.circular(24));
    return Semantics(
      container: true,
      explicitChildNodes: true,
      child: AnimatedContainer(
        key: const Key('chat.exercise.panel'),
        duration: _dragging ? Duration.zero : const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
        height: current,
        width: double.infinity,
        decoration: ShapeDecoration(
          color: surface,
          shape: RoundedSuperellipseBorder(borderRadius: radius),
          shadows: [BoxShadow(color: const Color(0xFF000000).withValues(alpha: 0.28), blurRadius: 36, offset: const Offset(0, -2))],
        ),
        foregroundDecoration: _EdgeDecoration(color: tint.withValues(alpha: run == null ? 0.2 : 0.45)),
        clipBehavior: Clip.antiAlias,
        child: OverflowBox(
          alignment: Alignment.topCenter,
          minHeight: 0,
          maxHeight: math.max(current, peek),
          child: Column(
            children: [
              _grabber(context),
              Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 10), child: _header(context, run)),
              if (current > peek + 24) ...[
                Container(height: 0.5, color: TegnalColors.separator.resolveFrom(context).withValues(alpha: 0.5)),
                Expanded(child: _details(context, run)),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// The grabber: drag between heights, or tap to toggle.
  Widget _grabber(BuildContext context) => Semantics(
    label: L10n.text('chat.panel.handle'),
    value: L10n.text(widget.detent == ChatPanelDetent.full ? 'chat.panel.full' : 'chat.panel.peek'),
    increasedValue: L10n.text('chat.panel.full'),
    decreasedValue: L10n.text('chat.panel.peek'),
    button: true,
    onIncrease: () => widget.onDetent(ChatPanelDetent.full),
    onDecrease: () => widget.onDetent(ChatPanelDetent.peek),
    child: GestureDetector(
      key: const Key('chat.panel.grabber'),
      behavior: HitTestBehavior.opaque,
      onTap: () => widget.onDetent(widget.detent == ChatPanelDetent.full ? ChatPanelDetent.peek : ChatPanelDetent.full),
      onVerticalDragUpdate: _dragUpdate,
      onVerticalDragEnd: _dragEnd,
      child: SizedBox(
        height: 18,
        width: double.infinity,
        child: Center(
          child: Container(
            width: 36,
            height: 5,
            decoration: ShapeDecoration(color: TegnalColors.tertiaryLabel.resolveFrom(context), shape: const StadiumBorder()),
          ),
        ),
      ),
    ),
  );

  // MARK: Header (always shown)

  Widget _header(BuildContext context, ChatExerciseRun? run) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final label = TegnalColors.label.resolveFrom(context);
    final peek = widget.detent == ChatPanelDetent.peek;
    final Widget subtitle;
    if (run != null) {
      final text = run.isTime
          ? (run.goalReached ? L10n.text('chat.exercise.goalReached') : L10n.text('chat.exercise.left', [ChatExerciseText.duration(run.remaining())]))
          : L10n.text('chat.count.of', ['${run.count}', '${exercise.goalValue}']);
      subtitle = Text(text, style: TegnalType.style(15, color: run.goalReached ? tint : secondary));
    } else {
      subtitle = Row(
        children: [
          Icon(exercise.kind == ChallengeGoalMode.time ? CupertinoIcons.timer : CupertinoIcons.square_stack, size: 15, color: secondary),
          const SizedBox(width: 5),
          Text(ChatExerciseText.goal(exercise), style: TegnalType.style(15, color: secondary)),
        ],
      );
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragUpdate: _dragUpdate,
      onVerticalDragEnd: _dragEnd,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    exercise.title,
                    key: const Key('chat.exercise.title'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TegnalType.style(17, weight: FontWeight.w600, color: label),
                  ),
                  const SizedBox(height: 2),
                  subtitle,
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (run != null) ...[
              if (peek && run.isTime) ...[
                ExcludeSemantics(
                  child: Text(
                    ChatExerciseText.clock(run.remaining()),
                    style: TegnalType.style(
                      22,
                      weight: FontWeight.w600,
                      color: run.paused ? secondary : label,
                    ).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                  ),
                ),
                const SizedBox(width: 12),
              ],
              if (run.isTime)
                ChatCircleButton(
                  key: const Key('chat.exercise.pause'),
                  icon: run.paused ? CupertinoIcons.play_fill : CupertinoIcons.pause_fill,
                  label: L10n.text(run.paused ? 'chat.exercise.resume' : 'chat.exercise.pause'),
                  tint: tint,
                  onPressed: run.goalReached ? null : run.togglePause,
                )
              else
                ChatCircleButton(
                  key: const Key('chat.exercise.increment'),
                  icon: CupertinoIcons.plus,
                  label: L10n.text('Increase Count'),
                  tint: tint,
                  onPressed: () => run.adjust(1),
                ),
              if (peek) ...[
                const SizedBox(width: 12),
                ChatCircleButton(
                  key: const Key('chat.exercise.peekDone'),
                  icon: CupertinoIcons.checkmark,
                  label: L10n.text('chat.exercise.done'),
                  tint: tint,
                  prominent: true,
                  onPressed: () => chat.finishRun(completed: true),
                ),
              ],
            ] else ...[
              ChatButton(
                key: const Key('chat.exercise.start'),
                title: L10n.text('chat.exercise.start'),
                icon: CupertinoIcons.play_fill,
                tint: tint,
                prominent: true,
                height: 36,
                onPressed: _start,
              ),
              const SizedBox(width: 12),
              Semantics(
                button: true,
                label: L10n.text('chat.exercise.dismiss'),
                excludeSemantics: true,
                child: GestureDetector(
                  key: const Key('chat.exercise.dismiss'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => chat.dismissExercise(widget.toolID, thread: widget.thread),
                  child: Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(color: ChatColors.fill.resolveFrom(context), shape: BoxShape.circle),
                    child: Icon(CupertinoIcons.xmark, size: 12, color: secondary, fontWeight: FontWeight.w800),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  void _start() {
    final started = chat.startExercise(
      exercise,
      tool: widget.toolID,
      message: widget.messageID,
      thread: widget.thread,
      booru: widget.booru.store,
      source: widget.booru.source,
      videos: chatExerciseVideos(widget.booru, exercise),
    );
    if (!started) {
      showCupertinoDialog<void>(
        context: context,
        builder: (context) => TegnalAlertDialog(
          title: Text(L10n.text('Unable to Continue')),
          content: Text(L10n.text('chat.error.upstream')),
          actions: [CupertinoDialogAction(isDefaultAction: true, onPressed: () => Navigator.pop(context), child: Text(L10n.text('OK')))],
        ),
      );
    } else {
      widget.onDetent(ChatPanelDetent.full);
    }
  }

  // MARK: Details (full)

  Widget _details(BuildContext context, ChatExerciseRun? run) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    Widget instruction() => Text(exercise.instruction, style: TegnalType.style(17, color: secondary));
    final children = run != null
        ? <Widget>[
            // The clock and its controls first, where the thumb is; then what to draw and the pictures.
            _meter(context, run),
            _buttons(context, run),
            if (exercise.instruction.isNotEmpty) instruction(),
            Container(height: 0.5, color: TegnalColors.separator.resolveFrom(context)),
            if (exercise.hasImages && exercise.hasVideos) ...[
              // Both kinds: one at a time, switched at the top, so neither long grid buries the other.
              TegnalSegmented<ChatReferenceKind>(
                key: const Key('chat.exercise.referenceKind'),
                options: [(ChatReferenceKind.images, L10n.text('chat.references')), (ChatReferenceKind.videos, L10n.text('chat.references.videos'))],
                selected: _referenceKind,
                onSelected: (kind) => setState(() => _referenceKind = kind),
              ),
              if (_referenceKind == ChatReferenceKind.images) ..._references(context, run, titled: false) else ..._videoReferences(context, run, titled: false),
            ] else if (exercise.hasVideos)
              ..._videoReferences(context, run)
            else
              ..._references(context, run),
          ]
        : <Widget>[
            if (exercise.instruction.isNotEmpty) instruction(),
            if (exercise.tags.isNotEmpty) ChatTagChips(tags: exercise.tags),
            if (exercise.hasVideos) ChatQueryChip(query: exercise.videoQuery),
            if (exercise.hasVideos && !ChatVideoSupport.usable(widget.booru)) const ChatVideoUnavailable(),
            Text(
              L10n.text(exercise.hasVideos ? (exercise.hasImages ? 'chat.exercise.startHintBoth' : 'chat.exercise.startHintVideo') : 'chat.exercise.startHint'),
              style: TegnalType.style(13, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
            ),
          ];
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (run != null && notification.metrics.extentAfter < 400) unawaited(run.loadMore());
        return false;
      },
      child: SingleChildScrollView(
        key: const Key('chat.exercise.details'),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (index, child) in children.indexed) ...[if (index > 0) const SizedBox(height: 16), child],
          ],
        ),
      ),
    );
  }

  Widget _meter(BuildContext context, ChatExerciseRun run) {
    final label = TegnalColors.label.resolveFrom(context);
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final clockSize = MediaQuery.textScalerOf(context).scale(52);
    final tabular = const [FontFeature.tabularFigures()];
    final List<Widget> rows;
    if (run.isTime) {
      final left = run.remaining();
      rows = [
        Semantics(
          label: L10n.text('chat.exercise.left', [ChatExerciseText.duration(left)]),
          excludeSemantics: true,
          child: Text(
            ChatExerciseText.clock(left),
            key: const Key('chat.exercise.clock'),
            style: TegnalType.style(
              clockSize,
              weight: FontWeight.w600,
              color: run.paused ? secondary : label,
            ).copyWith(fontFeatures: tabular, letterSpacing: 0),
          ),
        ),
        const SizedBox(height: 8),
        ChatProgressBar(value: 1 - left / math.max(1, exercise.goalValue), tint: tint),
      ];
    } else {
      rows = [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            ChatCircleButton(
              icon: CupertinoIcons.minus,
              label: L10n.text('Decrease Count'),
              tint: tint,
              size: 52,
              iconSize: 22,
              onPressed: run.count == 0 ? null : () => run.adjust(-1),
            ),
            const SizedBox(width: 22),
            Text(
              L10n.text('chat.count.of', ['${run.count}', '${exercise.goalValue}']),
              key: const Key('chat.exercise.count'),
              style: TegnalType.style(clockSize * 0.75, weight: FontWeight.w600, color: label).copyWith(fontFeatures: tabular, letterSpacing: 0),
            ),
            const SizedBox(width: 22),
            ChatCircleButton(
              icon: CupertinoIcons.plus,
              label: L10n.text('Increase Count'),
              tint: tint,
              size: 52,
              iconSize: 22,
              prominent: true,
              onPressed: () => run.adjust(1),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ChatProgressBar(value: run.count / math.max(1, exercise.goalValue), tint: tint),
      ];
    }
    return Column(
      children: [
        ...rows,
        if (run.paused) ...[const SizedBox(height: 8), Text(L10n.text('chat.exercise.paused'), style: TegnalType.style(15, color: secondary))],
      ],
    );
  }

  Widget _buttons(BuildContext context, ChatExerciseRun run) {
    final large = MediaQuery.textScalerOf(context).scale(17) > 28;
    final pause = run.isTime && !run.goalReached
        ? ChatButton(
            title: L10n.text(run.paused ? 'chat.exercise.resume' : 'chat.exercise.pause'),
            icon: run.paused ? CupertinoIcons.play_fill : CupertinoIcons.pause_fill,
            tint: tint,
            expand: true,
            height: 46,
            onPressed: run.togglePause,
          )
        : null;
    final done = ChatButton(
      key: const Key('chat.exercise.done'),
      title: L10n.text('chat.exercise.done'),
      icon: CupertinoIcons.checkmark,
      tint: tint,
      prominent: true,
      expand: true,
      height: 46,
      onPressed: () => chat.finishRun(completed: true),
    );
    return Column(
      children: [
        if (large) ...[
          ?pause,
          if (pause != null) const SizedBox(height: 10),
          done,
        ] else
          Row(
            children: [
              if (pause != null) ...[Expanded(child: pause), const SizedBox(width: 10)],
              Expanded(child: done),
            ],
          ),
        const SizedBox(height: 4),
        GestureDetector(
          key: const Key('chat.exercise.skip'),
          behavior: HitTestBehavior.opaque,
          onTap: () => chat.finishRun(completed: false),
          child: SizedBox(
            height: 36,
            width: double.infinity,
            child: Center(
              child: Text(L10n.text('chat.exercise.skip'), style: TegnalType.style(15, color: TegnalColors.secondaryLabel.resolveFrom(context))),
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _references(BuildContext context, ChatExerciseRun run, {bool titled = true}) {
    final posts = run.loader.visiblePosts;
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final place = run.place;
    Widget body;
    if (run.searching) {
      body = SizedBox(
        height: 100,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CupertinoActivityIndicator(),
              const SizedBox(height: 8),
              Text(L10n.text('chat.exercise.finding'), style: TegnalType.style(15, color: secondary)),
            ],
          ),
        ),
      );
    } else if (place == null || place.servers.isEmpty) {
      body = Text(L10n.text('chat.images.noServer'), style: TegnalType.style(13, color: secondary));
    } else if (posts.isEmpty) {
      body = Text(run.loader.error ?? L10n.text('chat.images.none'), style: TegnalType.style(13, color: secondary));
    } else {
      body = LayoutBuilder(
        builder: (context, constraints) {
          const spacing = 6.0;
          final columns = ((constraints.maxWidth + spacing) / (96 + spacing)).floor().clamp(1, 12);
          final width = math.min(180.0, (constraints.maxWidth - spacing * (columns - 1)) / columns);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: spacing,
                runSpacing: spacing,
                children: [
                  for (final post in posts)
                    SizedBox(
                      width: width,
                      child: ChatReferenceThumbnail(post: post, booru: widget.booru, open: () => _view(context, run, post)),
                    ),
                ],
              ),
              if (run.loader.loading)
                const Padding(
                  padding: EdgeInsets.only(top: 12),
                  child: Center(child: CupertinoActivityIndicator()),
                ),
            ],
          );
        },
      );
    }
    return [
      Row(
        children: [
          Expanded(
            child: titled
                ? Text(
                    L10n.text('chat.references'),
                    style: TegnalType.style(15, weight: FontWeight.w600, color: TegnalColors.label.resolveFrom(context)),
                  )
                : const SizedBox.shrink(),
          ),
          ChatButton(
            key: const Key('chat.exercise.source'),
            title: _sourceName(run),
            icon: place?.kind == 'folder' ? CupertinoIcons.folder : CupertinoIcons.rectangle_stack,
            tint: tint,
            small: true,
            onPressed: () => showAppSheet<void>(
              context,
              builder: (context, controller) => ChatSourceSheet(run: run, chat: chat, booru: widget.booru, tint: tint),
            ),
          ),
        ],
      ),
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ChatTagChips(
            tags: run.tags,
            edit: () => showAppSheet<void>(
              context,
              medium: true,
              builder: (context, controller) => ChatTagsSheet(run: run, tint: tint),
            ),
          ),
          if (run.tags.join(' ') != exercise.tags.join(' ') && !run.searching && exercise.tags.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(L10n.text('chat.exercise.fewerTags', [exercise.tags.join(' ')]), style: TegnalType.style(12, color: secondary)),
          ],
        ],
      ),
      body,
    ];
  }

  /// §11.2: a video exercise's references: video mode's cards for the query. A card plays in video mode's player, with the
  /// exercise's pill on top; the clock keeps running.
  List<Widget> _videoReferences(BuildContext context, ChatExerciseRun run, {bool titled = true}) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    Widget body;
    if (run.videoUnavailable) {
      body = const ChatVideoUnavailable();
    } else if (run.searchingVideos) {
      body = SizedBox(
        height: 100,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CupertinoActivityIndicator(),
              const SizedBox(height: 8),
              Text(L10n.text('chat.exercise.finding'), style: TegnalType.style(15, color: secondary)),
            ],
          ),
        ),
      );
    } else if (run.videos.isEmpty) {
      final failure = run.videoFailure;
      body = Text(failure == null ? L10n.text('chat.videos.none') : ChatVideoSupport.message(failure), style: TegnalType.style(13, color: secondary));
    } else {
      body = LayoutBuilder(
        builder: (context, constraints) {
          const spacing = 10.0;
          final columns = ((constraints.maxWidth + spacing) / (150 + spacing)).floor().clamp(1, 8);
          final width = math.min(260.0, (constraints.maxWidth - spacing * (columns - 1)) / columns);
          return Wrap(
            spacing: spacing,
            runSpacing: 14,
            children: [
              for (final item in run.videos)
                ChatVideoCard(
                  item: item,
                  width: width,
                  open: () => ChatVideoSupport.open(context, item: item, run: run, chat: chat, tint: tint),
                ),
            ],
          );
        },
      );
    }
    return [
      if (titled)
        Text(
          L10n.text('chat.references.videos'),
          style: TegnalType.style(15, weight: FontWeight.w600, color: TegnalColors.label.resolveFrom(context)),
        ),
      ChatQueryChip(query: exercise.videoQuery),
      KeyedSubtree(key: const Key('chat.exercise.videos'), child: body),
    ];
  }

  String _sourceName(ChatExerciseRun run) {
    final place = run.place;
    if (place == null) return L10n.text('Image Source');
    if (place.kind == 'folder') {
      final folder = widget.booru.store.folders().where((folder) => folder.id == place.folderID).firstOrNull;
      if (folder != null) return folder.displayName;
    }
    if (place.servers.length == 1) return place.servers.first.displayName;
    return place.servers.isEmpty ? L10n.text('Image Source') : L10n.text('chat.references.servers', ['${place.servers.length}']);
  }

  void _view(BuildContext context, ChatExerciseRun run, BooruPost post) {
    final place = run.place;
    if (place == null) return;
    BooruPostView.open(
      context,
      booru: widget.booru,
      post: post,
      posts: run.loader.visiblePosts,
      discovery: DiscoveryContext(),
      source: place.feed,
      challenge: run.controller,
      challengeControls: ChatExercisePill(run: run, chat: chat, tint: tint),
      loadMore: () async {
        await run.loadMore();
        return BooruViewerBatch(posts: run.loader.visiblePosts, hasMore: run.loader.hasMore, failure: run.loader.error);
      },
    );
  }
}

/// The panel's top edge: a thin line of the bot's colour fading out down the corners.
class _EdgeDecoration extends Decoration {
  const _EdgeDecoration({required this.color});
  final Color color;
  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) => _EdgePainter(color);
}

class _EdgePainter extends BoxPainter {
  _EdgePainter(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final size = configuration.size;
    if (size == null) return;
    final rect = offset & Size(size.width, math.min(40, size.height));
    final path = const RoundedSuperellipseBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))).getOuterPath((offset & size).deflate(0.5));
    canvas.save();
    canvas.clipRect(rect);
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..shader = LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [color, color.withValues(alpha: 0)]).createShader(rect),
    );
    canvas.restore();
  }
}

class ChatProgressBar extends StatelessWidget {
  const ChatProgressBar({super.key, required this.value, required this.tint});
  final double value;
  final Color tint;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SizedBox(
      height: 6,
      child: LayoutBuilder(
        builder: (context, constraints) => Stack(
          children: [
            Container(
              decoration: ShapeDecoration(color: tint.withValues(alpha: 0.15), shape: const StadiumBorder()),
            ),
            AnimatedContainer(
              duration: const Duration(milliseconds: 900),
              width: constraints.maxWidth * value.clamp(0.0, 1.0),
              decoration: ShapeDecoration(color: tint, shape: const StadiumBorder()),
            ),
          ],
        ),
      ),
    ),
  );
}

/// Search tags as quiet chips, with ✎ to change them when [edit] is given.
class ChatTagChips extends StatelessWidget {
  const ChatTagChips({super.key, required this.tags, this.edit});
  final List<String> tags;
  final VoidCallback? edit;

  @override
  Widget build(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final fill = ChatColors.fill.resolveFrom(context);
    Widget chip(Widget child) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: ShapeDecoration(color: fill, shape: const StadiumBorder()),
      child: child,
    );
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final tag in tags)
          chip(
            Text(
              tag.replaceAll('_', ' '),
              style: TegnalType.style(12, weight: FontWeight.w500, color: secondary),
            ),
          ),
        if (edit != null)
          Semantics(
            button: true,
            label: L10n.text('chat.tags.edit'),
            excludeSemantics: true,
            child: GestureDetector(
              key: const Key('chat.exercise.editTags'),
              onTap: edit,
              child: chip(Icon(CupertinoIcons.pencil, size: 15, color: secondary)),
            ),
          ),
      ],
    );
  }
}

/// One reference picture, with its own hit area.
class ChatReferenceThumbnail extends StatelessWidget {
  const ChatReferenceThumbnail({super.key, required this.post, required this.booru, required this.open, this.height});
  final BooruPost post;
  final BooruContext booru;
  final VoidCallback open;

  /// In a strip: a fixed height, the width following the 0.78 shape.
  final double? height;

  @override
  Widget build(BuildContext context) {
    final server = booru.server(post.serverID);
    if (server == null) return const SizedBox.shrink();
    final picture = ClipRSuperellipse(
      borderRadius: BorderRadius.circular(12),
      child: IgnorePointer(
        child: BooruThumbnail(post: post, server: server, booru: booru),
      ),
    );
    return Semantics(
      button: true,
      label: L10n.text('chat.images.item', [post.tags.take(3).join(', ')]),
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: open,
        child: height == null ? AspectRatio(aspectRatio: 0.78, child: picture) : SizedBox(height: height, width: height! * 0.78, child: picture),
      ),
    );
  }
}

/// The running exercise over the picture viewer (§9.3): a small pill with the time or count left. A tap opens it in place
/// to pause or resume (or count one more), Done and Skip; a tap anywhere else, or a few quiet seconds, folds it again.
/// Folded, it never finishes the exercise.
class ChatExercisePill extends StatefulWidget {
  const ChatExercisePill({super.key, required this.run, required this.chat, required this.tint, this.centered = false, this.top = 20});
  final ChatExerciseRun run;
  final ChatStore chat;
  final Color tint;

  /// Over video mode's player (§11.2) it sits in the middle of the top, clear of the player's own corner buttons.
  final bool centered;

  /// How far under the status bar it sits.
  final double top;

  /// How long the open pill waits, untouched, before it folds.
  static const quiet = Duration(seconds: 6);

  @override
  State<ChatExercisePill> createState() => _ChatExercisePillState();
}

class _ChatExercisePillState extends State<ChatExercisePill> {
  bool _open = false;
  Timer? _fold;

  ChatExerciseRun get run => widget.run;

  @override
  void dispose() {
    _fold?.cancel();
    super.dispose();
  }

  /// Every touch inside the open pill restarts the wait before it folds. Screen-reader users fold it themselves.
  void _touched() {
    _fold?.cancel();
    if (!_open || MediaQuery.accessibleNavigationOf(context)) return;
    _fold = Timer(ChatExercisePill.quiet, () {
      if (mounted) setState(() => _open = false);
    });
  }

  void _setOpen(bool open) {
    setState(() => _open = open);
    _touched();
  }

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    final pill = Padding(
      padding: EdgeInsets.fromLTRB(14, top + widget.top, 14, 0),
      child: Align(
        alignment: widget.centered ? Alignment.topCenter : Alignment.topRight,
        child: ListenableBuilder(listenable: run, builder: (context, _) => _pill(context)),
      ),
    );
    if (!_open) return pill;
    // Anywhere else folds it; nothing underneath is touched by that tap.
    return SizedBox(
      height: MediaQuery.sizeOf(context).height,
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(key: const Key('chat.exercise.pillOutside'), behavior: HitTestBehavior.opaque, onTap: () => _setOpen(false)),
          ),
          pill,
        ],
      ),
    );
  }

  Widget _pill(BuildContext context) {
    const white = Color(0xFFFFFFFF);
    final tint = widget.tint;
    final reading = run.isTime ? ChatExerciseText.clock(run.remaining()) : L10n.text('chat.count.of', ['${run.count}', '${run.exercise.goalValue}']);
    final figures = TegnalType.style(
      15,
      weight: FontWeight.w600,
      color: run.isTime && run.paused ? white.withValues(alpha: 0.6) : white,
    ).copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
    Widget control(IconData icon, String label, VoidCallback? action) => Semantics(
      button: true,
      label: label,
      enabled: action != null,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: action == null
            ? null
            : () {
                action();
                _touched();
              },
        child: Opacity(
          opacity: action == null ? 0.4 : 1,
          child: Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(color: white.withValues(alpha: 0.14), shape: BoxShape.circle),
            child: Icon(icon, size: 15, color: white, fontWeight: FontWeight.w700),
          ),
        ),
      ),
    );
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: ShapeDecoration(
        color: const Color(0xFF000000).withValues(alpha: 0.55),
        shape: StadiumBorder(
          side: BorderSide(color: tint.withValues(alpha: run.goalReached ? 0.8 : 0.4)),
        ),
        shadows: [BoxShadow(color: const Color(0xFF000000).withValues(alpha: 0.25), blurRadius: 16, offset: const Offset(0, 3))],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            button: true,
            label: run.exercise.title,
            value: run.isTime ? L10n.text('chat.exercise.left', [ChatExerciseText.duration(run.remaining())]) : reading,
            hint: L10n.text(_open ? 'chat.pill.fold' : 'chat.pill.open'),
            excludeSemantics: true,
            child: GestureDetector(
              key: const Key('chat.exercise.pill'),
              behavior: HitTestBehavior.opaque,
              onTap: () => _setOpen(!_open),
              child: SizedBox(
                height: 36,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        run.goalReached
                            ? CupertinoIcons.checkmark_circle_fill
                            : (run.isTime && run.paused ? CupertinoIcons.pause_circle_fill : CupertinoIcons.timer),
                        size: 16,
                        color: run.goalReached ? tint : white.withValues(alpha: 0.85),
                      ),
                      const SizedBox(width: 6),
                      Text(reading, style: figures),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (_open) ...[
            const SizedBox(width: 6),
            if (run.isTime)
              control(
                run.paused ? CupertinoIcons.play_fill : CupertinoIcons.pause_fill,
                L10n.text(run.paused ? 'chat.exercise.resume' : 'chat.exercise.pause'),
                run.goalReached ? null : run.togglePause,
              )
            else
              control(CupertinoIcons.plus, L10n.text('Increase Count'), () => run.adjust(1)),
            const SizedBox(width: 6),
            Semantics(
              button: true,
              label: L10n.text('chat.exercise.done'),
              excludeSemantics: true,
              child: GestureDetector(
                key: const Key('chat.exercise.pillDone'),
                behavior: HitTestBehavior.opaque,
                onTap: () => widget.chat.finishRun(completed: true),
                child: Container(
                  height: 32,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: ShapeDecoration(color: tint, shape: const StadiumBorder()),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(CupertinoIcons.checkmark, size: 14, color: white, fontWeight: FontWeight.w700),
                      const SizedBox(width: 4),
                      Text(
                        L10n.text('chat.exercise.done'),
                        style: TegnalType.style(15, weight: FontWeight.w700, color: white),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
            GestureDetector(
              key: const Key('chat.exercise.pillSkip'),
              behavior: HitTestBehavior.opaque,
              onTap: () => widget.chat.finishRun(completed: false),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 7, 12, 7),
                child: Text(
                  L10n.text('chat.exercise.skip'),
                  style: TegnalType.style(15, weight: FontWeight.w600, color: white.withValues(alpha: 0.8)),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Where the pictures come from: servers or a saved folder (the user's own image settings still apply).
class ChatSourceSheet extends StatefulWidget {
  const ChatSourceSheet({super.key, required this.run, required this.chat, required this.booru, required this.tint});
  final ChatExerciseRun run;
  final ChatStore chat;
  final BooruContext booru;
  final Color tint;

  @override
  State<ChatSourceSheet> createState() => _ChatSourceSheetState();
}

class _ChatSourceSheetState extends State<ChatSourceSheet> {
  late String _kind = widget.run.place?.kind ?? 'servers';
  late final List<String> _servers = [...(widget.run.place?.serverIDs ?? widget.booru.store.selectedServerIDs)];
  late String? _folder = widget.run.place?.folderID;

  bool get _valid => _kind == 'servers' ? _servers.isNotEmpty : _folder != null;

  @override
  Widget build(BuildContext context) {
    final store = widget.booru.store;
    final tint = widget.tint;
    return ScrollEdgeSheet(
      bar: SheetNavigationBar(
        title: L10n.text('Image Source'),
        leading: GlassTextButton(label: L10n.text('Cancel'), onPressed: () => Navigator.of(context).pop()),
        trailing: GlassTextButton(
          label: L10n.text('Done'),
          tint: tint,
          prominent: true,
          onPressed: _valid
              ? () {
                  widget.run.useSource(kind: _kind, servers: _servers, folder: _folder, chat: widget.chat);
                  Navigator.of(context).pop();
                }
              : null,
        ),
      ),
      child: ListView(
        padding: EdgeInsets.only(top: 86, bottom: 32 + MediaQuery.paddingOf(context).bottom),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TegnalSegmented<String>(
              options: [('servers', L10n.text('Servers')), ('folder', L10n.text('Saved Folder'))],
              selected: _kind,
              onSelected: (value) => setState(() => _kind = value),
            ),
          ),
          const SizedBox(height: 20),
          FormSection(
            footer: Text(L10n.text('chat.references.sourceFooter')),
            children: [
              if (_kind == 'servers')
                for (final server in store.servers)
                  FormRow(
                    child: Row(
                      children: [
                        Expanded(child: Text(server.displayName)),
                        TegnalSwitch(
                          tint: tint,
                          value: _servers.contains(server.id),
                          onChanged: (checked) => setState(() {
                            _servers.remove(server.id);
                            if (checked) _servers.add(server.id);
                          }),
                        ),
                      ],
                    ),
                  )
              else
                ChallengePickerRow<String?>(
                  tint: tint,
                  title: L10n.text('Saved Folder'),
                  options: [(null, L10n.text('Choose a Folder')), for (final folder in store.folders()) (folder.id, folder.displayName)],
                  selected: _folder,
                  onSelected: (value) => setState(() => _folder = value),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The search tags, to change by hand: up to three, separated by spaces.
class ChatTagsSheet extends StatefulWidget {
  const ChatTagsSheet({super.key, required this.run, required this.tint});
  final ChatExerciseRun run;
  final Color tint;

  @override
  State<ChatTagsSheet> createState() => _ChatTagsSheetState();
}

class _ChatTagsSheetState extends State<ChatTagsSheet> {
  late final _text = TextEditingController(text: widget.run.tags.join(' '));

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _done() {
    widget.run.useTags(_text.text.split(RegExp(r'\s+')).where((tag) => tag.isNotEmpty).toList());
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) => ScrollEdgeSheet(
    bar: SheetNavigationBar(
      title: L10n.text('chat.tags.title'),
      leading: GlassTextButton(label: L10n.text('Cancel'), onPressed: () => Navigator.of(context).pop()),
      trailing: GlassTextButton(label: L10n.text('Done'), tint: widget.tint, prominent: true, onPressed: _done),
    ),
    child: ListView(
      padding: const EdgeInsets.only(top: 86, bottom: 24),
      children: [
        FormSection(
          footer: Text(L10n.text('chat.tags.footer')),
          children: [
            FormRow(
              child: CupertinoTextField.borderless(
                key: const Key('chat.tags.field'),
                controller: _text,
                autofocus: true,
                autocorrect: false,
                enableSuggestions: false,
                padding: EdgeInsets.zero,
                cursorColor: widget.tint,
                placeholder: L10n.text('chat.tags.placeholder'),
                placeholderStyle: TegnalType.style(17, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
                style: TegnalType.style(17, color: TegnalColors.label.resolveFrom(context)),
                onSubmitted: (_) => _done(),
              ),
            ),
          ],
        ),
      ],
    ),
  );
}

// MARK: - images

/// A few pictures for the bot's tags inside the conversation. Tapping one opens the usual picture viewer.
class ChatImagesStrip extends StatefulWidget {
  const ChatImagesStrip({super.key, required this.images, required this.chat, required this.booru});
  final ChatImages images;
  final ChatStore chat;
  final BooruContext booru;

  @override
  State<ChatImagesStrip> createState() => _ChatImagesStripState();
}

class _ChatImagesStripState extends State<ChatImagesStrip> {
  List<BooruPost> _posts = [];
  ChatImageSource? _place;
  BooruFeedLoader? _loader;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _loader?.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final place = ChatImageSource(chat: widget.chat, store: widget.booru.store, source: widget.booru.source);
    final result = await place.tags(widget.images.tags, store: widget.booru.store);
    if (!mounted) {
      result.loader.dispose();
      return;
    }
    setState(() {
      _place = place;
      _loader = result.loader;
      _posts = result.loader.visiblePosts.take(12).toList();
      _loaded = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final height = MediaQuery.textScalerOf(context).scale(128);
    return Column(
      key: const Key('chat.images'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.images.caption.isNotEmpty) ...[
          Row(
            children: [
              Icon(CupertinoIcons.photo_on_rectangle, size: 16, color: secondary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  widget.images.caption,
                  style: TegnalType.style(15, weight: FontWeight.w600, color: secondary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
        ],
        if (!_loaded)
          SizedBox(
            height: height,
            child: const Center(child: CupertinoActivityIndicator()),
          )
        else if (_posts.isEmpty)
          Text(L10n.text(widget.booru.store.servers.isEmpty ? 'chat.images.noServer' : 'chat.images.none'), style: TegnalType.style(13, color: secondary))
        else
          SizedBox(
            height: height,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _posts.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, index) => ChatReferenceThumbnail(
                post: _posts[index],
                booru: widget.booru,
                height: height,
                open: () =>
                    BooruPostView.open(context, booru: widget.booru, post: _posts[index], posts: _posts, discovery: DiscoveryContext(), source: _place?.feed),
              ),
            ),
          ),
      ],
    );
  }
}

// MARK: - censor (§13)

/// What a censor tool changed (`ChatCensorCard`): Image Mode's censor as it is now, its preset and layers, with Undo and the Censor
/// settings. When it was asked to turn on before any model was downloaded, the card offers the download and turns it on after.
class ChatCensorCard extends StatelessWidget {
  const ChatCensorCard({super.key, required this.chat, required this.thread, required this.messageID, required this.tool, required this.tint});
  final ChatStore chat;
  final String thread;
  final String messageID;
  final ChatToolCall tool;
  final Color tint;

  @override
  Widget build(BuildContext context) {
    final state = CensorState.shared, store = CensorModelStore.shared;
    if (state == null || store == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: Listenable.merge([state, store]),
      builder: (context, _) {
        final record = tool.censor;
        final settings = state.settings;
        final layers = settings.layers;
        final label = TegnalColors.label.resolveFrom(context), secondary = TegnalColors.secondaryLabel.resolveFrom(context);
        final on = settings.enabled;
        final green = SystemColors.green.resolveFrom(context);
        return Container(
          key: const Key('chat.censor.card'),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: TegnalColors.secondaryBackground.resolveFrom(context), borderRadius: BorderRadius.circular(14)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(CupertinoIcons.square_grid_2x2_fill, size: 17, color: tint),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      L10n.text(
                        tool.name == ChatCapability.censorLock.wire
                            ? (ChatCensorLock.parse(tool.input)?.lock == 'off' ? 'chat.censor.unlocked' : 'chat.censor.locked')
                            : record?.undone == true
                            ? 'chat.censor.undone'
                            : record == null
                            ? 'chat.censor.title'
                            : 'chat.censor.changed',
                      ),
                      style: TegnalType.style(15, weight: FontWeight.w600, color: label),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: ShapeDecoration(color: (on ? green : secondary).withValues(alpha: 0.18), shape: const StadiumBorder()),
                    child: Text(
                      L10n.text(on ? 'settings.value.on' : 'settings.value.off'),
                      style: TegnalType.style(13, weight: FontWeight.w600, color: on ? green : secondary),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                CensorStyle.selectionTitle(settings.selection) + (settings.isEdited(settings.selection) ? ' · ${L10n.text('censor.edited')}' : ''),
                style: TegnalType.style(13, weight: FontWeight.w600, color: secondary),
              ),
              const SizedBox(height: 10),
              for (final layer in layers)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      SettingsIconTile(icon: CensorStyle.effectSymbol(layer.effect), tint: CensorStyle.effectTint(layer.effect).resolveFrom(context), size: 24),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              layer.displayTitle,
                              style: TegnalType.style(13, weight: FontWeight.w600, color: label),
                            ),
                            Text(
                              CensorStyle.summary(layer),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TegnalType.style(12, color: secondary),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              if (record?.needsModels == true && store.installed.isEmpty) ...[
                Text(L10n.text('chat.censor.needsModels'), style: TegnalType.style(13, color: SystemColors.orange.resolveFrom(context))),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: CupertinoButton.filled(
                    key: const Key('chat.censor.download'),
                    color: tint,
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    onPressed: store.isBusy ? null : () => store.download(const [], thenEnable: true),
                    child: Text(
                      L10n.text('chat.censor.download'),
                      style: TegnalType.style(15, weight: FontWeight.w600, color: const Color(0xFFFFFFFF)),
                    ),
                  ),
                ),
                if (store.progressText((id) => store.models.where((listing) => listing.id == id).firstOrNull?.title ?? id) case final progress?)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(progress, style: TegnalType.style(12, color: secondary)),
                  ),
                if (store.failure case final failure?)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(failure, style: TegnalType.style(12, color: secondary)),
                  ),
                const SizedBox(height: 8),
              ],
              Row(
                children: [
                  if (record != null && !record.undone && record.before != null && !state.locked) ...[
                    _CardButton(
                      key: const Key('chat.censor.undo'),
                      title: L10n.text('chat.censor.undo'),
                      icon: CupertinoIcons.arrow_uturn_left,
                      tint: tint,
                      onPressed: () => chat.undoCensor(ChatCensorTool.undo(record), tool: tool.id, message: messageID, thread: thread),
                    ),
                    const SizedBox(width: 8),
                  ],
                  if (AppPlatform.hasCensorModels)
                    _CardButton(
                      key: const Key('chat.censor.settings'),
                      title: L10n.text('Censor'),
                      icon: CupertinoIcons.slider_horizontal_3,
                      tint: tint,
                      onPressed: () => showAppSheet<void>(context, builder: (context, controller) => const CensorSettingsView(sheet: true)),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

class _CardButton extends StatelessWidget {
  const _CardButton({super.key, required this.title, required this.icon, required this.tint, required this.onPressed});
  final String title;
  final IconData icon;
  final Color tint;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => CupertinoButton(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    minimumSize: const Size(0, 30),
    color: tint.withValues(alpha: 0.15),
    borderRadius: BorderRadius.circular(15),
    onPressed: onPressed,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: tint),
        const SizedBox(width: 5),
        Text(
          title,
          style: TegnalType.style(13, weight: FontWeight.w600, color: tint),
        ),
      ],
    ),
  );
}
