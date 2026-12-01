// Video mode's part of `ThumbnailLoadingTests` (native-ios/TEGNALTests/BooruThumbnailCacheTests.swift):
// the same gate and cancellation, held videos keeping their pictures, and the address refresh.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/support/load_gate.dart';
import 'package:tegnal/core/video/video_models.dart';
import 'package:tegnal/core/video/video_thumbnail_cache.dart';

import '../../support/fixtures.dart';

final png = Uint8List.fromList(base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII='));

void main() {
  VideoThumbnailCache cache(Directory root, Future<Uint8List> Function(String url, LoadCancel cancel) load) =>
      VideoThumbnailCache(directory: Directory('${root.path}/cache'), keptDirectory: Directory('${root.path}/kept'), cancellableLoad: load);

  test('the refresh limit is 400 a launch', () => expect(VideoThumbnailCache.refreshLimit, 400));

  test('a picture no cell waits for is cancelled', () async {
    final root = temporaryDirectory(addTearDown);
    var started = 0, cancelled = 0;
    final pictures = cache(root, (url, cancel) async {
      started++;
      await cancel.whenCancelled.timeout(const Duration(seconds: 2), onTimeout: () {});
      if (cancel.isCancelled) cancelled++;
      cancel.check();
      return png;
    });
    final cell = LoadCancel();
    final shown = pictures.imageAt('https://example.test/picture.jpg', cancel: cell);
    for (var tries = 0; tries < 100 && started == 0; tries++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    cell.cancel();
    expect(await shown, isNull);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(cancelled, 1, reason: 'A cell scrolled past stops its picture');
  });

  test('a held video keeps its picture once it loads', () async {
    final root = temporaryDirectory(addTearDown);
    final pictures = cache(root, (url, cancel) async => png)..holds = (item) => item.key == 'held';
    final held = VideoItem(key: 'held', title: 'Held', thumbnailURL: 'https://example.test/held.jpg');
    final other = VideoItem(key: 'other', title: 'Other', thumbnailURL: 'https://example.test/other.jpg');
    expect(await pictures.image(held), png);
    expect(await pictures.image(other), png);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final kept = Directory('${root.path}/kept');
    expect(kept.listSync(), hasLength(1), reason: 'Only the video in the library keeps its picture');

    await pictures.clear();
    final offline = VideoThumbnailCache(
      directory: Directory('${root.path}/cache'),
      keptDirectory: kept,
      cancellableLoad: (url, cancel) async => throw const SocketException('offline'),
    );
    expect(await offline.image(held), png, reason: 'A held video shows its picture with the cache emptied');
  });

  test('a refresh whose cell left is skipped and may be asked again', () async {
    final root = temporaryDirectory(addTearDown);
    final pictures = cache(root, (url, cancel) async => url.contains('fresh') ? png : throw const SocketException('stale'));
    final first = Completer<String?>();
    final asked = <String>[];
    pictures.refresh = (item) {
      asked.add(item.key);
      return item.key == 'a' ? first.future : Future.value('https://example.test/fresh-${item.key}.jpg');
    };
    final a = VideoItem(key: 'a', title: 'A', thumbnailURL: 'https://example.test/stale-a.jpg');
    final b = VideoItem(key: 'b', title: 'B', thumbnailURL: 'https://example.test/stale-b.jpg');
    final c = VideoItem(key: 'c', title: 'C', thumbnailURL: 'https://example.test/stale-c.jpg');
    final showingA = pictures.image(a);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    final left = LoadCancel();
    final showingB = pictures.image(b, cancel: left);
    final showingC = pictures.image(c);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    left.cancel();
    first.complete(null);
    expect(await showingA, isNull);
    expect(await showingB, isNull);
    expect(await showingC, png);
    expect(asked, ['a', 'c'], reason: 'Pages are read one at a time, and only for cells still showing');

    // Back on screen, the video asks again.
    expect(await pictures.image(b), png);
    expect(asked, ['a', 'c', 'b']);
  });
}
