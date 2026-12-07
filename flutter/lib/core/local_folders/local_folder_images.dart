import '../booru/booru_client.dart';
import '../booru/booru_models.dart';
import '../study/study_models.dart';
import 'local_folder_files.dart';
import 'local_folders.dart';

extension LocalFolderServer on BooruServer {
  /// A folder on this device connected to image mode, read by [LocalFolderImages], never contacted.
  bool get isLocalFolder => LocalFolders.isServer(baseURL);
}

/// A folder inside a connected image folder, as a tile to step into.
class LocalImageFolder {
  const LocalImageFolder({required this.id, required this.name, required this.path, required this.images, required this.folders, this.cover});

  /// Also the pool number its list is opened with.
  final int id;
  final String name;
  final String path;

  /// Images directly inside, and folders inside.
  final int images;
  final int folders;

  /// The first image found inside, as its address, for the tile.
  final String? cover;
}

/// A connected folder read as an image server: each folder's images newest first, the folders
/// inside it as tiles (pools), and a search that looks through every folder for the words in
/// folder and file names.
class LocalFolderImages implements BooruProviding {
  static LocalFolderImages shared = LocalFolderImages();
  static const pageSize = 40;

  /// Folder lists are opened as pools; their numbers name paths read this session.
  final _paths = <int, ({String site, String path})>{};

  (LocalFolder, String) _root(BooruServer server) {
    final folder = LocalFolders.folderForServer(server);
    if (folder == null) throw const BooruError(BooruErrorKind.invalidResponse);
    return (folder, folder.location);
  }

  Future<({List<LocalFolderEntry> images, List<LocalFolderEntry> folders})> _listing(LocalFolder folder, String path, String ref) async {
    List<LocalFolderEntry> items;
    try {
      items = await LocalFolderPaths.list(folder, path, ref);
    } on Object {
      items = const [];
    }
    return (
      images: items.where((item) => !item.isDirectory && LocalFolders.isImage(item.name)).toList(),
      folders: items.where((item) => item.isDirectory).toList()..sort((a, b) => LocalFolders.naturalCompare(a.name, b.name)),
    );
  }

  /// Images as posts: their folders are their tags, so tag taps and searches find their neighbours.
  Future<List<BooruPost>> _posts(List<(LocalFolderEntry, String)> files, LocalFolder folder, BooruServer server) async {
    final sizes = await LocalFolders.files.pixelSizes([for (final (entry, _) in files) entry.ref]);
    return [
      for (final (index, (entry, path)) in files.indexed)
        () {
          final address = LocalFolders.address(folder.siteKey, path);
          final parts = path.split('/');
          return BooruPost(
            serverID: server.id,
            postID: LocalFolders.postID(folder.seed, path),
            previewURL: address,
            sampleURL: address,
            fileURL: address,
            width: sizes[index].$1,
            height: sizes[index].$2,
            tags: [for (final part in parts.sublist(0, parts.length - 1)) part.replaceAll(' ', '_').toLowerCase()],
            artists: const [],
            rating: 'g',
            score: 0,
            fileExtension: LocalFolders.extension(entry.name),
          );
        }(),
    ];
  }

  Future<BooruBatch> _page(List<(LocalFolderEntry, String)> files, int page, LocalFolder folder, BooruServer server) async {
    final slice = files.skip(page * pageSize).take(pageSize).toList();
    return BooruBatch(posts: await _posts(slice, folder, server), hasMore: (page + 1) * pageSize < files.length);
  }

  /// Images directly in a folder, newest first.
  Future<BooruBatch> _images(String path, BooruServer server, int page) async {
    final (folder, _) = _root(server);
    final ref = await LocalFolderPaths.resolve(folder, path);
    if (ref == null) return const BooruBatch(posts: [], hasMore: false);
    final images = (await _listing(folder, path, ref)).images
      ..sort((a, b) => a.modified != b.modified ? b.modified.compareTo(a.modified) : LocalFolders.naturalCompare(a.name, b.name));
    return _page([for (final image in images) (image, path.isEmpty ? image.name : '$path/${image.name}')], page, folder, server);
  }

  @override
  Future<BooruBatch> posts(BooruServer server, String query, int page) async {
    // Words a website would read as orders or ratings mean nothing here.
    final words = LocalFolders.terms(query.split(RegExp(r'\s+')).where((word) => !word.contains(':')).join(' '));
    if (words.isEmpty) return _images('', server, page);
    final (folder, root) = _root(server);
    final found = <(LocalFolderEntry, String)>[];
    Future<void> visit(String ref, List<String> path) async {
      if (path.length > LocalFolderIndex.maximumDepth) return;
      final listing = await _listing(folder, path.join('/'), ref);
      for (final image in listing.images) {
        final relative = [...path, image.name].join('/');
        if (LocalFolders.matches(relative.replaceAll('/', ' '), words)) found.add((image, relative));
      }
      for (final child in listing.folders) {
        await visit(child.ref, [...path, child.name]);
      }
    }

    await visit(root, const []);
    found.sort((a, b) => b.$1.modified.compareTo(a.$1.modified));
    return _page(found, page, folder, server);
  }

  /// The folders inside [path], for tiles above its images.
  Future<List<LocalImageFolder>> folders(BooruServer server, String path) async {
    final (folder, _) = _root(server);
    final ref = await LocalFolderPaths.resolve(folder, path);
    if (ref == null) return const [];
    final children = (await _listing(folder, path, ref)).folders;
    return Future.wait([
      for (final child in children)
        () async {
          final inner = path.isEmpty ? child.name : '$path/${child.name}';
          final listing = await _listing(folder, inner, child.ref);
          final cover = await _cover(folder, inner, child.ref, 0, listing);
          final tile = LocalImageFolder(
            id: _poolID(folder, inner),
            name: child.name,
            path: inner,
            images: listing.images.length,
            folders: listing.folders.length,
            cover: cover == null ? null : LocalFolders.address(folder.siteKey, cover),
          );
          _paths[tile.id] = (site: folder.siteKey, path: inner);
          return tile;
        }(),
    ]);
  }

  /// The first image found inside, three folders deep at most, as its path.
  Future<String?> _cover(
    LocalFolder folder,
    String path,
    String ref,
    int depth, [
    ({List<LocalFolderEntry> images, List<LocalFolderEntry> folders})? known,
  ]) async {
    final listing = known ?? await _listing(folder, path, ref);
    if (listing.images.isNotEmpty) {
      final first = listing.images.reduce((a, b) => LocalFolders.naturalOrder(b.name, a.name) ? b : a);
      return '$path/${first.name}';
    }
    if (depth >= 3) return null;
    for (final child in listing.folders) {
      final found = await _cover(folder, '$path/${child.name}', child.ref, depth + 1);
      if (found != null) return found;
    }
    return null;
  }

  int _poolID(LocalFolder folder, String path) => LocalFolders.postID('${folder.seed}\u0001', path);

  /// The path a folder list was opened for.
  String? pathOfPool(int id) => _paths[id]?.path;

  @override
  Future<List<BooruPool>> pools(BooruServer server, String query, int page) async {
    if (page != 0) return const [];
    final words = LocalFolders.terms(query);
    final (folder, root) = _root(server);
    final result = <BooruPool>[];
    Future<void> visit(String ref, List<String> path) async {
      if (path.length > LocalFolderIndex.maximumDepth) return;
      final listing = await _listing(folder, path.join('/'), ref);
      if (path.isNotEmpty && listing.images.isNotEmpty) {
        final relative = path.join('/');
        final folded = LocalFolders.folded(relative);
        if (words.every((term) => term.excluded != folded.contains(term.word))) {
          final id = _poolID(folder, relative);
          _paths[id] = (site: folder.siteKey, path: relative);
          result.add(BooruPool(id: id, name: relative, count: listing.images.length, hasKnownCount: true));
        }
      }
      for (final child in listing.folders) {
        await visit(child.ref, [...path, child.name]);
      }
    }

    await visit(root, const []);
    return result;
  }

  @override
  Future<BooruBatch> poolPosts(BooruServer server, int poolID, int page) async {
    final path = _paths[poolID]?.path;
    if (path == null) return const BooruBatch(posts: [], hasMore: false);
    return _images(path, server, page);
  }

  @override
  Future<List<BooruTag>> suggestions(BooruServer server, String token) async => const [];
  @override
  Future<List<BooruNote>> notes(BooruServer server, int postID) async => const [];
  @override
  Future<BooruPost> details(BooruServer server, BooruPost post) async => post;
  @override
  Future<List<BooruTag>> tags(BooruServer server, List<String> names) async => const [];
  @override
  Future<StudyWiki?> wiki(BooruServer server, String tag) async => null;
  @override
  Future<List<StudyRelatedTag>> relatedTags(BooruServer server, String tag) async => const [];
}
