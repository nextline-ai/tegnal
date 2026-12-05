import 'dart:async';
import 'dart:math' as math;

import 'package:characters/characters.dart';
import 'package:flutter/foundation.dart';

import '../storage/folder_palette.dart';
import '../support/privacy_settings.dart';
import '../support/sql_database.dart';
import '../support/swift_json.dart';
import '../sync/library_sync_record.dart';
import '../content/manga_urls.dart' show ContentPreferences;
import 'tube_client.dart';
import 'tube_parser.dart';
import 'video_models.dart';
import 'video_sources.dart';
import '../usage/usage_ledger.dart';
import '../usage/usage_recorder.dart';

/// A video kept in the library, in a folder or in none.
class VideoSaved {
  VideoSaved({required this.item, required this.savedAt, required this.folderID});
  final VideoItem item;

  /// Seconds since 1970.
  final double savedAt;
  String folderID;
  String get id => item.id;
}

class VideoFolder {
  VideoFolder({required this.id, required this.name, required this.position, this.color = FolderPalette.blue, this.site = ''});

  /// Saved videos filed nowhere: shown as a folder, as the other libraries show theirs.
  static const unfiledID = '';

  /// Downloaded videos saved nowhere else: shown as a folder while it holds any, as comics keeps its
  /// Downloads folder. It has no row of its own; a video is in it by this folder id.
  static const downloadsID = 'downloads';
  final String id;
  String name;
  int position;
  int color;

  /// The website the folder belongs to; empty for a global one, shown whichever website is chosen.
  String site;
  bool get isGlobal => site.isEmpty;
  bool get isUnfiled => id == unfiledID;
  bool get isDownloads => id == downloadsID;
  VideoFolder recolored(int color) => VideoFolder(id: id, name: name, position: position, color: color, site: site);
}

enum VideoTopicKind { tag, category, search }

/// Something kept in the Tags tab to open again: a tag, one of the website's categories, or a search.
class VideoTopic {
  const VideoTopic({required this.kind, required this.name, this.ref = ''});
  final VideoTopicKind kind;
  final String name;

  /// A category's number on the website; empty otherwise.
  final String ref;
  String get id => '${kind.name}:${name.toLowerCase()}';

  factory VideoTopic.fromJson(JsonObject json) => VideoTopic(
    kind: VideoTopicKind.values.where((kind) => kind.name == json.string('kind')).firstOrNull ?? (throw SwiftJsonError('Unknown topic kind')),
    name: json.string('name'),
    ref: json.string('ref'),
  );
  JsonObject toJson() => {'kind': kind.name, 'name': name, 'ref': ref};

  @override
  bool operator ==(Object other) => other is VideoTopic && other.kind == kind && other.name == name && other.ref == ref;
  @override
  int get hashCode => Object.hash(kind, name, ref);
}

enum VideoInterestKind { person, category, tag }

/// What the person keeps coming back to, learned on this device from what they watch.
class VideoInterest {
  VideoInterest({required this.kind, required this.name, this.payload, required this.weight});
  final VideoInterestKind kind;
  final String name;

  /// A person as the website names them, or a category.
  Uint8List? payload;
  double weight;
  String get id => '${kind.name}:${name.toLowerCase()}';
}

/// A video that was played, and where it was left.
class VideoWatch {
  VideoWatch({required this.item, required this.watchedAt, required this.position, required this.duration});
  final VideoItem item;

  /// Seconds since 1970.
  final double watchedAt;
  final double position;
  final double duration;
  String get id => item.id;
  double get fraction => duration > 0 ? (position / duration).clamp(0.0, 1.0) : 0;

  /// Seen to the end, or near enough that starting over is what is wanted.
  bool get finished => duration > 0 && (position >= duration - 15 || fraction >= 0.95);

  /// Worth offering to carry on with: started, and not finished.
  bool get resumable => position >= 10 && !finished;
}

/// Video mode's library, ported from `VideoStore.swift`: saved videos and their folders, what was watched
/// and where each was left, what plays next, the people followed and past searches. Kept in the image
/// database (`booru.sqlite`), so sync and backups carry it. Everything is read into memory once; the lists
/// are a person's own, never large.
class VideoStore extends ChangeNotifier {
  VideoStore({SqlDatabase? database}) {
    if (database != null) attach(database);
  }

  /// The app's library, attached to the image database at launch.
  static VideoStore shared = VideoStore();

  static const historyLimit = 500;
  static const searchLimit = 50;

  SqlDatabase? _database;

  /// Everything kept, from every website.
  List<VideoSaved> allSaved = [];
  List<VideoFolder> allFolders = [];
  List<VideoWatch> allHistory = [];
  List<VideoItem> allQueue = [];

  /// What the chosen website's library holds. Each connected website keeps its own saved videos,
  /// folders, history and Up Next, as each image server keeps its own; folders made global show
  /// under every one.
  List<VideoSaved> get saved => allSaved.where((entry) => inScope(entry.item)).toList();
  List<VideoFolder> get folders => allFolders.where((folder) => folder.site.isEmpty || sites.isEmpty || folder.site == selectedSite?.id).toList();
  List<VideoWatch> get history => allHistory.where((watch) => inScope(watch.item)).toList();
  List<VideoItem> get queue => allQueue.where(inScope).toList();

  bool inScope(VideoItem item) => item.origin == null || sites.isEmpty || item.origin == selectedSite?.id;

  /// Marks a video as the chosen website's, when it enters the library.
  VideoItem stamped(VideoItem item) {
    if (item.origin != null) return item;
    return item.copy()..origin = selectedSite?.id;
  }

  List<VideoPerson> follows = [];
  List<String> searches = [];
  List<VideoTopic> topics = [];
  List<VideoInterest> interests = [];

  /// The video websites connected, in the person's order, and the one being browsed.
  List<VideoSite> sites = [];
  String get selectedSiteID => ContentPreferences.defaults.string('video.selectedSite') ?? '';
  VideoSite? get selectedSite => sites.where((site) => site.id == selectedSiteID).firstOrNull ?? sites.firstOrNull;

  /// The color of the folder for videos filed nowhere; it has no row of its own.
  int unfiledColor = FolderPalette.blue;

  /// Saved videos, leaving out the ones kept only in Downloads: those are not bookmarked.
  Set<String> _savedIDs = {};

  /// Everything in the saved table, Downloads included.
  Set<String> _keptIDs = {};
  Map<String, VideoWatch> _watchByID = {};

  /// Whether a video is whole on this device. Set where the downloads are known; tests set their own.
  bool Function(VideoItem item) isDownloaded = _never;
  static bool _never(VideoItem item) => false;

  /// Deletes a video's download, when the video is deleted from Downloads.
  void Function(VideoItem item)? deleteDownload;

  /// A video's picture is kept while the library shows it, and let go when it no longer does.
  void Function(VideoItem item)? keepPicture;
  void Function(VideoItem item)? releasePicture;

  static void migrate(SqlDatabase db) {
    db.execute('''
      CREATE TABLE video_saved(id TEXT PRIMARY KEY, payload BLOB NOT NULL, saved_at REAL NOT NULL, folder_id TEXT NOT NULL DEFAULT '');
      CREATE TABLE video_folders(id TEXT PRIMARY KEY, name TEXT NOT NULL, position INTEGER NOT NULL);
      CREATE TABLE video_history(id TEXT PRIMARY KEY, payload BLOB NOT NULL, watched_at REAL NOT NULL, position REAL NOT NULL, duration REAL NOT NULL);
      CREATE TABLE video_queue(id TEXT PRIMARY KEY, payload BLOB NOT NULL, position INTEGER NOT NULL);
      CREATE TABLE video_follows(id TEXT PRIMARY KEY, payload BLOB NOT NULL, followed_at REAL NOT NULL);
      CREATE TABLE video_searches(query TEXT PRIMARY KEY, used_at REAL NOT NULL);
    ''');
  }

  /// Folder colors, the Tags tab's saved names, and what Smart learns from.
  static void migrateLibrary(SqlDatabase db) {
    db.execute('''
      ALTER TABLE video_folders ADD COLUMN color INTEGER NOT NULL DEFAULT ${FolderPalette.blue};
      CREATE TABLE video_topics(id TEXT PRIMARY KEY, payload BLOB NOT NULL, position INTEGER NOT NULL);
      CREATE TABLE video_interests(id TEXT PRIMARY KEY, kind TEXT NOT NULL, name TEXT NOT NULL, payload BLOB, weight REAL NOT NULL, updated_at REAL NOT NULL);
      CREATE TABLE video_settings(key TEXT PRIMARY KEY, value TEXT NOT NULL);
    ''');
  }

  /// Each website keeps its own folders, as each image server does; the ones made before stay global.
  static void migrateFolderSites(SqlDatabase db) => db.execute("ALTER TABLE video_folders ADD COLUMN site TEXT NOT NULL DEFAULT ''");

  /// Connected websites. Videos kept before sites were connected by address are filed under their kind of website.
  static void migrateSites(SqlDatabase db) {
    db.execute('CREATE TABLE video_sites(id TEXT PRIMARY KEY, payload BLOB NOT NULL, position INTEGER NOT NULL)');
    final prefix = '${VideoEngine.tube.name}:';
    for (final table in ['video_saved', 'video_history', 'video_queue', 'video_downloads']) {
      if (!db.tableExists(table)) continue;
      db.execute("UPDATE OR REPLACE $table SET id = ? || substr(id, instr(id, ':') + 1) WHERE id NOT LIKE ? AND instr(id, ':') > 0", [prefix, '$prefix%']);
    }
  }

  void attach(SqlDatabase database) {
    _database = database;
    reload();
  }

  static double _now() => DateTime.now().millisecondsSinceEpoch / 1000;
  static Uint8List payload(Object value) => encodeJson(value);
  static double _real(Object? value) => (value as num).toDouble();

  static T? _decoded<T>(Object? data, T Function(JsonObject json) read) {
    if (data is! List<int>) return null;
    try {
      return read(decodeJsonObject(data));
    } on Object {
      return null;
    }
  }

  /// Reads everything again, after a sync or a restored backup changed the database's rows.
  void reload() {
    final db = _database;
    if (db == null) return;
    try {
      allSaved = [
        for (final row in db.rows('SELECT payload, saved_at, folder_id FROM video_saved ORDER BY saved_at DESC'))
          if (_decoded(row['payload'], VideoItem.fromJson) case final item?)
            VideoSaved(item: item, savedAt: _real(row['saved_at']), folderID: row['folder_id'] as String? ?? ''),
      ];
      allFolders = [
        for (final row in db.rows('SELECT * FROM video_folders ORDER BY position, name'))
          VideoFolder(
            id: row['id']! as String,
            name: row['name']! as String,
            position: row['position']! as int,
            color: row['color']! as int,
            site: row['site'] as String? ?? '',
          ),
      ];
      topics = [for (final data in db.column<Object?>('SELECT payload FROM video_topics ORDER BY position')) ?_decoded(data, VideoTopic.fromJson)];
      interests = [
        for (final row in db.rows('SELECT kind, name, payload, weight FROM video_interests ORDER BY weight DESC'))
          if (VideoInterestKind.values.where((kind) => kind.name == row['kind']).firstOrNull case final kind?)
            VideoInterest(
              kind: kind,
              name: row['name']! as String,
              payload: row['payload'] is List<int> ? Uint8List.fromList(row['payload']! as List<int>) : null,
              weight: _real(row['weight']),
            ),
      ];
      unfiledColor = db.value<int>("SELECT CAST(value AS INTEGER) FROM video_settings WHERE key = 'unfiledColor'") ?? FolderPalette.blue;
      allHistory = [
        for (final row in db.rows('SELECT payload, watched_at, position, duration FROM video_history ORDER BY watched_at DESC'))
          if (_decoded(row['payload'], VideoItem.fromJson) case final item?)
            VideoWatch(item: item, watchedAt: _real(row['watched_at']), position: _real(row['position']), duration: _real(row['duration'])),
      ];
      allQueue = [for (final data in db.column<Object?>('SELECT payload FROM video_queue ORDER BY position')) ?_decoded(data, VideoItem.fromJson)];
      follows = [for (final data in db.column<Object?>('SELECT payload FROM video_follows ORDER BY followed_at DESC')) ?_decoded(data, VideoPerson.fromJson)];
      searches = db.column<String>('SELECT query FROM video_searches ORDER BY used_at DESC LIMIT ?', [searchLimit]);
      sites = db.tableExists('video_sites')
          ? [for (final data in db.column<Object?>('SELECT payload FROM video_sites ORDER BY position')) ?_decoded(data, VideoSite.fromJson)]
          : [];
    } on Object {
      // A database without the tables (an older backup being read) shows an empty library.
    }
    // A video's kind of website is one this version reads; anything older is the first kind.
    void settle(VideoItem item) {
      if (!VideoEngine.values.any((engine) => engine.name == item.site)) item.site = VideoEngine.tube.name;
    }

    for (final entry in allSaved) {
      settle(entry.item);
    }
    for (final watch in allHistory) {
      settle(watch.item);
    }
    allQueue.forEach(settle);
    _applySelectedSite();
    _index();
  }

  void _index() {
    _savedIDs = {
      for (final entry in allSaved)
        if (entry.folderID != VideoFolder.downloadsID) entry.id,
    };
    _keptIDs = {for (final entry in allSaved) entry.id};
    _watchByID = {};
    for (final watch in allHistory) {
      _watchByID.putIfAbsent(watch.id, () => watch);
    }
    notifyListeners();
  }

  void _write(void Function(SqlDatabase db) work) {
    try {
      _database?.write(work);
    } on Object {
      // The library on screen stays as changed; the next launch reads what was kept.
    }
  }

  // MARK: Websites

  /// Points the reader at the chosen website; with none connected it points nowhere.
  void _applySelectedSite() {
    final site = selectedSite;
    VideoSources.select(site);
    // The tube reader is one for all tube websites: it follows the chosen one. The other kinds have a reader each.
    if ((site?.engine ?? VideoEngine.tube) != VideoEngine.tube) return;
    final base = site?.baseURL ?? 'https://video.invalid';
    if (TubeParser.base == base) return;
    TubeParser.base = base;
    TubeClient.shared.accountChanged();
  }

  /// Connects a website, or returns the one already connected at that address.
  VideoSite? connect(String url, {String name = '', VideoEngine engine = VideoEngine.tube}) {
    final home = VideoSite.home(url);
    if (home == null) return null;
    final existing = sites.where((site) => site.baseURL == home).firstOrNull;
    if (existing != null) {
      select(existing);
      return existing;
    }
    final site = VideoSite(id: uuidString(), name: name.isEmpty ? VideoSite.domainOf(home) : name, baseURL: home, engine: engine);
    if (sites.isEmpty) _adopt(site);
    sites.add(site);
    final position = sites.length - 1;
    _write((db) => db.execute('INSERT OR REPLACE INTO video_sites VALUES (?, ?, ?)', [site.id, payload(site.toJson()), position]));
    select(site);
    return site;
  }

  /// A site's name as the app shows it.
  void renameSite(VideoSite site, String raw) {
    final name = raw.trim();
    final index = sites.indexWhere((other) => other.id == site.id);
    if (name.isEmpty || index < 0 || sites[index].name == name) return;
    final changed = VideoSite(id: site.id, name: name, baseURL: sites[index].baseURL, engine: sites[index].engine);
    sites[index] = changed;
    notifyListeners();
    _write((db) => db.execute('UPDATE video_sites SET payload = ? WHERE id = ?', [payload(changed.toJson()), changed.id]));
  }

  /// The first website connected takes what the library already held: it all came from there.
  void _adopt(VideoSite site) {
    for (final entry in allSaved) {
      entry.item.origin ??= site.id;
    }
    for (final watch in allHistory) {
      watch.item.origin ??= site.id;
    }
    for (final item in allQueue) {
      item.origin ??= site.id;
    }
    final saved = [for (final entry in allSaved) (entry.id, payload(entry.item.toJson()))];
    final history = [for (final watch in allHistory) (watch.id, payload(watch.item.toJson()))];
    _write((db) {
      for (final row in saved) {
        db.execute('UPDATE video_saved SET payload = ? WHERE id = ?', [row.$2, row.$1]);
      }
      for (final row in history) {
        db.execute('UPDATE video_history SET payload = ? WHERE id = ?', [row.$2, row.$1]);
      }
    });
    _persistQueue();
  }

  void select(VideoSite site) {
    ContentPreferences.defaults.set('video.selectedSite', site.id);
    _applySelectedSite();
    notifyListeners();
  }

  /// Disconnects a website. What was saved from it stays in the library.
  void disconnect(VideoSite site) {
    sites.removeWhere((other) => other.id == site.id);
    _write((db) => db.execute('DELETE FROM video_sites WHERE id = ?', [site.id]));
    _applySelectedSite();
    notifyListeners();
  }

  // MARK: Saved

  /// Saved in a folder; a video kept only in Downloads is not.
  bool isSaved(VideoItem item) => _savedIDs.contains(item.id);

  /// Kept only for its download, in Downloads and nowhere else.
  bool isOnlyInDownloads(VideoItem item) => _keptIDs.contains(item.id) && !_savedIDs.contains(item.id);

  /// Saved in a folder or kept in Downloads.
  bool isKept(VideoItem item) => _keptIDs.contains(item.id);
  String? folderID(VideoItem item) => allSaved.where((entry) => entry.id == item.id).firstOrNull?.folderID;
  List<VideoSaved> savedIn(String? folderID) => folderID == null ? saved : saved.where((entry) => entry.folderID == folderID).toList();

  /// [readsPage]: a video saved without its tags has its own page read once, as opening it would,
  /// so its tags are kept; videos brought in from an account in bulk are left for when they open.
  void save(VideoItem item, {String folderID = '', double? at, bool readsPage = true}) {
    final date = at ?? _now();
    item = stamped(item);
    // A video newly kept in the library; Downloads and account imports (`readsPage` off) are not saves of their own.
    if (readsPage && folderID != VideoFolder.downloadsID && !_savedIDs.contains(item.id)) UsageRecorder.shared.add(UsageKind.saves, UsageArea.video);
    // Saved again from a list, it keeps the tags it already has.
    if (item.tags == null) {
      final kept = allSaved.where((entry) => entry.id == item.id).firstOrNull?.item;
      if (kept != null && (kept.tags != null || kept.categories != null)) {
        item = item.copy()
          ..tags = kept.tags
          ..categories = kept.categories;
      }
    }
    final readPage = this.readPage;
    if (readsPage && item.tags == null && readPage != null) {
      final saved = item;
      unawaited(
        readPage(saved).then((detail) {
          if (detail != null) remember(detail);
        }, onError: (_) {}),
      );
    }
    allSaved.removeWhere((entry) => entry.id == item.id);
    allSaved.insert(0, VideoSaved(item: item, savedAt: date, folderID: folderID));
    _index();
    _write((db) => db.execute('INSERT OR REPLACE INTO video_saved VALUES (?, ?, ?, ?)', [item.id, payload(item.toJson()), date, folderID]));
    keepPicture?.call(item);
  }

  /// Reads a video's own page, for the tags of one just saved. Set where the website is known.
  Future<VideoDetail?> Function(VideoItem item)? readPage;

  /// Keeps a saved video's tags and categories from its own page, so library search finds them.
  void remember(VideoDetail detail) {
    final index = allSaved.indexWhere((entry) => entry.id == detail.item.id);
    if (index < 0) return;
    final tags = [...detail.tags], categories = [for (final category in detail.categories) category.name];
    if (tags.isEmpty && categories.isEmpty) return;
    final entry = allSaved[index];
    if (listEquals(entry.item.tags, tags) && listEquals(entry.item.categories, categories)) return;
    final item = entry.item.copy()
      ..tags = tags
      ..categories = categories;
    allSaved[index] = VideoSaved(item: item, savedAt: entry.savedAt, folderID: entry.folderID);
    _index();
    _write((db) => db.execute('UPDATE video_saved SET payload = ? WHERE id = ?', [payload(item.toJson()), item.id]));
  }

  /// Takes a video out of Saved. A downloaded one moves to Downloads instead, keeping what is known of
  /// it; one deleted from Downloads leaves the library and its download is deleted with it.
  void unsave(VideoItem item) {
    final onlyInDownloads = isOnlyInDownloads(item);
    if (!onlyInDownloads && isKept(item) && isDownloaded(item)) return move(item, VideoFolder.downloadsID);
    _forgetSaved(item);
    if (onlyInDownloads) deleteDownload?.call(item);
  }

  void _forgetSaved(VideoItem item) {
    allSaved.removeWhere((entry) => entry.id == item.id);
    _index();
    _write((db) => db.execute('DELETE FROM video_saved WHERE id = ?', [item.id]));
    _releasePicture(item);
  }

  // MARK: Downloads folder

  /// A finished download saved nowhere is kept in Downloads. True when it was added.
  bool keepDownloaded(VideoItem item) {
    if (isKept(item)) return false;
    save(item, folderID: VideoFolder.downloadsID, readsPage: false);
    return true;
  }

  /// A download deleted elsewhere takes its video out of Downloads, and so out of the library; a video
  /// saved in another folder stays there.
  void leaveDownloads(VideoItem item) {
    if (isOnlyInDownloads(item)) _forgetSaved(item);
  }

  /// Downloads finished before the folder existed are brought in, once.
  void adoptDownloads(Iterable<VideoItem> items) {
    const key = 'video.downloadsFolderAdopted';
    if (ContentPreferences.defaults.boolean(key) ?? false) return;
    for (final item in items) {
      keepDownloaded(item);
    }
    ContentPreferences.defaults.set(key, true);
  }

  /// Saves it, or takes it out of the library; true when it is saved afterwards.
  bool toggleSaved(VideoItem item) {
    if (isSaved(item)) {
      unsave(item);
      return false;
    }
    save(item);
    return true;
  }

  void move(VideoItem item, String folderID) {
    final index = allSaved.indexWhere((entry) => entry.id == item.id);
    if (index < 0) return save(item, folderID: folderID);
    allSaved[index].folderID = folderID;
    _index();
    _write((db) => db.execute('UPDATE video_saved SET folder_id = ? WHERE id = ?', [folderID, item.id]));
  }

  VideoFolder? addFolder(String raw) {
    final name = raw.trim();
    if (name.isEmpty) return null;
    // A name is taken only within the chosen website's own folders and the global ones.
    final existing = folders.where((folder) => folder.name.toLowerCase() == name.toLowerCase()).firstOrNull;
    if (existing != null) return existing;
    // Colors far apart first, as the other libraries hand them out; the unfiled folder holds the first.
    const order = FolderPalette.assignmentOrder;
    final folder = VideoFolder(
      id: uuidString(),
      name: name,
      position: (allFolders.isEmpty ? -1 : allFolders.map((folder) => folder.position).reduce(math.max)) + 1,
      color: order[(folders.length + 1) % order.length],
      site: selectedSite?.id ?? '',
    );
    allFolders.add(folder);
    notifyListeners();
    _write(
      (db) => db.execute('INSERT INTO video_folders(id, name, position, color, site) VALUES (?, ?, ?, ?, ?)', [
        folder.id,
        folder.name,
        folder.position,
        folder.color,
        folder.site,
      ]),
    );
    return folder;
  }

  /// The folders Saved shows: the one for videos filed nowhere, Downloads while it holds anything
  /// ([downloads]: what it holds besides the videos kept there), then the person's own in their order.
  List<VideoFolder> shownFolders(String unfiledName, {String? downloadsName, int downloads = 0}) => [
    VideoFolder(id: VideoFolder.unfiledID, name: unfiledName, position: -1, color: unfiledColor),
    if (downloadsName != null && (downloads > 0 || savedIn(VideoFolder.downloadsID).isNotEmpty))
      VideoFolder(id: VideoFolder.downloadsID, name: downloadsName, position: -1, color: FolderPalette.gray),
    ...folders,
  ];

  void recolor(VideoFolder folder, int color) {
    if (folder.isUnfiled) {
      unfiledColor = color;
      notifyListeners();
      _write((db) => db.execute("INSERT OR REPLACE INTO video_settings VALUES ('unfiledColor', ?)", ['$color']));
      return;
    }
    final index = allFolders.indexWhere((other) => other.id == folder.id);
    if (index < 0) return;
    allFolders[index].color = color;
    notifyListeners();
    _write((db) => db.execute('UPDATE video_folders SET color = ? WHERE id = ?', [color, folder.id]));
  }

  /// Makes a folder show under every website, or gives it back to the chosen one.
  void setGlobal(VideoFolder folder, bool global) {
    final index = allFolders.indexWhere((other) => other.id == folder.id);
    if (index < 0) return;
    final site = global ? '' : (selectedSite?.id ?? '');
    allFolders[index].site = site;
    notifyListeners();
    _write((db) => db.execute('UPDATE video_folders SET site = ? WHERE id = ?', [site, folder.id]));
  }

  void reorderFolders(List<String> ids) {
    final places = {for (final (index, id) in ids.indexed) id: index};
    for (final (index, folder) in allFolders.indexed) {
      folder.position = places[folder.id] ?? ids.length + index;
    }
    allFolders.sort((a, b) => a.position.compareTo(b.position));
    notifyListeners();
    final rows = [for (final folder in allFolders) (folder.position, folder.id)];
    _write((db) {
      for (final row in rows) {
        db.execute('UPDATE video_folders SET position = ? WHERE id = ?', [row.$1, row.$2]);
      }
    });
  }

  void moveAll(List<VideoItem> items, String folderID) {
    for (final item in items) {
      move(item, folderID);
    }
  }

  void unsaveAll(List<VideoItem> items) {
    for (final item in items) {
      unsave(item);
    }
  }

  /// Saved videos whose title, uploader, tags or categories hold every word of the search.
  List<VideoSaved> savedMatching(String? folderID, String text) {
    final words = text.toLowerCase().split(RegExp(r'\s+')).where((word) => word.isNotEmpty).toList();
    final listed = savedIn(folderID);
    if (words.isEmpty) return listed;
    return listed.where((entry) {
      final item = entry.item;
      final hay = [item.title, item.uploader?.name ?? '', ...?item.tags, ...?item.categories].join(' ').toLowerCase();
      return words.every(hay.contains);
    }).toList();
  }

  void rename(VideoFolder folder, String raw) {
    final name = raw.trim();
    final index = allFolders.indexWhere((other) => other.id == folder.id);
    if (name.isEmpty || index < 0) return;
    allFolders[index].name = name;
    notifyListeners();
    _write((db) => db.execute('UPDATE video_folders SET name = ? WHERE id = ?', [name, folder.id]));
  }

  /// Removes the folder; its videos stay saved, in no folder.
  void removeFolder(VideoFolder folder) {
    allFolders.removeWhere((other) => other.id == folder.id);
    for (final entry in allSaved) {
      if (entry.folderID == folder.id) entry.folderID = '';
    }
    notifyListeners();
    _write((db) {
      db.execute('DELETE FROM video_folders WHERE id = ?', [folder.id]);
      db.execute("UPDATE video_saved SET folder_id = '' WHERE folder_id = ?", [folder.id]);
    });
  }

  // MARK: History

  VideoWatch? watch(VideoItem item) => _watchByID[item.id];

  /// Where to start a video: where it was left, unless that is the very start or the end.
  double resumePosition(VideoItem item) {
    final watch = _watchByID[item.id];
    if (watch == null || !watch.resumable) return 0;
    return math.max(0, watch.position - 3);
  }

  /// Notes where a video is being watched. Nothing is noted in Incognito Mode.
  void record(VideoItem item, {required double position, required double duration, double? at}) {
    if (PrivacySettings.isIncognito || !position.isFinite || !duration.isFinite || duration <= 0) return;
    final date = at ?? _now();
    item = stamped(item);
    final watch = VideoWatch(item: item, watchedAt: date, position: math.max(0, position), duration: duration);
    allHistory.removeWhere((entry) => entry.id == item.id);
    allHistory.insert(0, watch);
    var dropped = <VideoWatch>[];
    if (allHistory.length > historyLimit) {
      dropped = allHistory.sublist(historyLimit);
      allHistory.removeRange(historyLimit, allHistory.length);
    }
    _index();
    _write((db) {
      db.execute('INSERT OR REPLACE INTO video_history VALUES (?, ?, ?, ?, ?)', [item.id, payload(item.toJson()), date, watch.position, duration]);
      for (final old in dropped) {
        db.execute('DELETE FROM video_history WHERE id = ?', [old.id]);
      }
    });
    keepPicture?.call(item);
    for (final old in dropped) {
      _releasePicture(old.item);
    }
  }

  void forget(VideoItem item) {
    allHistory.removeWhere((entry) => entry.id == item.id);
    _index();
    _write((db) => db.execute('DELETE FROM video_history WHERE id = ?', [item.id]));
    _releasePicture(item);
  }

  /// The chosen website's history; another website's is its own.
  void clearHistory() {
    final old = history;
    allHistory.removeWhere((watch) => inScope(watch.item));
    interests = [];
    _index();
    _write((db) {
      for (final watch in old) {
        db.execute('DELETE FROM video_history WHERE id = ?', [watch.id]);
      }
      db.execute('DELETE FROM video_interests');
    });
    for (final watch in old) {
      _releasePicture(watch.item);
    }
  }

  /// Videos started and left part-way, newest first.
  List<VideoWatch> get continuing => history.where((watch) => watch.resumable).toList();

  // MARK: Up Next

  bool isQueued(VideoItem item) => allQueue.any((other) => other.id == item.id);

  void enqueue(VideoItem item, {bool next = false}) {
    item = stamped(item);
    allQueue.removeWhere((other) => other.id == item.id);
    next ? allQueue.insert(0, item) : allQueue.add(item);
    _persistQueue();
    keepPicture?.call(item);
  }

  void dequeue(VideoItem item) {
    allQueue.removeWhere((other) => other.id == item.id);
    _persistQueue();
    _releasePicture(item);
  }

  /// Moves a waiting video within the chosen website's list, as a reorderable list reports it; the other
  /// websites' videos keep their places after it.
  void moveQueue(int from, int to) {
    final shown = queue;
    if (from < 0 || from >= shown.length) return;
    final item = shown.removeAt(from);
    shown.insert((to > from ? to - 1 : to).clamp(0, shown.length), item);
    allQueue = [...shown, ...allQueue.where((other) => !inScope(other))];
    _persistQueue();
  }

  /// Takes the first waiting video of the chosen website's own list, to play it.
  VideoItem? popQueue() {
    final item = queue.firstOrNull;
    if (item == null) return null;
    allQueue.removeWhere((other) => other.id == item.id);
    _persistQueue();
    return item;
  }

  void clearQueue() {
    final old = queue;
    allQueue.removeWhere(inScope);
    _persistQueue();
    for (final item in old) {
      _releasePicture(item);
    }
  }

  void _persistQueue() {
    notifyListeners();
    final rows = [for (final (index, item) in allQueue.indexed) (item.id, payload(item.toJson()), index)];
    _write((db) {
      db.execute('DELETE FROM video_queue');
      for (final row in rows) {
        db.execute('INSERT INTO video_queue VALUES (?, ?, ?)', [row.$1, row.$2, row.$3]);
      }
    });
  }

  // MARK: Following

  bool isFollowing(VideoPerson person) => follows.any((other) => other.id == person.id);

  bool toggleFollow(VideoPerson person, {double? at}) {
    if (isFollowing(person)) {
      follows.removeWhere((other) => other.id == person.id);
      notifyListeners();
      _write((db) => db.execute('DELETE FROM video_follows WHERE id = ?', [person.id]));
      return false;
    }
    follows.insert(0, person);
    notifyListeners();
    _write((db) => db.execute('INSERT OR REPLACE INTO video_follows VALUES (?, ?, ?)', [person.id, payload(person.toJson()), at ?? _now()]));
    return true;
  }

  /// Keeps a followed person's picture and counts as their page last gave them.
  void refresh(VideoPerson person) {
    final index = follows.indexWhere((other) => other.id == person.id);
    if (index < 0 || follows[index] == person) return;
    follows[index] = person;
    notifyListeners();
    _write((db) => db.execute('UPDATE video_follows SET payload = ? WHERE id = ?', [payload(person.toJson()), person.id]));
  }

  // MARK: Searches

  void recordSearch(String raw, {double? at}) {
    final text = raw.trim();
    if (text.isEmpty || PrivacySettings.isIncognito) return;
    final date = at ?? _now();
    searches.removeWhere((query) => query.toLowerCase() == text.toLowerCase());
    searches.insert(0, text);
    if (searches.length > searchLimit) searches.removeRange(searchLimit, searches.length);
    final kept = [...searches];
    notifyListeners();
    _write((db) {
      db.execute('DELETE FROM video_searches');
      for (final (offset, query) in kept.indexed) {
        db.execute('INSERT OR REPLACE INTO video_searches VALUES (?, ?)', [query, date - offset]);
      }
    });
  }

  void removeSearch(String text) {
    searches.removeWhere((query) => query == text);
    notifyListeners();
    _write((db) => db.execute('DELETE FROM video_searches WHERE query = ?', [text]));
  }

  void clearSearches() {
    searches = [];
    notifyListeners();
    _write((db) => db.execute('DELETE FROM video_searches'));
  }

  // MARK: Tags

  bool isTopicSaved(VideoTopic topic) => topics.any((other) => other.id == topic.id);
  List<VideoTopic> topicsOf(VideoTopicKind kind) => topics.where((topic) => topic.kind == kind).toList();

  bool toggleTopic(VideoTopic topic) {
    if (isTopicSaved(topic)) {
      removeTopic(topic);
      return false;
    }
    topics.add(topic);
    _persistTopics();
    return true;
  }

  void removeTopic(VideoTopic topic) {
    topics.removeWhere((other) => other.id == topic.id);
    _persistTopics();
  }

  /// Moves a kept topic among those of its kind, as a reorderable list reports it.
  void moveTopics(VideoTopicKind kind, int from, int to) {
    final listed = topicsOf(kind);
    if (from < 0 || from >= listed.length) return;
    final topic = listed.removeAt(from);
    listed.insert((to > from ? to - 1 : to).clamp(0, listed.length), topic);
    topics = [...topics.where((other) => other.kind != kind), ...listed];
    _persistTopics();
  }

  void _persistTopics() {
    notifyListeners();
    final rows = [for (final (index, topic) in topics.indexed) (topic.id, payload(topic.toJson()), index)];
    _write((db) {
      db.execute('DELETE FROM video_topics');
      for (final row in rows) {
        db.execute('INSERT OR REPLACE INTO video_topics VALUES (?, ?, ?)', [row.$1, row.$2, row.$3]);
      }
    });
  }

  // MARK: Smart

  /// Notes who and what a watched video was, so Smart can offer more of it. Nothing is noted in
  /// Incognito Mode, and nothing leaves the device.
  void learn(VideoDetail detail, {double? at}) {
    if (PrivacySettings.isIncognito) return;
    final gains = <VideoInterest>[
      for (final person in detail.performers) VideoInterest(kind: VideoInterestKind.person, name: person.name, payload: payload(person.toJson()), weight: 1.5),
    ];
    final uploader = detail.item.uploader;
    if (uploader != null && uploader.kind != VideoPersonKind.user && !detail.performers.any((person) => person.id == uploader.id)) {
      gains.add(VideoInterest(kind: VideoInterestKind.person, name: uploader.name, payload: payload(uploader.toJson()), weight: 1));
    }
    for (final category in detail.categories.take(6)) {
      gains.add(VideoInterest(kind: VideoInterestKind.category, name: category.name, payload: payload(category.toJson()), weight: 1));
    }
    for (final tag in detail.tags.take(8)) {
      gains.add(VideoInterest(kind: VideoInterestKind.tag, name: tag, weight: 0.5));
    }
    if (gains.isEmpty) return;
    // Older habits fade a little each time, so the list follows what is watched lately.
    final byID = <String, VideoInterest>{};
    for (final entry in interests) {
      byID.putIfAbsent(entry.id, () => VideoInterest(kind: entry.kind, name: entry.name, payload: entry.payload, weight: entry.weight * 0.97));
    }
    for (final gain in gains) {
      final entry = byID[gain.id] ?? VideoInterest(kind: gain.kind, name: gain.name, payload: gain.payload, weight: 0);
      entry.weight += gain.weight;
      if (gain.payload != null) entry.payload = gain.payload;
      byID[gain.id] = entry;
    }
    final sorted = byID.values.toList()..sort((a, b) => a.weight == b.weight ? a.id.compareTo(b.id) : b.weight.compareTo(a.weight));
    interests = sorted.take(200).toList();
    notifyListeners();
    final rows = [...interests];
    final date = at ?? _now();
    _write((db) {
      db.execute('DELETE FROM video_interests');
      for (final row in rows) {
        db.execute('INSERT OR REPLACE INTO video_interests VALUES (?, ?, ?, ?, ?, ?)', [row.id, row.kind.name, row.name, row.payload, row.weight, date]);
      }
    });
  }

  void removeInterest(VideoInterest interest) {
    interests.removeWhere((other) => other.id == interest.id);
    notifyListeners();
    _write((db) => db.execute('DELETE FROM video_interests WHERE id = ?', [interest.id]));
  }

  void clearInterests() {
    interests = [];
    notifyListeners();
    _write((db) => db.execute('DELETE FROM video_interests'));
  }

  /// Whether the library shows the video anywhere: saved, watched or waiting.
  bool holds(VideoItem item) => _keptIDs.contains(item.id) || _watchByID.containsKey(item.id) || isQueued(item);

  /// A kept picture is let go once nothing in the library shows the video any more.
  void _releasePicture(VideoItem item) {
    if (holds(item)) return;
    releasePicture?.call(item);
  }

  // MARK: Sync and backup

  /// The tables sync and backups carry, parents first. `video_interests` (what Smart learned) stays on the device.
  static const tables = [
    'video_folders',
    'video_saved',
    'video_history',
    'video_queue',
    'video_follows',
    'video_searches',
    'video_topics',
    'video_settings',
    'video_sites',
  ];

  /// Each table's columns, as sync names them (without the `booru.` prefix).
  static const columns = <String, List<String>>{
    'video_saved': ['id', 'payload', 'saved_at', 'folder_id'],
    'video_folders': ['id', 'name', 'position', 'color', 'site'],
    'video_history': ['id', 'payload', 'watched_at', 'position', 'duration'],
    'video_queue': ['id', 'payload', 'position'],
    'video_follows': ['id', 'payload', 'followed_at'],
    'video_searches': ['query', 'used_at'],
    'video_topics': ['id', 'payload', 'position'],
    'video_settings': ['key', 'value'],
    'video_sites': ['id', 'payload', 'position'],
  };

  static const keys = <String, List<String>>{
    'video_saved': ['id'],
    'video_folders': ['id'],
    'video_history': ['id'],
    'video_queue': ['id'],
    'video_follows': ['id'],
    'video_searches': ['query'],
    'video_topics': ['id'],
    'video_settings': ['key'],
    'video_sites': ['id'],
  };

  /// Whether a row from another device, or from a backup, is one this library can hold.
  static bool accepts(String table, Map<String, SyncValue> values) {
    String? text(String key, {int limit = 200}) {
      final value = values[key]?.string;
      if (value == null || value.isEmpty || value.characters.length > limit) return null;
      return value;
    }

    bool decodes(Object Function(JsonObject json) read) {
      final data = values['payload']?.data;
      if (data == null || data.length > 64 * 1024) return false;
      try {
        read(decodeJsonObject(data));
        return true;
      } on Object {
        return false;
      }
    }

    double? number(String key) {
      final value = values[key];
      if (value == null) return null;
      return switch (value.kind) {
        SyncValueKind.real => (value.value! as double).isFinite ? value.value! as double : null,
        SyncValueKind.integer => (value.value! as int).toDouble(),
        _ => null,
      };
    }

    switch (table) {
      case 'video_saved':
        return text('id') != null && decodes(VideoItem.fromJson) && number('saved_at') != null && (values['folder_id']?.string?.characters.length ?? 0) <= 200;
      case 'video_history':
        return text('id') != null &&
            decodes(VideoItem.fromJson) &&
            number('watched_at') != null &&
            (number('position') ?? -1) >= 0 &&
            (number('duration') ?? 0) > 0;
      case 'video_queue':
        return text('id') != null && decodes(VideoItem.fromJson) && number('position') != null;
      case 'video_follows':
        return text('id') != null && decodes(VideoPerson.fromJson) && number('followed_at') != null;
      case 'video_topics':
        return text('id') != null && decodes(VideoTopic.fromJson) && number('position') != null;
      case 'video_folders':
        final color = values['color']?.integer ?? -1;
        return text('id') != null &&
            text('name') != null &&
            number('position') != null &&
            color >= 0 &&
            color <= 0xFFFFFFFF &&
            (values['site']?.string?.characters.length ?? 0) <= 200;
      case 'video_searches':
        return text('query') != null && number('used_at') != null;
      case 'video_sites':
        final data = values['payload']?.data;
        if (text('id') == null || number('position') == null || data == null || data.length > 4096) return false;
        try {
          final site = VideoSite.fromJson(decodeJsonObject(data));
          return VideoSite.home(site.baseURL) == site.baseURL;
        } on Object {
          return false;
        }
      case 'video_settings':
        return text('key') == 'unfiledColor' && text('value') != null;
      default:
        return false;
    }
  }

  /// Video mode's part of a library backup: each table's rows as sync carries them.
  static Map<String, List<Map<String, SyncValue>>>? exportBackup(SqlDatabase db) {
    final result = <String, List<Map<String, SyncValue>>>{};
    for (final table in tables) {
      if (!db.tableExists(table)) continue;
      final names = columns[table]!;
      final rows = [
        for (final row in db.rows('SELECT ${names.join(',')} FROM $table')) {for (final name in names) name: SyncValue.fromDatabase(row[name])},
      ];
      if (rows.isNotEmpty) result[table] = rows;
    }
    return result.isEmpty ? null : result;
  }

  /// Adds a backup's videos to the library. What is here stays; a video in both keeps the backup's
  /// folder and the place it was left, as restoring a backup means going back to it.
  static void restoreBackup(Map<String, List<Map<String, SyncValue>>> backup, SqlDatabase db) {
    for (final table in tables) {
      final names = columns[table]!, primary = keys[table]!;
      for (final values in backup[table] ?? const <Map<String, SyncValue>>[]) {
        if (!accepts(table, values)) continue;
        final fields = names.where(values.containsKey).toList();
        if (!primary.every(fields.contains)) continue;
        final updates = fields.where((field) => !primary.contains(field)).map((field) => '$field = excluded.$field').join(',');
        db.execute(
          'INSERT INTO $table (${fields.join(',')}) VALUES (${fields.map((_) => '?').join(',')}) ON CONFLICT(${primary.join(',')}) DO ${updates.isEmpty ? 'NOTHING' : 'UPDATE SET $updates'}',
          [for (final field in fields) values[field]!.databaseValue],
        );
      }
    }
    // A video filed in a folder the backup did not carry is filed nowhere.
    // Downloads has no row of its own and is kept.
    db.execute("UPDATE video_saved SET folder_id = '' WHERE folder_id NOT IN ('', ?) AND folder_id NOT IN (SELECT id FROM video_folders)", [
      VideoFolder.downloadsID,
    ]);
  }

  /// Backup JSON (`BooruBackup.video`): `{table: [{column: SyncValue}]}`.
  static Map<String, List<Map<String, SyncValue>>> backupFromJson(JsonObject json) => json.map(
    (table, rows) => MapEntry(table, [
      for (final row in rows is List ? rows : const []) jsonObject(row).map((column, value) => MapEntry(column, SyncValue.fromJson(value))),
    ]),
  );

  static JsonObject backupToJson(Map<String, List<Map<String, SyncValue>>> backup) => {
    for (final MapEntry(:key, :value) in backup.entries)
      key: [
        for (final row in value) {for (final MapEntry(key: column, value: cell) in row.entries) column: cell.toJson()},
      ],
  };
}
