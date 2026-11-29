import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';

import '../../app/app_notice.dart';
import '../../core/chat/chat_markdown.dart';
import '../../core/chat/chat_models.dart';
import '../../core/chat/chat_store.dart';
import '../../core/lab/lab_store.dart';
import '../../core/support/l10n.dart';
import '../booru/booru_common.dart';
import '../design/app_sheet.dart';
import '../design/glass.dart';
import '../design/grouped_form.dart';
import '../design/ios_controls.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import '../lab/lab_shop_views.dart' show showLabShopItem;
import '../navigation/app_header.dart' show rootBarHeight;
import '../settings/settings_rows.dart' show SettingsIconTile;
import 'chat_area_views.dart';
import 'chat_kit.dart';
import 'chat_rich_text.dart';
import 'chat_views.dart';

/// Presents a character's page over a conversation (More → 챗봇 정보, the title): its main button comes back to it, and
/// 새 대화 or another conversation switches the one underneath.
Future<void> showChatBotPage(
  BuildContext context, {
  required String botID,
  required ChatStore chat,
  required BooruContext? booru,
  required String current,
  required ValueChanged<String> open,
}) => showAppSheet<void>(
  context,
  builder: (context, controller) => ChatBotPage(botID: botID, chat: chat, booru: booru, over: current, open: open, controller: controller),
);

/// A character's own page: where a card leads, and what "챗봇 정보" opens from a conversation. The cover large at the top
/// fading into the page, the name, line, badges and hashtags, then this bot's conversations, its introduction, the
/// start to begin with and its play guide, and the settings for this character. One action stays pinned at the bottom:
/// talk (or carry on), or what stands in the way (gems, an update, the code, a pause). As `ChatBotPage` on iOS.
class ChatBotPage extends StatefulWidget {
  const ChatBotPage({super.key, required this.botID, required this.chat, required this.open, this.booru, this.over, this.controller});
  final String botID;
  final ChatStore chat;
  final BooruContext? booru;

  /// Presented over this conversation (`over` mode): talking returns to it. Null: pushed from the 캐릭터 tab.
  final String? over;

  /// Opens a conversation: pushes it (browse) or switches the one underneath to it (over).
  final ValueChanged<String> open;
  final ScrollController? controller;

  /// The text column on tablets: as wide as the novel page.
  static const column = 640.0;

  @override
  State<ChatBotPage> createState() => _ChatBotPageState();
}

class _ChatBotPageState extends State<ChatBotPage> {
  late final _name = TextEditingController(text: widget.chat.customUserName(widget.botID) ?? '');
  late final ScrollController _scroll = widget.controller ?? ScrollController();
  double _offset = 0;

  ChatStore get chat => widget.chat;
  ChatBot? get bot => chat.bot(widget.botID);
  List<ChatThread> get threads => chat.threadsOf(widget.botID);
  bool get _overMode => widget.over != null;

  /// In a sheet the page stands on the sheet's grouped background and its cards on the sheet's rows, as on iOS.
  Color _background(BuildContext context) => (_overMode ? FormColors.background : ChatColors.background).resolveFrom(context);
  Color _surface(BuildContext context) => (_overMode ? FormColors.row : ChatColors.surface).resolveFrom(context);

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_scrolled);
  }

  void _scrolled() {
    if (!_scroll.hasClients) return;
    final offset = _scroll.offset;
    if (offset != _offset) setState(() => _offset = offset);
  }

  @override
  void dispose() {
    // Kept however the page closes, as `onDisappear` does.
    final name = _name.text, chat = this.chat, id = widget.botID;
    Future.microtask(() => chat.setUserName(name, botID: id));
    _scroll.removeListener(_scrolled);
    if (widget.controller == null) _scroll.dispose();
    _name.dispose();
    super.dispose();
  }

  ChatBotAvailability _availability(ChatBot bot) => ChatBotAvailability.of(bot, build: AppNotices.shared.build, owns: LabStore.shared.owns);

  void _go(String thread) {
    chat.setUserName(_name.text, botID: widget.botID);
    if (_overMode) Navigator.of(context).pop();
    widget.open(thread);
  }

  Future<void> _delete(ChatThread thread) async {
    if (await confirmChatDelete(context)) chat.deleteThread(thread.id);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([chat, LabStore.shared]),
    builder: (context, _) {
      final bot = this.bot;
      final tint = bot == null ? SystemColors.indigo.resolveFrom(context) : ChatColors.of(bot);
      return CupertinoTheme(
        data: CupertinoTheme.of(context).copyWith(primaryColor: tint),
        child: KeyedSubtree(
          key: const Key('chat.page'),
          child: ColoredBox(color: _background(context), child: bot == null ? _missing(context) : _page(context, bot, tint)),
        ),
      );
    },
  );

  Widget _missing(BuildContext context) => Stack(
    children: [
      Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(CupertinoIcons.person_crop_circle_badge_exclam, size: 44, color: TegnalColors.secondaryLabel.resolveFrom(context)),
            const SizedBox(height: 12),
            Text(L10n.text('chat.error.bot'), style: TegnalType.style(17, color: TegnalColors.secondaryLabel.resolveFrom(context))),
          ],
        ),
      ),
      _topButton(context, SystemColors.indigo.resolveFrom(context)),
    ],
  );

  Widget _page(BuildContext context, ChatBot bot, Color tint) {
    final media = MediaQuery.of(context);
    final width = media.size.width;
    final heroHeight = math.min(width, ChatBotHero.maximumHeight);
    final pull = MediaQuery.disableAnimationsOf(context) ? 0.0 : math.max(0.0, -_offset);
    // How far the hero has scrolled away (0 in full view, 1 once gone): the top edge gets a surface.
    final scrolled = ((_offset - heroHeight * 0.55) / 80).clamp(0.0, 1.0);
    final background = _background(context);
    return Stack(
      children: [
        Positioned(
          left: 0,
          right: 0,
          top: math.min(0.0, -_offset),
          height: heroHeight + pull,
          child: ChatBotHero(bot: bot, background: background),
        ),
        Positioned.fill(
          child: Column(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  controller: _scroll,
                  physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
                  keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                  child: Column(
                    children: [
                      SizedBox(height: heroHeight - 56),
                      Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: ChatBotPage.column),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: _sections(context, bot, tint)),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              _actionBar(context, bot, tint),
            ],
          ),
        ),
        // Once the cover has gone, the text scrolls under a soft surface rather than the status bar.
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: media.padding.top + 24,
          child: IgnorePointer(
            child: Opacity(
              opacity: scrolled,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [background, background, background.withValues(alpha: 0)],
                  ),
                ),
              ),
            ),
          ),
        ),
        _topButton(context, _overMode ? tint : TegnalColors.label.resolveFrom(context)),
      ],
    );
  }

  /// Back (pushed) or close (over a conversation), at the top left.
  Widget _topButton(BuildContext context, Color color) => Positioned(
    left: 16,
    top: (_overMode ? 16 : MediaQuery.paddingOf(context).top) + (rootBarHeight - 44) / 2 - 5,
    child: Semantics(
      button: true,
      label: L10n.text(_overMode ? 'Close' : 'Back'),
      excludeSemantics: true,
      child: GestureDetector(
        key: Key(_overMode ? 'chat.page.close' : 'chat.page.backButton'),
        behavior: HitTestBehavior.opaque,
        onTap: () => Navigator.of(context).maybePop(),
        child: Glass.circle(
          child: SizedBox.square(
            dimension: 44,
            child: Icon(_overMode ? CupertinoIcons.xmark : CupertinoIcons.chevron_left, size: _overMode ? 19 : 22, color: color),
          ),
        ),
      ),
    ),
  );

  List<Widget> _sections(BuildContext context, ChatBot bot, Color tint) {
    final start = chat.startOf(bot);
    final description = bot.description;
    return [
      _heading(context, bot, tint),
      if (threads.isNotEmpty) _previous(context, bot, tint),
      if (description != null && !description.isEmpty)
        _card(context, L10n.text('chat.info.about'), [
          Padding(
            key: const Key('chat.info.description'),
            padding: const EdgeInsets.all(16),
            child: ChatRichText(text: chat.display(description.text, bot), images: bot.images, tint: tint),
          ),
        ]),
      if (bot.starts.length > 1) _starts(context, bot, tint),
      if (start != null && start.guide.isNotEmpty)
        _card(context, L10n.text('chat.page.guide'), [
          Padding(
            key: const Key('chat.guide'),
            padding: const EdgeInsets.all(16),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(CupertinoIcons.lightbulb_fill, size: 19, color: tint),
                const SizedBox(width: 10),
                Expanded(
                  child: ChatRichText(text: chat.display(start.guide, bot), tint: tint, size: 15),
                ),
              ],
            ),
          ),
        ]),
      // Nothing to set for a bot this app cannot run yet.
      if (_availability(bot) is! ChatNeedsUpdate) _settings(context, bot, tint),
    ].expand((section) => [section, const SizedBox(height: 22)]).toList()..removeLast();
  }

  // MARK: Heading

  Widget _heading(BuildContext context, ChatBot bot, Color tint) {
    final badges = <(String, IconData, Color)>[
      if (!bot.safe) (L10n.text('chat.tester'), CupertinoIcons.person_fill, SystemColors.orange.resolveFrom(context)),
      if (bot.view == ChatView.novel) (L10n.text('chat.page.novel'), CupertinoIcons.book_fill, tint),
      ...switch (_availability(bot)) {
        ChatLocked() => [(L10n.text('chat.card.locked'), CupertinoIcons.lock_fill, SystemColors.gray.resolveFrom(context))],
        ChatNeedsUpdate() => [(L10n.text('chat.card.update'), CupertinoIcons.arrow_down_square_fill, SystemColors.orange.resolveFrom(context))],
        ChatAvailable() => <(String, IconData, Color)>[],
      },
    ];
    final summary = bot.summary;
    const white = Color(0xFFFFFFFF);
    final children = <Widget>[
      if (badges.isNotEmpty)
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final (text, icon, color) in badges)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: ShapeDecoration(color: color, shape: const StadiumBorder()),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 12, color: white),
                    const SizedBox(width: 4),
                    Text(
                      text,
                      style: TegnalType.style(12, weight: FontWeight.w700, color: white),
                    ),
                  ],
                ),
              ),
          ],
        ),
      Semantics(
        header: true,
        child: Text(
          L10n.keepingWords(bot.name.text),
          key: const Key('chat.page.name'),
          style: TegnalType.style(30, weight: FontWeight.w700, color: TegnalColors.label.resolveFrom(context)),
        ),
      ),
      if (summary != null && !summary.isEmpty)
        Text(L10n.keepingWords(chat.display(summary.text, bot)), style: TegnalType.style(17, color: TegnalColors.secondaryLabel.resolveFrom(context))),
      if (bot.hashtags.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final tag in bot.hashtags)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: ShapeDecoration(color: tint.withValues(alpha: 0.14), shape: const StadiumBorder()),
                  child: Text(
                    '#$tag',
                    style: TegnalType.style(13, weight: FontWeight.w600, color: tint),
                  ),
                ),
            ],
          ),
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (index, child) in children.indexed) ...[if (index > 0) const SizedBox(height: 10), child],
      ],
    );
  }

  // MARK: Sections

  /// A titled card, as the shop's detail and the settings pages group things.
  Widget _card(BuildContext context, String title, List<Widget> rows) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Semantics(
          header: true,
          child: Text(
            title.toUpperCase(),
            style: TegnalType.style(13, weight: FontWeight.w600, color: TegnalColors.secondaryLabel.resolveFrom(context)),
          ),
        ),
      ),
      const SizedBox(height: 8),
      ClipRSuperellipse(
        borderRadius: BorderRadius.circular(20),
        child: ColoredBox(
          color: _surface(context),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows),
        ),
      ),
    ],
  );

  Widget _divider(BuildContext context, double inset) => Container(
    height: 0.5,
    margin: EdgeInsets.only(left: inset),
    color: TegnalColors.separator.resolveFrom(context),
  );

  Widget _previous(BuildContext context, ChatBot bot, Color tint) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final surface = _surface(context);
    return _card(context, L10n.text('chat.page.previous'), [
      for (final (index, thread) in threads.take(5).indexed) ...[
        if (index > 0) _divider(context, 16),
        ChatSwipeToDelete(
          key: Key('chat.page.thread.$index'),
          background: surface,
          delete: () => _delete(thread),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _go(thread.id),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          L10n.keepingWords(chat.display(thread.preview, bot)),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TegnalType.style(15, color: TegnalColors.label.resolveFrom(context)),
                        ),
                        const SizedBox(height: 3),
                        Text(ChatFormat.when(thread.updated), style: TegnalType.style(12, color: secondary)),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (widget.over == thread.id) ...[
                    Text(
                      L10n.text('chat.page.current'),
                      style: TegnalType.style(12, weight: FontWeight.w600, color: tint),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Icon(CupertinoIcons.chevron_right, size: 13, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
                ],
              ),
            ),
          ),
        ),
      ],
    ]);
  }

  Widget _starts(BuildContext context, ChatBot bot, Color tint) {
    final chosen = chat.startOf(bot)?.id;
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _card(context, L10n.text('chat.info.starts'), [
          for (final (index, start) in bot.starts.indexed) ...[
            if (index > 0) _divider(context, 16),
            Semantics(
              selected: chosen == start.id,
              button: true,
              child: GestureDetector(
                key: Key('chat.info.start.${start.id}'),
                behavior: HitTestBehavior.opaque,
                onTap: () => chat.setStart(start.id, botID: bot.id),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Icon(
                          chosen == start.id ? CupertinoIcons.checkmark_circle_fill : CupertinoIcons.circle,
                          size: 22,
                          color: chosen == start.id ? tint : TegnalColors.tertiaryLabel.resolveFrom(context),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              start.title,
                              style: TegnalType.style(17, weight: FontWeight.w600, color: TegnalColors.label.resolveFrom(context)),
                            ),
                            if (start.situation.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                L10n.keepingWords(ChatImageTags.plain(chat.display(start.situation, bot))),
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: TegnalType.style(13, color: secondary),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ]),
        const SizedBox(height: 8),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text(L10n.text('chat.info.startsFooterNext'), style: TegnalType.style(13, color: secondary)),
        ),
      ],
    );
  }

  /// A settings row as the app's settings lay them out: the coloured tile, the title, then the value.
  Widget _row(BuildContext context, IconData icon, CupertinoDynamicColor tint, List<Widget> content) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 52),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Row(
        children: [
          SettingsIconTile(icon: icon, tint: tint.resolveFrom(context)),
          const SizedBox(width: 12),
          ...content,
        ],
      ),
    ),
  );

  Widget _settings(BuildContext context, ChatBot bot, Color tint) {
    final label = TegnalColors.label.resolveFrom(context);
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final pick = chat.choiceOf(bot);
    final cost = chat.costOf(bot);
    return _card(context, L10n.text('chat.page.settings'), [
      _row(context, CupertinoIcons.person_crop_rectangle_fill, SystemColors.blue, [
        Text(L10n.text('chat.info.name'), style: TegnalType.style(17, color: label)),
        const SizedBox(width: 12),
        Expanded(
          child: CupertinoTextField.borderless(
            key: const Key('chat.info.name'),
            controller: _name,
            padding: EdgeInsets.zero,
            textAlign: TextAlign.end,
            autocorrect: false,
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.done,
            inputFormatters: [ChatLengthLimit(ChatUserName.maximumLength)],
            cursorColor: tint,
            placeholder: chat.defaultUserName ?? bot.userName ?? L10n.text('chat.info.namePlaceholder'),
            placeholderStyle: TegnalType.style(17, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
            style: TegnalType.style(17, color: secondary),
            onSubmitted: (value) => chat.setUserName(value, botID: bot.id),
          ),
        ),
      ]),
      _divider(context, 57),
      _row(context, CupertinoIcons.book_fill, SystemColors.orange, [
        Expanded(
          child: Text(L10n.text('chat.view'), style: TegnalType.style(17, color: label)),
        ),
        const SizedBox(width: 12),
        SizedBox(
          key: const Key('chat.page.view'),
          width: 140,
          child: TegnalSegmented<ChatView>(
            options: [(ChatView.chat, L10n.text('chat.view.chat')), (ChatView.novel, L10n.text('chat.view.novel'))],
            selected: chat.viewOf(bot),
            onSelected: (view) => chat.setView(view, botID: bot.id),
          ),
        ),
      ]),
      if (bot.offersChoice) ...[
        _divider(context, 57),
        GestureDetector(
          key: const Key('chat.page.model'),
          behavior: HitTestBehavior.opaque,
          onTap: () => showChatModelSheet(context, chat: chat, bot: bot),
          child: _row(context, CupertinoIcons.cube_fill, SystemColors.indigo, [
            Expanded(
              child: Text(L10n.text('chat.more.model'), style: TegnalType.style(17, color: label)),
            ),
            const SizedBox(width: 12),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  [if (pick.model != null) ChatModelName.name(pick.model!), if (pick.effort != null) ChatModelName.effort(pick.effort!)].join(' · '),
                  style: TegnalType.style(17, color: secondary),
                ),
                if (cost != null)
                  Text(
                    L10n.text('chat.credits.average', [ChatFormat.count(cost)]),
                    style: TegnalType.style(12, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
                  ),
              ],
            ),
            const SizedBox(width: 8),
            Icon(CupertinoIcons.chevron_right, size: 13, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
          ]),
        ),
      ],
    ]);
  }

  // MARK: The action

  Widget _actionBar(BuildContext context, ChatBot bot, Color tint) {
    final bottom = _overMode ? MediaQuery.paddingOf(context).bottom : MediaQuery.paddingOf(context).bottom;
    return ClipRect(
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 20, sigmaY: 20),
        child: ColoredBox(
          color: ChatColors.bar.resolveFrom(context),
          child: Padding(
            padding: EdgeInsets.fromLTRB(20, 12, 20, 8 + bottom),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: ChatBotPage.column + 40),
                child: Column(mainAxisSize: MainAxisSize.min, children: _actions(context, bot, tint)),
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _actions(BuildContext context, ChatBot bot, Color tint) {
    final availability = _availability(bot);
    switch (availability) {
      case ChatLocked(:final product):
        return [
          _wide(L10n.text('chat.page.unlock'), CupertinoIcons.lock_open_fill, tint, const Key('chat.page.shop'), () => showLabShopItem(context, product)),
          _note(context, L10n.text('chat.list.locked')),
        ];
      case ChatNeedsUpdate():
        return [
          _wide(L10n.text('notice.update'), CupertinoIcons.arrow_down_square_fill, tint, const Key('chat.page.update'), openAppStore),
          _note(context, L10n.text('chat.list.update')),
        ];
      case ChatAvailable():
        if (!bot.safe && !chat.unlocked && chat.list?.access != ChatAccess.open) {
          return [
            _wide(L10n.text('chat.code.title'), CupertinoIcons.lock_fill, tint, const Key('chat.page.code'), () => showChatCodeSheet(context, chat)),
            _note(context, L10n.text('chat.error.needsCode')),
          ];
        }
        if (chat.closed) {
          return [
            _wide(L10n.text('chat.page.talk'), CupertinoIcons.bubble_left_bubble_right_fill, tint, const Key('chat.page.talk'), null),
            _note(context, L10n.text('chat.list.closed')),
          ];
        }
        return [_talk(context, bot, tint)];
    }
  }

  Widget _talk(BuildContext context, ChatBot bot, Color tint) {
    if (_overMode) {
      return Row(
        children: [
          _newButton(context, bot, tint),
          const SizedBox(width: 10),
          Expanded(
            child: _wide(L10n.text('chat.page.back'), CupertinoIcons.arrow_uturn_left, tint, const Key('chat.page.back'), () => Navigator.of(context).pop()),
          ),
        ],
      );
    }
    final latest = threads.firstOrNull;
    if (latest == null) {
      return _wide(
        L10n.text('chat.page.talk'),
        CupertinoIcons.bubble_left_bubble_right_fill,
        tint,
        const Key('chat.page.talk'),
        () => _go(chat.newThread(bot.id)),
      );
    }
    // The main action fills the bar; a new conversation sits beside it, smaller.
    return Row(
      children: [
        _newButton(context, bot, tint),
        const SizedBox(width: 10),
        Expanded(
          child: _wide(
            L10n.text('chat.page.continue'),
            CupertinoIcons.bubble_left_bubble_right_fill,
            tint,
            const Key('chat.page.continue'),
            () => _go(latest.id),
          ),
        ),
      ],
    );
  }

  Widget _newButton(BuildContext context, ChatBot bot, Color tint) => Semantics(
    button: true,
    label: L10n.text('chat.new'),
    excludeSemantics: true,
    child: GestureDetector(
      key: const Key('chat.page.new'),
      behavior: HitTestBehavior.opaque,
      onTap: () => _go(chat.newThread(bot.id)),
      child: Glass.capsule(
        child: SizedBox(
          height: 52,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 22),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(CupertinoIcons.square_pencil, size: 18, color: tint),
                const SizedBox(width: 7),
                Text(
                  L10n.text('chat.new'),
                  maxLines: 1,
                  style: TegnalType.style(16, weight: FontWeight.w600, color: tint),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Widget _note(BuildContext context, String text) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Text(
      L10n.keepingWords(text),
      textAlign: TextAlign.center,
      style: TegnalType.style(13, color: TegnalColors.secondaryLabel.resolveFrom(context)),
    ),
  );

  /// The bar's main button: a wide capsule filled with the bot's colour (dimmed when it cannot be pressed now).
  Widget _wide(String title, IconData icon, Color tint, Key key, VoidCallback? onTap) {
    final enabled = onTap != null;
    final foreground = enabled ? const Color(0xFFFFFFFF) : TegnalColors.tertiaryLabel.resolveFrom(context);
    return Semantics(
      button: true,
      enabled: enabled,
      label: title,
      excludeSemantics: true,
      child: GestureDetector(
        key: key,
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          height: 52,
          decoration: ShapeDecoration(color: enabled ? tint : ChatColors.disabledProminent.resolveFrom(context), shape: const StadiumBorder()),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 19, color: foreground),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TegnalType.style(17, weight: FontWeight.w700, color: foreground),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The cover large at the top of a bot's page: square art filling the width on a phone, and fading into the page below
/// where the title begins. On a wide screen the square sits in the middle with its sides feathered into a blurred, dimmed
/// copy of itself that fills the rest of the width.
class ChatBotHero extends StatelessWidget {
  const ChatBotHero({super.key, required this.bot, this.background});

  /// The page colour it fades into; the grouped background when null.
  final Color? background;
  final ChatBot bot;
  static const maximumHeight = 520.0;

  @override
  Widget build(BuildContext context) {
    final background = this.background ?? ChatColors.background.resolveFrom(context);
    return ExcludeSemantics(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth, height = constraints.maxHeight;
          final square = math.min(width, height);
          final fade = math.min(220.0, math.min(width, maximumHeight) * 0.45);
          return ClipRect(
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (width > square + 1) ...[
                  ImageFiltered(
                    imageFilter: ui.ImageFilter.blur(sigmaX: 40, sigmaY: 40, tileMode: TileMode.clamp),
                    child: ChatBotCover(bot: bot),
                  ),
                  const ColoredBox(color: Color(0x59000000)),
                  Center(
                    child: SizedBox(
                      width: square,
                      height: height,
                      child: ShaderMask(
                        blendMode: BlendMode.dstIn,
                        shaderCallback: (rect) => const LinearGradient(
                          colors: [Color(0x00000000), Color(0xFF000000), Color(0xFF000000), Color(0x00000000)],
                          stops: [0, 0.12, 0.88, 1],
                        ).createShader(rect),
                        child: ChatBotCover(bot: bot),
                      ),
                    ),
                  ),
                ] else
                  ChatBotCover(bot: bot),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: fade,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [background.withValues(alpha: 0), background.withValues(alpha: 0.75), background],
                        stops: const [0, 0.6, 1],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
