import 'dart:convert';

import 'backup_container.dart';

/// How the person chose to keep a backup.
enum BackupKeepChoice {
  /// The rules decide: kept longer when it is one of the backups worth keeping longer, otherwise ordinary.
  automatic,

  /// Kept longer whatever the rules say: inside the size limit, removed only after every ordinary backup.
  long,

  /// Never removed by TEGNAL and not counted toward the size limit. Only the person deletes it.
  always,
}

/// How a backup is kept now, from the choice and the rules.
enum BackupKeep { ordinary, long, always }

/// One keep choice and when it was made.
class BackupKeepMark {
  const BackupKeepMark({required this.keep, required this.at});
  final BackupKeepChoice keep;
  final DateTime at;

  @override
  bool operator ==(Object other) => other is BackupKeepMark && other.keep == keep && other.at == at;
  @override
  int get hashCode => Object.hash(keep, at);
}

/// The keep choices one device made, by backup file name. Every device writes only its own list, so lists
/// never conflict; for each backup the newest choice of any device wins. Same JSON as iOS.
class BackupKeepList {
  const BackupKeepList({required this.device, required this.updatedAt, required this.marks});
  final String device;
  final DateTime updatedAt;
  final Map<String, BackupKeepMark> marks;

  static const prefix = 'keep-';
  static const fileExtension = 'json';
  static String fileName(String device) => '$prefix$device.$fileExtension';

  /// The device of a list file name; null for any other file.
  static String? deviceOf(String fileName) {
    if (!fileName.startsWith(prefix) || !fileName.endsWith('.$fileExtension')) return null;
    final device = fileName.substring(prefix.length, fileName.length - fileExtension.length - 1);
    return device.isEmpty ? null : device;
  }

  static double _seconds(DateTime date) => date.microsecondsSinceEpoch / 1e6;
  static DateTime _date(Object? value) => DateTime.fromMicrosecondsSinceEpoch(((value as num) * 1e6).round(), isUtc: true);

  String encode() {
    final names = marks.keys.toList()..sort();
    return jsonEncode({
      'device': device,
      'marks': {for (final name in names) name: {'at': _seconds(marks[name]!.at), 'keep': marks[name]!.keep.name}},
      'updatedAt': _seconds(updatedAt),
    });
  }

  static BackupKeepList? decode(String text) {
    try {
      final json = jsonDecode(text) as Map<String, Object?>;
      final marks = <String, BackupKeepMark>{};
      for (final MapEntry(:key, :value) in (json['marks'] as Map<String, Object?>).entries) {
        final mark = value as Map<String, Object?>;
        final keep = BackupKeepChoice.values.where((choice) => choice.name == mark['keep']).firstOrNull;
        if (keep == null) continue;
        marks[key] = BackupKeepMark(keep: keep, at: _date(mark['at']));
      }
      return BackupKeepList(device: json['device'] as String, updatedAt: _date(json['updatedAt']), marks: marks);
    } on Object {
      return null;
    }
  }

  /// The newest choice for each backup across all lists. `automatic` is left out.
  static Map<String, BackupKeepChoice> merged(Iterable<BackupKeepList> lists) {
    final newest = <String, BackupKeepMark>{};
    for (final list in lists) {
      for (final MapEntry(key: name, value: mark) in list.marks.entries) {
        final known = newest[name];
        if (known == null || mark.at.isAfter(known.at)) newest[name] = mark;
      }
    }
    return {
      for (final MapEntry(key: name, value: mark) in newest.entries)
        if (mark.keep != BackupKeepChoice.automatic) name: mark.keep,
    };
  }
}

/// Which backups go. Works from names, sizes and keep choices only.
///
/// Three ways a backup is kept:
/// - **Always**: chosen by the person. Never removed and not counted toward the limit.
/// - **Longer**: the backups worth keeping longer (see [BackupRetention.longKept]) and those the person
///   chose. They count toward the limit and are not thinned; over the limit they go only after every
///   ordinary backup, oldest first, and the newest backup of each device never goes.
/// - **Ordinary**: everything else. Automatic backups made every few days are thinned as they age, so the
///   kept ones grow further apart rather than the oldest simply disappearing. Over the limit, the one
///   whose removal leaves the smallest gap for its age goes first, again widening the spacing.
abstract final class BackupRetention {
  static const limit = 100 * 1024 * 1024;
  static const _day = Duration(days: 1);

  /// How often an automatic backup is made while the app is used.
  static const periodicInterval = Duration(days: 3);

  /// How far apart kept automatic backups are, by age: every one for the first two weeks, then
  /// one in each two weeks until twelve weeks, one in each eight weeks until a year, and one in
  /// each 24 weeks after that. A null limit is the last tier.
  static const tiers = <(Duration?, Duration)>[
    (Duration(days: 14), Duration.zero),
    (Duration(days: 84), Duration(days: 14)),
    (Duration(days: 364), Duration(days: 56)),
    (null, Duration(days: 168)),
  ];

  /// How long the newest backup made before a restore is kept longer: the time in which a restore that
  /// went wrong is noticed.
  static const safetyKeptLonger = Duration(days: 30);

  static Set<String> always(Map<String, BackupKeepChoice> choices) => {
    for (final MapEntry(:key, :value) in choices.entries)
      if (value == BackupKeepChoice.always) key,
  };

  /// The newest backup of each device: the latest state, whatever made it.
  static Set<String> latest(List<BackupRetentionItem> items) => {
    for (final ofDevice in _byDevice(_unique(items)).values) (([...ofDevice]..sort(_compare)).last).name,
  };

  /// Kept longer, per device: the newest backup of any kind (the latest state), the newest made before an
  /// update (the way back from it), the newest made by hand (the person asked for it), the newest made
  /// before a restore while it is under a month old (the way back from that restore), and every backup
  /// the person chose to keep longer. Always-kept backups are not in it.
  static Set<String> longKept(List<BackupRetentionItem> items, {Map<String, BackupKeepChoice> choices = const {}, DateTime? now}) {
    final at = now ?? DateTime.now();
    final kept = latest(items);
    for (final ofDevice in _byDevice(_unique(items)).values) {
      final newest = [...ofDevice]..sort((a, b) => _compare(b, a));
      final update = newest.where((item) => item.kind == BackupKind.patch || item.kind == BackupKind.minor).firstOrNull;
      if (update != null) kept.add(update.name);
      final manual = newest.where((item) => item.kind == BackupKind.manual).firstOrNull;
      if (manual != null) kept.add(manual.name);
      final safety = newest.where((item) => item.kind == BackupKind.safety).firstOrNull;
      if (safety != null && at.difference(safety.date) < safetyKeptLonger) kept.add(safety.name);
    }
    kept.addAll([
      for (final MapEntry(:key, :value) in choices.entries)
        if (value == BackupKeepChoice.long) key,
    ]);
    return kept.difference(always(choices));
  }

  /// How each backup is kept now.
  static Map<String, BackupKeep> keep(List<BackupRetentionItem> items, {Map<String, BackupKeepChoice> choices = const {}, DateTime? now}) {
    final long = longKept(items, choices: choices, now: now);
    final pinned = always(choices);
    return {
      for (final item in _unique(items))
        item.name: pinned.contains(item.name)
            ? BackupKeep.always
            : long.contains(item.name)
            ? BackupKeep.long
            : BackupKeep.ordinary,
    };
  }

  /// Automatic backups the spacing no longer needs. Within each window of an age tier only the
  /// oldest stays, so a window keeps the same backup as newer ones age into it. Windows are fixed
  /// in time, not counted from today, so what is kept does not shift from day to day. Backups kept
  /// longer or always are never thinned.
  static List<String> thinned(
    List<BackupRetentionItem> items, {
    required DateTime now,
    Set<String> keeping = const {},
    Map<String, BackupKeepChoice> choices = const {},
  }) {
    final kept = {...longKept(items, choices: choices, now: now), ...always(choices), ...keeping};
    final deleted = <String>[];
    final periodic = _unique(items).where((item) => item.kind == BackupKind.periodic).toList();
    for (final ofDevice in _byDevice(periodic).values) {
      final windows = <String>{};
      for (final item in [...ofDevice]..sort(_compare)) {
        final age = now.difference(item.date);
        final tier = tiers.indexWhere((tier) => tier.$1 == null || age < tier.$1!);
        if (tier < 0 || tiers[tier].$2 == Duration.zero) continue;
        final window = '$tier:${(item.date.millisecondsSinceEpoch / tiers[tier].$2.inMilliseconds).floor()}';
        if (!windows.add(window) && !kept.contains(item.name)) deleted.add(item.name);
      }
    }
    return deleted;
  }

  /// The backups to delete until the rest fit. Always-kept backups are not counted and never go; [keeping]
  /// (the backup just made) never goes. Ordinary backups go first, each step removing the one whose removal
  /// leaves the smallest gap for its age, so older backups grow further apart; the oldest and newest of all
  /// go only when nothing else can. Then backups kept longer go, oldest first, but never the newest backup
  /// of a device.
  static List<String> expired(
    List<BackupRetentionItem> items, {
    int limit = limit,
    Set<String> keeping = const {},
    DateTime? now,
    Map<String, BackupKeepChoice> choices = const {},
  }) {
    final at = now ?? DateTime.now();
    final pinned = always(choices);
    final all = _unique(items);
    final timeline = all.where((item) => !pinned.contains(item.name)).toList()..sort(_compare);
    var total = timeline.fold<int>(0, (sum, item) => sum + item.size);
    if (total <= limit) return [];
    final long = longKept(all, choices: choices, now: at);
    final deleted = <String>[];
    while (total > limit) {
      int? best;
      var bestScore = double.infinity;
      for (var index = 0; index < timeline.length; index++) {
        final item = timeline[index];
        if (long.contains(item.name) || keeping.contains(item.name)) continue;
        var score = double.infinity;
        if (index > 0 && index < timeline.length - 1) {
          final gap = timeline[index + 1].date.difference(timeline[index - 1].date).inSeconds;
          final age = at.difference(item.date);
          score = gap / (age > _day ? age : _day).inSeconds;
        }
        // Ties go to the older backup.
        if (best == null || score < bestScore) {
          best = index;
          bestScore = score;
        }
      }
      if (best == null) break;
      final item = timeline.removeAt(best);
      deleted.add(item.name);
      total -= item.size;
    }
    final newest = latest(all);
    while (total > limit) {
      final index = timeline.indexWhere((item) => !newest.contains(item.name) && !keeping.contains(item.name));
      if (index < 0) break;
      final item = timeline.removeAt(index);
      deleted.add(item.name);
      total -= item.size;
    }
    return deleted;
  }

  static int _compare(BackupRetentionItem a, BackupRetentionItem b) {
    final byDate = a.date.compareTo(b.date);
    return byDate != 0 ? byDate : a.name.compareTo(b.name);
  }

  static Map<String, List<BackupRetentionItem>> _byDevice(List<BackupRetentionItem> items) {
    final byDevice = <String, List<BackupRetentionItem>>{};
    for (final item in items) {
      byDevice.putIfAbsent(item.device, () => []).add(item);
    }
    return byDevice;
  }

  /// A backup kept in two places counts once.
  static List<BackupRetentionItem> _unique(List<BackupRetentionItem> items) {
    final seen = <String>{};
    return [
      for (final item in items)
        if (seen.add(item.name)) item,
    ];
  }
}

class BackupRetentionItem {
  const BackupRetentionItem({required this.name, required this.size, required this.device, required this.kind, required this.date});
  final String name;
  final int size;
  final String device;
  final BackupKind kind;
  final DateTime date;
}
