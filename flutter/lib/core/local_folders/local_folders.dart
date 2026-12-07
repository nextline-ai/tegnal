import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../booru/booru_models.dart';
import '../content/content_errors.dart';
import '../content/gallery_content.dart';
import '../content/manga_urls.dart';
import '../downloads/download_store.dart' show foldDiacritics;
import '../storage/library_maintenance.dart' show localizedStandardCompare;
import '../support/l10n.dart';
import '../support/preferences.dart';
import 'local_folder_files.dart';

enum LocalFolderKind { comics, images }

/// A folder on this device the person connected like a website: comics mode reads each folder of
/// images inside it as one work, image mode browses it folder by folder. The files stay where
/// they are; only the folder's location (and on the phone its read grant) is kept, in this
/// device's settings, never synced.
class LocalFolder {
  const LocalFolder({required this.id, required this.name, required this.kind, required this.location, required this.seed});

  /// Eight hex digits, also the first label of the folder's site key.
  final String id;
  final String name;
  final LocalFolderKind kind;

  /// What [LocalFolderFiles] reads the folder with: a document tree address on the phone, a path on a computer.
  final String location;

  /// The folder's name when it was connected. Work and image numbers come from it and the path
  /// inside, so connecting the same folder again opens what was saved from it.
  final String seed;

  /// The key comics mode lists the folder under, shaped like a host so links and site lists
  /// treat it as one connected site.
  String get siteKey => id + LocalFolders.siteSuffix;

  /// The address image mode keeps for the folder's server. Never contacted.
  String get serverURL => 'https://$siteKey';

  LocalFolder copyWith({String? name}) => LocalFolder(id: id, name: name ?? this.name, kind: kind, location: location, seed: seed);

  Map<String, Object?> toJson() => {'id': id, 'name': name, 'kind': kind.name, 'location': location, 'seed': seed};

  static LocalFolder? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'], name = json['name'], location = json['location'], seed = json['seed'];
    final kind = LocalFolderKind.values.where((kind) => kind.name == json['kind']).firstOrNull;
    if (id is! String || name is! String || location is! String || seed is! String || kind == null) return null;
    return LocalFolder(id: id, name: name, kind: kind, location: location, seed: seed);
  }
}

class LocalFolderUnreadable implements Exception {
  const LocalFolderUnreadable();
  String get message => L10n.text('This folder can’t be opened. Pick another folder on this device.');
  @override
  String toString() => message;
}

/// The connected folders, and what they hold.
abstract final class LocalFolders {
  static const siteSuffix = '.tegnal-folder';
  static const _key = 'local.folders';

  /// Reads folders: the phone's document trees, or a computer's directories. Tests use the latter.
  static LocalFolderFiles files = LocalFolderFiles.platform();

  /// Works read from folders are numbered in a band no website uses, so a saved work's number
  /// alone says it came from a folder (works are saved by number across sites). The band stays
  /// inside what links accept.
  static const workIDStart = 9000000000;
  static const workIDEnd = 9999999999;
  static const _workIDCount = workIDEnd - workIDStart + 1;
  static bool isWorkID(int id) => id >= workIDStart && id <= workIDEnd;
  static bool isSite(String? site) => site?.toLowerCase().endsWith(siteSuffix) ?? false;

  /// Whether an image server's address is a connected folder's.
  static bool isServer(String baseURL) => isSite(Uri.tryParse(baseURL)?.host);

  static const imageExtensions = {'jpg', 'jpeg', 'png', 'gif', 'webp', 'heic', 'heif', 'avif', 'bmp', 'tif', 'tiff'};
  static bool isImage(String name) {
    final dot = name.lastIndexOf('.');
    return dot > 0 && imageExtensions.contains(name.substring(dot + 1).toLowerCase());
  }

  static String extension(String name) {
    final dot = name.lastIndexOf('.');
    return dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
  }

  static Preferences get _defaults => ContentPreferences.defaults;
  static Preferences? _cachedFrom;
  static List<LocalFolder>? _cachedAll;

  static List<LocalFolder> get all {
    final defaults = _defaults;
    if (identical(_cachedFrom, defaults) && _cachedAll != null) return _cachedAll!;
    var decoded = <LocalFolder>[];
    try {
      final text = defaults.string(_key);
      if (text != null) decoded = (jsonDecode(text) as List).map(LocalFolder.fromJson).nonNulls.toList();
    } on Object {
      decoded = [];
    }
    _cachedFrom = defaults;
    return _cachedAll = decoded;
  }

  static LocalFolder? folder(String id) => all.where((folder) => folder.id == id).firstOrNull;

  static LocalFolder? folderForSite(String? site) {
    final key = site?.toLowerCase();
    if (key == null || !isSite(key)) return null;
    return folder(key.substring(0, key.length - siteSuffix.length));
  }

  static LocalFolder? folderForServer(BooruServer server) => folderForSite(Uri.tryParse(server.baseURL)?.host);

  /// A folder's name for lists, or the key unchanged for a website.
  static String displayName(String site) => folderForSite(site)?.name ?? site;

  static void _save(List<LocalFolder> folders) {
    _cachedFrom = _defaults;
    _cachedAll = folders;
    _defaults.set(_key, jsonEncode([for (final folder in folders) folder.toJson()]));
  }

  /// Keeps access to a picked folder. A folder already connected for the same mode is returned as it is.
  static Future<LocalFolder> add({required String location, required String name, required LocalFolderKind kind}) async {
    if (!await files.isReadable(location)) throw const LocalFolderUnreadable();
    final known = all.where((folder) => folder.kind == kind && folder.location == location).firstOrNull;
    if (known != null) return known;
    final random = Random.secure();
    String id;
    do {
      id = random.nextInt(1 << 32).toRadixString(16).padLeft(8, '0');
    } while (folder(id) != null);
    final seed = _lastComponent(location, name);
    final folder0 = LocalFolder(id: id, name: name.isEmpty ? seed : name, kind: kind, location: location, seed: seed);
    _save([...all, folder0]);
    return folder0;
  }

  /// The folder's own name on disk, as iOS's `lastPathComponent`: a path's last part, or a
  /// document tree's last folder.
  static String _lastComponent(String location, String name) {
    final uri = Uri.tryParse(location);
    var path = location;
    if (uri != null && uri.scheme == 'content') {
      final segments = uri.pathSegments;
      final tree = segments.indexOf('tree');
      if (tree >= 0 && tree + 1 < segments.length) path = segments[tree + 1];
      final colon = path.indexOf(':');
      if (colon >= 0) path = path.substring(colon + 1);
    }
    final last = path.split(RegExp(r'[/\\]')).where((part) => part.isNotEmpty).lastOrNull;
    return last ?? (name.isEmpty ? location : name);
  }

  static void remove(String id) {
    final removed = folder(id);
    if (removed == null) return;
    final remaining = all.where((folder) => folder.id != id).toList();
    _save(remaining);
    LocalFolderIndex.shared.forget(id);
    LocalFolderPaths.forget(id);
    // The grant stays while another mode still reads the same folder.
    if (!remaining.any((folder) => folder.location == removed.location)) unawaited(files.release(removed.location));
  }

  static void rename(String id, String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    _save([for (final folder in all) folder.id == id ? folder.copyWith(name: trimmed) : folder]);
  }

  /// A stable number for a path inside a folder: FNV-1a over the folder's seed and the path, as
  /// iOS works it out, so numbers match on every device.
  static int hash(String folder, String path) {
    var value = 0xcbf29ce484222325;
    for (final byte in utf8.encode('$folder\n$path')) {
      value = (value ^ byte) * 0x100000001b3;
    }
    return value;
  }

  /// The 64-bit [value] read as unsigned, modulo [modulus] (below 2^52).
  static int _unsignedModulo(int value, int modulus) => value >= 0 ? value % modulus : (2 * ((value >>> 1) % modulus) + (value & 1)) % modulus;

  static int workID(String folder, String path) => workIDStart + _unsignedModulo(hash(folder, path), _workIDCount);

  /// Image numbers only need to stay positive and stable.
  static int postID(String folder, String path) => 1 + (hash(folder, path) & ((1 << 52) - 1));

  /// Files are named "1.jpg", "2.jpg" … "10.jpg": ordered as Finder orders them.
  static bool naturalOrder(String a, String b) => localizedStandardCompare(a, b) < 0;
  static int naturalCompare(String a, String b) => localizedStandardCompare(a, b);

  /// The address an image in a connected folder is kept under: the folder's key as host and the
  /// path inside it. Saved images keep it, so they open again wherever the folder now is.
  static String address(String site, String path) => Uri(scheme: 'https', host: site, path: '/$path').toString();

  /// The path inside its folder an image address names, or null for any other address or one
  /// that steps outside.
  static ({LocalFolder folder, String path})? pathFor(String url) {
    final uri = Uri.tryParse(url);
    final folder = folderForSite(uri?.host);
    if (uri == null || folder == null) return null;
    final parts = uri.pathSegments.where((part) => part.isNotEmpty).toList();
    if (parts.contains('..')) return null;
    return (folder: folder, path: parts.join('/'));
  }

  /// The file an image address names, inside its connected folder.
  static Future<String?> fileFor(String url) async {
    final found = pathFor(url);
    if (found == null) return null;
    return LocalFolderPaths.resolve(found.folder, found.path);
  }

  /// A folder's words a search matches: case, marks and underscores set aside.
  static String folded(String text) => foldDiacritics(text.toLowerCase()).replaceAll('_', ' ');

  /// A search's words; "-word" leaves out what holds it.
  static List<({String word, bool excluded})> terms(String text) => [
    for (final raw in text.split(RegExp(r'\s+')).where((part) => part.isNotEmpty))
      if (folded(raw.startsWith('-') ? raw.substring(1) : raw) case final word when word.isNotEmpty) (word: word, excluded: raw.startsWith('-')),
  ];

  static bool matches(String text, List<({String word, bool excluded})> terms) {
    final folded = LocalFolders.folded(text);
    return terms.every((term) => term.excluded != folded.contains(term.word));
  }
}

/// Where each path inside a connected folder is, as read: on the phone a document's address
/// can't be worked out from its path, so what listings found is kept and anything else is
/// looked up one folder at a time.
abstract final class LocalFolderPaths {
  static final _refs = <String, Map<String, String>>{};

  static void note(LocalFolder folder, String path, String ref) => (_refs[folder.id] ??= {})[path] = ref;

  static void forget(String folderID) => _refs.remove(folderID);

  static Future<String?> resolve(LocalFolder folder, String path) async {
    if (path.isEmpty) return folder.location;
    final known = _refs[folder.id]?[path];
    if (known != null) return known;
    final parts = path.split('/');
    var ref = folder.location;
    var walked = '';
    for (final part in parts) {
      final next = walked.isEmpty ? part : '$walked/$part';
      var found = _refs[folder.id]?[next];
      if (found == null) {
        for (final entry in await LocalFolders.files.children(ref)) {
          note(folder, walked.isEmpty ? entry.name : '$walked/${entry.name}', entry.ref);
        }
        found = _refs[folder.id]?[next];
      }
      if (found == null) return null;
      ref = found;
      walked = next;
    }
    return ref;
  }

  /// A folder's listing, its items remembered by path.
  static Future<List<LocalFolderEntry>> list(LocalFolder folder, String path, String ref) async {
    final entries = await LocalFolders.files.children(ref);
    for (final entry in entries) {
      note(folder, path.isEmpty ? entry.name : '$path/${entry.name}', entry.ref);
    }
    return entries;
  }
}

/// One comic read from a folder: a folder that holds images directly.
class LocalComic {
  const LocalComic({
    required this.id,
    required this.path,
    required this.title,
    required this.parents,
    required this.files,
    required this.refs,
    required this.modified,
  });

  final int id;

  /// The folder's path inside the connected folder, "" for the connected folder itself.
  final String path;
  final String title;

  /// The folders between the connected folder and this one, outermost first.
  final List<String> parents;

  /// Image names in natural order.
  final List<String> files;

  /// Where each image is, by name.
  final Map<String, String> refs;

  /// The newest image's modification time, in milliseconds.
  final int modified;
}

/// What a connected folder holds, read once and kept until it is refreshed.
class LocalFolderIndex {
  static final shared = LocalFolderIndex();

  /// How deep comics are looked for, so a folder linked into itself can't run on.
  static const maximumDepth = 8;

  final _comics = <String, ({List<LocalComic> works, Map<int, LocalComic> byID})>{};
  final _reading = <String, Future<List<LocalComic>>>{};

  void forget(String folderID) => _comics.remove(folderID);

  /// The folder's comics, newest first. [refresh] reads the folder again.
  Future<List<LocalComic>> comics(LocalFolder folder, {bool refresh = false}) {
    final cached = _comics[folder.id];
    if (!refresh && cached != null) return Future.value(cached.works);
    final running = _reading[folder.id];
    if (running != null) return running;
    final read = () async {
      try {
        if (!await LocalFolders.files.isReadable(folder.location)) throw ContentError.galleryNotFound;
        final works = await _scan(folder);
        _comics[folder.id] = (works: works, byID: {for (final work in works.reversed) work.id: work});
        return works;
      } finally {
        _reading.remove(folder.id);
      }
    }();
    _reading[folder.id] = read;
    return read;
  }

  /// A comic already read, without reading the folder.
  LocalComic? cachedComic(int id, LocalFolder folder) => _comics[folder.id]?.byID[id];

  Future<LocalComic?> comic(int id, LocalFolder folder) async {
    final cached = _comics[folder.id];
    if (cached != null) return cached.byID[id];
    return (await comics(folder)).where((comic) => comic.id == id).firstOrNull;
  }

  Future<List<LocalComic>> _scan(LocalFolder folder) async {
    final works = <LocalComic>[];
    Future<void> visit(String ref, List<String> path) async {
      if (path.length > maximumDepth) return;
      final relative = path.join('/');
      final List<LocalFolderEntry> items;
      try {
        items = await LocalFolderPaths.list(folder, relative, ref);
      } on Object {
        return;
      }
      final images = items.where((item) => !item.isDirectory && LocalFolders.isImage(item.name)).toList();
      final folders = items.where((item) => item.isDirectory).toList()..sort((a, b) => LocalFolders.naturalCompare(a.name, b.name));
      if (images.isNotEmpty) {
        works.add(
          LocalComic(
            id: LocalFolders.workID(folder.seed, relative),
            path: relative,
            title: path.lastOrNull ?? folder.seed,
            parents: path.isEmpty ? const [] : path.sublist(0, path.length - 1),
            files: images.map((image) => image.name).toList()..sort(LocalFolders.naturalCompare),
            refs: {for (final image in images) image.name: image.ref},
            modified: images.map((image) => image.modified).reduce(max),
          ),
        );
      }
      await Future.wait([
        for (final child in folders) visit(child.ref, [...path, child.name]),
      ]);
    }

    await visit(folder.location, const []);
    return works..sort((a, b) => a.modified != b.modified ? b.modified.compareTo(a.modified) : LocalFolders.naturalCompare(a.title, b.title));
  }
}

/// A connected folder read as a comics site: each folder of images is a work, its images are the
/// pages in name order. Lists are newest first; a search matches the title and folder names.
class LocalFolderContent extends ContentProviding {
  LocalFolderContent(this.folderID, {LocalFolderIndex? index}) : _index = index ?? LocalFolderIndex.shared;
  final String folderID;
  final LocalFolderIndex _index;

  static final _sources = <String, LocalFolderContent>{};

  /// The reader of a connected folder's site key, or null for a website.
  static LocalFolderContent? forSite(String site) {
    final folder = LocalFolders.folderForSite(site);
    if (folder == null) return null;
    return _sources.putIfAbsent(folder.id, () => LocalFolderContent(folder.id));
  }

  LocalFolder _folder() => LocalFolders.folder(folderID) ?? (throw ContentError.galleryNotFound);

  Future<LocalComic> _comic(int id) async {
    if (!LocalFolders.isWorkID(id)) throw ContentError.galleryNotFound;
    return await _index.comic(id, _folder()) ?? (throw ContentError.galleryNotFound);
  }

  NativeGallery _gallery(LocalComic comic, List<(int, int)>? sizes) {
    final stamp = comic.modified ~/ 1000;
    final pages = [
      for (final (index, name) in comic.files.indexed)
        GalleryPage(
          hash: 'local:$folderID:${comic.id}:$stamp:$name',
          name: name,
          width: sizes?[index].$1 ?? 0,
          height: sizes?[index].$2 ?? 0,
          hasAVIF: false,
          index: index + 1,
        ),
    ];
    return NativeGallery(
      id: comic.id,
      title: comic.title,
      artists: const [],
      language: '',
      type: '',
      tags: [for (final parent in comic.parents) parent.replaceAll(' ', '_')],
      pages: pages,
      pageCount: pages.length,
    );
  }

  @override
  Future<NativeGallery> gallery(int id) async {
    final comic = await _comic(id);
    final sizes = await LocalFolders.files.pixelSizes([for (final name in comic.files) comic.refs[name]!]);
    return _gallery(comic, sizes);
  }

  @override
  Future<NativeGallery> preview(int id) async => _gallery(await _comic(id), null);

  @override
  NativeGallery? cachedPreview(int id) {
    final folder = LocalFolders.folder(folderID);
    final comic = folder == null ? null : _index.cachedComic(id, folder);
    return comic == null ? null : _gallery(comic, null);
  }

  @override
  Future<GalleryBatch> list(GalleryQuery query, {required int offset, required int count}) async {
    // A list read from the top reads the folder again, so new files show on refresh.
    final works = await _index.comics(_folder(), refresh: offset == 0);
    final terms = LocalFolders.terms(query.typed ?? query.text);
    final matching = terms.isEmpty ? works : works.where((comic) => LocalFolders.matches([comic.title, ...comic.parents].join(' '), terms)).toList();
    final sorted = query.sort == GallerySort.latest ? matching : ([...matching]..sort((a, b) => LocalFolders.naturalCompare(a.title, b.title)));
    final page = sorted.skip(offset).take(count).toList();
    return GalleryBatch(ids: [for (final comic in page) comic.id], hasMore: offset + page.length < sorted.length, total: sorted.length);
  }

  @override
  Future<Uint8List> image(GalleryPage page, {required int galleryID, required bool thumbnail}) async {
    final comic = await _comic(galleryID);
    final ref = comic.refs[page.name] ?? (throw ContentError.galleryNotFound);
    if (thumbnail) {
      final small = await LocalFolders.files.thumbnail(ref);
      if (small != null) return small;
    }
    try {
      return await LocalFolders.files.read(ref);
    } on Object {
      throw ContentError.galleryNotFound;
    }
  }
}
