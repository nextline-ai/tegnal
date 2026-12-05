import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../content/manga_urls.dart' show ContentPreferences;
import '../support/web_client.dart';
import '../support/sql_database.dart';
import '../support/swift_json.dart';
import 'video_hls_download.dart';
import 'video_models.dart';
import 'video_playback.dart';
import 'video_sources.dart';
import 'video_store.dart';
import 'video_thumbnail_cache.dart';
import '../usage/usage_ledger.dart';
import '../usage/usage_recorder.dart';

enum VideoDownloadState { waiting, loading, done, failed }

/// A video kept on the device to watch without a connection.
class VideoDownload {
  VideoDownload({required this.item, required this.state, this.height = 0, this.bytes = 0, required this.addedAt});
  final VideoItem item;
  VideoDownloadState state;

  /// The picture height of the file kept, once known.
  int height;
  int bytes;

  /// Seconds since 1970.
  final double addedAt;
  String get id => item.id;
}

/// Fetches one file to [destination], reporting how far it has come; answers its size.
typedef VideoFileFetch = Future<int> Function(Uri url, Map<String, String> headers, File destination, void Function(double progress) report);

/// Keeps one HLS stream (a master or media playlist) at [stem] plus the extension its pieces need,
/// no taller than [limit]; answers its size and extension.
typedef VideoStreamFetch = Future<VideoKeptStream> Function(
  Uri url,
  Map<String, String> headers,
  String stem,
  int limit,
  void Function(double progress) report,
);

/// Offline videos, ported from `VideoDownloads.swift`. One file is fetched at a time over one connection,
/// with a pause before the next, the way the downloaders this was modelled on (yt-dlp's default) treat the
/// website: a download is one read of the video's page, one read of its file list, and the file itself.
///
/// A download is a plain mp4 from the website's own file list, or the HLS stream joined into one file
/// (`.ts`, or `.mp4` for fMP4 pieces; iOS keeps a `.movpkg`) when the website's plain files are small or
/// refused; which one is chosen per website ([VideoDownloadPreferences.downloadsHLS], on by default for the
/// kinds of website that need it). They live in the app's support folder, outside the library database,
/// backups and sync.
class VideoDownloads extends ChangeNotifier {
  VideoDownloads({SqlDatabase? database, Directory? directory, VideoFileFetch? fetch, VideoStreamFetch? fetchStream})
    : directory = directory ?? Directory('${Directory.systemTemp.path}/VideoDownloads'),
      _fetch = fetch ?? _fetchFile,
      _fetchStream = fetchStream ?? _fetchHLS {
    if (database != null) attach(database);
  }

  static VideoDownloads shared = VideoDownloads();

  List<VideoDownload> entries = [];

  /// How far the file being fetched has come, 0 to 1.
  double progress = 0;
  SqlDatabase? _database;
  Map<String, int> _byID = {};
  Future<void>? _worker;
  int _generation = 0;
  VideoProviding? _source;
  VideoProviding get source => _source ?? VideoSources.current;
  set source(VideoProviding value) => _source = value;
  final Directory directory;
  final VideoFileFetch _fetch;
  final VideoStreamFetch _fetchStream;

  /// The wait between two files; tests wait no time.
  Duration pause = const Duration(seconds: 2);

  /// A download finished (with the page's tags): Saved keeps it in Downloads when it is saved nowhere else.
  void Function(VideoItem item)? finishedDownload;

  /// A download was deleted or cancelled: its video leaves Downloads.
  void Function(VideoItem item)? deletedDownload;

  static void migrate(SqlDatabase db) => db.execute(
    'CREATE TABLE video_downloads(id TEXT PRIMARY KEY, payload BLOB NOT NULL, state TEXT NOT NULL, height INTEGER NOT NULL, bytes INTEGER NOT NULL, added_at REAL NOT NULL)',
  );

  void attach(SqlDatabase database) {
    _database = database;
    reload();
  }

  void reload() {
    final db = _database;
    if (db == null) return;
    try {
      entries = [
        for (final row in db.rows('SELECT payload, state, height, bytes, added_at FROM video_downloads ORDER BY added_at DESC'))
          if (_item(row['payload']) case final item?)
            VideoDownload(
              item: item,
              // A fetch cut short by the app closing starts over.
              state: switch (VideoDownloadState.values.where((state) => state.name == row['state']).firstOrNull ?? VideoDownloadState.failed) {
                VideoDownloadState.loading => VideoDownloadState.waiting,
                final state => state,
              },
              height: row['height'] as int? ?? 0,
              bytes: row['bytes'] as int? ?? 0,
              addedAt: (row['added_at'] as num).toDouble(),
            ),
      ];
    } on Object {
      entries = [];
    }
    // A file that has gone missing is no download.
    for (final entry in entries) {
      if (entry.state == VideoDownloadState.done && _kept(entry.item) == null) entry.state = VideoDownloadState.failed;
    }
    _index();
    if (entries.any((entry) => entry.state == VideoDownloadState.waiting)) run();
  }

  static VideoItem? _item(Object? data) {
    if (data is! List<int>) return null;
    try {
      return VideoItem.fromJson(decodeJsonObject(data));
    } on Object {
      return null;
    }
  }

  void _index() {
    _byID = {};
    for (final (index, entry) in entries.indexed) {
      _byID.putIfAbsent(entry.id, () => index);
    }
    notifyListeners();
  }

  // MARK: Reading

  VideoDownload? download(VideoItem item) => _byID[item.id] == null ? null : entries[_byID[item.id]!];

  /// The chosen website's downloads, as Saved lists them.
  List<VideoDownload> get shown => entries.where((entry) => VideoStore.shared.inScope(entry.item)).toList();
  List<VideoDownload> get finished => entries.where((entry) => entry.state == VideoDownloadState.done).toList();
  int get totalBytes => finished.fold(0, (total, entry) => total + entry.bytes);

  File file(VideoItem item) {
    final name = item.id.replaceAll(RegExp(r'[^A-Za-z0-9]'), '_');
    return File('${directory.path}/$name.mp4');
  }

  /// Where a video kept from transport-stream HLS pieces lives (fMP4 pieces become [file]'s `.mp4`).
  File streamFile(VideoItem item) => File('${_stem(item)}.ts');

  String _stem(VideoItem item) {
    final path = file(item).path;
    return path.substring(0, path.length - '.mp4'.length);
  }

  /// The kept file, whichever of the two is on the device.
  File? _kept(VideoItem item) => [file(item), streamFile(item)].where((file) => file.existsSync()).firstOrNull;

  /// The kept file, when the video is fully on the device.
  File? localFile(VideoItem item) {
    if (download(item)?.state != VideoDownloadState.done) return null;
    return _kept(item);
  }

  /// Whether the video is whole on the device: Saved marks it, and it plays from the device.
  bool isDownloaded(VideoItem item) => download(item)?.state == VideoDownloadState.done;

  /// How much of an unfinished download has come, 0...1; null when none is under way.
  double? unfinishedProgress(VideoItem item) => switch (download(item)?.state) {
    VideoDownloadState.loading => progress,
    VideoDownloadState.waiting || VideoDownloadState.failed => 0,
    VideoDownloadState.done || null => null,
  };

  /// Whether an unfinished download stopped (failed) rather than running or waiting its turn.
  bool isStalled(VideoItem item) => download(item)?.state == VideoDownloadState.failed;

  /// Ties the downloads to the library's Downloads folder: a finished download saved nowhere goes in, a
  /// deleted download comes out, and a video deleted from Downloads takes its download along. Downloads
  /// finished before the folder existed are brought in once.
  void connect(VideoStore store) {
    store.isDownloaded = isDownloaded;
    store.deleteDownload = remove;
    finishedDownload = store.keepDownloaded;
    deletedDownload = store.leaveDownloads;
    store.adoptDownloads([for (final entry in finished) entry.item]);
  }

  // MARK: Changing

  /// Queues a video. One already kept or waiting is left as it is; a failed one is tried again.
  void add(VideoItem original, {double? at}) {
    final item = VideoStore.shared.stamped(original);
    final existing = download(item);
    if (existing != null && existing.state != VideoDownloadState.failed) return;
    entries.removeWhere((entry) => entry.id == item.id);
    entries.insert(0, VideoDownload(item: item, state: VideoDownloadState.waiting, addedAt: at ?? DateTime.now().millisecondsSinceEpoch / 1000));
    _index();
    _persist(entries.first);
    VideoThumbnailCache.shared?.keep(item);
    run();
  }

  void remove(VideoItem item) {
    final existing = download(item);
    if (existing == null) return;
    final wasLoading = existing.state == VideoDownloadState.loading;
    entries.removeWhere((entry) => entry.id == item.id);
    _index();
    _write((db) => db.execute('DELETE FROM video_downloads WHERE id = ?', [item.id]));
    _delete(file(item));
    _delete(streamFile(item));
    if (wasLoading) {
      _cancelActive();
      _generation++;
      _worker = null;
      progress = 0;
      run();
    }
    deletedDownload?.call(existing.item);
  }

  void removeAll() {
    _cancelActive();
    _generation++;
    _worker = null;
    progress = 0;
    final removed = [for (final entry in entries) entry.item];
    entries = [];
    _index();
    _write((db) => db.execute('DELETE FROM video_downloads'));
    try {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    } on Object {
      // What could not be removed now is removed with the next delete.
    }
    for (final item in removed) {
      deletedDownload?.call(item);
    }
  }

  static void _delete(File file) {
    try {
      if (file.existsSync()) file.deleteSync();
    } on Object {
      // Removed with the folder later.
    }
  }

  void _set(String id, void Function(VideoDownload entry) change) {
    final index = _byID[id];
    if (index == null) return;
    change(entries[index]);
    _persist(entries[index]);
    notifyListeners();
  }

  void _persist(VideoDownload entry) => _write(
    (db) => db.execute('INSERT OR REPLACE INTO video_downloads VALUES (?, ?, ?, ?, ?, ?)', [
      entry.id,
      encodeJson(entry.item.toJson()),
      entry.state.name,
      entry.height,
      entry.bytes,
      entry.addedAt,
    ]),
  );

  void _write(void Function(SqlDatabase db) work) {
    try {
      _database?.write(work);
    } on Object {
      // The list on screen stays as changed.
    }
  }

  // MARK: Fetching

  /// The picture height to keep: the tallest file no taller than the limit, or the smallest there is.
  static VideoStream? pick(List<VideoStream> streams, int limit) {
    final files = streams.where((stream) => stream.kind == VideoStreamKind.mp4).toList()..sort((a, b) => b.height.compareTo(a.height));
    return files.where((stream) => limit <= 0 || stream.height <= limit).firstOrNull ?? files.lastOrNull;
  }

  /// The HLS stream to keep: the tallest no taller than the limit, or the smallest there is; a master
  /// playlist (height 0) only when nothing else is listed.
  static VideoStream? pickStream(List<VideoStream> streams, int limit) {
    final hls = streams.where((stream) => stream.kind == VideoStreamKind.hls).toList();
    final sized = hls.where((stream) => stream.height > 0).toList()..sort((a, b) => b.height.compareTo(a.height));
    return sized.where((stream) => limit <= 0 || stream.height <= limit).firstOrNull ?? sized.lastOrNull ?? hls.firstOrNull;
  }

  /// Whether the website's downloads keep the HLS stream rather than a plain file.
  static bool prefersStream(VideoProviding source) {
    if (source is! VideoSiteClient) return false;
    final site = VideoStore.shared.selectedSite;
    return VideoDownloadPreferences.downloadsHLS(site?.id, site?.engine ?? source.engine);
  }

  /// Fetches the waiting videos, oldest first, one after another.
  void run() {
    if (_worker != null) return;
    final generation = _generation;
    _worker = () async {
      await VideoNetwork.refresh();
      while (generation == _generation) {
        final next = entries.lastWhere((entry) => entry.state == VideoDownloadState.waiting, orElse: () => _none);
        if (identical(next, _none)) break;
        // On mobile data the list waits for Wi-Fi, unless Settings says otherwise.
        if (VideoDownloadPreferences.onWiFiOnly && (VideoNetwork.isExpensive || VideoNetwork.isConstrained)) break;
        await _fetchOne(next.item, generation);
        if (generation != _generation) break;
        await Future<void>.delayed(pause);
      }
      if (generation == _generation) _worker = null;
    }();
  }

  static final _none = VideoDownload(
    item: VideoItem(key: '', title: ''),
    state: VideoDownloadState.failed,
    addedAt: 0,
  );

  Future<void> _fetchOne(VideoItem item, int generation) async {
    _set(item.id, (entry) => entry.state = VideoDownloadState.loading);
    progress = 0;
    try {
      final detail = await source.detail(item.key);
      await directory.create(recursive: true);
      void report(double value) {
        if (generation != _generation) return;
        progress = value;
        notifyListeners();
      }

      final limit = VideoDownloadPreferences.quality;
      final files = prefersStream(source) ? <VideoStream>[] : await source.files(detail);
      final VideoStream stream;
      final int bytes;
      if (pick(files, limit) case final plain?) {
        stream = plain;
        bytes = await _fetch(Uri.parse(stream.url), source.playbackHeaders, file(item), report);
      } else if (pickStream(detail.streams, limit) case final hls?) {
        // No plain file (or the website keeps its streams better): the HLS stream itself is kept.
        stream = hls;
        bytes = (await _fetchStream(Uri.parse(hls.url), source.playbackHeaders, _stem(item), limit, report)).bytes;
      } else {
        throw VideoError.unreadable;
      }
      if (_byID[item.id] == null || generation != _generation) {
        _delete(file(item));
        _delete(streamFile(item));
        return;
      }
      _set(item.id, (entry) {
        entry.state = VideoDownloadState.done;
        entry.height = stream.height;
        entry.bytes = bytes;
      });
      UsageRecorder.shared.add(UsageKind.downloads, UsageArea.video);
      // Kept with the page's tags, so a search of Saved finds it in Downloads.
      var kept = download(item)?.item ?? item;
      if (kept.tags == null) {
        kept = kept.copy()
          ..tags = [...detail.tags]
          ..categories = [for (final category in detail.categories) category.name];
      }
      finishedDownload?.call(kept);
    } on Object {
      if (generation != _generation) return;
      _set(item.id, (entry) => entry.state = VideoDownloadState.failed);
    }
    progress = 0;
    notifyListeners();
  }

  /// Cancels the file being fetched, called when that download is taken away, so a new one never
  /// runs beside it.
  static void Function()? _active;

  static void _cancelActive() {
    _active?.call();
    _active = null;
  }

  /// One HLS stream joined into one file ([VideoHLSDownloader]), on the same website stack as plain files.
  static Future<VideoKeptStream> _fetchHLS(Uri url, Map<String, String> headers, String stem, int limit, void Function(double progress) report) async {
    final cancel = VideoDownloadCancel();
    void stop() => cancel.cancel();
    _active = stop;
    try {
      return await VideoHLSDownloader().download(url.toString(), headers, stem: stem, limit: limit, report: report, cancel: cancel);
    } finally {
      if (_active == stop) _active = null;
    }
  }

  /// One plain download, moved into place when whole. It goes out on the app's website stack
  /// (`WebClient`: Cronet where the device has it), claiming the desktop browser the pages were read with.
  static Future<int> _fetchFile(Uri url, Map<String, String> headers, File destination, void Function(double progress) report) async {
    var cancelled = false;
    void Function()? abort;
    void cancel() {
      cancelled = true;
      abort?.call();
    }

    _active = cancel;
    final partial = File('${destination.path}.part');
    try {
      final reply = await WebClient.open(url, headers: {'Sec-Fetch-Dest': 'video', ...headers}, layout: WebLayout.desktop);
      abort = reply.abort;
      if (cancelled || reply.statusCode < 200 || reply.statusCode >= 300) {
        reply.abort?.call();
        throw VideoError(VideoErrorKind.http, reply.statusCode);
      }
      final length = reply.headers.entries.where((entry) => entry.key.toLowerCase() == 'content-length').firstOrNull?.value.firstOrNull;
      final total = int.tryParse(length ?? '') ?? -1;
      final sink = partial.openWrite();
      var received = 0;
      try {
        await for (final chunk in reply.body) {
          sink.add(chunk);
          received += chunk.length;
          if (total > 0) report(received / total);
        }
      } finally {
        await sink.close();
      }
      // A cancelled download's body just ends; only a whole file is kept.
      if (cancelled || (total > 0 && received < total)) throw const VideoError(VideoErrorKind.http);
      if (destination.existsSync()) destination.deleteSync();
      await partial.rename(destination.path);
      return destination.lengthSync();
    } catch (_) {
      _delete(partial);
      rethrow;
    } finally {
      abort?.call();
      if (_active == cancel) _active = null;
    }
  }
}

/// Download choices, kept under the iOS app's keys.
abstract final class VideoDownloadPreferences {
  /// Whether a website's downloads keep its HLS stream (joined into one file) instead of a plain file.
  /// On by default for the kinds of website whose plain files are small or refused.
  static bool downloadsHLS(String? site, VideoEngine engine) {
    if (site == null) return engine.capabilities.downloadsHLS;
    return ContentPreferences.defaults.boolean('video.download.hls.$site') ?? engine.capabilities.downloadsHLS;
  }

  static void setDownloadsHLS(bool value, String site) => ContentPreferences.defaults.set('video.download.hls.$site', value);

  /// The tallest picture to keep offline.
  static int get quality => ContentPreferences.defaults.integerOrNull('video.download.quality') ?? 720;
  static set quality(int value) => ContentPreferences.defaults.set('video.download.quality', value);

  static bool get onWiFiOnly => ContentPreferences.defaults.boolean('video.download.wifi') ?? true;
  static set onWiFiOnly(bool value) => ContentPreferences.defaults.set('video.download.wifi', value);
}
