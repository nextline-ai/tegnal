import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../booru/booru_thumbnail_disk_cache.dart';
import '../content/content_transport.dart';
import 'tube_parser.dart';
import 'video_models.dart';

/// Pictures for video mode: list thumbnails, seek-bar sheets and people's pictures. Ported from
/// `VideoThumbnailCache.swift`.
///
/// The website signs every picture address for about a day, so an address is only a way to fetch a
/// picture once. Pictures are kept by what they show (the video's id, or the address without its
/// signature), and a video in the library keeps its picture in a folder of its own that is never
/// cleared for space, so a saved video still has its picture next month.
class VideoThumbnailCache {
  VideoThumbnailCache({required Directory directory, required this.keptDirectory, Future<Uint8List> Function(String url)? load})
    : _disk = BooruThumbnailDiskCache(directory: directory, capacity: 192 * 1024 * 1024, fileExtension: 'jpg'),
      _load = load ?? _routed();

  /// Set at launch with the app's folders; tests make their own.
  static VideoThumbnailCache? shared;

  BooruThumbnailDiskCache _disk;
  final Directory keptDirectory;
  final Future<Uint8List> Function(String url) _load;
  final _memory = <String, Uint8List>{};
  int _memoryBytes = 0;
  static const _memoryLimit = 96 * 1024 * 1024;
  final _flights = <String, Future<Uint8List?>>{};

  /// Pictures go the same way the website's pages do, with the website as the referrer.
  static Future<Uint8List> Function(String url) _routed() {
    final fetcher = ContentTransport.defaultFetcher();
    return (url) async {
      final reply = await fetcher.send(
        HttpExchange(method: 'GET', url: Uri.parse(url), headers: {'Referer': TubeParser.playbackHeaders['Referer']!}, timeout: const Duration(seconds: 20)),
      );
      if (reply.statusCode < 200 || reply.statusCode >= 300) {
        reply.abort?.call();
        throw const VideoError(VideoErrorKind.http);
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in reply.body) {
        builder.add(chunk);
      }
      return builder.takeBytes();
    };
  }

  /// The website sends list pictures 320 wide; the same address answers for a sharper one.
  static String sharp(String url) => url.replaceFirst(RegExp(r'rs:fit:\d+:\d+'), 'rs:fit:640:360');

  /// What a picture address shows, whatever it is signed with today.
  static String key(String url) {
    final mark = url.indexOf('?');
    return mark < 0 ? url : url.substring(0, mark);
  }

  File _keptFile(String key) => File('${keptDirectory.path}/${sha256.convert(utf8.encode(key))}.jpg');

  /// A picture already in memory, for drawing a cell without a flash.
  Uint8List? cachedItem(VideoItem item) => _memory[item.id];
  Uint8List? cachedURL(String url) => _memory[key(url)];

  Future<Uint8List?> image(VideoItem item) async {
    final url = item.thumbnailURL;
    if (url == null) return _image(item.id, null);
    final sharper = sharp(url);
    final found = await _image(item.id, sharper);
    if (found != null) return found;
    // Some picture hosts sign the size too and refuse another; the size the list gave still loads.
    if (sharper != url) {
      final listed = await _image(item.id, url);
      if (listed != null) return listed;
    }
    return _refreshed(item);
  }

  /// Asks for a video's picture address again. A library that came from another device or a backup holds
  /// addresses signed on another day, which no longer answer; the video's own page has today's.
  Future<String?> Function(VideoItem item)? refresh;
  final _refreshTried = <String>{};
  Future<void> _refreshQueue = Future.value();

  /// Pages read for pictures in one run of the app, so a large library never reads the website in bulk.
  static const refreshLimit = 40;

  Future<Uint8List?> _refreshed(VideoItem item) async {
    final refresh = this.refresh;
    if (refresh == null || item.thumbnailURL?.startsWith('fixture:') == true || _refreshTried.length >= refreshLimit || !_refreshTried.add(item.id)) {
      return null;
    }
    // One page at a time, each after the last.
    final previous = _refreshQueue;
    final work = () async {
      await previous;
      final url = await refresh(item);
      if (url == null) return null;
      return await _image(item.id, sharp(url)) ?? await _image(item.id, url);
    }();
    _refreshQueue = work.then((_) {}, onError: (_) {});
    final image = await work;
    if (image != null) {
      // Kept for good, as a library video's picture is.
      try {
        await keptDirectory.create(recursive: true);
        await _keptFile(item.id).writeAsBytes(image, flush: true);
      } on Object {
        // The disk cache still has it.
      }
    }
    return image;
  }

  Future<Uint8List?> imageAt(String url) => _image(key(url), url);

  Future<Uint8List?> _image(String key, String? url) {
    final memory = _memory[key];
    if (memory != null) return Future.value(memory);
    final flight = _flights[key];
    if (flight != null) return flight;
    final future = () async {
      final kept = _keptFile(key);
      Uint8List? data;
      try {
        if (await kept.exists()) data = await kept.readAsBytes();
      } on Object {
        data = null;
      }
      data ??= await _disk.readAsync(key);
      if (data == null && url != null && !url.startsWith('fixture:')) {
        try {
          data = await _load(url);
          if (data.isEmpty || !_looksLikeImage(data)) {
            data = null;
          } else {
            _disk.write(data, key);
          }
        } on Object {
          data = null;
        }
      }
      if (data != null) _remember(key, data);
      return data;
    }();
    _flights[key] = future;
    return future.whenComplete(() => _flights.remove(key));
  }

  void _remember(String key, Uint8List data) {
    final old = _memory.remove(key);
    if (old != null) _memoryBytes -= old.length;
    _memory[key] = data;
    _memoryBytes += data.length;
    while (_memoryBytes > _memoryLimit && _memory.length > 1) {
      final first = _memory.keys.first;
      _memoryBytes -= _memory.remove(first)!.length;
    }
  }

  /// JPEG, PNG, GIF or WebP, by their first bytes; an error page is no picture.
  static bool _looksLikeImage(Uint8List data) {
    if (data.length < 12) return false;
    if (data[0] == 0xFF && data[1] == 0xD8) return true;
    if (data[0] == 0x89 && data[1] == 0x50) return true;
    if (data[0] == 0x47 && data[1] == 0x49) return true;
    return data[0] == 0x52 && data[1] == 0x49 && data[8] == 0x57 && data[9] == 0x45;
  }

  /// Keeps a library video's picture for good. Called whenever a video enters the library.
  void keep(VideoItem item) => unawaited(_keepNow(item));

  Future<void> _keepNow(VideoItem item) async {
    final file = _keptFile(item.id);
    try {
      if (await file.exists()) return;
      var data = _memory[item.id] ?? await _disk.readAsync(item.id);
      final url = item.thumbnailURL;
      if (data == null && url != null && !url.startsWith('fixture:')) {
        try {
          data = await _load(sharp(url));
          if (!_looksLikeImage(data)) data = await _load(url);
        } on Object {
          data = null;
        }
      }
      if (data == null || !_looksLikeImage(data)) return;
      await keptDirectory.create(recursive: true);
      await file.writeAsBytes(data, flush: true);
    } on Object {
      // Kept the next time the video is shown.
    }
  }

  void release(VideoItem item) {
    final file = _keptFile(item.id);
    unawaited(() async {
      try {
        if (await file.exists()) await file.delete();
      } on Object {
        // Removed with the folder later.
      }
    }());
  }

  /// Empties the cache; pictures of videos in the library are kept.
  Future<void> clear() async {
    _memory.clear();
    _memoryBytes = 0;
    final directory = _disk.directory;
    try {
      await _disk.idle;
      if (await directory.exists()) await directory.delete(recursive: true);
    } on Object {
      // What could not be removed is removed for space later.
    }
    _disk = BooruThumbnailDiskCache(directory: directory, capacity: _disk.capacity, fileExtension: 'jpg');
  }
}
