import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'lab_app_icon.dart';
import 'lab_store.dart';

/// Since when this person has used TEGNAL, for the member badge (user, 2026-11-29). Ported from `MemberSince.swift`. No account
/// and no server: the date is the earliest of what the device can show, and it is kept so that it only ever moves earlier.
///
/// Evidence on Android, strongest first:
/// - `saved`: a date worked out earlier, kept in the app's preferences (Android Auto Backup restores them after a reinstall on
///   the same Google account, when the person's backup is on) and in the lab's records (`state:memberSince`, in Drive sync and
///   in backups, merged to the earlier of two devices).
/// - `install`: `PackageInfo.firstInstallTime`, this install's first install (an update keeps it; a reinstall resets it).
/// - `learning`: the oldest learning-mode records (cards, 망작, purchases, the diagnosis), which sync from other devices.
/// - `backups`: the oldest automatic backup in the vault (this device or Google Drive), made by this app.
/// There is no store receipt to read on Android (Play has no signed first-download date for a free app). Library dates are not
/// used: imports from other apps and websites bring older dates that say nothing about TEGNAL. Anything before [floor] or
/// after now is ignored for the same reason.
enum MemberSource { appStore, saved, install, learning, backups, firstLaunch }

class MemberEvidence {
  const MemberEvidence(this.date, this.source, {this.version});

  /// Seconds since 1970.
  final double date;
  final MemberSource source;

  /// The version of the first download, where a store says it (iOS only).
  final String? version;

  @override
  bool operator ==(Object other) => other is MemberEvidence && other.date == date && other.source == source && other.version == version;
  @override
  int get hashCode => Object.hash(date, source, version);
}

/// How a member is named, by when they started.
enum MemberTier {
  /// Before the App Store release: TestFlight and the first builds.
  founder,

  /// In the first year on the stores.
  early,
  member;

  static MemberTier of(double since) => since < MemberSince.storeLaunch
      ? founder
      : since < MemberSince.firstYearEnd
      ? early
      : member;
}

abstract final class MemberSince {
  /// A day at midnight in Seoul, in seconds since 1970.
  static double day(int year, int month, int day) => DateTime.utc(year, month, day).subtract(const Duration(hours: 9)).millisecondsSinceEpoch / 1000;

  /// Before TEGNAL's first builds: no date earlier than this is believed.
  static final floor = day(2026, 10, 1);

  /// The App Store release (1.4, build 38). Earlier users came in through TestFlight or a direct install.
  static final storeLaunch = day(2026, 11, 9);

  /// The end of the first year on the stores.
  static final firstYearEnd = day(2027, 11, 9);

  /// The earliest believable evidence; with none, [now] as this first launch.
  static MemberEvidence resolve(List<MemberEvidence> evidence, double now) {
    final believable = evidence.where((item) => item.date >= floor && item.date <= now + 86400).toList()
      // Earliest wins; on a tie the stronger source (earlier in [MemberSource]) names it.
      ..sort((a, b) => a.date != b.date ? a.date.compareTo(b.date) : a.source.index.compareTo(b.source.index));
    return believable.firstOrNull ?? MemberEvidence(now, MemberSource.firstLaunch);
  }

  static DateTime _local(double seconds) => DateTime.fromMillisecondsSinceEpoch((seconds * 1000).round());

  /// Whole years since the start, 0 in the first year.
  static int years(double since, double now) {
    final start = _local(since), end = _local(now);
    var years = end.year - start.year;
    if (end.month < start.month || (end.month == start.month && end.day < start.day)) years -= 1;
    return years < 0 ? 0 : years;
  }

  /// Days since the start, counting the first day as day 1.
  static int days(double since, double now) {
    final start = _local(since), end = _local(now);
    final first = DateTime.utc(start.year, start.month, start.day), last = DateTime.utc(end.year, end.month, end.day);
    final days = last.difference(first).inDays + 1;
    return days < 1 ? 1 : days;
  }
}

/// The badge's state: the date found, how it was found, and the tier it gives.
class MemberBadge extends ChangeNotifier {
  static final MemberBadge shared = MemberBadge();
  static const _key = 'member.since';

  MemberEvidence? since;
  MemberTier? get tier => since == null ? null : MemberTier.of(since!.date);
  bool _refreshing = false;
  DateTime? _lastRun;

  /// `TEGNAL_MEMBER_SINCE=yyyy-MM-dd` stands in for a saved date, for screenshots and tests.
  static const _test = String.fromEnvironment('TEGNAL_MEMBER_SINCE');

  /// Gathers the evidence, keeps the earliest date in the preferences and the lab's records, and shows it.
  Future<void> refresh({Iterable<DateTime> backups = const [], LabStore? store}) async {
    final last = _lastRun;
    if (_refreshing || (last != null && DateTime.now().difference(last) < const Duration(minutes: 1))) return;
    _lastRun = DateTime.now();
    _refreshing = true;
    try {
      final lab = store ?? LabStore.shared;
      final evidence = <MemberEvidence>[];
      if (_test.isNotEmpty) {
        final date = DateTime.tryParse(_test);
        if (date != null) evidence.add(MemberEvidence(date.millisecondsSinceEpoch / 1000, MemberSource.saved));
      }
      SharedPreferences? preferences;
      try {
        preferences = await SharedPreferences.getInstance();
      } on Object {
        preferences = null;
      }
      final kept = preferences?.getDouble(_key);
      if (kept != null) evidence.add(MemberEvidence(kept, MemberSource.saved));
      if (lab.progress.memberSince case final saved?) evidence.add(MemberEvidence(saved, MemberSource.saved));
      if (await AppIcons.shared.installTime() case final installed?) evidence.add(MemberEvidence(installed, MemberSource.install));
      final progress = lab.progress;
      final learned = [
        ...progress.cards.values,
        ...progress.fails.values,
        ...progress.purchases.values.map((purchase) => purchase.date),
        ?progress.diagnosed,
      ].where((date) => date > 0).toList();
      if (learned.isNotEmpty) evidence.add(MemberEvidence(learned.reduce((a, b) => a < b ? a : b), MemberSource.learning));
      if (backups.isNotEmpty) {
        final oldest = backups.reduce((a, b) => a.isBefore(b) ? a : b);
        evidence.add(MemberEvidence(oldest.millisecondsSinceEpoch / 1000, MemberSource.backups));
      }
      final found = MemberSince.resolve(evidence, DateTime.now().millisecondsSinceEpoch / 1000);
      lab.noteMemberSince(found.date);
      if (kept == null || kept > found.date) await preferences?.setDouble(_key, found.date.floorToDouble());
      if (since != found) {
        since = found;
        notifyListeners();
      }
    } finally {
      _refreshing = false;
    }
  }
}
