import 'dart:async';
import 'dart:collection' show Queue;
import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../content/content_errors.dart';
import '../content/content_transport.dart';
import '../downloads/download_store.dart';
import '../local_folders/local_folders.dart';
import '../storage/folder_rules.dart' show DownloadedPosts;
import '../support/load_gate.dart';
import '../support/network_bypass.dart' show SiteRefusing;
import 'booru_browser.dart';
import 'booru_client.dart';
import 'booru_models.dart';
import 'booru_thumbnail_disk_cache.dart';

/// What encoded media bytes are, read from their signature rather than a file name.
abstract final class BooruMediaType {
  /// The file extension for the image or video format of [data], or null for anything else.
  static String? sniff(Uint8List data) {
    bool starts(List<int> bytes, [int offset = 0]) {
      if (data.length < offset + bytes.length) return false;
      for (var index = 0; index < bytes.length; index++) {
        if (data[offset + index] != bytes[index]) return false;
      }
      return true;
    }

    String ascii(int offset, int length) => data.length < offset + length ? '' : String.fromCharCodes(data.sublist(offset, offset + length));
    if (starts(const [0xFF, 0xD8, 0xFF])) return 'jpeg';
    if (starts(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) return 'png';
    if (ascii(0, 6) == 'GIF87a' || ascii(0, 6) == 'GIF89a') return 'gif';
    if (ascii(0, 4) == 'RIFF' && ascii(8, 4) == 'WEBP') return 'webp';
    if (ascii(0, 2) == 'BM' && data.length > 14) return 'bmp';
    if (starts(const [0xFF, 0x0A]) || starts(const [0, 0, 0, 0x0C, 0x4A, 0x58, 0x4C, 0x20])) return 'jxl';
    if (starts(const [0x1A, 0x45, 0xDF, 0xA3])) return 'webm';
    if (ascii(4, 4) == 'ftyp') {
      final brand = ascii(8, 4);
      if (brand == 'avif' || brand == 'avis') return 'avif';
      if (['heic', 'heix', 'hevc', 'heim', 'heis', 'mif1', 'msf1'].contains(brand)) return 'heic';
      if (brand == 'qt  ') return 'mov';
      if (brand.startsWith('M4V')) return 'm4v';
      return 'mp4';
    }
    return null;
  }

  static const _images = {'jpeg', 'png', 'gif', 'webp', 'bmp', 'jxl', 'avif', 'heic'};

  /// Whether [data] is an image the viewer can decode (`CGImageSourceGetCount > 0`).
  static bool isImage(Uint8List data) => _images.contains(sniff(data));

  /// `UTType.preferredFilenameExtension` for a saved image.
  static String? imageExtension(Uint8List data) {
    final type = sniff(data);
    if (!_images.contains(type)) return null;
    return type == 'jpeg' ? 'jpeg' : type;
  }
}

class _MemoryCache {
  _MemoryCache(this.capacity, this.countLimit);
  final int capacity;
  final int countLimit;
  final _values = <String, Uint8List>{};
  var _bytes = 0;

  Uint8List? operator [](String key) {
    final value = _values.remove(key);
    if (value != null) _values[key] = value;
    return value;
  }

  void put(String key, Uint8List value) {
    final old = _values.remove(key);
    if (old != null) _bytes -= old.length;
    if (value.length > capacity) return;
    _values[key] = value;
    _bytes += value.length;
    while (_bytes > capacity || _values.length > countLimit) {
      final oldest = _values.keys.first;
      _bytes -= _values.remove(oldest)!.length;
    }
  }

  void clear() {
    _values.clear();
    _bytes = 0;
  }
}

typedef BooruMediaLoader = Future<Uint8List> Function(String url, BooruServer server);

/// A loader that stops when its [LoadCancel] is called off, as the app's own connection does.
typedef BooruCancellableLoader = Future<Uint8List> Function(String url, BooruServer server, LoadCancel cancel);

/// A download and how many cells wait for it; when every one has gone, it is cancelled.
class _Flight {
  _Flight(this.future, this.cancel);
  final Future<Uint8List> future;
  final LoadCancel cancel;
  int waiters = 0;
}

/// Encoded image bytes for one purpose: grid thumbnails ([BooruImageCache.thumbnails]) or
/// viewer originals ([BooruImageCache.viewer]). Memory serves synchronous cell reads, the
/// bounded disk cache survives relaunches, and simultaneous consumers share one download.
class BooruImageCache {
  BooruImageCache({
    required Directory directory,
    int diskCapacity = 256 * 1024 * 1024,
    int memoryCapacity = 128 * 1024 * 1024,
    int memoryCount = 256,
    String fileExtension = 'img',
    this.maximumBytes = 64 * 1024 * 1024,
    this.isViewer = false,
    this.prefetchWorkers = 2,
    this.loadData,
    this.cancellableLoad,
    this.client,
    this.transform,
    this.keptDirectory,
  }) : _disk = BooruThumbnailDiskCache(directory: directory, capacity: diskCapacity, fileExtension: fileExtension),
       _memory = _MemoryCache(memoryCapacity, memoryCount);

  /// Grid previews: `Caches/BooruThumbnails`, 256 MB on disk. Saved images keep theirs in
  /// [keptDirectory] (`BooruPictures` in the app's container).
  factory BooruImageCache.thumbnails(
    Directory caches, {
    BooruMediaLoader? loadData,
    Future<Uint8List?> Function(Uint8List data)? transform,
    Directory? keptDirectory,
    BooruClient? client,
  }) => BooruImageCache(
    directory: BooruThumbnailDiskCache.defaultDirectory(caches),
    loadData: loadData,
    transform: transform,
    fileExtension: 'png',
    keptDirectory: keptDirectory,
    client: client,
  );

  /// Viewer originals: `Caches/BooruViewerImages`, 512 MB on disk, a few in memory.
  factory BooruImageCache.viewer(Directory caches, {BooruMediaLoader? loadData, BooruClient? client}) => BooruImageCache(
    directory: Directory('${caches.path}/BooruViewerImages'),
    diskCapacity: 512 * 1024 * 1024,
    memoryCapacity: 48 * 1024 * 1024,
    memoryCount: 6,
    fileExtension: 'media',
    maximumBytes: 128 * 1024 * 1024,
    isViewer: true,
    loadData: loadData,
    client: client,
  );

  static BooruImageCache? sharedThumbnails;
  static BooruImageCache? sharedViewer;

  final BooruThumbnailDiskCache _disk;
  final _MemoryCache _memory;
  final BooruMediaLoader? loadData;
  final BooruCancellableLoader? cancellableLoad;

  /// Saved images keep their thumbnail here for good, never cleared for space, and out of the
  /// device's backup: it can be downloaded again, it just should not have to be. Null keeps none.
  final Directory? keptDirectory;

  /// Whether an image is saved, so its thumbnail is kept. Set once the library is open.
  bool Function(String serverID, int postID) isSaved = (_, _) => false;

  /// Sixteen downloads at once, the newest first, so the cells on screen come before ones scrolled
  /// past. A website hears from the app no faster than `SiteCooldown` paces it (16 a second); this
  /// only bounds how many wait on the network together. At six, a first screen of 30 thumbnails
  /// took five round trips on a 200 ms network; at sixteen it takes two.
  static const concurrentDownloads = 16;
  final gate = LoadGate(limit: concurrentDownloads);

  /// The client whose connection and profile downloads use; [BooruClient.shared] without one.
  final BooruClient? client;
  final int maximumBytes;
  final bool isViewer;
  final int prefetchWorkers;

  /// Prepares what the cache keeps from downloaded bytes, such as a downscaled PNG for the
  /// grid. Null keeps the downloaded bytes; a null result rejects them as undecodable.
  final Future<Uint8List?> Function(Uint8List data)? transform;

  final _inFlight = <String, _Flight>{};
  final _prefetchQueue = Queue<(String, String, BooruServer)>();
  final _prefetchKeys = <String>{};
  var _activePrefetches = 0;
  var _generation = 0;
  var _prefetchGeneration = 0;

  BooruClient get _client => client ?? BooruClient.shared;

  static String cacheKey(String url, BooruServer server) => '${server.canonicalAddress}:${server.id}:$url';

  Uint8List? cached(String url, BooruServer server) => _memory[cacheKey(url, server)];

  /// Downloads in progress that consumers share, for tests.
  int get inFlightCount => _inFlight.length;

  /// A saved image's kept thumbnail, named by the server and the image, not its address.
  File? keptFile(BooruPost post) => keptFileNamed(post.id);

  File? keptFileNamed(String id) {
    final directory = keptDirectory;
    return directory == null ? null : File('${directory.path}/${keptName(id)}');
  }

  /// `sha256("<server>:<image>").img`, as iOS names them.
  static String keptName(String id) => '${sha256.convert(utf8.encode(id))}.img';

  void _keep(Uint8List data, BooruPost post) {
    final file = keptFile(post);
    if (file == null) return;
    try {
      if (file.existsSync()) return;
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(data, flush: true);
    } on Object {
      // Kept the next time it is shown.
    }
  }

  /// Removes kept thumbnails of images no longer saved, however they left (a folder deleted, a
  /// change from another device). [saved] holds "server:image" names, as the library writes them.
  Future<void> pruneKept(Set<String> saved) async {
    final directory = keptDirectory;
    if (directory == null) return;
    final keep = {for (final id in saved) keptName(id)};
    try {
      if (!await directory.exists()) return;
      await for (final entry in directory.list()) {
        if (entry is File && !keep.contains(entry.uri.pathSegments.last)) await entry.delete();
      }
    } on Object {
      // Tidied at the next launch.
    }
  }

  /// Lets go of a kept thumbnail when its image leaves the library.
  void release(BooruPost post) {
    final file = keptFile(post);
    if (file == null) return;
    unawaited(file.delete().then<void>((_) {}, onError: (_) {}));
  }

  /// [post] names the image, so a saved one keeps its thumbnail for good. A cell that leaves calls
  /// [cancel] off; when every cell waiting for a download has gone, the download is cancelled.
  Future<Uint8List> load(String url, BooruServer server, {BooruPost? post, LoadCancel? cancel}) async {
    final key = cacheKey(url, server);
    final kept = post != null && keptDirectory != null && isSaved(post.serverID, post.postID) ? post : null;
    final memory = _memory[key];
    if (memory != null) {
      if (kept != null && !(keptFile(kept)?.existsSync() ?? true)) _keep(memory, kept);
      return memory;
    }
    cancel?.check();
    var flight = _inFlight[key];
    if (flight == null) {
      final captured = _generation;
      final stop = LoadCancel();
      // A shared load survives cell reuse and feeds both memory and disk caches.
      final task = () async {
        try {
          // An image in a connected folder is read where it is, never copied into the disk cache.
          if (LocalFolders.isServer(server.baseURL)) {
            final data = await _readFolder(url);
            if (captured != _generation) throw const BooruError(BooruErrorKind.invalidResponse);
            _memory.put(key, data);
            return data;
          }
          // A downloaded image is read from the device; the website only when its file is gone.
          final local = isViewer ? await _readDownloaded(url) : null;
          if (local != null && captured == _generation) {
            _memory.put(key, local);
            return local;
          }
          // A saved image's own copy first, then the cache; both read off the frame.
          final keptCopy = kept == null ? null : await _readKept(kept);
          if (keptCopy != null && _valid(keptCopy) && captured == _generation) {
            _memory.put(key, keptCopy);
            return keptCopy;
          }
          final disk = await _disk.readAsync(key);
          if (disk != null && captured == _generation) {
            if (_valid(disk)) {
              _memory.put(key, disk);
              if (kept != null) _keep(disk, kept);
              return disk;
            }
            _disk.remove(key);
          }
          // Viewer originals are opened one by one; grid pictures wait their turn at the gate.
          final downloaded = isViewer ? await _download(url, server, stop) : await gate.run(() => _download(url, server, stop), cancel: stop);
          stop.check();
          final data = transform == null ? downloaded : await transform!(downloaded);
          if (data == null || captured != _generation) throw const BooruError(BooruErrorKind.invalidResponse);
          _memory.put(key, data);
          _disk.write(data, key);
          if (kept != null) _keep(data, kept);
          return data;
        } finally {
          if (identical(_inFlight[key]?.cancel, stop)) _inFlight.remove(key);
        }
      }();
      // Nobody may be waiting when it fails.
      task.ignore();
      flight = _inFlight[key] = _Flight(task, stop);
    }
    final waiting = flight;
    waiting.waiters++;
    try {
      if (cancel == null) return await waiting.future;
      return await Future.any([
        waiting.future,
        cancel.whenCancelled.then<Uint8List>((_) => throw const LoadCancelled()),
      ]);
    } finally {
      _leave(key, waiting);
    }
  }

  /// A cell stops waiting. The last one to go cancels a download no one still wants.
  void _leave(String key, _Flight flight) {
    flight.waiters--;
    if (flight.waiters > 0) return;
    flight.cancel.cancel();
    if (identical(_inFlight[key], flight)) _inFlight.remove(key);
  }

  Future<Uint8List?> _readDownloaded(String url) async {
    final address = Uri.tryParse(url);
    final path = address == null ? null : DownloadedPosts.file(address);
    if (path == null) return null;
    try {
      final data = await File(path).readAsBytes();
      return _valid(data) ? data : null;
    } on Object {
      return null;
    }
  }

  Future<Uint8List> _readFolder(String url) async {
    final file = await LocalFolders.fileFor(url);
    if (file == null) throw const BooruError(BooruErrorKind.invalidResponse);
    final small = isViewer ? null : await LocalFolders.files.thumbnail(file);
    if (small != null) return small;
    final data = await LocalFolders.files.read(file);
    final transform = this.transform;
    final prepared = transform == null ? data : await transform(data);
    if (prepared == null) throw const BooruError(BooruErrorKind.invalidResponse);
    return prepared;
  }

  Future<Uint8List?> _readKept(BooruPost post) async {
    final file = keptFile(post);
    try {
      return file != null && await file.exists() ? await file.readAsBytes() : null;
    } on Object {
      return null;
    }
  }

  bool _valid(Uint8List data) => BooruMediaType.isImage(data);

  Future<Uint8List> _download(String url, BooruServer server, LoadCancel cancel) async {
    cancel.check();
    final Uint8List data;
    final loadData = this.loadData;
    final cancellableLoad = this.cancellableLoad;
    if (cancellableLoad != null) {
      data = await cancellableLoad(url, server, cancel);
    } else if (loadData != null) {
      data = await loadData(url, server);
    } else if (BooruWebTransport.prefersBrowser(server)) {
      // The server answers direct requests with a browser check, so a direct try only adds a round trip.
      data = await BooruWebTransport.imageData(url, server);
    } else {
      final target = Uri.tryParse(url);
      if (target == null || target.scheme != 'https' || target.userInfo.isNotEmpty) throw const BooruError(BooruErrorKind.invalidServer);
      try {
        final request = BooruRequest(target);
        _client.session.prepare(request, server);
        final response = await _client.send(request, publicMedia: true, limit: maximumBytes, cancel: cancel);
        if (isViewer && server.engine == BooruEngine.danbooru && response.statusCode == 451) throw BooruPostAccessError.removed;
        if (BooruWebTransport.isAvailable && BooruClient.needsBrowser(response.data, response.statusCode)) BooruWebTransport.directChallenged(server);
        if (response.statusCode < 200 || response.statusCode >= 300 || !_valid(response.data)) {
          final restriction = isViewer ? BooruPostAccessError.detect(response.data, server) : null;
          if (restriction != null) throw restriction;
          throw const BooruError(BooruErrorKind.invalidResponse);
        }
        return response.data;
      } catch (error) {
        // A paused website is not asked another way either.
        if (error is BooruPostAccessError || error is LoadCancelled || error is SiteRefusing || !BooruWebTransport.hasSession(server)) rethrow;
        data = await BooruWebTransport.imageData(url, server);
      }
    }
    if (data.length > maximumBytes || !_valid(data)) {
      final restriction = isViewer ? BooruPostAccessError.detect(data, server) : null;
      if (restriction != null) throw restriction;
      throw const BooruError(BooruErrorKind.invalidResponse);
    }
    return data;
  }

  /// Loads ahead of the visible cells, two at a time. A fast fling replaces obsolete
  /// lookahead: at most 24 addresses wait.
  void prefetch(List<(String, BooruServer)> items) {
    for (final (url, server) in items) {
      final key = cacheKey(url, server);
      if (_memory[key] != null || _inFlight.containsKey(key) || !_prefetchKeys.add(key)) continue;
      _prefetchQueue.add((key, url, server));
    }
    while (_prefetchQueue.length > 24) {
      _prefetchKeys.remove(_prefetchQueue.removeFirst().$1);
    }
    _startPrefetches();
  }

  void _startPrefetches() {
    while (_activePrefetches < prefetchWorkers && _prefetchQueue.isNotEmpty) {
      final (key, url, server) = _prefetchQueue.removeFirst();
      final captured = _prefetchGeneration;
      _activePrefetches += 1;
      load(url, server).then<void>((_) {}, onError: (_) {}).whenComplete(() {
        if (captured == _prefetchGeneration) _prefetchKeys.remove(key);
        _activePrefetches -= 1;
        _startPrefetches();
      });
    }
  }

  /// Drops waiting lookahead. Loads already running keep their slots until they finish,
  /// since a visible cell may share them.
  void cancelPrefetch() {
    _prefetchGeneration += 1;
    _prefetchQueue.clear();
    _prefetchKeys.clear();
  }

  /// Number of lookahead loads running, for tests.
  int get activePrefetches => _activePrefetches;

  /// Completes once downloaded copies started so far are on disk (for tests and relaunch).
  Future<void> get idle => _disk.idle;

  /// Reads the disk cache's index on another isolate, so the first image needs no folder scan on the main thread.
  Future<void> prepare() => _disk.prepare();

  Future<void> clear() async {
    _generation += 1;
    for (final flight in _inFlight.values) {
      flight.cancel.cancel();
    }
    _inFlight.clear();
    cancelPrefetch();
    _memory.clear();
    _disk.clear();
  }
}

/// Saves image-mode media for the download queue, with the server's browser profile.
class BooruMediaDownloader implements BooruMediaDownloading {
  BooruMediaDownloader({this.source, this.connection});

  final BooruProviding? source;

  /// The client whose connection and profile downloads use; [BooruClient.shared] without one.
  final BooruClient? connection;
  BooruClient get client => connection ?? BooruClient.shared;

  @override
  Future<BooruPost> details(BooruServer server, BooruPost post) => (source ?? client).details(server, post);

  @override
  Future<String> download(
    Uri url, {
    required BooruServer server,
    required BooruPost post,
    required Directory folder,
    void Function(double fraction)? progress,
  }) async {
    if (url.scheme != 'https') throw const BooruError(BooruErrorKind.invalidResponse);
    try {
      return await _downloadMedia(url, server, post, folder, progress);
    } catch (error) {
      if (post.isVideo) {
        if (!BooruWebTransport.isAvailable) rethrow;
        return _downloadVideoInBrowser(url, server, post, folder, progress);
      }
      if (!BooruWebTransport.hasSession(server)) rethrow;
      final data = await BooruWebTransport.imageData(url.toString(), server);
      final ext = BooruMediaType.imageExtension(data);
      if (ext == null) throw ContentError.unsupportedFormat;
      final name = '${post.postID}.$ext';
      await File('${folder.path}/$name').writeAsBytes(data, flush: true);
      return name;
    }
  }

  /// A server that refuses the app's own connection still serves the validated page; the page
  /// streams the video into the file piece by piece.
  Future<String> _downloadVideoInBrowser(Uri url, BooruServer server, BooruPost post, Directory folder, void Function(double fraction)? progress) async {
    await folder.create(recursive: true);
    final temporary = File('${folder.path}/.${post.postID}.download');
    try {
      final type = await BooruWebTransport.download(url.toString(), server, temporary, progress: progress);
      if (type.isNotEmpty && !type.toLowerCase().startsWith('video/')) throw const BooruError(BooruErrorKind.invalidResponse);
    } catch (_) {
      await temporary.delete().catchError((_) => temporary);
      rethrow;
    }
    final destination = File('${folder.path}/${post.postID}.${post.fileExtension.toLowerCase()}');
    if (await destination.exists()) await destination.delete();
    await temporary.rename(destination.path);
    return destination.uri.pathSegments.last;
  }

  Future<String> _downloadMedia(Uri url, BooruServer server, BooruPost post, Directory folder, void Function(double fraction)? progress) async {
    final request = BooruRequest(url);
    client.session.prepare(request, server);
    final (head, reply) = await client.open(request, publicMedia: true);
    if (head.statusCode < 200 || head.statusCode >= 300) {
      reply.abort?.call();
      throw const BooruError(BooruErrorKind.invalidResponse);
    }
    final total = int.tryParse(head.headers['content-length']?.firstOrNull ?? '') ?? -1;
    await folder.create(recursive: true);
    final temporary = File('${folder.path}/.${post.postID}.download');
    final sink = temporary.openWrite();
    var received = 0;
    final prefix = BytesBuilder(copy: false);
    try {
      await for (final chunk in reply.body.timeout(const Duration(seconds: 60))) {
        if (prefix.length < 64) prefix.add(chunk.take(64 - prefix.length).toList());
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) progress?.call(received / total);
      }
      await sink.close();
    } on TimeoutException {
      await sink.close();
      await temporary.delete().catchError((_) => temporary);
      throw const NetworkError(NetworkErrorCode.timedOut);
    } on IOException catch (error) {
      await sink.close();
      await temporary.delete().catchError((_) => temporary);
      throw IoHttpFetcher.networkError(error);
    }
    final String ext;
    if (post.isVideo) {
      final type = head.headers['content-type']?.firstOrNull?.toLowerCase() ?? '';
      if (!type.startsWith('video/')) {
        await temporary.delete();
        throw const BooruError(BooruErrorKind.invalidResponse);
      }
      ext = post.fileExtension.toLowerCase();
    } else {
      final sniffed = BooruMediaType.imageExtension(prefix.takeBytes());
      if (sniffed == null) {
        await temporary.delete();
        throw ContentError.unsupportedFormat;
      }
      ext = sniffed;
    }
    final name = '${post.postID}.$ext';
    final destination = File('${folder.path}/$name');
    if (await destination.exists()) await destination.delete();
    await temporary.rename(destination.path);
    return name;
  }
}
