import 'dart:math' as math;

/// `UsageArea`: the parts of TEGNAL the Usage page counts apart. Time on the home scene counts only
/// toward the app's total.
enum UsageArea { comics, image, video, learning }

/// `UsageKind`: what is counted. A key is `<area>.<kind>`, or the kind alone for the whole app.
enum UsageKind {
  /// Seconds on screen: the app's whole time, or one area's.
  time('time'),

  /// Comics: works read (a few seconds or more). Image mode: pictures opened. Video mode: videos played.
  opened('opened'),

  /// Comics pages looked at, counted once each per reading.
  pages('pages'),

  /// Works read to their last page.
  finished('finished'),

  /// Seconds in the viewer (comics, pictures) or of playback (video).
  viewing('viewing'),
  searches('searches'),
  saves('saves'),
  downloads('downloads'),

  /// Pages translated by AI translation, and pages read with the standard translation.
  aiPages('translated.ai'),
  standardPages('translated.standard'),

  /// Gems earned in learning mode.
  gems('gems'),

  /// Messages sent to the AI chatbots.
  messages('messages');

  const UsageKind(this.raw);
  final String raw;

  String key([UsageArea? area]) => area == null ? raw : '${area.name}.$raw';
}

/// `UsageDay`: a calendar day, as days since 1970-01-01 of the proleptic Gregorian calendar. The
/// day is read in the device's time zone when it is counted, and kept as plain numbers afterwards.
class UsageDay implements Comparable<UsageDay> {
  const UsageDay(this.number);

  /// The local calendar day of a moment.
  factory UsageDay.of(DateTime moment) {
    final local = moment.toLocal();
    return UsageDay(numberOf(local.year, local.month, local.day));
  }

  /// `yyyy-MM-dd`.
  static UsageDay? parse(String? key) {
    if (key == null) return null;
    final parts = key.split('-').map(int.tryParse).toList();
    if (parts.length != 3 || parts.any((part) => part == null)) return null;
    final month = parts[1]!, day = parts[2]!;
    if (month < 1 || month > 12 || day < 1 || day > 31) return null;
    return UsageDay(numberOf(parts[0]!, month, day));
  }

  final int number;

  String get key {
    final (year, month, day) = civil;
    return '${year.toString().padLeft(4, '0')}-${month.toString().padLeft(2, '0')}-${day.toString().padLeft(2, '0')}';
  }

  /// The Monday that starts this day's week (weeks start on Monday, as the Recap's do).
  UsageDay get weekStart => UsageDay(number - weekday(number));

  /// 0 for Monday … 6 for Sunday. 1970-01-01 was a Thursday.
  static int weekday(int number) => ((number + 3) % 7 + 7) % 7;

  UsageDay adding(int days) => UsageDay(number + days);

  /// The day's first moment, in local time.
  DateTime get start {
    final (year, month, day) = civil;
    return DateTime(year, month, day);
  }

  @override
  int compareTo(UsageDay other) => number.compareTo(other.number);
  bool operator <(UsageDay other) => number < other.number;
  bool operator >(UsageDay other) => number > other.number;

  @override
  bool operator ==(Object other) => other is UsageDay && other.number == number;

  @override
  int get hashCode => number.hashCode;

  @override
  String toString() => key;

  // Howard Hinnant's days-from-civil and civil-from-days, the same arithmetic as on iOS.
  static int numberOf(int year, int month, int day) {
    final y = month <= 2 ? year - 1 : year;
    final era = (y >= 0 ? y : y - 399) ~/ 400;
    final yoe = y - era * 400;
    final doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) ~/ 5 + day - 1;
    final doe = yoe * 365 + yoe ~/ 4 - yoe ~/ 100 + doy;
    return era * 146097 + doe - 719468;
  }

  (int, int, int) get civil {
    final z = number + 719468;
    final era = (z >= 0 ? z : z - 146096) ~/ 146097;
    final doe = z - era * 146097;
    final yoe = (doe - doe ~/ 1460 + doe ~/ 36524 - doe ~/ 146096) ~/ 365;
    final doy = doe - (365 * yoe + yoe ~/ 4 - yoe ~/ 100);
    final mp = (5 * doy + 2) ~/ 153;
    final day = doy - (153 * mp + 2) ~/ 5 + 1;
    final month = mp < 10 ? mp + 3 : mp - 9;
    return (yoe + era * 400 + (month <= 2 ? 1 : 0), month, day);
  }
}

class UsageWeek {
  const UsageWeek(this.start, this.value);
  final UsageDay start;
  final double value;
}

/// `UsageLedger`: the cumulative record behind the Usage page: all-time totals, per-day totals for the
/// last `keptDays`, and the days the app was used. Only sums are kept, never which work or page; it
/// stays on this device (and in its backups). The JSON is the same as iOS's.
class UsageLedger {
  UsageLedger();

  static const keptDays = 400;

  String? since;
  final Map<String, double> total = {};
  final Map<String, Map<String, double>> days = {};
  int activeDays = 0;
  int streak = 0;
  int longestStreak = 0;
  String? lastDay;

  bool get isEmpty => since == null;

  double value(String key) => total[key] ?? 0;
  double valueOf(UsageKind kind, [UsageArea? area]) => value(kind.key(area));
  double valueOn(String key, UsageDay day) => days[day.key]?[key] ?? 0;

  /// Adds to a total, on a day. Anything above zero also marks the day as used.
  void add(String key, double amount, UsageDay day) {
    if (!(amount > 0) || !amount.isFinite) return;
    total[key] = (total[key] ?? 0) + amount;
    final entry = days.putIfAbsent(day.key, () => {});
    entry[key] = (entry[key] ?? 0) + amount;
    touch(day);
  }

  void addKind(UsageKind kind, UsageArea? area, double amount, UsageDay day) => add(kind.key(area), amount, day);

  /// Time on screen from `start` to `end`, split at each local midnight so every day gets its own
  /// share; an area's time also counts toward the app's.
  void addTime(UsageArea? area, DateTime start, DateTime end) {
    var moment = start;
    while (moment.isBefore(end)) {
      final day = UsageDay.of(moment);
      final midnight = day.adding(1).start;
      final next = midnight.isBefore(end) ? midnight : end;
      if (!next.isAfter(moment)) break;
      final seconds = next.difference(moment).inMicroseconds / 1e6;
      add(UsageKind.time.key(), seconds, day);
      if (area != null) add(UsageKind.time.key(area), seconds, day);
      moment = next;
    }
  }

  /// Marks a day as used: the day count, the run of days and its longest.
  void touch(UsageDay day) {
    final first = UsageDay.parse(since);
    if (first == null || day < first) since = day.key;
    final last = UsageDay.parse(lastDay);
    if (last == null) {
      lastDay = day.key;
      activeDays = 1;
      streak = 1;
      longestStreak = math.max(longestStreak, 1);
      return;
    }
    // The same day, or a clock set back: the days already counted stand.
    if (!(day > last)) return;
    streak = day.number == last.number + 1 ? streak + 1 : 1;
    activeDays += 1;
    longestStreak = math.max(longestStreak, streak);
    lastDay = day.key;
    final limit = day.adding(-keptDays);
    days.removeWhere((key, _) => (UsageDay.parse(key)?.compareTo(limit) ?? -1) < 0);
  }

  /// Days in a row up to today: the run still counts on a day not yet used, until it is missed.
  int currentStreak(UsageDay today) {
    final last = UsageDay.parse(lastDay);
    if (last == null) return 0;
    return today.number - last.number <= 1 ? streak : 0;
  }

  /// The sum of keys over each of the last `count` weeks, oldest first; the last holds `today`.
  List<UsageWeek> weekly(List<String> keys, int count, UsageDay today) {
    final current = today.weekStart;
    return [
      for (var back = count - 1; back >= 0; back--)
        () {
          final start = current.adding(-7 * back);
          var sum = 0.0;
          for (var offset = 0; offset < 7; offset++) {
            final entry = days[start.adding(offset).key];
            if (entry == null) continue;
            for (final key in keys) {
              sum += entry[key] ?? 0;
            }
          }
          return UsageWeek(start, sum);
        }(),
    ];
  }

  Map<String, Object?> toJson() => {
    'version': 1,
    'since': since,
    'total': total,
    'days': days,
    'activeDays': activeDays,
    'streak': streak,
    'longestStreak': longestStreak,
    'lastDay': lastDay,
  };

  static UsageLedger fromJson(Map<String, Object?> json) {
    Map<String, double> numbers(Object? value) => {
      if (value is Map) for (final entry in value.entries) if (entry.value is num) '${entry.key}': (entry.value as num).toDouble(),
    };
    final ledger = UsageLedger()
      ..since = json['since'] as String?
      ..activeDays = (json['activeDays'] as num?)?.toInt() ?? 0
      ..streak = (json['streak'] as num?)?.toInt() ?? 0
      ..longestStreak = (json['longestStreak'] as num?)?.toInt() ?? 0
      ..lastDay = json['lastDay'] as String?;
    ledger.total.addAll(numbers(json['total']));
    final days = json['days'];
    if (days is Map) {
      for (final entry in days.entries) {
        ledger.days['${entry.key}'] = numbers(entry.value);
      }
    }
    return ledger;
  }
}

/// `UsageSummary`: the Usage page's figures from the record, with the areas the app hides (Safe Mode
/// closes Comics and Video Mode) left out of every total, so a hidden mode's use cannot be read from them.
class UsageSummary {
  UsageSummary({required this.ledger, required this.today, required bool adultModesClosed})
    : visible = [
        for (final area in UsageArea.values)
          if (!adultModesClosed || (area != UsageArea.comics && area != UsageArea.video)) area,
      ];

  final UsageLedger ledger;
  final UsageDay today;
  final List<UsageArea> visible;

  List<UsageArea> get hidden => [for (final area in UsageArea.values) if (!visible.contains(area)) area];
  bool get isEmpty => ledger.isEmpty;
  UsageDay? get since => UsageDay.parse(ledger.since);

  double _hiddenTime(double Function(String key) read) => hidden.fold(0.0, (sum, area) => sum + read(UsageKind.time.key(area)));

  /// The app's time, less the hidden areas' time.
  double get totalTime => math.max(0, ledger.value(UsageKind.time.key()) - _hiddenTime(ledger.value));
  int get activeDays => ledger.activeDays;
  int get currentStreak => ledger.currentStreak(today);
  int get longestStreak => ledger.longestStreak;

  /// Average time on a day the app was used.
  double get averagePerDay => activeDays > 0 ? totalTime / activeDays : 0;
  double get todayTime =>
      math.max(0, ledger.valueOn(UsageKind.time.key(), today) - _hiddenTime((key) => ledger.valueOn(key, today)));

  double value(UsageKind kind, UsageArea area) => visible.contains(area) ? ledger.valueOf(kind, area) : 0;

  /// A kind summed over the visible areas.
  double sum(UsageKind kind) => visible.fold(0.0, (sum, area) => sum + ledger.valueOf(kind, area));

  /// The app's time by week, less the hidden areas' time.
  List<UsageWeek> weeklyTime([int weeks = 12]) {
    final all = ledger.weekly([UsageKind.time.key()], weeks, today);
    final hidden = ledger.weekly([for (final area in this.hidden) UsageKind.time.key(area)], weeks, today);
    return [for (var i = 0; i < all.length; i++) UsageWeek(all[i].start, math.max(0, all[i].value - hidden[i].value))];
  }

  List<UsageWeek> weekly(UsageKind kind, UsageArea area, [int weeks = 12]) {
    final result = ledger.weekly([kind.key(area)], weeks, today);
    return visible.contains(area) ? result : [for (final week in result) UsageWeek(week.start, 0)];
  }

  /// The visible area used most, by time.
  UsageArea? get favoriteArea {
    UsageArea? best;
    for (final area in visible) {
      final time = ledger.valueOf(UsageKind.time, area);
      if (time > 0 && (best == null || time > ledger.valueOf(UsageKind.time, best))) best = area;
    }
    return best;
  }
}
