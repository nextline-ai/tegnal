import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../booru/booru_thumbnail_disk_cache.dart';
import '../content/content_transport.dart';
import '../support/load_gate.dart';
import '../support/network_bypass.dart' show BypassMode, SiteGuardedFetcher;
import 'video_models.dart';
import 'video_sources.dart';
import 'video_transport.dart';

/// Pictures for video mode: list thumbnails, seek-bar sheets and people's pictures. Ported from
/// `VideoThumbnailCache.swift`.
///
/// The website signs every picture address for about a day, so an address is only a way to fetch a
/// picture once. Pictures are kept by what they show (the video's id, or the address without its
/// signature), and a video in the library keeps its picture in a folder of its own that is never
/// cleared for space, so a saved video still has its picture next month.
class VideoThumbnailCache {
  /// [load] fetches a picture; [cancellableLoad] does too, and stops when its cell has gone.
  VideoThumbnailCache({
    required Directory directory,
    required this.keptDirectory,
    Future<Uint8List> Function(String url)? load,
    Future<Uint8List> Function(String url, LoadCancel cancel)? cancellableLoad,
  }) : _disk = BooruThumbnailDiskCache(directory: directory, capacity: 192 * 1024 * 1024, fileExtension: 'jpg'),
       _load = cancellableLoad ?? (load == null ? _routed() : (url, _) => load(url));

  /// Set at launch with the app's folders; tests make their own.
  static VideoThumbnailCache? shared;

  BooruThumbnailDiskCache _disk;
  final Directory keptDirectory;
  final Future<Uint8List> Function(String url, LoadCancel cancel) _load;
  final _memory = <String, Uint8List>{};
  int _memoryBytes = 0;
  static const _memoryLimit = 96 * 1024 * 1024;

  /// A load and how many cells wait for it; when every one has gone, it is cancelled.
  final _flights = <String, ({Future<Uint8List?> future, LoadCancel cancel, List<int> waiters})>{};

  /// Six pictures at once, the newest first, so a long library scrolled far down shows what is on screen.
  final gate = LoadGate(limit: 6);

  /// The chosen website's address, the referrer its pictures expect.
  static Map<String, String>? _referer() {
    final referer = VideoSources.current.playbackHeaders['Referer'];
    return referer == null ? null : {'Referer': referer};
  }

  /// Pictures go the same way the website's pages do, with the website as the referrer.
  static Future<Uint8List> Function(String url, LoadCancel cancel) _routed() {
    // Pictures are paced per website and held back while one refuses.
    final fetcher = SiteGuardedFetcher(ContentTransport.defaultFetcher(BypassMode.video));
    return (url, cancel) async {
      cancel.check();
      final reply = await fetcher.send(
        HttpExchange(
          method: 'GET',
          url: Uri.parse(url),
          // Named a picture: the addresses end in resize steps, not a file name, so they would pass for a page.
          headers: {'User-Agent': VideoTransport.userAgentFor(Uri.parse(url)), 'Sec-Fetch-Dest': 'image', ...?_referer()},
          timeout: const Duration(seconds: 20),
        ),
      );
      if (reply.statusCode < 200 || reply.statusCode >= 300 || cancel.isCancelled) {
        reply.abort?.call();
        cancel.check();
        throw const VideoError(VideoErrorKind.http);
      }
      // A cell that left stops its picture where it is.
      unawaited(cancel.whenCancelled.then((_) => reply.abort?.call()));
      final builder = BytesBuilder(copy: false);
      await for (final chunk in reply.body) {
        cancel.check();
        builder.add(chunk);
      }
      cancel.check();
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

  /// A cell that leaves calls [cancel] off: a load no other cell waits for stops, and a page
  /// not yet read for a fresh address gives its turn up.
  Future<Uint8List?> image(VideoItem item, {LoadCancel? cancel}) async {
    final image = await _picture(item, cancel);
    // A library video whose picture had only reached the cache (one synced from another device,
    // or saved before pictures were kept) keeps it now.
    if (image != null && (holds?.call(item) ?? false)) await _keepFromDisk(item, image);
    return image;
  }

  Future<Uint8List?> _picture(VideoItem item, LoadCancel? cancel) async {
    final url = item.thumbnailURL;
    if (url == null) return _image(item.id, null, cancel);
    final sharper = sharp(url);
    final found = await _image(item.id, sharper, cancel);
    if (found != null) return found;
    // Some picture hosts sign the size too and refuse another; the size the list gave still loads.
    if (sharper != url) {
      final listed = await _image(item.id, url, cancel);
      if (listed != null) return listed;
    }
    if (cancel?.isCancelled ?? false) return null;
    return _refreshed(item, cancel);
  }

  /// Whether a video is in the library, watched or waiting, so its picture is kept.
  bool Function(VideoItem item)? holds;

  Future<void> _keepFromDisk(VideoItem item, Uint8List image) async {
    final file = _keptFile(item.id);
    try {
      if (await file.exists()) return;
      await keptDirectory.create(recursive: true);
      await file.writeAsBytes(image, flush: true);
    } on Object {
      // Kept the next time it is shown.
    }
  }

  /// Asks for a video's picture address again. A library that came from another device or a backup holds
  /// addresses signed on another day, which no longer answer; the video's own page has today's.
  Future<String?> Function(VideoItem item)? refresh;
  final _refreshTried = <String>{};
  Future<void> _refreshQueue = Future.value();

  /// Pages read for pictures in one run of the app, so a large library never reads the website in
  /// bulk; the limit follows other apps for this website. Pages are read one at a time, only for
  /// cells still on screen when their turn comes, and a picture found this way is kept for good.
  static const refreshLimit = 40;

  /// Cells that left the screen before their page was read; their turn is skipped.
  final _abandoned = <String>{};

  /// Pages asked for this launch, for tests.
  int get refreshTriedCount => _refreshTried.length;

  Future<Uint8List?> _refreshed(VideoItem item, LoadCancel? cancel) async {
    final refresh = this.refresh;
    if (refresh == null || item.thumbnailURL?.startsWith('fixture:') == true || _refreshTried.length >= refreshLimit || !_refreshTried.add(item.id)) {
      return null;
    }
    // One page at a time, each after the last.
    final previous = _refreshQueue;
    final id = item.id;
    _abandoned.remove(id);
    if (cancel != null) unawaited(cancel.whenCancelled.then((_) => _abandoned.add(id)));
    final work = () async {
      await previous;
      // A cell gone before its page was read gives its turn up, and may ask again when it returns.
      if (_abandoned.remove(id)) {
        _refreshTried.remove(id);
        return null;
      }
      final url = await refresh(item);
      if (url == null) return null;
      return await _image(id, sharp(url), null) ?? await _image(id, url, null);
    }();
    _refreshQueue = work.then((_) {}, onError: (_) {});
    final image = await work;
    if (image != null) {
      // Kept for good, as a library video's picture is.
      try {
        await keptDirectory.create(recursive: true);
        await _keptFile(id).writeAsBytes(image, flush: true);
      } on Object {
        // The disk cache still has it.
      }
    }
    return image;
  }

  Future<Uint8List?> imageAt(String url, {LoadCancel? cancel}) => _image(key(url), url, cancel);

  Future<Uint8List?> _image(String key, String? url, LoadCancel? cancel) async {
    final memory = _memory[key];
    if (memory != null) return memory;
    if (cancel?.isCancelled ?? false) return null;
    var flight = _flights[key];
    if (flight == null) {
      final stop = LoadCancel();
      final future = () async {
        try {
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
              final loaded = await gate.run(() => _load(url, stop), cancel: stop);
              if (loaded.isNotEmpty && _looksLikeImage(loaded)) {
                _disk.write(loaded, key);
                data = loaded;
              }
            } on Object {
              data = null;
            }
          }
          final found = data;
          if (found != null) _remember(key, found);
          return found;
        } finally {
          if (identical(_flights[key]?.cancel, stop)) _flights.remove(key);
        }
      }();
      flight = _flights[key] = (future: future, cancel: stop, waiters: [0]);
    }
    final waiting = flight;
    waiting.waiters[0]++;
    try {
      if (cancel == null) return await waiting.future;
      return await Future.any([waiting.future, cancel.whenCancelled.then<Uint8List?>((_) => null)]);
    } finally {
      // A cell stops waiting. The last one to go cancels a load no one still wants.
      if (--waiting.waiters[0] == 0) {
        waiting.cancel.cancel();
        if (identical(_flights[key], waiting)) _flights.remove(key);
      }
    }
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
          data = await _load(sharp(url), LoadCancel());
          if (!_looksLikeImage(data)) data = await _load(url, LoadCancel());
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
