import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';

import '../../app/app_notice.dart';
import '../../core/chat/chat_client.dart';
import '../../core/chat/chat_fixture.dart';
import '../../core/chat/chat_models.dart';
import '../../core/chat/chat_store.dart';
import '../../core/lab/lab_store.dart';
import '../../core/support/l10n.dart';
import '../design/layout_metrics.dart';
import '../design/app_sheet.dart';
import '../design/grouped_form.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import '../settings/settings_rows.dart' show settingsIconInset, SettingsLeadingTile;
import 'chat_kit.dart';

// AI 챗봇 (beta): the settings row, the code field, the one-time notice and the 캐릭터 grid (`docs/features/chatbots.md` §5, §9).

/// The row under Challenge Roulette in image-mode settings: the same tile and label as its neighbours; the beta badge is
/// the row's trailing value, where other rows show theirs. It opens the chatbot area over everything (§8.1).
class ChatSettingsRow extends StatelessWidget implements FormSeparatorInset {
  const ChatSettingsRow({super.key, required this.onTap});
  final VoidCallback onTap;

  @override
  double get separatorInset => settingsIconInset;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: '${L10n.text('chat.title')} ${L10n.text('chat.beta')}',
    excludeSemantics: true,
    child: FormRow(
      key: const Key('booru.chatLink'),
      onTap: onTap,
      separatorInset: settingsIconInset,
      child: Row(
        children: [
          // `ellipsis.message.fill`, about as wide as its neighbours' symbols.
          SettingsLeadingTile(icon: CupertinoIcons.ellipses_bubble_fill, tint: SystemColors.indigo.resolveFrom(context)),
          const SizedBox(width: 16),
          Expanded(
            child: Text(L10n.text('chat.title'), style: TegnalType.style(17, color: TegnalColors.label.resolveFrom(context))),
          ),
          const ChatBetaBadge(),
          const SizedBox(width: 6),
          Icon(CupertinoIcons.chevron_right, size: 15, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
        ],
      ),
    ),
  );
}

// MARK: - Codes

/// One field for every code (§9.2): a tier code switches this device's tier (opening tester bots), a coupon adds bonus
/// credits once. Says what the code did, or why it did nothing.
class ChatCodeField extends StatefulWidget {
  const ChatCodeField({super.key, required this.chat, this.autofocus = false, this.done, this.rowColor, this.hint});
  final ChatStore chat;

  /// The footer before a code is tried; the chat's own hint when null (Language & Translation says event codes work too).
  final String? hint;
  final bool autofocus;
  final VoidCallback? done;
  final Color? rowColor;

  /// What a code did, in words.
  static String result(ChatRegistration answer) => switch (answer.kind) {
    ChatCodeKind.coupon when (answer.pages ?? 0) > 0 =>
      (answer.granted ?? 0) > 0
          ? L10n.text('chat.code.couponAndPages', [ChatFormat.count(answer.granted!), ChatFormat.count(answer.pages!)])
          : L10n.text('chat.code.pages', [ChatFormat.count(answer.pages!)]),
    ChatCodeKind.coupon => [
      L10n.text('chat.code.coupon', [ChatFormat.count(answer.granted ?? 0)]),
      if (answer.expiresAt case final expiry?) L10n.text('chat.code.couponUntil', [ChatFormat.longDate(expiry)]),
    ].join(' '),
    ChatCodeKind.tier => answer.tier.isEmpty ? L10n.text('chat.code.tierPlain') : L10n.text('chat.code.tier', [answer.tier]),
    null => '',
  };

  @override
  State<ChatCodeField> createState() => _ChatCodeFieldState();
}

class _ChatCodeFieldState extends State<ChatCodeField> {
  late final _code = TextEditingController(text: ChatFixture.codeDraft ?? '');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => widget.chat.clearRedeemResult());
    _code.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _apply() async {
    if (!await widget.chat.redeem(_code.text) || !mounted) return;
    _code.clear();
    if (widget.done case final done?) {
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      if (mounted) done();
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.chat,
    builder: (context, _) {
      final chat = widget.chat;
      final red = SystemColors.red.resolveFrom(context);
      final green = SystemColors.green.resolveFrom(context);
      final tint = CupertinoTheme.of(context).primaryColor;
      Widget line(IconData icon, String text, Color color, Key key) => Row(
        key: key,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 15, color: color),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(text, style: TegnalType.style(13, color: color)),
          ),
        ],
      );
      final done = chat.redeemed;
      return FormSection(
        header: Text(L10n.text('chat.code.title')),
        prominentHeader: true,
        rowColor: widget.rowColor,
        footer: chat.redeemError != null
            ? line(CupertinoIcons.exclamationmark_circle, chat.redeemError!.message, red, const Key('chat.codeError'))
            : done != null && done.kind != null
            ? line(
                done.kind == ChatCodeKind.coupon ? CupertinoIcons.gift_fill : CupertinoIcons.checkmark_seal_fill,
                ChatCodeField.result(done),
                green,
                const Key('chat.codeResult'),
              )
            : Text(widget.hint ?? L10n.text('chat.code.hint')),
        children: [
          FormRow(
            child: Row(
              children: [
                Expanded(
                  child: CupertinoTextField.borderless(
                    key: const Key('chat.code'),
                    controller: _code,
                    autofocus: widget.autofocus,
                    autocorrect: false,
                    enableSuggestions: false,
                    textInputAction: TextInputAction.done,
                    padding: EdgeInsets.zero,
                    placeholder: L10n.text('chat.code.field'),
                    placeholderStyle: TegnalType.style(17, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
                    style: TegnalType.style(17, color: TegnalColors.label.resolveFrom(context)),
                    onChanged: (value) {
                      if (value.isNotEmpty) chat.clearRedeemResult();
                    },
                    onSubmitted: (_) => _apply(),
                  ),
                ),
                const SizedBox(width: 10),
                if (chat.redeeming)
                  const CupertinoActivityIndicator()
                else
                  Semantics(
                    button: true,
                    enabled: _code.text.trim().isNotEmpty,
                    label: L10n.text('chat.code.apply'),
                    excludeSemantics: true,
                    child: GestureDetector(
                      key: const Key('chat.codeApply'),
                      behavior: HitTestBehavior.opaque,
                      onTap: _code.text.trim().isEmpty ? null : _apply,
                      child: Text(
                        L10n.text('chat.code.apply'),
                        style: TegnalType.style(
                          17,
                          weight: FontWeight.w600,
                          color: _code.text.trim().isEmpty ? TegnalColors.tertiaryLabel.resolveFrom(context) : tint,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      );
    },
  );
}

/// The code field on its own, for a tester bot that asked for a code mid-conversation or on its page.
Future<void> showChatCodeSheet(BuildContext context, ChatStore chat) =>
    showAppSheet<void>(context, grabber: true, builder: (context, controller) => ChatCodeSheet(chat: chat));

class ChatCodeSheet extends StatelessWidget {
  const ChatCodeSheet({super.key, required this.chat});
  final ChatStore chat;

  @override
  Widget build(BuildContext context) => ScrollEdgeSheet(
    bar: SheetNavigationBar(
      title: L10n.text('chat.code.title'),
      leading: GlassTextButton(label: L10n.text('Close'), onPressed: () => Navigator.of(context).pop()),
    ),
    child: ListView(
      padding: const EdgeInsets.only(top: 86, bottom: 24),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(32, 0, 32, 16),
          child: Text(L10n.text('chat.code.body'), style: TegnalType.style(13, color: TegnalColors.secondaryLabel.resolveFrom(context))),
        ),
        ChatCodeField(
          chat: chat,
          autofocus: true,
          done: () {
            if (chat.unlocked) Navigator.of(context).pop();
          },
        ),
      ],
    ),
  );
}

/// Numbers and dates as the chat shows them, in the app's language.
abstract final class ChatFormat {
  /// `1,000`.
  static String count(int value) {
    final digits = value.abs().toString();
    final buffer = StringBuffer(value < 0 ? '-' : '');
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) buffer.write(',');
      buffer.write(digits[i]);
    }
    return buffer.toString();
  }

  static String _two(int value) => value.toString().padLeft(2, '0');

  /// `2026년 12월 6일` / `December 6, 2026` / `2026年12月6日`.
  static String longDate(DateTime date) {
    final local = date.toLocal();
    // Korean wraps between words, as on iOS.
    return L10n.keepingWords(switch (L10n.language) {
      'ko' => '${local.year}년 ${local.month}월 ${local.day}일',
      'ja' => '${local.year}年${local.month}月${local.day}日',
      _ => '${_months[local.month - 1]} ${local.day}, ${local.year}',
    });
  }

  /// `12월 6일` / `Dec 6` / `12月6日`.
  static String monthDay(DateTime date) {
    final local = date.toLocal();
    // Korean wraps between words, as on iOS.
    return L10n.keepingWords(switch (L10n.language) {
      'ko' => '${local.month}월 ${local.day}일',
      'ja' => '${local.month}月${local.day}日',
      _ => '${_months[local.month - 1].substring(0, 3)} ${local.day}',
    });
  }

  /// `오전 12:00` / `12:00 AM` / `0:00`.
  static String time(DateTime date) {
    final local = date.toLocal();
    final hour12 = local.hour % 12 == 0 ? 12 : local.hour % 12;
    // Korean wraps between words, as on iOS.
    return L10n.keepingWords(switch (L10n.language) {
      'ko' => '${local.hour < 12 ? '오전' : '오후'} $hour12:${_two(local.minute)}',
      'ja' => '${local.hour}:${_two(local.minute)}',
      _ => '$hour12:${_two(local.minute)} ${local.hour < 12 ? 'AM' : 'PM'}',
    });
  }

  /// `월요일` / `Monday` / `月曜日`.
  static String weekday(DateTime date, {bool short = false}) {
    final index = date.toLocal().weekday - 1;
    return switch (L10n.language) {
      'ko' => short ? _koDays[index] : '${_koDays[index]}요일',
      'ja' => short ? _jaDays[index] : '${_jaDays[index]}曜日',
      _ => short ? _enDays[index].substring(0, 3) : _enDays[index],
    };
  }

  static const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
  static const _koDays = ['월', '화', '수', '목', '금', '토', '일'];
  static const _jaDays = ['月', '火', '水', '木', '金', '土', '日'];
  static const _enDays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

  /// The moment the week's credits come back, in the device's own time: "월요일 오전 12:00".
  static String reset(DateTime date, {DateTime? now}) {
    final within = date.difference(now ?? DateTime.now()) < const Duration(days: 6);
    final day = within
        ? weekday(date)
        : switch (L10n.language) {
            'ko' => '${monthDay(date)} (${weekday(date, short: true)})',
            'ja' => '${monthDay(date)}(${weekday(date, short: true)})',
            _ => '${weekday(date, short: true)}, ${monthDay(date)}',
          };
    return '$day ${time(date)}';
  }

  /// A list's "when": today the time, this week the weekday (yesterday by name), before that the date.
  static String when(DateTime date, {DateTime? now}) {
    final today = now ?? DateTime.now();
    final local = date.toLocal();
    final start = DateTime(today.year, today.month, today.day);
    final day = DateTime(local.year, local.month, local.day);
    final days = start.difference(day).inHours ~/ 24;
    if (days <= 0) return time(local);
    if (days == 1) return L10n.text('chat.threads.yesterday');
    if (days < 7) return weekday(local);
    return monthDay(local);
  }

  /// `12월 6일 오후 3:04`, for when a conversation started.
  static String started(DateTime date) => '${monthDay(date)} ${time(date)}';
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

/// The 캐릭터 tab (§8.1): the bots as a grid of cards. Tapping a card opens the bot's page, whatever its state: the page
/// says what can be done (talk, buy, update).
class ChatBotListView extends StatefulWidget {
  const ChatBotListView({super.key, required this.chat, required this.open, required this.showMe, this.top = 0, this.bottom = 0});
  final ChatStore chat;
  final ValueChanged<String> open;

  /// Goes to 내 정보, where the code is entered.
  final VoidCallback showMe;
  final double top;
  final double bottom;

  @override
  State<ChatBotListView> createState() => _ChatBotListViewState();
}

class _ChatBotListViewState extends State<ChatBotListView> {
  ChatStore get chat => widget.chat;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(chat.refreshBots()));
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: ChatColors.background.resolveFrom(context),
    child: ListenableBuilder(
      listenable: Listenable.merge([chat, LabStore.shared]),
      builder: (context, _) {
        final list = chat.list;
        if (list != null) return _grid(context, list);
        if (chat.listError case final error?) return ChatFailedList(error: error, retry: chat.refreshBots);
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
  );

  Widget _grid(BuildContext context, ChatBotList list) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return CustomScrollView(
      physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
      slivers: [
        SliverPadding(padding: EdgeInsets.only(top: widget.top)),
        CupertinoSliverRefreshControl(onRefresh: chat.refreshBots),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + widget.bottom),
          sliver: SliverToBoxAdapter(
            child: Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: ReadableWidth.media.value),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ..._banners(context, list),
                    // Two columns on a phone, more as the width grows (tablets).
                    LayoutBuilder(
                      builder: (context, constraints) {
                        const spacing = 14.0, minimum = 150.0, maximum = 220.0;
                        final columns = ((constraints.maxWidth + spacing) / (minimum + spacing)).floor().clamp(1, 20);
                        final width = ((constraints.maxWidth - spacing * (columns - 1)) / columns).clamp(0.0, maximum);
                        return Wrap(
                          spacing: spacing,
                          runSpacing: 18,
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
                    if (!chat.unlocked)
                      Padding(
                        padding: const EdgeInsets.only(top: 22),
                        child: Semantics(
                          button: true,
                          child: GestureDetector(
                            key: const Key('chat.enterCode'),
                            behavior: HitTestBehavior.opaque,
                            onTap: widget.showMe,
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(CupertinoIcons.lock_fill, size: 13, color: secondary),
                                const SizedBox(width: 6),
                                Flexible(
                                  child: Text(
                                    L10n.text('chat.code.hintShort'),
                                    style: TegnalType.style(13, weight: FontWeight.w500, color: secondary),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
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
    if (chat.offline)
      ChatBanner(
        key: const Key('chat.offline'),
        icon: CupertinoIcons.wifi_slash,
        text: L10n.text('chat.list.offline'),
        tint: TegnalColors.secondaryLabel.resolveFrom(context),
      ),
  ].expand((banner) => [banner, const SizedBox(height: 14)]).toList();

  Widget _card(ChatBot bot) {
    final availability = ChatBotAvailability.of(bot, build: AppNotices.shared.build, owns: LabStore.shared.owns);
    return ChatPressable(
      key: Key('chat.bot.${bot.id}'),
      onTap: () => widget.open(bot.id),
      child: ChatBotCard(bot: bot, availability: availability),
    );
  }
}

/// The list could not be loaded and none was saved.
class ChatFailedList extends StatelessWidget {
  const ChatFailedList({super.key, required this.error, required this.retry});
  final ChatError error;
  final Future<void> Function() retry;

  @override
  Widget build(BuildContext context) => Center(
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
          ChatButton(title: L10n.text('Try Again'), tint: TegnalColors.tint.resolveFrom(context), onPressed: retry),
        ],
      ),
    ),
  );
}

/// A card pressed: it sinks a little.
class ChatPressable extends StatefulWidget {
  const ChatPressable({super.key, required this.child, required this.onTap});
  final Widget child;
  final VoidCallback onTap;

  @override
  State<ChatPressable> createState() => _ChatPressableState();
}

class _ChatPressableState extends State<ChatPressable> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => _pressed = true),
      onTapCancel: () => setState(() => _pressed = false),
      onTapUp: (_) => setState(() => _pressed = false),
      onTap: () {
        HapticFeedback.selectionClick();
        widget.onTap();
      },
      child: AnimatedScale(scale: _pressed ? 0.97 : 1, duration: const Duration(milliseconds: 180), curve: Curves.easeOut, child: widget.child),
    ),
  );
}

/// A bot as a card (§9.3): its square picture (or a designed placeholder) on top, small badges in the picture's corners
/// (tester, gem lock, update), and the name and its line below, never over the picture.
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

  Widget _badge(IconData? icon, String text, Color fill) => Padding(
    padding: const EdgeInsets.all(8),
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2.5),
      decoration: ShapeDecoration(color: fill.withValues(alpha: 0.92), shape: const StadiumBorder()),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[Icon(icon, size: 11, color: const Color(0xFFFFFFFF)), const SizedBox(width: 3)],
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
    final color = ChatColors.of(bot);
    final label = TegnalColors.label.resolveFrom(context);
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    Widget cover = ChatBotCover(bot: bot);
    if (availability is ChatNeedsUpdate) cover = ColorFiltered(colorFilter: const ColorFilter.matrix(_desaturate), child: cover);
    final picture = AspectRatio(
      aspectRatio: 1,
      child: Container(
        foregroundDecoration: ShapeDecoration(
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(color: label.withValues(alpha: 0.08)),
          ),
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            ClipRSuperellipse(borderRadius: BorderRadius.circular(18), child: cover),
            if (!bot.safe) Positioned(left: 0, top: 0, child: _badge(null, L10n.text('chat.tester'), SystemColors.orange.resolveFrom(context))),
            Positioned(
              left: 0,
              bottom: 0,
              child: switch (availability) {
                ChatLocked() => _badge(CupertinoIcons.lock_fill, L10n.text('chat.card.locked'), color),
                ChatNeedsUpdate() => _badge(CupertinoIcons.arrow_down_square, L10n.text('chat.card.update'), SystemColors.orange.resolveFrom(context)),
                ChatAvailable() => const SizedBox.shrink(),
              },
            ),
          ],
        ),
      ),
    );
    final summary = bot.summary?.text ?? '';
    return Semantics(
      label: [bot.name.text, summary, if (!bot.safe) L10n.text('chat.tester')].where((text) => text.isNotEmpty).join(', '),
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          picture,
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  bot.name.text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TegnalType.style(15, weight: FontWeight.w600, color: label),
                ),
                const SizedBox(height: 2),
                // Two lines kept, so the cards in a row line up.
                SizedBox(
                  height: TegnalType.style(12).fontSize! * 1.25 * 2 * MediaQuery.textScalerOf(context).scale(1),
                  child: Text(
                    L10n.keepingWords(summary),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TegnalType.style(12, color: secondary).copyWith(height: 1.25),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
