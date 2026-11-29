import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/core/support/store_review.dart';

void main() {
  testWidgets('the rating prompt waits for days, successes and the end of play', (tester) async {
    var clock = DateTime(2033, 5, 18, 12);
    final preferences = MemoryPreferences();
    var asked = 0;
    final review = StoreReview(preferences: preferences, build: 30, now: () => clock, request: () async => asked++);
    for (var day = 0; day < 5; day++) {
      review.opened();
      clock = clock.add(const Duration(days: 1));
    }
    final reader = Object();
    review.play(reader, true);
    review
      ..success('read.1')
      ..success('read.1')
      ..success('lesson.a');
    expect(review.policy.successes, 2, reason: 'A work read twice in one session counts once');
    review.success('lab.e1');
    review.askIfDue();
    expect(asked, 0, reason: 'Never while a work is open');
    review.play(reader, false);
    await tester.pump(const Duration(milliseconds: 1000));
    expect(asked, 0, reason: 'Not the moment it closes');
    await tester.pump(const Duration(milliseconds: 600));
    expect(asked, 1, reason: 'Asked a moment after the reader closed');
    expect(review.policy.successes, 0);

    review
      ..success('read.2')
      ..success('read.3')
      ..success('read.4');
    clock = clock.add(const Duration(days: 200));
    review.askIfDue();
    expect(asked, 1, reason: 'Not again for the same build');

    final fresh = StoreReview(preferences: MemoryPreferences(), build: 30, now: () => clock, request: () async => asked++)
      ..opened()
      ..success('a')
      ..success('b')
      ..success('c')
      ..askIfDue();
    expect(fresh.pending, isTrue);
    expect(asked, 1, reason: 'A new person is not asked in their first days');
    expect(StoreReview(preferences: preferences, build: 31).policy.askedBuild, 30, reason: 'The counts survive a relaunch');
  });

  testWidgets('a play screen opened in the moment before asking holds the prompt back', (tester) async {
    var clock = DateTime(2033, 5, 18);
    var asked = 0;
    final review = StoreReview(preferences: MemoryPreferences(), build: 30, now: () => clock, request: () async => asked++);
    for (var day = 0; day < 5; day++) {
      review.opened();
      clock = clock.add(const Duration(days: 1));
    }
    final lesson = Object();
    review
      ..play(lesson, true)
      ..success('a')
      ..success('b')
      ..success('c')
      ..play(lesson, false);
    final viewer = Object();
    await tester.pump(const Duration(milliseconds: 500));
    review.play(viewer, true);
    await tester.pump(const Duration(seconds: 3));
    expect(asked, 0);
    review.play(viewer, false);
    await tester.pump(const Duration(seconds: 2));
    expect(asked, 1);
  });
}
