import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport, ScrollDirection;
import 'package:flutter/services.dart';

import '../../core/chat/chat_markdown.dart';
import '../../core/chat/chat_models.dart';
import '../../core/chat/chat_store.dart';
import '../../core/support/l10n.dart';
import '../booru/booru_common.dart';
import '../design/layout_metrics.dart';
import '../design/alert_dialog.dart';
import '../design/context_menu.dart';
import '../design/glass.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import '../navigation/app_header.dart' show rootBarHeight;
import 'chat_area_views.dart';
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

/// One conversation with a bot, the single surface for everything the bot does: the opening (greeting, or the chosen
/// start's situation and first message, §7), the messages kept on this device, the answer as it arrives, the tools under
/// each answer, and the exercise panel over the input bar. Drawn as chat bubbles or as a novel page (§8.3); the More menu
/// at the top right holds everything else (§8.2).
class ChatConversationView extends StatefulWidget {
  const ChatConversationView({super.key, required this.chat, required this.thread, required this.booru, this.beside = false});
  final ChatStore chat;

  /// Beside the list of conversations (a wide window): a column with the chat's tabs still showing, not a page pushed over
  /// them, so it has no way back.
  final bool beside;

  /// The conversation it opens with. New conversation and the bot's own list switch it in place.
  final String thread;
  final BooruContext booru;

  @override
  State<ChatConversationView> createState() => _ChatConversationViewState();
}

class _ChatConversationViewState extends State<ChatConversationView> {
  final _input = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  final _moreKey = GlobalKey();
  late String _thread = widget.thread;
  ChatPanelDetent _detent = ChatPanelDetent.peek;
  String? _panelTool;
  int _raise = 0;
  int _count = 0;
  int _streamLength = 0;
  bool _wasSending = false;

  /// The answer in progress (its streaming row, then its finished row): the page keeps to its top.
  final _answerKey = GlobalKey();

  /// The reader moved the page during the answer in progress: nothing scrolls it for them until they send again.
  bool _handsOn = false;

  /// An answer is arriving or has just ended, so its top is what the page keeps to.
  bool _answering = false;
  bool _wasNovel = false;
  double _keyboard = 0;

  ChatStore get chat => widget.chat;
  String get thread => _thread;
  String get botID => chat.botIDOf(thread) ?? '';
  ChatBot? get bot => chat.botOf(thread);
  List<ChatMessage> get messages => chat.messages(thread);
  bool get sending => chat.isSending(thread);
  Color get tint => bot == null ? SystemColors.indigo.resolveFrom(context) : ChatColors.of(bot!);
  ChatStart? get start => bot == null ? null : chat.startOf(bot!, thread: thread);
  bool get novel => bot != null && chat.viewOf(bot!) == ChatView.novel;

  /// Before the user's first message: the play guide and suggested replies show.
  bool get fresh => !messages.any((message) => message.role == ChatRole.user);
  bool get canSend => !sending && !chat.closed && chat.state.noticeAccepted && _input.text.trim().isNotEmpty;

  @override
  void initState() {
    super.initState();
    _raise = chat.panelRaise;
    _panelTool = chat.panelExercise(thread)?.tool.id;
    _count = messages.length;
    _wasNovel = novel;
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

  /// Another conversation goes on screen in place (New conversation, the bot's list, the page over this one).
  void _switch(String id) {
    if (!mounted || id == _thread) return;
    setState(() {
      _thread = id;
      _detent = ChatPanelDetent.peek;
      _panelTool = chat.panelExercise(id)?.tool.id;
      _count = messages.length;
    });
    _input.clear();
    _scrollDown(animated: false);
  }

  void _changed() {
    if (!mounted) return;
    // The conversation was deleted elsewhere (its page's list): leave it.
    if (chat.thread(thread) == null) {
      Navigator.of(context).maybePop();
      return;
    }
    final tool = chat.panelExercise(thread)?.tool.id;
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
    if (sending && !_wasSending) {
      _answering = true;
      _handsOn = false;
    }
    if (messages.length != _count) {
      _count = messages.length;
      // The user's own message goes to the bottom; a finished answer stays where it is being read.
      if (messages.isNotEmpty && messages.last.role == ChatRole.user) {
        _handsOn = false;
        _scrollDown();
      } else {
        _keepAnswerTop();
      }
    }
    final length = chat.streaming?.text.length ?? 0;
    if (length != _streamLength) {
      _streamLength = length;
      _keepAnswerTop();
    }
    if (_wasSending && !sending) {
      // The finished answer's tools lay out after its text.
      Future<void>.delayed(const Duration(milliseconds: 150), () {
        _keepAnswerTop();
        _answering = false;
      });
    }
    if (novel != _wasNovel) {
      _wasNovel = novel;
      Future<void>.delayed(const Duration(milliseconds: 100), () => _scrollDown(animated: false));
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

  /// An answer is read from its top: it grows downwards until its first line reaches the top of the screen, and from then
  /// on the page stays still while the rest arrives below. A short answer sits at the bottom, by the input. The reader's
  /// own scroll wins (`_handsOn`).
  void _keepAnswerTop() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients || !_answering || _handsOn) return;
      final box = _answerKey.currentContext?.findRenderObject();
      final position = _scroll.position;
      if (box == null || !box.attached) {
        _scroll.jumpTo(position.maxScrollExtent);
        return;
      }
      final media = MediaQuery.of(context);
      final top = media.padding.top + rootBarHeight + 12;
      final reveal = RenderAbstractViewport.of(box).getOffsetToReveal(box, 0).offset - top;
      _scroll.jumpTo(reveal.clamp(position.minScrollExtent, position.maxScrollExtent));
    });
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
    chat.send(text, thread: thread);
  }

  bool get _panelFull => _detent == ChatPanelDetent.full && chat.panelExercise(thread) != null;

  Color get _background => (novel ? TegnalColors.background : ChatColors.background).resolveFrom(context);

  void _showInfo() {
    if (bot == null) return;
    // The bot's page over this conversation: its main button comes back here.
    showChatBotPage(context, botID: botID, chat: chat, booru: widget.booru, current: thread, open: _switch);
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final target = chat.panelExercise(thread);
    final full = _panelFull;
    if (media.viewInsets.bottom != _keyboard) {
      // The keyboard moved the input: keep the latest rows in view above it.
      final rising = media.viewInsets.bottom > _keyboard;
      _keyboard = media.viewInsets.bottom;
      if (rising) _scrollDown(animated: false);
    }
    final background = _background;
    return CupertinoTheme(
      data: CupertinoTheme.of(context).copyWith(primaryColor: tint),
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: CupertinoTheme.brightnessOf(context) == Brightness.dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
        child: ColoredBox(
          color: background,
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
                                  child: _header(context, background),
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
                                child: ColoredBox(color: background),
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
                                        thread: thread,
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

  Widget _header(BuildContext context, Color background) {
    final label = TegnalColors.label.resolveFrom(context);
    final bot = this.bot;
    return ChatTopEdge(
      background: background,
      child: Padding(
        padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
        child: SizedBox(
          height: rootBarHeight,
          child: Stack(
            children: [
              if (!widget.beside)
                Positioned(
                  left: 16,
                  top: 0,
                  child: Semantics(
                    button: true,
                    label: L10n.text('Back'),
                    excludeSemantics: true,
                    child: GestureDetector(
                      key: const Key('chat.back'),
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
                      onTap: bot == null ? null : _showInfo,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (bot != null) ...[ChatAvatar(bot: bot, size: 28), const SizedBox(width: 8)],
                          Flexible(
                            child: Text(
                              bot?.name.text ?? chat.thread(thread)?.botName ?? L10n.text('chat.title'),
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
                  label: L10n.text('chat.more'),
                  excludeSemantics: true,
                  child: GestureDetector(
                    key: const Key('chat.more'),
                    behavior: HitTestBehavior.opaque,
                    onTap: _more,
                    child: Glass.circle(
                      key: _moreKey,
                      child: SizedBox.square(dimension: 44, child: Icon(CupertinoIcons.ellipsis, size: 21, color: label)),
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

  // MARK: More (§8.2)

  /// The More menu's rows, in order (the tests read them too).
  List<ContextMenuAction> moreActions() {
    final bot = this.bot;
    final empty = messages.isEmpty;
    String choiceLine(ChatBot bot) {
      final pick = chat.choiceOf(bot);
      return [if (pick.model != null) ChatModelName.name(pick.model!), if (pick.effort != null) ChatModelName.effort(pick.effort!)].join(' · ');
    }

    return [
      if (bot != null && bot.starts.length > 1)
        ContextMenuAction(
          title: L10n.text('chat.new'),
          icon: CupertinoIcons.square_pencil,
          children: empty
              ? null
              : [
                  for (final option in bot.starts)
                    ContextMenuAction(
                      title: option.title,
                      onSelected: () => _switch(chat.newThread(botID, start: option.id)),
                    ),
                ],
        )
      else
        ContextMenuAction(title: L10n.text('chat.new'), icon: CupertinoIcons.square_pencil, onSelected: empty ? null : () => _switch(chat.newThread(botID))),
      ContextMenuAction(
        title: L10n.text('chat.more.threads'),
        icon: CupertinoIcons.list_bullet,
        onSelected: () => showChatThreadPicker(context, chat: chat, botID: botID, current: thread, choose: _switch, tint: tint),
      ),
      if (chat.canRegenerate(thread))
        ContextMenuAction(
          title: L10n.text('chat.more.regenerate'),
          icon: CupertinoIcons.arrow_clockwise,
          startsSection: true,
          onSelected: () => chat.regenerate(thread),
        ),
      if (bot != null) ...[
        // A submenu that says what the view is now.
        ContextMenuAction(
          title: L10n.text('chat.view'),
          subtitle: L10n.text(novel ? 'chat.view.novel' : 'chat.view.chat'),
          icon: novel ? CupertinoIcons.book : CupertinoIcons.bubble_left_bubble_right,
          startsSection: true,
          children: [
            ContextMenuAction(
              title: L10n.text('chat.view.chat'),
              checked: !novel,
              onSelected: () => chat.setView(ChatView.chat, botID: bot.id),
            ),
            ContextMenuAction(
              title: L10n.text('chat.view.novel'),
              checked: novel,
              onSelected: () => chat.setView(ChatView.novel, botID: bot.id),
            ),
          ],
        ),
        if (bot.offersChoice)
          ContextMenuAction(
            title: L10n.text('chat.more.model'),
            subtitle: choiceLine(bot),
            icon: CupertinoIcons.cube,
            onSelected: () => showChatModelSheet(context, chat: chat, bot: bot),
          ),
        ContextMenuAction(
          title: L10n.text('chat.info.name'),
          subtitle: chat.userName(bot),
          icon: CupertinoIcons.person_crop_rectangle,
          startsSection: true,
          onSelected: () => _name(bot),
        ),
        ContextMenuAction(title: L10n.text('chat.info.title'), icon: CupertinoIcons.info_circle, onSelected: _showInfo),
      ],
      if (!empty)
        ContextMenuAction(title: L10n.text('chat.more.delete'), icon: CupertinoIcons.trash, destructive: true, startsSection: true, onSelected: _confirmDelete),
    ];
  }

  void _more() {
    final box = _moreKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    showActionMenu(context, anchor: box.localToGlobal(Offset.zero) & box.size, actions: moreActions(), iconTint: tint);
  }

  Future<void> _confirmDelete() async {
    if (!await confirmChatDelete(context) || !mounted) return;
    final id = thread;
    Navigator.of(context).maybePop();
    chat.deleteThread(id);
  }

  Future<void> _name(ChatBot bot) async {
    final draft = TextEditingController(text: chat.customUserName(bot.id) ?? '');
    final save = await showCupertinoDialog<bool>(
      context: context,
      builder: (context) => TegnalAlertDialog(
        title: Text(L10n.text('chat.info.name')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(L10n.text('chat.info.nameFooter')),
            const SizedBox(height: 12),
            CupertinoTextField(
              key: const Key('chat.name.field'),
              controller: draft,
              autofocus: true,
              autocorrect: false,
              textCapitalization: TextCapitalization.words,
              inputFormatters: [ChatLengthLimit(ChatUserName.maximumLength)],
              placeholder: chat.defaultUserName ?? bot.userName ?? L10n.text('chat.info.namePlaceholder'),
              placeholderStyle: TegnalType.style(15, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
              style: TegnalType.style(15, color: TegnalColors.label.resolveFrom(context)),
              cursorColor: tint,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
              decoration: BoxDecoration(color: ChatColors.fill.resolveFrom(context), borderRadius: BorderRadius.circular(8)),
              onSubmitted: (_) => Navigator.pop(context, true),
            ),
          ],
        ),
        actions: [
          CupertinoDialogAction(onPressed: () => Navigator.pop(context, false), child: Text(L10n.text('Cancel'))),
          CupertinoDialogAction(isDefaultAction: true, onPressed: () => Navigator.pop(context, true), child: Text(L10n.text('Save'))),
        ],
      ),
    );
    if (save == true) chat.setUserName(draft.text, botID: bot.id);
    draft.dispose();
  }

  // MARK: Transcript

  Widget _transcript(BuildContext context, {required double bottom}) {
    final media = MediaQuery.of(context);
    final bot = this.bot;
    final start = this.start;
    final streaming = chat.streaming;
    final novel = this.novel;
    Widget? streamingRow;
    if (streaming != null && sending) {
      final text = ChatMarkdown.continuing(streaming.text, after: _cutBefore(null));
      streamingRow = streaming.text.isEmpty
          ? (novel ? ChatTypingIndicator(tint: tint, bare: true) : _assistantRow(ChatTypingIndicator(tint: tint)))
          : (novel ? _novelText(context, text) : _assistantRow(_bubble(context, text)));
    }
    final rows = <Widget>[
      if (bot != null) _intro(context, bot),
      ..._opening(context),
      for (final (index, message) in messages.indexed)
        KeyedSubtree(
          // The finished answer takes the streaming row's place, so the page keeps to the same top.
          key: streamingRow == null && _answering && index == messages.length - 1 && message.role != ChatRole.user ? _answerKey : ValueKey(message.id),
          child: _row(context, message),
        ),
      if (streamingRow != null) KeyedSubtree(key: _answerKey, child: streamingRow),
      if (fresh && !sending && start != null && bot != null) ?_guide(context, start, bot),
      ..._footer(context),
    ];
    final top = media.padding.top + rootBarHeight + 12;
    final gap = novel ? ChatNovelStyle.blockGap : 14.0;
    final side = novel ? 22.0 : 16.0;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: () => _focus.unfocus(),
      // A short conversation sits at the bottom, by the input, as `defaultScrollAnchor(.bottom)` keeps it.
      child: LayoutBuilder(
        builder: (context, viewport) => NotificationListener<UserScrollNotification>(
          onNotification: (notification) {
            if (sending && notification.direction != ScrollDirection.idle) _handsOn = true;
            return false;
          },
          child: SingleChildScrollView(
            controller: _scroll,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: EdgeInsets.fromLTRB(side, top, side, 12 + bottom),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: math.max(0, viewport.maxHeight - top - 12 - bottom)),
              child: Align(
                alignment: Alignment.bottomCenter,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: novel ? ChatNovelStyle.measure : ReadableWidth.text.value),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (index, row) in rows.indexed) ...[if (index > 0) SizedBox(height: gap), row],
                    ],
                  ),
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
    final novel = this.novel;
    return Semantics(
      button: true,
      hint: L10n.text('chat.info.title'),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _showInfo,
        child: Padding(
          padding: EdgeInsets.only(top: 8, bottom: novel ? 8 : 4),
          child: Column(
            children: [
              ChatAvatar(bot: bot, size: novel ? 56 : 72),
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Flexible(
                    child: Text(
                      bot.name.text,
                      textAlign: TextAlign.center,
                      style: TegnalType.style(20, weight: novel ? FontWeight.w600 : FontWeight.w700, color: TegnalColors.label.resolveFrom(context)),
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
              if (novel) ...[
                const SizedBox(height: 16),
                Container(
                  width: 36,
                  height: 3,
                  decoration: ShapeDecoration(color: secondary.withValues(alpha: 0.25), shape: const StadiumBorder()),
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
    Widget said(String text) => novel ? _novelText(context, text) : _assistantRow(_bubble(context, text));
    if (start != null) {
      return [
        if (start.situation.trim().isNotEmpty)
          if (novel)
            KeyedSubtree(
              key: const Key('chat.situation'),
              child: ChatRichText(text: chat.display(start.situation, bot), images: bot.images, tint: tint, style: ChatTextStyle.novel),
            )
          else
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
        if (messages.firstOrNull?.start == null && start.message.isNotEmpty) said(start.message),
      ];
    }
    if (bot.greeting case final greeting? when !greeting.isEmpty) return [said(greeting.text)];
    return const [];
  }

  /// Before the first message: the start's play guide and replies to begin with.
  Widget? _guide(BuildContext context, ChatStart start, ChatBot bot) {
    if (start.guide.isEmpty && start.suggestions.isEmpty) return null;
    return Padding(
      padding: EdgeInsets.only(left: _indent),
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

  double get _indent => novel ? 0 : ChatLayout.indent;

  Widget _row(BuildContext context, ChatMessage message) {
    switch (message.role) {
      case ChatRole.user:
        if (message.note == true || message.text.isEmpty) {
          final note = resultNote(message);
          if (note == null) return const SizedBox.shrink();
          return Center(child: _resultCapsule(context, note));
        }
        // An answer picked after Done or Skip carries the exercise's result: how it went shows above it.
        final carried = resultNote(message);
        final line = novel ? ChatNovelUserLine(text: message.text, tint: tint) : ChatBubble(text: message.text, tint: tint);
        if (carried == null) return line;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(child: _resultCapsule(context, carried)),
            const SizedBox(height: 14),
            line,
          ],
        );
      case ChatRole.assistant:
        final latest = message.id == messages.lastOrNull?.id;
        final carried = ChatMarkdown.continuing(message.text, after: _cutBefore(message.id));
        final text = message.cut ? ChatMarkdown.closingOpenFence(carried) : carried;
        final hasText = ChatImageTags.plain(text).trim().isNotEmpty || text.contains('<img');
        final continuation = latest && !sending ? chat.continuation(thread) : null;
        final parts = <Widget>[
          if (hasText) novel ? _novelText(context, text) : _assistantRow(_bubble(context, text)),
          if (message.refused)
            Padding(
              key: const Key('chat.refusal'),
              padding: EdgeInsets.only(left: _indent),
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
                padding: EdgeInsets.only(left: _indent),
                child: ChatToolView(chat: chat, thread: thread, message: message, tool: tool, latest: latest, booru: widget.booru, tint: tint),
              ),
          if (continuation != null) _cutRow(context, continuation),
        ];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (index, part) in parts.indexed) ...[if (index > 0) const SizedBox(height: 10), part],
          ],
        );
    }
  }

  /// The text of the cut answer this one continues: the assistant message two before it, with only the user's
  /// continuation between them. Null [id] is the answer still arriving.
  String? _cutBefore(String? id) {
    final all = messages;
    final found = id == null ? -1 : all.indexWhere((message) => message.id == id);
    final index = found < 0 ? all.length : found;
    if (index < 2 || all[index - 1].role != ChatRole.user || all[index - 2].role != ChatRole.assistant || !all[index - 2].cut) return null;
    return all[index - 2].text;
  }

  /// Under an answer that stopped at its length limit (§8.6): a quiet note, and "이어서 쓰기" when the bot says what to send.
  Widget _cutRow(BuildContext context, String continuation) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return Padding(
      key: const Key('chat.cutRow'),
      padding: EdgeInsets.only(left: _indent),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: ShapeDecoration(
          color: (novel ? TegnalColors.secondaryBackground : ChatColors.surface).resolveFrom(context),
          shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(14)),
        ),
        child: Row(
          children: [
            Icon(CupertinoIcons.text_append, size: 14, color: secondary),
            const SizedBox(width: 6),
            Expanded(
              child: Text(L10n.text('chat.cut'), style: TegnalType.style(13, color: secondary)),
            ),
            if (continuation.isNotEmpty) ...[
              const SizedBox(width: 8),
              ChatButton(
                key: const Key('chat.continue'),
                title: L10n.text('chat.continue'),
                tint: tint,
                small: true,
                onPressed: chat.closed || !chat.state.noticeAccepted ? null : () => chat.continueAnswer(thread),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// A tool this app can draw; any other leaves no gap.
  static bool _shows(ChatToolCall tool) => ChatCapability.known.contains(tool.name);

  Widget _resultCapsule(BuildContext context, ({String text, IconData icon}) note) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return Container(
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
    );
  }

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

  /// The bot's words on the page, full width (§8.3).
  Widget _novelText(BuildContext context, String text) {
    final bot = this.bot;
    final shown = bot == null ? text : chat.display(text, bot);
    return Semantics(
      key: const Key('chat.novel.text'),
      label: ChatImageTags.plain(shown),
      excludeSemantics: true,
      child: SizedBox(
        width: double.infinity,
        child: ChatSelectable(
          child: ChatRichText(text: shown, images: bot?.images ?? const [], tint: tint, style: ChatTextStyle.novel),
        ),
      ),
    );
  }

  /// Not enough credits (§10.3) says what is left and when the week's credits come back. This is the only place the
  /// conversation shows credits.
  String _failureText(ChatError failure) {
    final credits = chat.credits;
    if (failure != ChatError.credits || credits == null) return failure.message;
    final left = L10n.text('chat.error.creditsLeft', [ChatFormat.count(credits.left)]);
    final reset = credits.resetsAt;
    return reset == null ? left : '$left ${L10n.text('chat.error.creditsReset', [ChatFormat.reset(reset)])}';
  }

  List<Widget> _footer(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final failure = chat.failure(thread);
    final bot = this.bot;
    final cheaper = failure == ChatError.credits && bot != null ? chat.cheaperChoiceOf(bot) : null;
    final retry = ChatButton(
      key: const Key('chat.retry'),
      title: L10n.text('Try Again'),
      icon: CupertinoIcons.arrow_clockwise,
      tint: tint,
      small: true,
      onPressed: () => chat.retry(thread),
    );
    final finish = chat.finishReplies(thread);
    return [
      // Done or Skip was pressed: the result goes with one of these answers (or with what the person types).
      if (finish != null)
        Padding(
          key: const Key('chat.finish.replies'),
          padding: EdgeInsets.only(left: _indent),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(finish.completed ? CupertinoIcons.checkmark_circle_fill : CupertinoIcons.forward_end, size: 14, color: secondary),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      L10n.text(finish.completed ? 'chat.finish.prompt.done' : 'chat.finish.prompt.skip'),
                      style: TegnalType.style(13, weight: FontWeight.w600, color: secondary),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final (index, reply) in finish.replies.indexed)
                    ChatChip(
                      key: Key('chat.finish.reply.$index'),
                      text: reply,
                      tint: tint,
                      enabled: chat.state.noticeAccepted && !chat.closed,
                      onPressed: () => chat.answerFinish(reply, thread: thread),
                    ),
                ],
              ),
            ],
          ),
        ),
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
                    child: Text(_failureText(failure), style: TegnalType.style(15, color: secondary)),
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
              ] else if (failure == ChatError.credits) ...[
                // A cheaper pick may fit what is left; the question can then go again as it is.
                if (cheaper != null || messages.lastOrNull?.role == ChatRole.user) const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (cheaper != null)
                      ChatButton(
                        key: const Key('chat.failure.models'),
                        title: L10n.text('chat.credits.cheaper', [ChatModelName.name(cheaper.model)]),
                        icon: CupertinoIcons.cube,
                        tint: tint,
                        prominent: true,
                        small: true,
                        onPressed: () => showChatModelSheet(context, chat: chat, bot: bot!),
                      ),
                    if (messages.lastOrNull?.role == ChatRole.user) retry,
                  ],
                ),
              ] else if (failure.retryable && messages.lastOrNull?.role == ChatRole.user) ...[
                const SizedBox(height: 10),
                retry,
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
        ),
    ];
  }

  Future<void> _enterCode() async {
    await showChatCodeSheet(context, chat);
    if (chat.unlocked && chat.failure(thread) == ChatError.needsCode) {
      chat.clearFailure(thread);
      chat.retry(thread);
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
                constraints: BoxConstraints(maxWidth: ReadableWidth.text.value),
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
                            inputFormatters: [ChatLengthLimit(ChatWireRequest.maximumUserText)],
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

/// The bar's edge over the transcript: the page colour under the bar, softly blurred and fading out just below it, so
/// rows scroll away under the title and buttons instead of colliding with them.
class ChatTopEdge extends StatelessWidget {
  const ChatTopEdge({super.key, required this.child, this.background});
  final Widget child;

  /// The page colour under the bar; the grouped background when null.
  final Color? background;

  @override
  Widget build(BuildContext context) {
    final background = this.background ?? ChatColors.background.resolveFrom(context);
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
  const ChatTypingIndicator({super.key, required this.tint, this.bare = false});
  final Color tint;

  /// Novel mode: the dots alone on the page, without a bubble.
  final bool bare;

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
        padding: EdgeInsets.symmetric(horizontal: widget.bare ? 0 : 16, vertical: 14),
        decoration: ShapeDecoration(color: widget.bare ? null : ChatColors.surface.resolveFrom(context), shape: const ChatBubbleShape(mine: false)),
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
