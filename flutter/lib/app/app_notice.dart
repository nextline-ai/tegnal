import 'dart:convert';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:url_launcher/url_launcher.dart';

import '../core/addons/addon_market.dart';
import '../core/lab/lab_course.dart';
import '../core/lab/lab_shop.dart';
import '../core/support/l10n.dart';
import '../presentation/lab/lab_pages.dart';
import '../presentation/design/layout_metrics.dart';

/// A notice TEGNAL can publish to ask older copies of the app to update (`v1/app/notice.json`, signed with the add-on key).
/// It applies to the builds in the range given for this platform, between optional dates. Ported from `AppNotice.swift`;
/// format in `docs/features/live-shop.md` §3. Every field after `message` is optional, so it still reads in older apps.
class AppNotice {
  const AppNotice({
    required this.id,
    required this.level,
    required this.title,
    required this.message,
    this.details,
    this.updateLabel,
    this.laterLabel,
    this.remindDays,
    this.start,
    this.end,
    this.ios,
    this.android,
    this.windows,
    this.linux,
  });

  static const format = 'tegnal-app-notice';
  static const schemaVersion = 1;
  static const maximumBytes = 64 * 1024;
  static final url = AddonMarket.liveBase.resolve('app/notice.json');

  /// Where the app is sold, for a notice that names no address: Google Play, the Microsoft Store
  /// (its package family name) or Flathub.
  static String get storeURL => switch (defaultTargetPlatform) {
    TargetPlatform.windows => 'ms-windows-store://pdp/?PFN=25333DEAUM.TEGNAL_2acgkdh8ey3sy',
    TargetPlatform.linux => 'https://flathub.org/apps/work.nextline.tegnal',
    _ => 'https://play.google.com/store/apps/details?id=work.nextline.tegnal',
  };

  final String id;

  /// `required`: cannot be closed. `recommended`: can be put off. `info`: an announcement closed with OK.
  final AppNoticeLevel level;
  final LabText title;
  final LabText message;

  /// What is new, in Markdown. With it the notice opens as a card instead of an alert.
  final LabText? details;

  /// The button that opens the store (or the address), and the one that closes the notice.
  final LabText? updateLabel;
  final LabText? laterLabel;

  /// Days after "Later" before the same notice shows again. Null or 0: never again.
  final int? remindDays;

  /// First and last days the notice shows, `yyyy-MM-dd` on the device, both included.
  final String? start;
  final String? end;
  final AppNoticePlatform? ios;
  final AppNoticePlatform? android;

  /// Windows and Linux builds read only their own range: a notice for Android builds, whose numbers
  /// they share, is not for them.
  final AppNoticePlatform? windows;
  final AppNoticePlatform? linux;

  /// The range for the platform this app runs on.
  AppNoticePlatform? get here => switch (defaultTargetPlatform) {
    TargetPlatform.windows => windows,
    TargetPlatform.linux => linux,
    _ => android,
  };

  /// True when this build is in the notice's range and [date] (today) is within its days.
  bool appliesTo(int build, {DateTime? date}) {
    final range = here;
    if (range == null || build >= range.below || build < (range.atLeast ?? 0)) return false;
    final now = date ?? DateTime.now();
    final first = start == null ? null : day(start!);
    if (first != null && now.isBefore(first)) return false;
    final last = end == null ? null : day(end!);
    if (last != null && !now.isBefore(DateTime(last.year, last.month, last.day + 1))) return false;
    return true;
  }

  String get store {
    final url = here?.url;
    return url != null && url.startsWith('https://') ? url : storeURL;
  }

  /// An announcement opens its address only when it gives one; an update always has the store.
  bool get opensAddress => level != AppNoticeLevel.info || (here?.url?.startsWith('https://') ?? false);
  bool get hasDetails => details != null && !details!.isEmpty;

  String get actionTitle {
    final label = updateLabel;
    if (label != null && !label.isEmpty) return label.text;
    return L10n.text(level == AppNoticeLevel.info ? 'notice.open' : 'notice.update');
  }

  String get closeTitle {
    final label = laterLabel;
    if (label != null && !label.isEmpty) return label.text;
    if (level == AppNoticeLevel.info) return L10n.text(opensAddress ? 'Close' : 'OK');
    return L10n.text('notice.later');
  }

  /// The start of a `yyyy-MM-dd` day on this device.
  static DateTime? day(String text) {
    final parts = text.split('-').map(int.tryParse).toList();
    if (text.length != 10 || parts.length != 3 || parts.contains(null)) return null;
    return DateTime(parts[0]!, parts[1]!, parts[2]!);
  }

  AppNotice copyWith({
    String? id,
    AppNoticeLevel? level,
    AppNoticePlatform? android,
    bool noAndroid = false,
    LabText? details,
    int? remindDays,
    String? start,
    String? end,
    bool undated = false,
  }) => AppNotice(
    id: id ?? this.id,
    level: level ?? this.level,
    title: title,
    message: message,
    details: details ?? this.details,
    updateLabel: updateLabel,
    laterLabel: laterLabel,
    remindDays: remindDays ?? this.remindDays,
    start: undated ? null : start ?? this.start,
    end: undated ? null : end ?? this.end,
    ios: ios,
    android: noAndroid ? null : android ?? this.android,
    windows: windows,
    linux: linux,
  );

  static AppNotice decode(List<int> data) {
    try {
      final top = jsonDecode(utf8.decode(data));
      if (top is! Map || top['format'] != format || top['schemaVersion'] is! int) throw LabShopError.invalid;
      final schema = top['schemaVersion'] as int;
      final id = top['id'];
      final level = AppNoticeLevel.values.where((level) => level.name == top['level']).firstOrNull;
      if (schema < 1 || schema > schemaVersion || id is! String || id.isEmpty || id.length > 64 || level == null) throw LabShopError.invalid;
      String? date(String key) {
        final value = top[key];
        if (value == null) return null;
        if (value is! String || day(value) == null) throw LabShopError.invalid;
        return value;
      }

      final remind = top['remindDays'];
      if (remind != null && (remind is! int || remind < 0)) throw LabShopError.invalid;
      LabText? text(String key) => top[key] == null ? null : LabText.parse(top[key]);
      return AppNotice(
        id: id,
        level: level,
        title: LabText.parse(top['title']),
        message: LabText.parse(top['message']),
        details: text('details'),
        updateLabel: text('updateLabel'),
        laterLabel: text('laterLabel'),
        remindDays: remind as int?,
        start: date('start'),
        end: date('end'),
        ios: AppNoticePlatform.parse(top['ios']),
        android: AppNoticePlatform.parse(top['android']),
        windows: AppNoticePlatform.parse(top['windows']),
        linux: AppNoticePlatform.parse(top['linux']),
      );
    } on LabShopError {
      rethrow;
    } on Object {
      throw LabShopError.invalid;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is AppNotice &&
      other.id == id &&
      other.level == level &&
      other.here?.below == here?.below &&
      other.here?.atLeast == here?.atLeast &&
      other.remindDays == remindDays &&
      other.start == start &&
      other.end == end;
  @override
  int get hashCode => Object.hash(id, level, here?.below, here?.atLeast, remindDays, start, end);
}

enum AppNoticeLevel { required, recommended, info }

class AppNoticePlatform {
  const AppNoticePlatform({required this.below, this.atLeast, this.url});

  /// Builds below this number see the notice.
  final int below;

  /// Builds at or above this number see it, so one notice can name a range. Null: every older build.
  final int? atLeast;
  final String? url;

  static AppNoticePlatform? parse(Object? json) {
    if (json is! Map || json['below'] is! int) return null;
    return AppNoticePlatform(
      below: json['below'] as int,
      atLeast: json['atLeast'] is int ? json['atLeast'] as int : null,
      url: json['url'] is String ? json['url'] as String : null,
    );
  }
}

/// Reads TEGNAL's update notice when the app opens or comes back, at most once an hour, and holds the one to show.
class AppNotices extends ChangeNotifier {
  AppNotices({this.build = 0, Future<List<int>> Function()? fetch, this.putOffStore, DateTime Function()? now})
    : _fetch = fetch ?? (() => AddonMarket.live.fetch(AppNotice.url, AppNotice.maximumBytes * 2)),
      _now = now ?? DateTime.now;

  static final AppNotices shared = AppNotices();

  /// Fixture runs never reach the network; `TEGNAL_APP_NOTICE=required|recommended` shows a sample notice.
  static const _fixture = String.fromEnvironment('TEGNAL_FIXTURE');
  static const _sample = String.fromEnvironment('TEGNAL_APP_NOTICE');

  /// `TEGNAL_APP_NOTICE_DETAILS=true` adds what is new to the sample, so it opens as a card.
  static const _sampleDetails = bool.fromEnvironment('TEGNAL_APP_NOTICE_DETAILS');

  /// The installed build number (Android's `versionCode`), set when the app starts.
  int build;
  final Future<List<int>> Function() _fetch;

  /// Remembers which notice was put off, and when (`id|seconds`). Set when the app starts; kept in memory without it.
  ({String? Function() read, void Function(String) write})? putOffStore;
  String? _putOff;
  final DateTime Function() _now;

  /// The notice to show now, if any.
  AppNotice? current;

  /// The last notice read, shown or not. The shop's "update the app" button uses its store address.
  AppNotice? latest;
  DateTime? _checked;

  String get storeURL => latest?.store ?? AppNotice.storeURL;

  Future<void> check({bool force = false}) async {
    final level = AppNoticeLevel.values.where((level) => level.name == _sample).firstOrNull;
    if (level != null) {
      return show(
        AppNotice(
          id: 'test',
          level: level,
          title: const LabText({'ko': '업데이트가 필요합니다', 'en': 'Update Required'}),
          message: const LabText({'ko': '테스트 알림입니다.', 'en': 'This is a test notice.'}),
          details: _sampleDetails ? const LabText({'ko': '## 새로운 점\n- 읽기 목록에서 바로 저장\n- 태그 접기', 'en': "## What's New\n- Save from Up Next\n- Folded tags"}) : null,
          android: const AppNoticePlatform(below: 1 << 31),
          windows: const AppNoticePlatform(below: 1 << 31),
          linux: const AppNoticePlatform(below: 1 << 31),
        ),
      );
    }
    if (_fixture.isNotEmpty) return;
    final checked = _checked;
    if (!force && checked != null && DateTime.now().difference(checked) < const Duration(hours: 1)) return;
    _checked = DateTime.now();
    try {
      final payload = LabSigned.payload(await _fetch(), AddonMarket.live.publicKey, AppNotice.maximumBytes);
      show(AppNotice.decode(payload));
    } on Object {
      // No notice, or one that is not TEGNAL's: nothing to show.
    }
  }

  /// Takes a notice read and decides whether it is shown.
  void show(AppNotice notice) {
    latest = notice;
    current = notice.appliesTo(build, date: _now()) && !_waiting(notice) ? notice : null;
    notifyListeners();
  }

  /// Put off, and its reminder (if any) is not due yet.
  bool _waiting(AppNotice notice) {
    if (notice.level == AppNoticeLevel.required) return false;
    final stored = (putOffStore?.read() ?? _putOff)?.split('|');
    if (stored == null || stored.first != notice.id) return false;
    final days = notice.remindDays ?? 0;
    if (days <= 0) return true;
    final seconds = stored.length > 1 ? int.tryParse(stored[1]) ?? 0 : 0;
    return _now().difference(DateTime.fromMillisecondsSinceEpoch(seconds * 1000)) < Duration(days: days);
  }

  /// "Later" (or OK) on a notice that can be closed: it is not shown again, or not until its reminder is due.
  void putOff() {
    final current = this.current;
    if (current == null || current.level == AppNoticeLevel.required) return;
    final value = '${current.id}|${_now().millisecondsSinceEpoch ~/ 1000}';
    _putOff = value;
    putOffStore?.write(value);
    this.current = null;
    notifyListeners();
  }
}

/// Opens the app's page in the store: the address TEGNAL's last notice gave, else this platform's store.
void openAppStore() => launchUrl(Uri.parse(AppNotices.shared.storeURL), mode: LaunchMode.externalApplication);

/// Shows TEGNAL's update notice over the whole app: a recommended one as an alert, a required one as a screen that stays.
class AppNoticeGate extends StatefulWidget {
  // ignore: prefer_initializing_formals
  const AppNoticeGate({super.key, required this.child, AppNotices? notices}) : _notices = notices;
  final Widget child;
  final AppNotices? _notices;

  @override
  State<AppNoticeGate> createState() => _AppNoticeGateState();
}

class _AppNoticeGateState extends State<AppNoticeGate> with WidgetsBindingObserver {
  AppNotices get notices => widget._notices ?? AppNotices.shared;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    notices.addListener(_changed);
    notices.check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    notices.removeListener(_changed);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) notices.check();
  }

  void _changed() => setState(() {});

  void _update() => launchUrl(Uri.parse(notices.storeURL), mode: LaunchMode.externalApplication);

  @override
  Widget build(BuildContext context) {
    final notice = notices.current;
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        if (notice != null && notice.level == AppNoticeLevel.required)
          PopScope(canPop: false, child: AppNoticeScreen(notice: notice, update: _update))
        // What is new reads better as a card than in an alert.
        else if (notice != null && notice.hasDetails)
          AppNoticeCard(
            notice: notice,
            open: () {
              _update();
              notices.putOff();
            },
            close: notices.putOff,
          )
        else if (notice != null)
          ColoredBox(
            color: const Color(0x66000000),
            child: Center(
              child: CupertinoAlertDialog(
                key: const Key('notice.alert'),
                title: Text(notice.title.text),
                content: Text(notice.message.text),
                actions: [
                  CupertinoDialogAction(onPressed: notices.putOff, child: Text(notice.closeTitle)),
                  if (notice.opensAddress)
                    CupertinoDialogAction(
                      isDefaultAction: true,
                      onPressed: () {
                        _update();
                        notices.putOff();
                      },
                      child: Text(notice.actionTitle),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// The screen a required update leaves: what happened, and the one way on.
class AppNoticeScreen extends StatelessWidget {
  const AppNoticeScreen({super.key, required this.notice, required this.update});
  final AppNotice notice;
  final VoidCallback update;

  @override
  Widget build(BuildContext context) {
    final tint = CupertinoTheme.of(context).primaryColor;
    return ColoredBox(
      color: CupertinoColors.systemBackground.resolveFrom(context),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(28, 0, 28, 24),
          child: Column(
            children: [
              const Spacer(),
              Icon(CupertinoIcons.arrow_down_circle_fill, size: 64, color: tint),
              const SizedBox(height: 18),
              Text(
                notice.title.text,
                key: const Key('notice.title'),
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700).copyWith(color: CupertinoColors.label.resolveFrom(context)),
              ),
              const SizedBox(height: 12),
              Text(
                notice.message.text,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 17, color: CupertinoColors.secondaryLabel.resolveFrom(context)),
              ),
              if (notice.hasDetails) ...[
                const SizedBox(height: 18),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 260),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(16),
                    decoration: ShapeDecoration(
                      color: CupertinoColors.secondarySystemBackground.resolveFrom(context),
                      shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(20)),
                    ),
                    child: SingleChildScrollView(child: LabMarkdown(text: notice.details!.text)),
                  ),
                ),
              ],
              const Spacer(),
              SizedBox(
                width: double.infinity,
                child: CupertinoButton.filled(
                  key: const Key('notice.update'),
                  borderRadius: BorderRadius.circular(28),
                  onPressed: update,
                  child: Text(notice.actionTitle, style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A notice that tells what is new: its title and message, the Markdown details, and its buttons at the bottom.
class AppNoticeCard extends StatelessWidget {
  const AppNoticeCard({super.key, required this.notice, required this.open, required this.close});
  final AppNotice notice;
  final VoidCallback open;
  final VoidCallback close;

  @override
  Widget build(BuildContext context) {
    final tint = CupertinoTheme.of(context).primaryColor;
    final media = MediaQuery.of(context);
    return ColoredBox(
      color: const Color(0x66000000),
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Container(
          key: const Key('notice.card'),
          constraints: BoxConstraints(maxWidth: ReadableWidth.form.value, maxHeight: media.size.height * 0.85),
          decoration: ShapeDecoration(
            color: CupertinoColors.systemGroupedBackground.resolveFrom(context),
            shape: const RoundedSuperellipseBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(34))),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(24, 32, 24, 12),
                  child: Column(
                    children: [
                      Icon(notice.level == AppNoticeLevel.info ? CupertinoIcons.speaker_2_fill : CupertinoIcons.arrow_down_circle_fill, size: 44, color: tint),
                      const SizedBox(height: 14),
                      Text(
                        notice.title.text,
                        key: const Key('notice.title'),
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: CupertinoColors.label.resolveFrom(context)),
                      ),
                      if (!notice.message.isEmpty) ...[
                        const SizedBox(height: 10),
                        Text(
                          notice.message.text,
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 17, color: CupertinoColors.secondaryLabel.resolveFrom(context)),
                        ),
                      ],
                      const SizedBox(height: 14),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(16),
                        decoration: ShapeDecoration(
                          color: CupertinoColors.secondarySystemGroupedBackground.resolveFrom(context),
                          shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(20)),
                        ),
                        child: LabMarkdown(text: notice.details!.text),
                      ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(24, 8, 24, 20 + media.padding.bottom),
                child: Column(
                  children: [
                    if (notice.opensAddress)
                      SizedBox(
                        width: double.infinity,
                        child: CupertinoButton.filled(
                          key: const Key('notice.update'),
                          borderRadius: BorderRadius.circular(28),
                          onPressed: open,
                          child: Text(notice.actionTitle, style: const TextStyle(fontWeight: FontWeight.w600)),
                        ),
                      ),
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: CupertinoButton.tinted(
                        key: const Key('notice.later'),
                        borderRadius: BorderRadius.circular(28),
                        onPressed: close,
                        child: Text(notice.closeTitle),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
