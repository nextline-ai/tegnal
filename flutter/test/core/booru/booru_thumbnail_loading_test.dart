// `ThumbnailLoadingTests` (image mode) from native-ios/TEGNALTests/BooruThumbnailCacheTests.swift.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/booru/booru_fixture_source.dart';
import 'package:tegnal/core/booru/booru_image_cache.dart';
import 'package:tegnal/core/booru/booru_models.dart';
import 'package:tegnal/core/support/load_gate.dart';
import 'package:tegnal/core/support/network_bypass.dart' show SiteCooldown;

import '../../support/fixtures.dart';

final png = Uint8List.fromList(base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII='));

/// Loads after a delay, counting how loads began, ended or were called off.
class _SlowLoader {
  _SlowLoader({this.delay = const Duration(seconds: 2)});
  final Duration delay;
  var started = 0, finished = 0, cancelled = 0;
  var offline = false;

  Future<Uint8List> load(String url, BooruServer server, LoadCancel cancel) async {
    if (offline) throw const SocketException('offline');
    started++;
    final timer = Completer<void>();
    final waiting = Timer(delay, timer.complete);
    await Future.any([timer.future, cancel.whenCancelled]);
    if (cancel.isCancelled) {
      waiting.cancel();
      cancelled++;
      throw const LoadCancelled();
    }
    finished++;
    return png;
  }
}

BooruPost post(BooruServer server, int id) =>
    BooruPost(serverID: server.id, postID: id, width: 40, height: 40, tags: const [], artists: const [], rating: 'g', score: 0, fileExtension: 'png');

void main() {
  final server = BooruFixtureEnvironment.servers[0];

  test('a download no cell waits for is cancelled', () async {
    final root = temporaryDirectory(addTearDown);
    final loader = _SlowLoader();
    final cache = BooruImageCache(directory: Directory('${root.path}/cache'), keptDirectory: Directory('${root.path}/kept'), cancellableLoad: loader.load);
    final cell = LoadCancel();
    final shown = cache.load('https://example.test/left.png', server, cancel: cell);
    for (var tries = 0; tries < 100 && loader.started == 0; tries++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    cell.cancel();
    await expectLater(shown, throwsA(isA<LoadCancelled>()));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(loader.finished, 0);
    expect(loader.cancelled, 1, reason: 'A cell scrolled past stops its download');
    expect(cache.inFlightCount, 0);
  });

  // `testAScreenOfThumbnailsDownloadsTogetherUpToTheGate`: at six at once, thirty thumbnails took
  // five round trips before the last one showed.
  test('a screen of thumbnails downloads together, up to the gate', () async {
    final root = temporaryDirectory(addTearDown);
    var active = 0, peak = 0;
    final cache = BooruImageCache(
      directory: Directory('${root.path}/cache'),
      cancellableLoad: (url, server, cancel) async {
        active++;
        if (active > peak) peak = active;
        await Future<void>.delayed(const Duration(milliseconds: 60));
        active--;
        return png;
      },
    );
    await Future.wait([for (var index = 0; index < 30; index++) cache.load('https://example.test/screen-$index.png', server)]);
    expect(peak, BooruImageCache.concurrentDownloads, reason: "A screen's thumbnails start together, up to the gate");
    expect(BooruImageCache.concurrentDownloads, SiteCooldown.perSecond.round(), reason: 'The gate holds about one second of the pace');
  });

  test('a download another cell still waits for goes on', () async {
    final root = temporaryDirectory(addTearDown);
    final loader = _SlowLoader(delay: const Duration(milliseconds: 30));
    final cache = BooruImageCache(directory: Directory('${root.path}/cache'), cancellableLoad: loader.load);
    final left = LoadCancel();
    final first = cache.load('https://example.test/shared.png', server, cancel: left);
    final second = cache.load('https://example.test/shared.png', server, cancel: LoadCancel());
    left.cancel();
    await expectLater(first, throwsA(isA<LoadCancelled>()));
    expect(await second, png);
    expect(loader.started, 1);
    expect(loader.cancelled, 0);
  });

  test('a saved image keeps its thumbnail when the cache is cleared', () async {
    final root = temporaryDirectory(addTearDown);
    final kept = Directory('${root.path}/kept');
    final loader = _SlowLoader(delay: const Duration(milliseconds: 5));
    final cache = BooruImageCache(directory: Directory('${root.path}/cache'), keptDirectory: kept, cancellableLoad: loader.load)..isSaved = (_, id) => id == 7;
    final saved = post(server, 7), other = post(server, 8);
    final first = await cache.load('https://example.test/7.png', server, post: saved);
    await cache.load('https://example.test/8.png', server, post: other);
    expect(kept.listSync(), hasLength(1), reason: 'Only the saved image is kept');
    expect(kept.listSync().single.uri.pathSegments.last, BooruImageCache.keptName('${server.id}:7'));

    await cache.clear();
    loader.offline = true;
    final back = await cache.load('https://example.test/7.png', server, post: saved);
    expect(back, first, reason: 'A saved image shows with the cache emptied and no network');

    await cache.pruneKept({'${server.id}:8'});
    expect(kept.listSync(), isEmpty, reason: 'An image no longer saved lets its thumbnail go');
  });

  test('unsaving an image lets its kept thumbnail go', () async {
    final root = temporaryDirectory(addTearDown);
    final kept = Directory('${root.path}/kept');
    final cache = BooruImageCache(directory: Directory('${root.path}/cache'), keptDirectory: kept, loadData: (_, _) async => png)..isSaved = (_, _) => true;
    final saved = post(server, 3);
    await cache.load('https://example.test/3.png', server, post: saved);
    expect(cache.keptFile(saved)!.existsSync(), isTrue);
    cache.release(saved);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(cache.keptFile(saved)!.existsSync(), isFalse);
  });
}
