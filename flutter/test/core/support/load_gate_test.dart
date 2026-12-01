// `ThumbnailLoadingTests.testGateRunsAFewAtOnceNewestFirstAndDropsCancelledWaiters` from
// native-ios/TEGNALTests/BooruThumbnailCacheTests.swift.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/support/load_gate.dart';

void main() {
  test('the gate runs a few at once, newest first, and drops cancelled waiters', () async {
    final gate = LoadGate(limit: 2);
    final log = <String>[];
    final release = Completer<void>();
    final blockers = [
      for (var index = 0; index < 2; index++)
        gate.run(() async {
          await release.future;
          log.add('b$index');
        }),
    ];
    final old = gate.run(() async => log.add('old'));
    final cancel = LoadCancel();
    final gone = gate.run(() async => log.add('gone'), cancel: cancel);
    final newest = gate.run(() async => log.add('new'));
    await Future<void>.delayed(Duration.zero);
    expect(gate.runningCount, 2);
    expect(gate.waitingCount, 3, reason: 'Two run; the rest wait');

    cancel.cancel();
    await expectLater(gone, throwsA(isA<LoadCancelled>()), reason: 'A cancelled waiter never runs');
    expect(gate.waitingCount, 2);
    release.complete();
    await Future.wait([...blockers, old, newest]);
    expect(log, isNot(contains('gone')));
    expect(log.indexOf('new'), lessThan(log.indexOf('old')), reason: 'The newest waiting runs first');
    expect(gate.runningCount, 0, reason: 'Every slot is given back');
  });

  test('an already cancelled request never waits', () async {
    final gate = LoadGate(limit: 1);
    final cancel = LoadCancel()..cancel();
    await expectLater(gate.run(() async => 1, cancel: cancel), throwsA(isA<LoadCancelled>()));
    expect(await gate.run(() async => 2), 2);
  });

  test('a failed load gives its slot back', () async {
    final gate = LoadGate(limit: 1);
    await expectLater(gate.run<int>(() async => throw StateError('refused')), throwsStateError);
    expect(await gate.run(() async => 3), 3);
  });
}
