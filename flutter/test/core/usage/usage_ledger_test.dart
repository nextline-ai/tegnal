import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/backup/update_backup.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/core/usage/usage_ledger.dart';
import 'package:tegnal/core/usage/usage_recorder.dart';

import '../backup/backup_test_support.dart';

/// The Usage page's record: days, time split at midnight, streaks, Incognito Mode, storage, backups and
/// the summary's figures. The same cases as iOS's `UsageTests`.
void main() {
  UsageDay day(String key) => UsageDay.parse(key)!;

  group('days', () {
    test('read and write their keys and know their week', () {
      expect(day('1970-01-01').number, 0);
      expect(day('2026-12-06').key, '2026-12-06');
      expect(const UsageDay(-1).key, '1969-12-31');
      expect(day('2024-02-29').adding(1).key, '2024-03-01', reason: 'leap day');
      expect(UsageDay.parse('2026-13-01'), isNull);
      expect(UsageDay.parse('nonsense'), isNull);
      // 2026-12-06 is a Sunday; its week started on Monday the 30th of November.
      expect(day('2026-12-06').weekStart.key, '2026-11-30');
      expect(day('2026-11-30').weekStart.key, '2026-11-30');
      expect(UsageDay.of(DateTime(2026, 12, 6, 23, 59, 59)).key, '2026-12-06');
      expect(UsageDay.of(DateTime(2026, 12, 7)).key, '2026-12-07');
      expect(day('2026-12-06').start, DateTime(2026, 12, 6));
    });
  });

  group('time', () {
    test('across midnight is split between the two days', () {
      final ledger = UsageLedger()..addTime(UsageArea.comics, DateTime(2026, 12, 6, 23, 50), DateTime(2026, 12, 7, 0, 20));
      expect(ledger.valueOn('time', day('2026-12-06')), 600);
      expect(ledger.valueOn('time', day('2026-12-07')), 1200);
      expect(ledger.valueOn('comics.time', day('2026-12-07')), 1200);
      expect(ledger.valueOf(UsageKind.time), 1800);
      expect(ledger.valueOf(UsageKind.time, UsageArea.comics), 1800);
      expect(ledger.activeDays, 2);
      expect(ledger.streak, 2);
      expect(ledger.since, '2026-12-06');
    });

    test('on the home scene counts only toward the app\'s total', () {
      final ledger = UsageLedger()..addTime(null, DateTime(2026, 12, 6, 10), DateTime(2026, 12, 6, 10, 1));
      expect(ledger.valueOf(UsageKind.time), 60);
      expect(UsageArea.values.every((area) => ledger.valueOf(UsageKind.time, area) == 0), isTrue);
    });
  });

  group('streaks', () {
    test('count days in a row and keep the longest', () {
      final ledger = UsageLedger();
      final first = day('2026-12-01');
      for (var offset = 0; offset < 3; offset++) {
        ledger.addKind(UsageKind.opened, UsageArea.image, 1, first.adding(offset));
      }
      ledger.addKind(UsageKind.opened, UsageArea.image, 1, first.adding(2));
      expect(ledger.activeDays, 3, reason: 'a second count on the same day is the same day');
      expect(ledger.streak, 3);
      // A missed day starts the run again; the longest stays.
      ledger.addKind(UsageKind.opened, UsageArea.image, 1, first.adding(4));
      expect(ledger.streak, 1);
      expect(ledger.longestStreak, 3);
      expect(ledger.activeDays, 4);
      expect(ledger.currentStreak(first.adding(4)), 1);
      expect(ledger.currentStreak(first.adding(5)), 1, reason: 'the run still stands on a day not yet used');
      expect(ledger.currentStreak(first.adding(6)), 0, reason: 'a missed day ends it');
      // A clock set back counts the amount but not another day.
      ledger.addKind(UsageKind.opened, UsageArea.image, 1, first);
      expect(ledger.activeDays, 4);
      expect(ledger.valueOf(UsageKind.opened, UsageArea.image), 6);
    });

    test('old days leave the detail but not the totals', () {
      final ledger = UsageLedger();
      final first = day('2025-01-01');
      ledger.addKind(UsageKind.pages, UsageArea.comics, 10, first);
      ledger.addKind(UsageKind.pages, UsageArea.comics, 5, first.adding(UsageLedger.keptDays + 1));
      expect(ledger.days[first.key], isNull);
      expect(ledger.valueOf(UsageKind.pages, UsageArea.comics), 15);
      expect(ledger.activeDays, 2);
      expect(ledger.since, first.key);
    });

    test('nothing, a negative or a non-number does not count', () {
      final ledger = UsageLedger()
        ..add('time', 0, day('2026-12-06'))
        ..add('time', -5, day('2026-12-06'))
        ..add('time', double.nan, day('2026-12-06'))
        ..add('time', double.infinity, day('2026-12-06'));
      expect(ledger.isEmpty, isTrue);
      expect(ledger.activeDays, 0);
    });
  });

  test('weeks sum their days, oldest first', () {
    final today = day('2026-12-06');
    final ledger = UsageLedger()
      ..add('time', 60, today)
      ..add('time', 120, today.adding(-6))
      ..add('time', 30, today.adding(-7));
    final weeks = ledger.weekly(['time'], 3, today);
    expect(weeks.map((week) => week.start.key), ['2026-11-16', '2026-11-23', '2026-11-30']);
    expect(weeks.map((week) => week.value), [0, 30, 180]);
  });

  test('the JSON is the same shape as iOS\'s and reads back', () {
    final ledger = UsageLedger()
      ..addKind(UsageKind.aiPages, UsageArea.comics, 3, day('2026-12-05'))
      ..addTime(UsageArea.video, DateTime(2026, 12, 6, 10), DateTime(2026, 12, 6, 10, 5));
    final json = jsonDecode(jsonEncode(ledger.toJson())) as Map<String, Object?>;
    expect(json.keys, containsAll(['version', 'since', 'total', 'days', 'activeDays', 'streak', 'longestStreak', 'lastDay']));
    expect((json['total'] as Map)['comics.translated.ai'], 3);
    expect(((json['days'] as Map)['2026-12-06'] as Map)['video.time'], 300);
    final read = UsageLedger.fromJson(json);
    expect(jsonEncode(read.toJson()), jsonEncode(ledger.toJson()));
    // A record iOS wrote, with whole numbers.
    final ios = UsageLedger.fromJson(
      jsonDecode(
            '{"version":1,"since":"2026-12-01","total":{"time":90,"image.opened":2},"days":{"2026-12-01":{"time":90}},'
            '"activeDays":1,"streak":1,"longestStreak":1,"lastDay":"2026-12-01"}',
          )
          as Map<String, Object?>,
    );
    expect(ios.valueOf(UsageKind.opened, UsageArea.image), 2);
    expect(ios.valueOn('time', day('2026-12-01')), 90);
  });

  group('summary', () {
    test('Safe Mode leaves hidden modes out of every figure', () {
      final today = day('2026-12-06');
      final ledger = UsageLedger()
        ..add('time', 1000, today)
        ..add('comics.time', 400, today)
        ..add('video.time', 100, today)
        ..add('image.time', 300, today)
        ..addKind(UsageKind.searches, UsageArea.comics, 5, today)
        ..addKind(UsageKind.searches, UsageArea.image, 2, today)
        ..addKind(UsageKind.aiPages, UsageArea.comics, 7, today);

      final open = UsageSummary(ledger: ledger, today: today, adultModesClosed: false);
      expect(open.visible, UsageArea.values);
      expect(open.totalTime, 1000);
      expect(open.sum(UsageKind.searches), 7);
      expect(open.favoriteArea, UsageArea.comics);
      expect(open.averagePerDay, 1000);

      final closed = UsageSummary(ledger: ledger, today: today, adultModesClosed: true);
      expect(closed.visible, [UsageArea.image, UsageArea.learning]);
      expect(closed.hidden, [UsageArea.comics, UsageArea.video]);
      expect(closed.totalTime, 500, reason: 'comics and video time leave the total');
      expect(closed.todayTime, 500);
      expect(closed.weeklyTime(2).last.value, 500);
      expect(closed.sum(UsageKind.searches), 2);
      expect(closed.sum(UsageKind.aiPages), 0);
      expect(closed.value(UsageKind.searches, UsageArea.comics), 0);
      expect(closed.weekly(UsageKind.time, UsageArea.comics, 2).every((week) => week.value == 0), isTrue);
      expect(closed.favoriteArea, UsageArea.image);
    });
  });

  group('recorder', () {
    test('writes time for the area on screen and keeps it across launches', () {
      final store = MemoryPreferences();
      var clock = DateTime(2026, 12, 6, 9);
      final recorder = UsageRecorder(preferences: store, isIncognito: () => false, now: () => clock);
      addTearDown(recorder.dispose);
      recorder
        ..setArea(UsageArea.comics)
        ..setForeground(true);
      clock = clock.add(const Duration(seconds: 300));
      recorder.setArea(UsageArea.learning);
      clock = clock.add(const Duration(seconds: 120));
      recorder.setForeground(false);
      clock = clock.add(const Duration(hours: 1));
      recorder
        ..setForeground(false)
        ..add(UsageKind.pages, UsageArea.comics, 12)
        ..save();
      expect(recorder.ledger.valueOf(UsageKind.time), 420);
      expect(recorder.ledger.valueOf(UsageKind.time, UsageArea.comics), 300);
      expect(recorder.ledger.valueOf(UsageKind.time, UsageArea.learning), 120);

      final relaunched = UsageRecorder(preferences: store, isIncognito: () => false, now: () => clock);
      addTearDown(relaunched.dispose);
      expect(jsonEncode(relaunched.ledger.toJson()), jsonEncode(recorder.ledger.toJson()));
      expect(relaunched.ledger.valueOf(UsageKind.pages, UsageArea.comics), 12);
    });

    test('records nothing in Incognito Mode', () {
      var clock = DateTime(2026, 12, 6, 9);
      var incognito = true;
      final recorder = UsageRecorder(preferences: MemoryPreferences(), isIncognito: () => incognito, now: () => clock);
      addTearDown(recorder.dispose);
      recorder
        ..setArea(UsageArea.image)
        ..setForeground(true)
        ..add(UsageKind.opened, UsageArea.image)
        ..add(UsageKind.searches, UsageArea.image)
        ..read(seconds: 40, pages: 3, finished: true);
      clock = clock.add(const Duration(minutes: 10));
      recorder.setForeground(false);
      expect(recorder.ledger.isEmpty, isTrue);
      expect(recorder.ledger.activeDays, 0);

      incognito = false;
      recorder.setForeground(true);
      clock = clock.add(const Duration(minutes: 1));
      recorder
        ..add(UsageKind.opened, UsageArea.image)
        ..setForeground(false);
      expect(recorder.ledger.valueOf(UsageKind.time, UsageArea.image), 60);
      expect(recorder.ledger.valueOf(UsageKind.opened, UsageArea.image), 1);
    });

    test('a comics reading adds its work, pages, time and ending', () {
      final recorder = UsageRecorder(preferences: MemoryPreferences(), isIncognito: () => false, now: () => DateTime(2026, 12, 6, 9));
      addTearDown(recorder.dispose);
      recorder
        ..read(seconds: 95, pages: 14, finished: true)
        ..read(seconds: 30, pages: 2, finished: false);
      expect(recorder.ledger.valueOf(UsageKind.opened, UsageArea.comics), 2);
      expect(recorder.ledger.valueOf(UsageKind.pages, UsageArea.comics), 16);
      expect(recorder.ledger.valueOf(UsageKind.finished, UsageArea.comics), 1);
      expect(recorder.ledger.valueOf(UsageKind.viewing, UsageArea.comics), 125);
    });

    test('the stand-in before launch records and writes nothing', () {
      final store = MemoryPreferences();
      final recorder = UsageRecorder(preferences: store, isIncognito: () => false, enabled: false);
      addTearDown(recorder.dispose);
      recorder
        ..setForeground(true)
        ..add(UsageKind.searches, UsageArea.video)
        ..setForeground(false);
      expect(recorder.ledger.isEmpty, isTrue);
      expect(store.string(UsageRecorder.key), isNull);
    });

    test('a damaged record starts over instead of failing', () {
      final store = MemoryPreferences({UsageRecorder.key: '{not json'});
      expect(UsageRecorder.load(store).isEmpty, isTrue);
      store.set(UsageRecorder.key, '[1, 2]');
      expect(UsageRecorder.load(store).isEmpty, isTrue);
    });
  });

  test('the record is in every backup and comes back with a restore', () async {
    final fixture = BackupFixture(addTearDown);
    final recorder = UsageRecorder(preferences: fixture.defaults, isIncognito: () => false, now: () => DateTime(2026, 12, 6, 9));
    addTearDown(recorder.dispose);
    recorder
      ..add(UsageKind.saves, UsageArea.video, 4)
      ..save();
    final saved = fixture.store.values[UsageRecorder.key];
    expect(saved, isA<String>());
    final library = fixture.openLibrary();
    final backup = await fixture.manualBackup(library);
    fixture.closeLibrary(library);

    // Used more after the backup, then the backup is restored.
    recorder
      ..add(UsageKind.saves, UsageArea.video, 6)
      ..save();
    expect(fixture.store.values[UsageRecorder.key], isNot(saved));
    expect(UpdateBackup.isKept(UsageRecorder.key), isFalse, reason: 'the record returns to the backup\'s, as every other setting');
    final prepared = await UpdateBackup.prepareRestore(backup, setup: fixture.setup);
    await UpdateBackup.stageRestore(prepared.folder, manifest: prepared.manifest, setup: fixture.setup);
    expect((await UpdateBackup.runAtLaunch(fixture.setup)).restored, isTrue);
    expect(fixture.store.values[UsageRecorder.key], saved);
    expect(UsageRecorder.load(fixture.defaults).valueOf(UsageKind.saves, UsageArea.video), 4);
  });
}
