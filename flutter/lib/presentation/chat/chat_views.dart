import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';

import '../../app/app_notice.dart';
import '../../core/chat/chat_models.dart';
import '../../core/chat/chat_store.dart';
import '../../core/lab/lab_store.dart';
import '../../core/support/l10n.dart';
import '../booru/booru_common.dart';
import '../design/app_sheet.dart';
import '../design/context_menu.dart';
import '../design/grouped_form.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import '../lab/lab_shop_views.dart' show showLabShopItem;
import '../library/folders_view.dart' show anchorOf;
import '../navigation/root_tab_view.dart' show tabBarClearance;
import '../settings/settings_page.dart' show InlineTitleHeader;
import '../settings/settings_rows.dart' show settingsIconInset;
import '../navigation/app_header.dart' show rootBarHeight;
import 'chat_bot_info_view.dart';
import 'chat_conversation_view.dart';
import 'chat_kit.dart';

// AI 챗봇 (beta): the settings row, the invite-code gate, the one-time notice and the bot list (`docs/features/chatbots.md` §5).

/// The row under Challenge Roulette in image-mode settings, with its beta badge.
class ChatSettingsRow extends StatelessWidget implements FormSeparatorInset {
  const ChatSettingsRow({super.key, required this.onTap});
  final VoidCallback onTap;

  @override
  double get separatorInset => settingsIconInset;

  @override
  Widget build(BuildContext context) {
    final indigo = SystemColors.indigo.resolveFrom(context);
    return Semantics(
      button: true,
      label: '${L10n.text('chat.title')} ${L10n.text('chat.beta')}',
      excludeSemantics: true,
      child: FormRow(
        key: const Key('booru.chatLink'),
        onTap: onTap,
        separatorInset: settingsIconInset,
        child: Row(
          children: [
            SizedBox(
              width: 24,
              child: Center(child: Icon(CupertinoIcons.bubble_left_bubble_right_fill, size: 21, color: indigo)),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: Text(L10n.text('chat.title'), style: TegnalType.style(17, color: TegnalColors.label.resolveFrom(context))),
                  ),
                  const SizedBox(width: 6),
                  const ChatBetaBadge(),
                ],
              ),
            ),
            Icon(CupertinoIcons.chevron_right, size: 15, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
          ],
        ),
      ),
    );
  }
}

// MARK: - Invite code

/// One field: the shared invite code that opens the tester chatbots on this device.
Future<void> showChatCodeSheet(BuildContext context, ChatStore chat) =>
    showAppSheet<void>(context, grabber: true, builder: (context, controller) => ChatCodeSheet(chat: chat));

class ChatCodeSheet extends StatefulWidget {
  const ChatCodeSheet({super.key, required this.chat});
  final ChatStore chat;

  @override
  State<ChatCodeSheet> createState() => _ChatCodeSheetState();
}

class _ChatCodeSheetState extends State<ChatCodeSheet> {
  final _code = TextEditingController();

  @override
  void initState() {
    super.initState();
    widget.chat.clearUnlockError();
    _code.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _unlock() async {
    if (await widget.chat.unlock(_code.text) && mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.chat,
    builder: (context, _) {
      final chat = widget.chat;
      final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
      return ScrollEdgeSheet(
        bar: SheetNavigationBar(
          title: L10n.text('chat.code.title'),
          leading: GlassTextButton(label: L10n.text('Cancel'), onPressed: () => Navigator.of(context).pop()),
          trailing: chat.unlocking
              ? const SizedBox(width: 44, height: 44, child: CupertinoActivityIndicator())
              : GlassTextButton(
                  key: const Key('chat.codeOpen'),
                  label: L10n.text('chat.code.open'),
                  prominent: true,
                  onPressed: _code.text.trim().isEmpty ? null : _unlock,
                ),
        ),
        child: ListView(
          padding: const EdgeInsets.only(top: 86, bottom: 24),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(32, 0, 32, 10),
              child: Text(L10n.text('chat.code.body'), style: TegnalType.style(15, color: secondary)),
            ),
            FormSection(
              footer: chat.unlockError == null
                  ? null
                  : Row(
                      key: const Key('chat.codeError'),
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(CupertinoIcons.exclamationmark_circle, size: 15, color: SystemColors.red.resolveFrom(context)),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(chat.unlockError!.message, style: TegnalType.style(13, color: SystemColors.red.resolveFrom(context))),
                        ),
                      ],
                    ),
              children: [
                FormRow(
                  child: CupertinoTextField.borderless(
                    key: const Key('chat.code'),
                    controller: _code,
                    autofocus: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    textInputAction: TextInputAction.done,
                    padding: EdgeInsets.zero,
                    placeholder: L10n.text('chat.code.field'),
                    placeholderStyle: TegnalType.style(17, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
                    style: TegnalType.style(17, color: TegnalColors.label.resolveFrom(context)),
                    onChanged: (_) => chat.clearUnlockError(),
                    onSubmitted: (_) => _unlock(),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    },
  );
}

// MARK: - Notice

/// Shown once, before the first message: what is sent where.
Future<void> showChatNotice(BuildContext context, ChatStore chat) => showAppSheet<void>(
  context,
  builder: (context, controller) => ChatNoticeView(chat: chat, controller: controller),
);

class ChatNoticeView extends StatelessWidget {
  const ChatNoticeView({super.key, required this.chat, this.controller});
  final ChatStore chat;
  final ScrollController? controller;

  Widget _point(BuildContext context, IconData icon, String key) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(width: 24, child: Icon(icon, size: 20, color: SystemColors.indigo.resolveFrom(context))),
        const SizedBox(width: 8),
        Expanded(
          child: Text(L10n.text(key), style: TegnalType.style(17, color: TegnalColors.label.resolveFrom(context))),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final indigo = SystemColors.indigo.resolveFrom(context);
    final bottom = MediaQuery.paddingOf(context).bottom;
    return ColoredBox(
      color: FormColors.background.resolveFrom(context),
      child: Column(
        children: [
          Expanded(
            child: ListView(
              controller: controller,
              padding: const EdgeInsets.fromLTRB(24, 40, 24, 24),
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: Icon(CupertinoIcons.hand_raised_fill, size: 40, color: indigo),
                ),
                const SizedBox(height: 18),
                Text(
                  L10n.text('chat.notice.title'),
                  style: TegnalType.style(22, weight: FontWeight.w700, color: TegnalColors.label.resolveFrom(context)),
                ),
                const SizedBox(height: 18),
                _point(context, CupertinoIcons.paperplane, 'chat.notice.sent'),
                _point(context, CupertinoIcons.device_phone_portrait, 'chat.notice.device'),
                _point(context, CupertinoIcons.exclamationmark_bubble, 'chat.notice.mistakes'),
              ],
            ),
          ),
          ColoredBox(
            color: ChatColors.bar.resolveFrom(context),
            child: Padding(
              padding: EdgeInsets.fromLTRB(20, 12, 20, 12 + bottom),
              child: Column(
                children: [
                  ChatButton(
                    key: const Key('chat.noticeAccept'),
                    title: L10n.text('chat.notice.accept'),
                    tint: indigo,
                    prominent: true,
                    expand: true,
                    height: 50,
                    onPressed: () {
                      chat.acceptNotice();
                      Navigator.of(context).pop();
                    },
                  ),
                  const SizedBox(height: 8),
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => Navigator.of(context).pop(),
                    child: SizedBox(
                      height: 36,
                      child: Center(
                        child: Text(L10n.text('chat.notice.later'), style: TegnalType.style(15, color: indigo)),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// MARK: - Bots

/// Where the settings row leads: the bot list, for everyone. The device registers itself without a code (§5).
class ChatHomeView extends StatefulWidget {
  const ChatHomeView({super.key, required this.booru, this.chat});
  final BooruContext booru;

  /// The store to show; the app's own when null.
  final ChatStore? chat;

  @override
  State<ChatHomeView> createState() => _ChatHomeViewState();
}

class _ChatHomeViewState extends State<ChatHomeView> {
  late final ChatStore _chat = widget.chat ?? ChatStore.shared;

  @override
  void initState() {
    super.initState();
    _chat.refreshBots();
  }

  void _open(ChatBot bot) {
    switch (ChatBotAvailability.of(bot, build: AppNotices.shared.build, owns: LabStore.shared.owns)) {
      case ChatAvailable():
        Navigator.of(context, rootNavigator: true).push(
          CupertinoPageRoute<void>(
            builder: (context) => ChatConversationView(chat: _chat, botID: bot.id, booru: widget.booru),
          ),
        );
      case ChatLocked(:final product):
        showLabShopItem(context, product);
      case ChatNeedsUpdate():
        openAppStore();
    }
  }

  void _info(ChatBot bot) => showChatBotInfo(context, bot: bot, chat: _chat);

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final top = media.padding.top + rootBarHeight;
    return ColoredBox(
      color: ChatColors.background.resolveFrom(context),
      child: Stack(
        children: [
          Positioned.fill(
            child: ListenableBuilder(
              listenable: Listenable.merge([_chat, LabStore.shared]),
              builder: (context, _) {
                final list = _chat.list;
                if (list != null) return _grid(context, list, top);
                if (_chat.listError case final error?) {
                  return Padding(
                    padding: EdgeInsets.only(top: top),
                    child: _failed(context, error),
                  );
                }
                return Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const CupertinoActivityIndicator(),
                      const SizedBox(height: 8),
                      Text(L10n.text('Loading'), style: TegnalType.style(15, color: TegnalColors.secondaryLabel.resolveFrom(context))),
                    ],
                  ),
                );
              },
            ),
          ),
          Positioned(left: 0, right: 0, top: 0, child: InlineTitleHeader(title: L10n.text('chat.title'))),
        ],
      ),
    );
  }

  Widget _failed(BuildContext context, ChatError error) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(CupertinoIcons.wifi_exclamationmark, size: 44, color: TegnalColors.secondaryLabel.resolveFrom(context)),
          const SizedBox(height: 12),
          Text(
            L10n.text('chat.list.failed'),
            textAlign: TextAlign.center,
            style: TegnalType.style(22, weight: FontWeight.w700, color: TegnalColors.label.resolveFrom(context)),
          ),
          const SizedBox(height: 8),
          Text(
            error.message,
            textAlign: TextAlign.center,
            style: TegnalType.style(15, color: TegnalColors.secondaryLabel.resolveFrom(context)),
          ),
          const SizedBox(height: 16),
          ChatButton(title: L10n.text('Try Again'), tint: TegnalColors.tint.resolveFrom(context), onPressed: _chat.refreshBots),
        ],
      ),
    ),
  );

  Widget _grid(BuildContext context, ChatBotList list, double top) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return CustomScrollView(
      physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
      slivers: [
        SliverPadding(padding: EdgeInsets.only(top: top)),
        CupertinoSliverRefreshControl(onRefresh: _chat.refreshBots),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(16, 16, 16, tabBarClearance(context)),
          sliver: SliverToBoxAdapter(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1100),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ..._banners(context, list),
                    // Two columns on a phone, more as the width grows (tablets).
                    LayoutBuilder(
                      builder: (context, constraints) {
                        const spacing = 12.0, minimum = 158.0, maximum = 230.0;
                        final columns = ((constraints.maxWidth + spacing) / (minimum + spacing)).floor().clamp(1, 20);
                        final width = ((constraints.maxWidth - spacing * (columns - 1)) / columns).clamp(0.0, maximum);
                        return Wrap(
                          spacing: spacing,
                          runSpacing: spacing,
                          children: [for (final bot in list.bots) SizedBox(width: width, child: _card(bot))],
                        );
                      },
                    ),
                    if (list.bots.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 48),
                        child: Column(
                          children: [
                            Icon(CupertinoIcons.bubble_left_bubble_right, size: 44, color: secondary),
                            const SizedBox(height: 12),
                            Text(
                              L10n.text('chat.list.empty'),
                              textAlign: TextAlign.center,
                              style: TegnalType.style(22, weight: FontWeight.w700, color: TegnalColors.label.resolveFrom(context)),
                            ),
                          ],
                        ),
                      ),
                    const SizedBox(height: 14),
                    _codeRow(context),
                    if (list.dailyLimit > 0 && _chat.remaining != null) ...[
                      const SizedBox(height: 16),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(CupertinoIcons.text_bubble, size: 14, color: secondary),
                          const SizedBox(width: 5),
                          Text(L10n.text('chat.list.remaining', ['${_chat.remaining}', '${list.dailyLimit}']), style: TegnalType.style(13, color: secondary)),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _banners(BuildContext context, ChatBotList list) => [
    if (list.access == ChatAccess.closed)
      ChatBanner(
        key: const Key('chat.closed'),
        icon: CupertinoIcons.pause_circle_fill,
        text: L10n.text('chat.list.closed'),
        tint: SystemColors.orange.resolveFrom(context),
      ),
    if (_chat.offline)
      ChatBanner(
        key: const Key('chat.offline'),
        icon: CupertinoIcons.wifi_slash,
        text: L10n.text('chat.list.offline'),
        tint: TegnalColors.secondaryLabel.resolveFrom(context),
      ),
    if (list.notice case final notice? when !notice.isEmpty)
      ChatBanner(key: const Key('chat.notice'), icon: CupertinoIcons.speaker_3_fill, text: notice.text, tint: SystemColors.indigo.resolveFrom(context)),
  ].expand((banner) => [banner, const SizedBox(height: 14)]).toList();

  /// Under the bots: the invite code for the tester chatbots, or that they are open on this device.
  Widget _codeRow(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    if (_chat.unlocked) {
      return Padding(
        key: const Key('chat.unlocked'),
        padding: const EdgeInsets.only(top: 6),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(CupertinoIcons.checkmark_seal_fill, size: 14, color: secondary),
            const SizedBox(width: 5),
            Text(
              L10n.text('chat.code.unlocked'),
              style: TegnalType.style(13, weight: FontWeight.w500, color: secondary),
            ),
          ],
        ),
      );
    }
    final orange = SystemColors.orange.resolveFrom(context);
    return Semantics(
      button: true,
      child: GestureDetector(
        key: const Key('chat.enterCode'),
        behavior: HitTestBehavior.opaque,
        onTap: () => showChatCodeSheet(context, _chat),
        child: Container(
          margin: const EdgeInsets.only(top: 6),
          padding: const EdgeInsets.all(12),
          decoration: ShapeDecoration(
            color: ChatColors.surface.resolveFrom(context),
            shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(18)),
          ),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(color: orange.withValues(alpha: 0.14), shape: BoxShape.circle),
                child: Icon(CupertinoIcons.lock_fill, size: 16, color: orange),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      L10n.text('chat.code.title'),
                      style: TegnalType.style(15, weight: FontWeight.w600, color: TegnalColors.label.resolveFrom(context)),
                    ),
                    const SizedBox(height: 2),
                    Text(L10n.text('chat.code.hint'), style: TegnalType.style(12, color: secondary)),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(CupertinoIcons.chevron_right, size: 13, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
            ],
          ),
        ),
      ),
    );
  }

  /// Tapping a card opens the conversation (or the shop / the store for a locked or outdated bot); the ⓘ in its
  /// corner and the long-press menu open the bot's page.
  Widget _card(ChatBot bot) {
    final availability = ChatBotAvailability.of(bot, build: AppNotices.shared.build, owns: LabStore.shared.owns);
    return Builder(
      builder: (cardContext) => Stack(
        children: [
          Semantics(
            button: true,
            child: GestureDetector(
              key: Key('chat.bot.${bot.id}'),
              behavior: HitTestBehavior.opaque,
              onTap: () => _open(bot),
              onLongPress: () {
                HapticFeedback.mediumImpact();
                showActionMenu(
                  cardContext,
                  anchor: anchorOf(cardContext),
                  actions: [ContextMenuAction(title: L10n.text('chat.info.title'), icon: CupertinoIcons.info_circle, onSelected: () => _info(bot))],
                );
              },
              child: ChatBotCard(bot: bot, availability: availability),
            ),
          ),
          Positioned(
            top: 2,
            right: 2,
            child: Semantics(
              button: true,
              label: L10n.text('chat.info.open', [bot.name.text]),
              excludeSemantics: true,
              child: GestureDetector(
                key: Key('chat.info.${bot.id}'),
                behavior: HitTestBehavior.opaque,
                onTap: () => _info(bot),
                child: SizedBox.square(
                  dimension: 44,
                  child: Center(
                    child: Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(color: const Color(0xFF000000).withValues(alpha: 0.35), shape: BoxShape.circle),
                      alignment: Alignment.center,
                      child: Text(
                        'i',
                        style: TegnalType.style(15, weight: FontWeight.w800, color: const Color(0xFFFFFFFF)).copyWith(height: 1, fontFamily: 'serif'),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A bot as a portrait card: its picture (or a designed placeholder) fills it, the name and one line over a gradient at the
/// bottom, and small badges for a tester bot, a gem lock or an update.
class ChatBotCard extends StatelessWidget {
  const ChatBotCard({super.key, required this.bot, required this.availability});
  final ChatBot bot;
  final ChatBotAvailability availability;

  static const _desaturate = <double>[
    0.62, 0.37, 0.01, 0, 0, //
    0.11, 0.88, 0.01, 0, 0,
    0.11, 0.37, 0.52, 0, 0,
    0, 0, 0, 1, 0,
  ];

  Widget _label(BuildContext context, IconData icon, String text, Color fill) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: ShapeDecoration(color: fill, shape: const StadiumBorder()),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11, color: const Color(0xFFFFFFFF)),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TegnalType.style(11, weight: FontWeight.w700, color: const Color(0xFFFFFFFF)),
            ),
          ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    const white = Color(0xFFFFFFFF);
    final color = ChatColors.of(bot);
    Widget card = AspectRatio(
      aspectRatio: 3 / 4,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ChatBotCover(bot: bot),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Container(
              padding: const EdgeInsets.fromLTRB(12, 36, 12, 12),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [const Color(0x00000000), const Color(0xFF000000).withValues(alpha: 0.55), const Color(0xFF000000).withValues(alpha: 0.78)],
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    bot.name.text,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TegnalType.style(17, weight: FontWeight.w600, color: white),
                  ),
                  if (bot.summary case final summary? when !summary.isEmpty) ...[
                    const SizedBox(height: 3),
                    Text(
                      summary.text,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TegnalType.style(12, color: white.withValues(alpha: 0.85)),
                    ),
                  ],
                  switch (availability) {
                    ChatLocked() => _label(context, CupertinoIcons.lock_fill, L10n.text('chat.card.locked'), color.withValues(alpha: 0.9)),
                    ChatNeedsUpdate() => _label(
                      context,
                      CupertinoIcons.arrow_down_square,
                      L10n.text('chat.card.update'),
                      SystemColors.orange.resolveFrom(context).withValues(alpha: 0.9),
                    ),
                    ChatAvailable() => const SizedBox.shrink(),
                  },
                ],
              ),
            ),
          ),
          if (!bot.safe)
            Positioned(
              left: 10,
              top: 10,
              child: ChatBadge(text: L10n.text('chat.tester'), color: SystemColors.orange.resolveFrom(context), filled: true),
            ),
        ],
      ),
    );
    if (availability is ChatNeedsUpdate) card = ColorFiltered(colorFilter: const ColorFilter.matrix(_desaturate), child: card);
    return Semantics(
      label: [bot.name.text, bot.summary?.text ?? '', if (!bot.safe) L10n.text('chat.tester')].where((text) => text.isNotEmpty).join(', '),
      child: Container(
        foregroundDecoration: ShapeDecoration(
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: white.withValues(alpha: 0.08)),
          ),
        ),
        child: ClipRSuperellipse(borderRadius: BorderRadius.circular(20), child: card),
      ),
    );
  }
}
