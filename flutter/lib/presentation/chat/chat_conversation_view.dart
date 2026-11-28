import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';

import '../../core/chat/chat_markdown.dart';
import '../../core/chat/chat_models.dart';
import '../../core/chat/chat_store.dart';
import '../../core/support/l10n.dart';
import '../booru/booru_common.dart';
import '../design/glass.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import '../navigation/app_header.dart' show rootBarHeight;
import 'chat_bot_info_view.dart';
import 'chat_kit.dart';
import 'chat_rich_text.dart';
import 'chat_tool_views.dart';
import 'chat_views.dart';

/// Tools and notes under an answer line up with its bubble, past the avatar.
abstract final class ChatLayout {
  static const avatar = 30.0;
  static const indent = avatar + 8;
}

/// One bot's conversation, the single surface for everything the bot does: the opening (greeting, or the chosen start's
/// situation and first message, §7), the messages kept on this device, the answer as it arrives, the tools under each
/// answer, and the exercise panel over the input bar.
class ChatConversationView extends StatefulWidget {
  const ChatConversationView({super.key, required this.chat, required this.botID, required this.booru});
  final ChatStore chat;
  final String botID;
  final BooruContext booru;

  @override
  State<ChatConversationView> createState() => _ChatConversationViewState();
}

class _ChatConversationViewState extends State<ChatConversationView> {
  final _input = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  ChatPanelDetent _detent = ChatPanelDetent.peek;
  String? _panelTool;
  int _raise = 0;
  int _count = 0;
  int _streamLength = 0;
  bool _wasSending = false;
  double _keyboard = 0;

  ChatStore get chat => widget.chat;
  String get botID => widget.botID;
  ChatBot? get bot => chat.bot(botID);
  List<ChatMessage> get messages => chat.messages(botID);
  bool get sending => chat.isSending(botID);
  Color get tint => bot == null ? SystemColors.indigo.resolveFrom(context) : ChatColors.of(bot!);
  ChatStart? get start => bot == null ? null : chat.startOf(bot!);

  /// Before the user's first message: the play guide and suggested replies show.
  bool get fresh => !messages.any((message) => message.role == ChatRole.user);
  bool get canSend => !sending && !chat.closed && chat.state.noticeAccepted && _input.text.trim().isNotEmpty;

  @override
  void initState() {
    super.initState();
    _raise = chat.panelRaise;
    _panelTool = chat.panelExercise(botID)?.tool.id;
    _count = messages.length;
    chat.addListener(_changed);
    _input.addListener(() => setState(() {}));
    _focus.addListener(() {
      // Typing: the panel steps down to its peek bar, which stays above the field.
      if (_focus.hasFocus) {
        _setDetent(ChatPanelDetent.peek);
        _scrollDown();
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollDown(animated: false);
      // The notice comes before the first message (§5); the input stays off until it is accepted.
      if (mounted && !chat.state.noticeAccepted) showChatNotice(context, chat);
    });
  }

  @override
  void dispose() {
    chat.removeListener(_changed);
    _input.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    final tool = chat.panelExercise(botID)?.tool.id;
    if (tool != _panelTool) {
      // A new exercise rises a little by itself; the chat stays in view above it.
      if (tool != null && chat.run?.toolID != tool) _detent = ChatPanelDetent.peek;
      if (tool == null) _detent = ChatPanelDetent.peek;
      _panelTool = tool;
      _scrollDown();
    }
    if (chat.panelRaise != _raise) {
      _raise = chat.panelRaise;
      _setDetent(ChatPanelDetent.full);
    }
    if (messages.length != _count) {
      _count = messages.length;
      _scrollDown();
    }
    final length = chat.streaming?.text.length ?? 0;
    if (length != _streamLength) {
      _streamLength = length;
      _scrollDown(animated: false);
    }
    if (_wasSending && !sending) {
      // The finished answer's tools lay out after its text: follow them down.
      Future<void>.delayed(const Duration(milliseconds: 150), _scrollDown);
    }
    _wasSending = sending;
    setState(() {});
  }

  void _setDetent(ChatPanelDetent detent) {
    if (!mounted) return;
    setState(() => _detent = detent);
    // Pulling the panel up puts the keyboard away; the panel needs the room.
    if (detent == ChatPanelDetent.full) _focus.unfocus();
    // The bottom inset follows the panel; keep the latest rows in view above it.
    if (detent == ChatPanelDetent.peek) Future<void>.delayed(const Duration(milliseconds: 320), _scrollDown);
  }

  void _scrollDown({bool animated = true}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final end = _scroll.position.maxScrollExtent;
      if (animated && !MediaQuery.disableAnimationsOf(context)) {
        _scroll.animateTo(end, duration: const Duration(milliseconds: 300), curve: Curves.easeOutCubic);
      } else {
        _scroll.jumpTo(end);
      }
    });
  }

  void _send(String text) {
    if (sending || chat.closed || !chat.state.noticeAccepted || text.trim().isEmpty) return;
    if (text == _input.text) _input.clear();
    chat.send(text, to: botID);
  }

  bool get _panelFull => _detent == ChatPanelDetent.full && chat.panelExercise(botID) != null;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final target = chat.panelExercise(botID);
    final full = _panelFull;
    if (media.viewInsets.bottom != _keyboard) {
      // The keyboard moved the input: keep the latest rows in view above it.
      final rising = media.viewInsets.bottom > _keyboard;
      _keyboard = media.viewInsets.bottom;
      if (rising) _scrollDown(animated: false);
    }
    return CupertinoTheme(
      data: CupertinoTheme.of(context).copyWith(primaryColor: tint),
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: CupertinoTheme.brightnessOf(context) == Brightness.dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
        child: ColoredBox(
          color: ChatColors.background.resolveFrom(context),
          child: Padding(
            // The keyboard pushes the panel and the input bar up together.
            padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
            child: MediaQuery.removeViewInsets(
              context: context,
              removeBottom: true,
              child: Column(
                children: [
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final peek = ChatExercisePanel.peekHeight(context);
                        return Stack(
                          children: [
                            Positioned.fill(child: _transcript(context, bottom: target == null ? 0 : peek)),
                            Positioned(
                              left: 0,
                              right: 0,
                              top: 0,
                              child: IgnorePointer(
                                ignoring: full,
                                child: AnimatedOpacity(
                                  opacity: full ? 0 : 1,
                                  duration: Duration(milliseconds: MediaQuery.disableAnimationsOf(context) ? 0 : 250),
                                  child: _header(context),
                                ),
                              ),
                            ),
                            // Full reaches the top inset: the transcript stays hidden behind the status bar too.
                            if (full)
                              Positioned(
                                left: 0,
                                right: 0,
                                top: 0,
                                height: media.padding.top,
                                child: ColoredBox(color: ChatColors.background.resolveFrom(context)),
                              ),
                            Positioned(
                              left: 0,
                              right: 0,
                              bottom: 0,
                              child: AnimatedSwitcher(
                                duration: const Duration(milliseconds: 300),
                                transitionBuilder: (child, animation) => FadeTransition(
                                  opacity: animation,
                                  child: SlideTransition(
                                    position: Tween(begin: const Offset(0, 0.3), end: Offset.zero).animate(animation),
                                    child: child,
                                  ),
                                ),
                                child: target == null
                                    ? const SizedBox.shrink()
                                    : ChatExercisePanel(
                                        key: ValueKey(target.tool.id),
                                        exercise: target.exercise,
                                        toolID: target.tool.id,
                                        messageID: target.message.id,
                                        botID: botID,
                                        chat: chat,
                                        booru: widget.booru,
                                        tint: tint,
                                        detent: _detent,
                                        onDetent: _setDetent,
                                        available: math.max(200, constraints.maxHeight - media.padding.top),
                                      ),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                  _inputBar(context),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // MARK: Header

  Widget _header(BuildContext context) {
    final label = TegnalColors.label.resolveFrom(context);
    final bot = this.bot;
    final canClear = messages.isNotEmpty || sending;
    return ChatTopEdge(
      child: Padding(
        padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
        child: SizedBox(
          height: rootBarHeight,
          child: Stack(
            children: [
              Positioned(
                left: 16,
                top: 0,
                child: Semantics(
                  button: true,
                  label: L10n.text('Back'),
                  excludeSemantics: true,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => Navigator.of(context).maybePop(),
                    child: Glass.circle(
                      child: SizedBox.square(dimension: 44, child: Icon(CupertinoIcons.chevron_left, size: 22, color: label)),
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 72,
                right: 72,
                top: 0,
                height: 44,
                child: Center(
                  child: Semantics(
                    button: true,
                    label: L10n.text('chat.info.open', [bot?.name.text ?? '']),
                    excludeSemantics: true,
                    child: GestureDetector(
                      key: const Key('chat.header'),
                      behavior: HitTestBehavior.opaque,
                      onTap: bot == null ? null : () => showChatBotInfo(context, bot: bot, chat: chat),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (bot != null) ...[ChatAvatar(bot: bot, size: 28), const SizedBox(width: 8)],
                          Flexible(
                            child: Text(
                              bot?.name.text ?? L10n.text('chat.title'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TegnalType.style(17, weight: FontWeight.w600, color: label),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                right: 16,
                top: 0,
                child: Semantics(
                  button: true,
                  enabled: canClear,
                  label: L10n.text('chat.new'),
                  excludeSemantics: true,
                  child: GestureDetector(
                    key: const Key('chat.new'),
                    behavior: HitTestBehavior.opaque,
                    onTap: canClear ? _confirmNew : null,
                    child: Glass.circle(
                      child: SizedBox.square(
                        dimension: 44,
                        child: Icon(CupertinoIcons.square_pencil, size: 21, color: label.withValues(alpha: canClear ? 1 : 0.3)),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _confirmNew() {
    final bot = this.bot;
    showCupertinoModalPopup<void>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        title: Text(L10n.text('chat.new.confirm')),
        message: Text(L10n.text('chat.new.message')),
        actions: [
          if (bot != null && bot.starts.length > 1)
            for (final option in bot.starts)
              CupertinoActionSheetAction(
                onPressed: () {
                  Navigator.pop(context);
                  chat.newConversation(botID, start: option.id);
                },
                child: Text(L10n.text('chat.new.with', [option.title])),
              )
          else
            CupertinoActionSheetAction(
              isDestructiveAction: true,
              onPressed: () {
                Navigator.pop(context);
                chat.newConversation(botID);
              },
              child: Text(L10n.text('chat.new')),
            ),
        ],
        cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(context), child: Text(L10n.text('Cancel'))),
      ),
    );
  }

  // MARK: Transcript

  Widget _transcript(BuildContext context, {required double bottom}) {
    final media = MediaQuery.of(context);
    final bot = this.bot;
    final start = this.start;
    final streaming = chat.streaming;
    final rows = <Widget>[
      if (bot != null) _intro(context, bot),
      ..._opening(context),
      for (final message in messages) KeyedSubtree(key: ValueKey(message.id), child: _row(context, message)),
      if (streaming != null && sending)
        streaming.text.isEmpty ? _assistantRow(ChatTypingIndicator(tint: tint)) : _assistantRow(_bubble(context, streaming.text)),
      if (fresh && !sending && start != null && bot != null) ?_guide(context, start, bot),
      ..._footer(context),
    ];
    final top = media.padding.top + rootBarHeight + 12;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: () => _focus.unfocus(),
      // A short conversation sits at the bottom, by the input, as `defaultScrollAnchor(.bottom)` keeps it.
      child: LayoutBuilder(
        builder: (context, viewport) => SingleChildScrollView(
          controller: _scroll,
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: EdgeInsets.fromLTRB(16, top, 16, 12 + bottom),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: math.max(0, viewport.maxHeight - top - 12 - bottom)),
            child: Align(
              alignment: Alignment.bottomCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (index, row) in rows.indexed) ...[if (index > 0) const SizedBox(height: 14), row],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _intro(BuildContext context, ChatBot bot) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return Semantics(
      button: true,
      hint: L10n.text('chat.info.title'),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => showChatBotInfo(context, bot: bot, chat: chat),
        child: Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 4),
          child: Column(
            children: [
              ChatAvatar(bot: bot, size: 72),
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Flexible(
                    child: Text(
                      bot.name.text,
                      textAlign: TextAlign.center,
                      style: TegnalType.style(20, weight: FontWeight.w700, color: TegnalColors.label.resolveFrom(context)),
                    ),
                  ),
                  if (!bot.safe) ...[const SizedBox(width: 6), const ChatTesterBadge()],
                ],
              ),
              if (bot.summary case final summary? when !summary.isEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  summary.text,
                  textAlign: TextAlign.center,
                  style: TegnalType.style(13, color: secondary),
                ),
              ],
              if (bot.hashtags.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  bot.hashtags.take(5).map((tag) => '#$tag').join(' '),
                  textAlign: TextAlign.center,
                  style: TegnalType.style(12, color: tint),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// The start's situation as narration and its first message, or the greeting (shown only; never sent).
  List<Widget> _opening(BuildContext context) {
    final bot = this.bot;
    if (bot == null) return const [];
    final start = this.start;
    if (start != null) {
      return [
        if (start.situation.trim().isNotEmpty)
          Container(
            key: const Key('chat.situation'),
            padding: const EdgeInsets.all(14),
            decoration: ShapeDecoration(
              color: tint.withValues(alpha: 0.07),
              shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(16)),
            ),
            child: ChatRichText(text: chat.display(start.situation, bot), images: bot.images, tint: tint, secondary: true, size: 16),
          ),
        // Once sent, the opening message is the first message in the history and shows there.
        if (messages.firstOrNull?.start == null && start.message.isNotEmpty) _assistantRow(_bubble(context, start.message)),
      ];
    }
    if (bot.greeting case final greeting? when !greeting.isEmpty) return [_assistantRow(_bubble(context, greeting.text))];
    return const [];
  }

  /// Before the first message: the start's play guide and replies to begin with.
  Widget? _guide(BuildContext context, ChatStart start, ChatBot bot) {
    if (start.guide.isEmpty && start.suggestions.isEmpty) return null;
    return Padding(
      padding: const EdgeInsets.only(left: ChatLayout.indent),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (start.guide.isNotEmpty)
            Row(
              key: const Key('chat.guide'),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(CupertinoIcons.lightbulb, size: 17, color: tint),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ChatRichText(text: chat.display(start.guide, bot), tint: tint, size: 15),
                ),
              ],
            ),
          if (start.guide.isNotEmpty && start.suggestions.isNotEmpty) const SizedBox(height: 10),
          if (start.suggestions.isNotEmpty)
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (index, suggestion) in start.suggestions.indexed)
                  ChatChip(
                    key: Key('chat.suggestion.$index'),
                    text: chat.display(suggestion, bot),
                    tint: tint,
                    enabled: chat.state.noticeAccepted && !chat.closed,
                    onPressed: () => _send(chat.display(suggestion, bot)),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _row(BuildContext context, ChatMessage message) {
    switch (message.role) {
      case ChatRole.user:
        if (message.note == true || message.text.isEmpty) {
          final note = resultNote(message);
          if (note == null) return const SizedBox.shrink();
          final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
          return Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: ShapeDecoration(color: ChatColors.surface.resolveFrom(context), shape: const StadiumBorder()),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(note.icon, size: 14, color: secondary),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      note.text,
                      style: TegnalType.style(13, weight: FontWeight.w600, color: secondary),
                    ),
                  ),
                ],
              ),
            ),
          );
        }
        return ChatBubble(text: message.text, tint: tint);
      case ChatRole.assistant:
        final latest = message.id == messages.lastOrNull?.id;
        final hasText = ChatImageTags.plain(message.text).trim().isNotEmpty || message.text.contains('<img');
        final parts = <Widget>[
          if (hasText) _assistantRow(_bubble(context, message.text)),
          if (message.refused)
            Padding(
              key: const Key('chat.refusal'),
              padding: const EdgeInsets.only(left: ChatLayout.indent),
              child: Row(
                children: [
                  Icon(CupertinoIcons.hand_raised, size: 14, color: TegnalColors.secondaryLabel.resolveFrom(context)),
                  const SizedBox(width: 5),
                  Text(L10n.text('chat.refusal'), style: TegnalType.style(13, color: TegnalColors.secondaryLabel.resolveFrom(context))),
                ],
              ),
            ),
          for (final tool in message.tools)
            if (_shows(tool))
              Padding(
                padding: const EdgeInsets.only(left: ChatLayout.indent),
                child: ChatToolView(chat: chat, botID: botID, message: message, tool: tool, latest: latest, booru: widget.booru, tint: tint),
              ),
        ];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (index, part) in parts.indexed) ...[if (index > 0) const SizedBox(height: 10), part],
          ],
        );
    }
  }

  /// A tool this app can draw; any other leaves no gap.
  static bool _shows(ChatToolCall tool) => const {'exercise', 'images', 'choices'}.contains(tool.name);

  /// The line shown for a message that only says what happened to an exercise.
  static ({String text, IconData icon})? resultNote(ChatMessage message) {
    String plain(String text) => text.replaceAll('⁠', '');
    if (message.note == true) {
      final skipped = plain(message.text) == plain(L10n.text('chat.result.skipped'));
      return (text: message.text, icon: skipped ? CupertinoIcons.forward_end : CupertinoIcons.checkmark_circle_fill);
    }
    if (message.results?.contains('completed') ?? false) return (text: L10n.text('chat.result.completed'), icon: CupertinoIcons.checkmark_circle_fill);
    if (message.results?.contains('skipped') ?? false) return (text: L10n.text('chat.result.skipped'), icon: CupertinoIcons.forward_end);
    return null;
  }

  /// An assistant row: the bot's small avatar, then the content.
  Widget _assistantRow(Widget content) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (bot != null) ...[
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: ChatAvatar(bot: bot!, size: ChatLayout.avatar),
        ),
        const SizedBox(width: 8),
      ],
      Flexible(child: content),
      const SizedBox(width: 24),
    ],
  );

  Widget _bubble(BuildContext context, String text) {
    final bot = this.bot;
    final shown = bot == null ? text : chat.display(text, bot);
    return Semantics(
      label: '${bot?.name.text ?? ''}: ${ChatImageTags.plain(shown)}',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: ShapeDecoration(color: ChatColors.surface.resolveFrom(context), shape: const ChatBubbleShape(mine: false)),
        child: ChatSelectable(
          child: ChatRichText(text: shown, images: bot?.images ?? const [], tint: tint),
        ),
      ),
    );
  }

  List<Widget> _footer(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final failure = chat.failure(botID);
    return [
      if (failure != null)
        Container(
          key: const Key('chat.failure'),
          padding: const EdgeInsets.all(14),
          decoration: ShapeDecoration(
            color: ChatColors.surface.resolveFrom(context),
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: SystemColors.orange.resolveFrom(context).withValues(alpha: 0.35)),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(CupertinoIcons.exclamationmark_triangle_fill, size: 16, color: secondary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(failure.message, style: TegnalType.style(15, color: secondary)),
                  ),
                ],
              ),
              if (failure == ChatError.needsCode) ...[
                const SizedBox(height: 10),
                ChatButton(
                  key: const Key('chat.failure.enterCode'),
                  title: L10n.text('chat.code.title'),
                  icon: CupertinoIcons.lock_fill,
                  tint: tint,
                  small: true,
                  onPressed: _enterCode,
                ),
              ] else if (failure.retryable && messages.lastOrNull?.role == ChatRole.user) ...[
                const SizedBox(height: 10),
                ChatButton(
                  key: const Key('chat.retry'),
                  title: L10n.text('Try Again'),
                  icon: CupertinoIcons.arrow_clockwise,
                  tint: tint,
                  small: true,
                  onPressed: () => chat.retry(botID),
                ),
              ],
            ],
          ),
        ),
      if (chat.closed)
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(CupertinoIcons.pause_circle_fill, size: 14, color: secondary),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                L10n.text('chat.list.closed'),
                textAlign: TextAlign.center,
                style: TegnalType.style(13, color: secondary),
              ),
            ),
          ],
        )
      else if (chat.remaining case final remaining? when chat.dailyLimit > 0 && remaining <= chat.lowThreshold)
        Text(
          remaining == 0 ? L10n.text('chat.remaining.none') : L10n.text('chat.remaining.low', ['$remaining']),
          key: const Key('chat.remaining'),
          textAlign: TextAlign.center,
          style: TegnalType.style(13, color: secondary),
        ),
    ];
  }

  Future<void> _enterCode() async {
    await showChatCodeSheet(context, chat);
    if (chat.unlocked && chat.failure(botID) == ChatError.needsCode) {
      chat.clearFailure(botID);
      chat.retry(botID);
    }
  }

  // MARK: Input

  Widget _inputBar(BuildContext context) {
    final accepted = chat.state.noticeAccepted;
    final enabled = !chat.closed && accepted;
    final media = MediaQuery.of(context);
    final keyboard = media.viewInsets.bottom > 0;
    return ClipRect(
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 20, sigmaY: 20),
        child: ColoredBox(
          color: ChatColors.bar.resolveFrom(context),
          child: Padding(
            padding: EdgeInsets.fromLTRB(12, 8, 12, 8 + (keyboard ? 0 : media.padding.bottom)),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(
                      child: Stack(
                        children: [
                          CupertinoTextField(
                            key: const Key('chat.input'),
                            controller: _input,
                            focusNode: _focus,
                            enabled: enabled,
                            minLines: 1,
                            maxLines: 5,
                            keyboardType: TextInputType.multiline,
                            textInputAction: TextInputAction.newline,
                            inputFormatters: [_LengthLimit(ChatWireRequest.maximumUserText)],
                            placeholder: L10n.text('chat.placeholder'),
                            placeholderStyle: TegnalType.style(17, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
                            style: TegnalType.style(17, color: TegnalColors.label.resolveFrom(context)),
                            cursorColor: tint,
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                            decoration: BoxDecoration(
                              color: ChatColors.surface.resolveFrom(context),
                              borderRadius: BorderRadius.circular(22),
                              border: Border.all(color: TegnalColors.separator.resolveFrom(context).withValues(alpha: 0.5), width: 0.5),
                            ),
                          ),
                          // Until the notice is accepted, tapping the field shows it again.
                          if (!accepted)
                            Positioned.fill(
                              child: Semantics(
                                button: true,
                                label: L10n.text('chat.notice.title'),
                                child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => showChatNotice(context, chat)),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 1),
                      child: sending
                          ? ChatCircleButton(
                              key: const Key('chat.stop'),
                              icon: CupertinoIcons.stop_fill,
                              label: L10n.text('chat.stop'),
                              tint: TegnalColors.secondaryLabel.resolveFrom(context),
                              prominent: true,
                              size: 40,
                              onPressed: chat.cancel,
                            )
                          : ChatCircleButton(
                              key: const Key('chat.send'),
                              icon: CupertinoIcons.arrow_up,
                              label: L10n.text('chat.send'),
                              tint: tint,
                              prominent: true,
                              size: 40,
                              iconSize: 19,
                              onPressed: canSend ? () => _send(_input.text) : null,
                            ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// At most this many characters.
class _LengthLimit extends TextInputFormatter {
  _LengthLimit(this.maximum);
  final int maximum;
  @override
  TextEditingValue formatEditUpdate(TextEditingValue old, TextEditingValue value) {
    if (value.text.characters.length <= maximum) return value;
    final text = value.text.characters.take(maximum).toString();
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }
}

/// The bar's edge over the transcript: the page colour under the bar, softly blurred and fading out just below it, so
/// rows scroll away under the title and buttons instead of colliding with them.
class ChatTopEdge extends StatelessWidget {
  const ChatTopEdge({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final background = ChatColors.background.resolveFrom(context);
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          bottom: -18,
          child: IgnorePointer(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final height = math.max(constraints.maxHeight, 1.0);
                return DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [background, background, background.withValues(alpha: 0)],
                      stops: [0, math.max(0, (height - 26) / height), 1],
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        child,
      ],
    );
  }
}

/// A chat bubble: round, with a softer corner on the speaker's side.
class ChatBubbleShape extends OutlinedBorder {
  const ChatBubbleShape({required this.mine, super.side});
  final bool mine;

  BorderRadius get _radius => BorderRadius.only(
    topLeft: Radius.circular(mine ? 20 : 6),
    bottomLeft: const Radius.circular(20),
    bottomRight: const Radius.circular(20),
    topRight: Radius.circular(mine ? 6 : 20),
  );

  RoundedSuperellipseBorder get _shape => RoundedSuperellipseBorder(borderRadius: _radius, side: side);

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) => _shape.getInnerPath(rect, textDirection: textDirection);
  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) => _shape.getOuterPath(rect, textDirection: textDirection);
  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) => _shape.paint(canvas, rect, textDirection: textDirection);
  @override
  ShapeBorder scale(double t) => ChatBubbleShape(mine: mine, side: side.scale(t));
  @override
  OutlinedBorder copyWith({BorderSide? side}) => ChatBubbleShape(mine: mine, side: side ?? this.side);
  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.all(side.width);
}

/// The user's message on the right, in the bot's colour.
class ChatBubble extends StatelessWidget {
  const ChatBubble({super.key, required this.text, required this.tint});
  final String text;
  final Color tint;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      const SizedBox(width: 56),
      Expanded(
        child: Align(
          alignment: Alignment.centerRight,
          child: Semantics(
            label: '${L10n.text('chat.you')}: $text',
            excludeSemantics: true,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: ShapeDecoration(color: tint, shape: const ChatBubbleShape(mine: true)),
              child: ChatSelectable(
                child: ChatInlineText(
                  text: text,
                  style: TegnalType.style(17, color: const Color(0xFFFFFFFF)),
                  tint: const Color(0xFFFFFFFF),
                ),
              ),
            ),
          ),
        ),
      ),
    ],
  );
}

class ChatTypingIndicator extends StatefulWidget {
  const ChatTypingIndicator({super.key, required this.tint});
  final Color tint;

  @override
  State<ChatTypingIndicator> createState() => _ChatTypingIndicatorState();
}

class _ChatTypingIndicatorState extends State<ChatTypingIndicator> {
  Timer? _timer;
  int _step = 0;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(milliseconds: 350), (_) => setState(() => _step = (_step + 1) % 3));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    final dot = TegnalColors.secondaryLabel.resolveFrom(context);
    return Semantics(
      label: L10n.text('chat.typing'),
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: ShapeDecoration(color: ChatColors.surface.resolveFrom(context), shape: const ChatBubbleShape(mine: false)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var index = 0; index < 3; index++) ...[
              if (index > 0) const SizedBox(width: 5),
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: dot.withValues(alpha: still || index == _step ? 0.9 : 0.35),
                  shape: BoxShape.circle,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
