// `ReadingQueueTests` from native-ios/TEGNALTests/ReaderUXTests.swift.

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/content/reading_queue.dart';
import 'package:tegnal/core/support/preferences.dart';

void main() {
  late Directory covers;
  setUp(() => covers = Directory.systemTemp.createTempSync('reading-queue'));
  tearDown(() {
    if (covers.existsSync()) covers.deleteSync(recursive: true);
  });

  ReadingQueueItem item(int id) => ReadingQueueItem(id: id, title: 'Work $id', artists: '', details: '');

  test('works wait in order once and leave when read', () async {
    final preferences = MemoryPreferences();
    final queue = ReadingQueue(preferences, covers: covers);
    expect(queue.add(item(1), cover: Future.value(Uint8List.fromList([1, 2, 3]))), isTrue);
    expect(queue.add(item(2)), isTrue);
    expect(queue.add(item(1)), isFalse, reason: 'A waiting work keeps its place');
    expect(queue.add(item(3)), isTrue);
    expect([for (final item in queue.items) item.id], [1, 2, 3]);
    expect(queue.sequence(2), [2, 3], reason: 'The reader pages on through the rest of the list');
    await Future<void>.delayed(Duration.zero);
    expect(queue.cover(1), [1, 2, 3]);

    queue.move(2, 0);
    expect([for (final item in ReadingQueue(preferences, covers: covers).items) item.id], [3, 1, 2], reason: 'The order survives a relaunch');

    queue.finished(1);
    expect([for (final item in queue.items) item.id], [3, 1, 2], reason: 'A work read to the end stays while it is open');
    queue.left(2);
    expect([for (final item in queue.items) item.id], [3, 1, 2], reason: 'Leaving a work not read to the end keeps it');
    queue.left(1);
    expect([for (final item in queue.items) item.id], [3, 2], reason: 'Leaving it takes it out');
    expect(queue.cover(1), isNull);
    queue.finished(9);
    expect(queue.readThrough, isEmpty, reason: 'A work not in the list is never marked');
    queue.clear();
    expect(preferences.object(ReadingQueue.key), isNull);
  });

  test('a carried work joins only when let go over the drop panel', () {
    final queue = ReadingQueue(MemoryPreferences(), covers: covers);
    const panel = Rect.fromLTWH(16, 560, 370, 133);
    queue.beginCarry(item(7), at: const Offset(100, 300));
    queue.dropZone = panel;
    queue.moveCarry(const Offset(120, 400));
    expect(queue.isOverDropZone, isFalse);
    expect(queue.endCarry(), isFalse, reason: 'Letting go anywhere else adds nothing');
    expect(queue.carried, isNull);
    expect(queue.isEmpty, isTrue);

    queue.beginCarry(item(9), at: const Offset(100, 300));
    queue.moveCarry(const Offset(200, 640));
    expect(queue.isOverDropZone, isTrue);
    expect(queue.endCarry(), isTrue);
    expect([for (final item in queue.items) item.id], [9]);
    expect(queue.carried, isNull);
  });

  test('covers move out of the cache folder and a lost one comes back', () async {
    final root = Directory.systemTemp.createTempSync('reading-queue-move');
    addTearDown(() => root.deleteSync(recursive: true));
    final legacy = Directory('${root.path}/Caches'), kept = Directory('${root.path}/Support');
    final red = Uint8List.fromList([9, 9, 9]);
    final preferences = MemoryPreferences();
    final first = ReadingQueue(preferences, covers: legacy);
    first.add(item(1), cover: Future.value(red));
    first.add(item(2), cover: Future.value(red));
    await Future<void>.delayed(Duration.zero);
    expect(first.cover(1), red);

    // Covers kept in the old place move to the new one.
    final queue = ReadingQueue(preferences, covers: kept, legacyCovers: legacy);
    expect(queue.cover(1), red);
    expect(legacy.existsSync(), isFalse);

    // A cover the system removed is found again: the library first, then the website, once.
    File('${kept.path}/1.jpg').deleteSync();
    File('${kept.path}/2.jpg').deleteSync();
    final fresh = ReadingQueue(preferences, covers: kept);
    final asked = <int>[];
    fresh.libraryCover = (id) async => id == 1 ? red : null;
    fresh.websiteCover = (id) async {
      asked.add(id);
      return id == 2 ? red : null;
    };
    var notified = 0;
    fresh.addListener(() => notified++);
    final revision = fresh.coverRevision;
    await fresh.recoverCover(1);
    await fresh.recoverCover(2);
    await fresh.recoverCover(2);
    await fresh.recoverCover(9);
    expect(fresh.cover(1), red);
    expect(fresh.cover(2), red);
    expect(File('${kept.path}/2.jpg').existsSync(), isTrue, reason: 'A found cover is kept again');
    expect(asked, [2], reason: 'The website is asked only when the library has none, and once');
    expect(fresh.coverRevision, revision + 2);
    expect(notified, 2);
  });
}
