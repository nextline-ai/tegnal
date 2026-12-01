import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'dart:ui' show Offset, Rect;

import 'package:flutter/foundation.dart';

import '../support/l10n.dart';
import '../support/preferences.dart';
import 'gallery_content.dart';

/// `ReadingQueueItem`: a work waiting to be read, kept with what the list shows so the list
/// never has to load it.
@immutable
class ReadingQueueItem {
  const ReadingQueueItem({required this.id, required this.title, required this.artists, required this.details, this.site, this.pages});

  factory ReadingQueueItem.fromGallery({
    required int id,
    NativeGallery? gallery,
    String? title,
    String? artists,
    String? language,
    String? type,
    String? site,
    int? pages,
  }) => ReadingQueueItem(
    id: id,
    title: gallery?.title ?? title ?? '',
    artists: gallery?.artists.join(', ') ?? artists ?? '',
    details: [gallery?.language ?? language, gallery?.type ?? type].whereType<String>().where((part) => part.isNotEmpty).join(' · '),
    site: site == null || site.isEmpty ? null : site,
    pages: gallery?.displayedPageCount ?? pages,
  );

  factory ReadingQueueItem.fromJson(Map<String, Object?> json) => ReadingQueueItem(
    id: (json['id'] as num).toInt(),
    title: json['title'] as String? ?? '',
    artists: json['artists'] as String? ?? '',
    details: json['details'] as String? ?? '',
    site: json['site'] as String?,
    pages: (json['pages'] as num?)?.toInt(),
  );

  final int id;
  final String title;
  final String artists;
  final String details;

  /// The comics site the work was found on, so it opens there.
  final String? site;

  /// How many pages the work has, when known.
  final int? pages;

  String get displayTitle => title.isEmpty ? L10n.text('Work %@', ['$id']) : title;

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'artists': artists,
    'details': details,
    if (site != null) 'site': site,
    if (pages != null) 'pages': pages,
  };
}

/// `ReadingQueue`: Up Next for comics, like a music queue. Works held and carried down, or added
/// from a menu, wait here in order. A work read to its last page stays while it is open, and leaves
/// once the reader closes it or moves on to another work; removing it takes it away at once.
class ReadingQueue extends ChangeNotifier {
  ReadingQueue(this._preferences, {Directory? covers, Directory? legacyCovers}) : _covers = covers ?? defaultCoverDirectory {
    adoptCovers(legacyCovers ?? (covers == null ? legacyCoverDirectory : null), into: _covers);
    final stored = _preferences.string(key);
    if (stored != null) {
      try {
        _items = [for (final entry in jsonDecode(stored) as List<Object?>) ReadingQueueItem.fromJson((entry as Map).cast<String, Object?>())];
      } on Object {
        _items = [];
      }
    }
  }

  static const key = 'manga.readingQueue';

  /// Set at launch to `ReadingQueue` in the app's support folder. Covers used to live in the cache
  /// folder, which Android empties when space runs low, and a list kept for weeks lost its
  /// pictures; the support folder is kept out of the device's backup (`backup_rules.xml`).
  static Directory defaultCoverDirectory = Directory('${Directory.systemTemp.path}/ReadingQueue');

  /// Set at launch to where covers used to be kept, in the cache folder; they move over once.
  static Directory? legacyCoverDirectory;

  /// Moves covers kept in the old place to the new one; a cover already there is kept.
  static void adoptCovers(Directory? legacy, {required Directory into}) {
    if (legacy == null || legacy.path == into.path) return;
    try {
      if (!legacy.existsSync()) return;
      into.createSync(recursive: true);
      for (final entry in legacy.listSync().whereType<File>()) {
        final target = File('${into.path}/${entry.uri.pathSegments.last}');
        if (target.existsSync()) continue;
        try {
          entry.renameSync(target.path);
        } on FileSystemException {
          // Another volume: copied instead.
          entry.copySync(target.path);
        }
      }
      legacy.deleteSync(recursive: true);
    } on Object {
      // Covers are only pictures; a cover that did not move is found again.
    }
  }

  final Preferences _preferences;
  final Directory _covers;
  List<ReadingQueueItem> _items = [];

  List<ReadingQueueItem> get items => List.unmodifiable(_items);
  bool get isEmpty => _items.isEmpty;

  /// Changes with every work that joins, for the bar's arrival bounce.
  int arrivals = 0;

  bool contains(int id) => _items.any((item) => item.id == id);

  /// Works read to their last page that are still open in the reader.
  final Set<int> readThrough = {};

  /// Told when a work joins, so taste analysis can count it as interest.
  void Function(ReadingQueueItem item)? onAdd;

  /// Adds the work at the end. A work already waiting keeps its place.
  bool add(ReadingQueueItem item, {Future<Uint8List?>? cover}) {
    if (contains(item.id)) return false;
    _items = [..._items, item];
    arrivals++;
    _save();
    if (cover != null) unawaited(_storeCover(item.id, cover));
    notifyListeners();
    onAdd?.call(item);
    return true;
  }

  void remove(int id) {
    if (!contains(id)) return;
    _items = _items.where((item) => item.id != id).toList();
    readThrough.remove(id);
    _coverCache.remove(id);
    try {
      _coverFile(id).deleteSync();
    } on Object {
      // Nothing was stored for it.
    }
    _save();
    notifyListeners();
  }

  /// Moves a work, with [to] counted after it has left its place.
  void move(int from, int to) {
    final list = [..._items];
    final item = list.removeAt(from);
    list.insert(to.clamp(0, list.length), item);
    _items = list;
    _save();
    notifyListeners();
  }

  void clear() {
    _items = [];
    readThrough.clear();
    _coverCache.clear();
    try {
      if (_covers.existsSync()) _covers.deleteSync(recursive: true);
    } on Object {
      // Covers are only a cache.
    }
    _save();
    notifyListeners();
  }

  /// A work read to its last page has been read.
  /// It stays in the list while it is open, so the list and the reader's Up Next bar keep their
  /// place until the reader leaves it.
  void finished(int id) {
    if (contains(id)) readThrough.add(id);
  }

  /// The reader closed the work or moved on: a work it read to the end leaves the list now.
  void left(int id) {
    if (readThrough.contains(id)) remove(id);
  }

  /// The works from the given one to the end, in the order the reader pages through them.
  List<int> sequence(int from) {
    final index = _items.indexWhere((item) => item.id == from);
    return index < 0 ? [from] : [for (final item in _items.skip(index)) item.id];
  }

  // MARK: Carrying

  /// The work being carried to the drop panel, and where the finger is.
  ReadingQueueItem? carried;
  ui.Image? carriedCover;
  Future<Uint8List?>? _carriedCoverData;
  Offset carryLocation = Offset.zero;
  bool isOverDropZone = false;

  /// The drop panel's frame on screen, measured while it shows.
  Rect dropZone = Rect.zero;

  void beginCarry(ReadingQueueItem item, {ui.Image? image, Future<Uint8List?>? cover, required Offset at}) {
    carried = item;
    carriedCover = image;
    _carriedCoverData = cover;
    moveCarry(at);
  }

  void moveCarry(Offset location) {
    if (carried == null) return;
    carryLocation = location;
    isOverDropZone = dropZone.contains(location);
    notifyListeners();
  }

  /// Lets go of the carried work: it joins the list when let go over the drop panel.
  bool endCarry() {
    final item = carried;
    final over = isOverDropZone;
    final cover = _carriedCoverData;
    carried = null;
    carriedCover = null;
    _carriedCoverData = null;
    isOverDropZone = false;
    if (item == null || !over) {
      notifyListeners();
      return false;
    }
    final added = add(item, cover: cover);
    if (!added) notifyListeners();
    return added;
  }

  // MARK: Covers

  final _coverCache = <int, Uint8List>{};

  /// Changes when a lost cover is found again; listeners redraw the rows showing it.
  int coverRevision = 0;

  /// A saved work's own thumbnail, which a lost cover is taken from first.
  Future<Uint8List?> Function(int id) libraryCover = (_) async => null;

  /// Fetches a work's cover from its website, the last way to find a lost one.
  Future<Uint8List?> Function(int id) websiteCover = (_) async => null;

  /// Covers looked for this launch, so a work whose cover cannot be found is not asked for again.
  final _recovering = <int>{};

  /// Finds a cover that is missing, from the library's thumbnail or else the work's website, and
  /// keeps it again. Asked by each row that shows no cover; once per work and launch.
  Future<void> recoverCover(int id) async {
    if (!contains(id) || cover(id) != null || !_recovering.add(id)) return;
    Uint8List? found;
    try {
      found = await libraryCover(id);
    } on Object {
      found = null;
    }
    if (found == null) {
      try {
        found = await websiteCover(id);
      } on Object {
        found = null;
      }
    }
    if (found == null || !contains(id)) return;
    try {
      _covers.createSync(recursive: true);
      _coverFile(id).writeAsBytesSync(found);
    } on Object {
      // Shown from memory this launch.
    }
    _coverCache[id] = found;
    coverRevision++;
    notifyListeners();
  }

  File _coverFile(int id) => File('${_covers.path}/$id.jpg');

  /// The stored cover, read once and kept for the list and the bar.
  Uint8List? cover(int id) {
    final cached = _coverCache[id];
    if (cached != null) return cached;
    try {
      final file = _coverFile(id);
      if (!file.existsSync()) return null;
      return _coverCache[id] = file.readAsBytesSync();
    } on Object {
      return null;
    }
  }

  Future<void> _storeCover(int id, Future<Uint8List?> loading) async {
    try {
      final data = await loading;
      if (data == null || !contains(id)) return;
      _covers.createSync(recursive: true);
      _coverFile(id).writeAsBytesSync(data);
      _coverCache[id] = data;
      notifyListeners();
    } on Object {
      // The row shows a placeholder.
    }
  }

  void _save() {
    if (_items.isEmpty) {
      _preferences.remove(key);
    } else {
      _preferences.set(key, jsonEncode([for (final item in _items) item.toJson()]));
    }
  }
}
