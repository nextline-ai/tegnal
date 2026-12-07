import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/booru/booru_client.dart';
import 'package:tegnal/core/booru/booru_image_cache.dart';
import 'package:tegnal/core/booru/booru_models.dart';
import 'package:tegnal/core/booru/booru_store.dart';
import 'package:tegnal/core/content/content_environment.dart';
import 'package:tegnal/core/content/content_errors.dart';
import 'package:tegnal/core/content/cover_queue.dart';
import 'package:tegnal/core/content/gallery_content.dart';
import 'package:tegnal/core/content/site_fallback_content.dart';
import 'package:tegnal/core/local_folders/local_folder_files.dart';
import 'package:tegnal/core/local_folders/local_folder_images.dart';
import 'package:tegnal/core/local_folders/local_folders.dart';
import 'package:tegnal/core/storage/app_database.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/core/sync/library_sync_adapter.dart';

import '../content/content_test_support.dart';

/// Ported from `LocalFolderTests`: folders on this device connected as a comics site or an image
/// server, what is read from them, how their numbers stay apart from websites', and that nothing
/// of theirs leaves the device. Plain directories stand in for the phone's document trees.
void main() {
  late Directory root;
  final added = <String>[];

  setUp(() {
    resetContent();
    LocalFolders.files = const DirectoryFiles();
    final base = Directory.systemTemp.createTempSync('local-folder-');
    root = Directory('${base.path}/Library')..createSync();
  });

  tearDown(() {
    for (final id in added) {
      LocalFolders.remove(id);
    }
    added.clear();
    root.parent.deleteSync(recursive: true);
  });

  void image(String path, {int width = 40, int height = 60, int age = 0}) {
    final file = File('${root.path}/$path')..parent.createSync(recursive: true);
    file.writeAsBytesSync(png(width, height));
    file.setLastModifiedSync(DateTime.now().subtract(Duration(seconds: age)));
  }

  Future<LocalFolder> connect(LocalFolderKind kind) async {
    final folder = await LocalFolders.add(location: root.path, name: 'Library', kind: kind);
    added.add(folder.id);
    return folder;
  }

  test('numbers match the iOS app for the same folder and path', () {
    expect(LocalFolders.workID('Library', 'Artist A/Work One'), 9982207226);
    expect(LocalFolders.workID('만화', ''), 9793993753);
    expect(LocalFolders.postID('Library', 'cat.png'), 584913651100484);
    expect(LocalFolders.postID('Library\u0001', 'Trips'), 2667206628175078);
  });

  test('each folder of images is one comic with pages in Finder order', () async {
    image('Artist A/Work One/10.png', age: 100);
    image('Artist A/Work One/2.png', age: 100);
    image('Artist A/Work One/1.png', age: 100);
    image('Work Two/001.png', width: 80, height: 30, age: 10);
    File('${root.path}/Work Two/readme.txt').writeAsStringSync('notes');
    Directory('${root.path}/Empty').createSync();

    final folder = await connect(LocalFolderKind.comics);
    expect(LocalFolders.isSite(folder.siteKey), isTrue);
    expect(ContentEnvironment.supportsComicsAddress(folder.siteKey), isTrue, reason: "A folder's key is accepted where a website's address is");
    final source = LocalFolderContent.forSite(folder.siteKey)!;

    final list = await source.list(const GalleryQuery(), offset: 0, count: 24);
    expect(list.ids, hasLength(2), reason: 'Only folders that hold images are works');
    expect(list.hasMore, isFalse);
    final newest = await source.gallery(list.ids[0]);
    expect(newest.title, 'Work Two', reason: 'Newest first');
    expect(newest.pages.map((page) => page.name), ['001.png'], reason: 'Only images are pages');
    expect([newest.pages[0].width, newest.pages[0].height], [80, 30]);

    final older = await source.gallery(list.ids[1]);
    expect(older.title, 'Work One');
    expect(older.pages.map((page) => page.name), ['1.png', '2.png', '10.png']);
    expect(older.tags, ['Artist_A'], reason: 'The folders around a work are its tags');
    for (final id in list.ids) {
      expect(LocalFolders.isWorkID(id), isTrue, reason: 'Folder works are numbered in their own band');
    }
    expect(older.id, LocalFolders.workID('Library', 'Artist A/Work One'));

    final page = await source.image(older.pages[2], galleryID: older.id, thumbnail: false);
    expect(ImageHeader.size(page), (40, 60));
    expect(await source.image(older.pages[0], galleryID: older.id, thumbnail: true), isNotEmpty);

    final found = await source.list(const GalleryQuery(text: 'artist_a'), offset: 0, count: 24);
    expect(found.ids, [older.id], reason: 'A search matches folder names, underscores as spaces');
    final excluded = await source.list(const GalleryQuery(text: 'work -two'), offset: 0, count: 24);
    expect(excluded.ids, [older.id]);

    // Connecting the same folder again keeps its numbers, so saved works open again.
    LocalFolders.remove(folder.id);
    final again = await connect(LocalFolderKind.comics);
    expect(again.id, isNot(folder.id));
    final reread = await LocalFolderContent.forSite(again.siteKey)!.list(const GalleryQuery(), offset: 0, count: 24);
    expect(reread.ids, list.ids);
  });

  test('a new file shows when the list is read from the top', () async {
    image('Work/1.png');
    final folder = await connect(LocalFolderKind.comics);
    final source = LocalFolderContent.forSite(folder.siteKey)!;
    final first = await source.list(const GalleryQuery(), offset: 0, count: 24);
    image('Another/1.png');
    final refreshed = await source.list(const GalleryQuery(), offset: 0, count: 24);
    expect(first.ids, hasLength(1));
    expect(refreshed.ids, hasLength(2));
  });

  test('a folder that cannot be read is not connected', () async {
    await expectLater(LocalFolders.add(location: '${root.path}/missing', name: 'missing', kind: LocalFolderKind.comics), throwsA(isA<LocalFolderUnreadable>()));
    expect(LocalFolders.all, isEmpty);
  });

  test('connecting a comics folder checks it as the site', () async {
    image('Work/1.png');
    final environment = ContentEnvironment(browserPreferences: MemoryPreferences());
    final folder = await environment.connectComicsFolder(location: root.path, name: 'Library');
    added.add(folder.id);
    expect(environment.mangaSiteAddress, folder.siteKey);
    expect(environment.isSiteVerified, isTrue);
    expect(environment.comicSites, contains(folder.siteKey));
    expect(LocalFolders.displayName(folder.siteKey), 'Library');
    environment.removeComicsSite(folder.siteKey);
    expect(LocalFolders.folder(folder.id), isNull, reason: 'Removing the site lets go of the folder');
  });

  test("folder works and website works never answer for each other", () async {
    const localID = LocalFolders.workIDStart + 7;
    final website = _NamedSource({localID: "website's", 5: 'five'});
    final folder = _NamedSource({localID: 'mine', 5: 'not mine'});
    const key = '0000abcd${LocalFolders.siteSuffix}';
    final content = SiteFallbackContent(
      primary: website,
      sourceFor: (site) => site == key ? folder : website,
      sites: () => ('a.example', ['a.example', key]),
      memory: WorkSiteMemory(),
    );
    expect(content.candidates(localID), [key]);
    expect(content.candidates(5), ['a.example']);
    expect((await content.gallery(localID)).title, 'mine');
    expect((await content.gallery(5)).title, 'five');

    // A folder checked as the site lists its own works.
    final checked = SiteFallbackContent(
      primary: website,
      sourceFor: (site) => site == key ? folder : website,
      sites: () => (key, ['a.example', key]),
      memory: WorkSiteMemory(),
    );
    await checked.list(const GalleryQuery(), offset: 0, count: 10);
    expect(folder.lists, 1);
    expect(website.lists, 0);

    // A folder gone from the device leaves its works unopened rather than asking websites.
    final gone = SiteFallbackContent(primary: website, sourceFor: (_) => website, sites: () => ('a.example', ['a.example']), memory: WorkSiteMemory());
    await expectLater(gone.gallery(localID), throwsA(ContentError.galleryNotFound));
    expect(
      CoverFillGuard.skipped(['a.example', key], blocks: (site) => site == 'a.example'),
      isEmpty,
      reason: "A folder doesn't count as another website a fill could read instead",
    );
  });

  test('image folders browse folder by folder and search every folder', () async {
    image('cat.png', age: 50);
    image('dog.png', age: 10);
    image('Trips/Seoul/tower.png');
    image('Trips/beach.png');
    final folder = await connect(LocalFolderKind.images);
    final server = BooruServer(name: folder.name, baseURL: folder.serverURL, engine: BooruEngine.gelbooru);
    expect(server.isLocalFolder, isTrue);

    String? last(BooruPost post) => Uri.parse(post.fileURL!).pathSegments.last;
    final top = await BooruClient.shared.posts(server, '', 0);
    expect(top.posts.map(last), ['dog.png', 'cat.png'], reason: "The folder's own images, newest first");
    expect([top.posts.first.width, top.posts.first.height], [40, 60]);

    final folders = await LocalFolderImages.shared.folders(server, '');
    expect(folders.map((folder) => folder.name), ['Trips']);
    expect([folders[0].images, folders[0].folders], [1, 1]);
    expect(folders[0].cover, isNotNull);
    final inside = await BooruClient.shared.poolPosts(server, folders[0].id, 0);
    expect(inside.posts.map(last), ['beach.png']);
    expect(inside.posts.first.tags, ['trips'], reason: "Its folders are an image's tags");

    final searched = await BooruClient.shared.posts(server, 'seoul order:score', 0);
    expect(searched.posts.map(last), ['tower.png']);

    final address = searched.posts.first.fileURL!;
    expect(Uri.parse(address).host, folder.siteKey);
    expect(await LocalFolders.fileFor(address), File('${root.path}/Trips/Seoul/tower.png').path);
    final caches = Directory.systemTemp.createTempSync('local-folder-cache-');
    addTearDown(() => caches.deleteSync(recursive: true));
    final viewer = BooruImageCache.viewer(caches);
    expect(ImageHeader.size(await viewer.load(address, server)), (40, 60));
    expect(caches.listSync(recursive: true).whereType<File>(), isEmpty, reason: 'A folder image is never copied into the cache');
    expect(await LocalFolders.fileFor('https://${folder.siteKey}/Trips/../../secret.png'), isNull, reason: 'An address never reaches outside its folder');
  });

  test('folder works stay off other devices', () {
    final preferences = AppPreferences.memory();
    final manga = AppDatabase.inMemory(preferences: preferences);
    manga.upsertWork(galleryId: 12345, title: 'website work');
    manga.upsertWork(galleryId: LocalFolders.workIDStart + 1, title: 'folder work', site: '0000abcd${LocalFolders.siteSuffix}');
    final booru = BooruStore.inMemory(preferences: preferences);
    final folderServer = BooruServer(name: 'Pictures', baseURL: 'https://0000abcd${LocalFolders.siteSuffix}', engine: BooruEngine.gelbooru);
    booru.saveServer(folderServer);
    booru.setBlacklist('rule', serverID: folderServer.id);
    final adapter = LibrarySyncAdapter(manga: manga, booru: booru, mangaDefaults: preferences.defaults, booruDefaults: preferences.booruDefaults);
    final rows = adapter.snapshot().values;
    final works = rows.where((row) => row.table == 'manga.works').map((row) => row.values['gallery_id']?.integer).nonNulls;
    expect(works, [12345]);
    expect(
      rows.where((row) => row.table == 'booru.servers' && String.fromCharCodes(row.values['payload']?.data ?? []).contains(LocalFolders.siteSuffix)),
      isEmpty,
    );
    expect(
      rows.where((row) => row.values['server_id']?.string == folderServer.id || row.values['server_id']?.string == folderServer.canonicalAddress),
      isEmpty,
    );
    expect(rows.where((row) => row.values['key']?.string?.startsWith('blacklist.') ?? false), isEmpty);
  });

  test('image headers give pixel sizes without decoding', () {
    expect(ImageHeader.size(png(12, 34)), (12, 34));
    expect(ImageHeader.size(Uint8List.fromList('GIF89a'.codeUnits + [5, 0, 7, 0])), (5, 7));
    expect(ImageHeader.size(Uint8List.fromList(const [1, 2, 3])), (0, 0));
  });
}

class _NamedSource extends ContentProviding {
  _NamedSource(this.works);
  final Map<int, String> works;
  int lists = 0;

  @override
  Future<NativeGallery> gallery(int id) async {
    final title = works[id];
    if (title == null) throw ContentError.galleryNotFound;
    return NativeGallery(id: id, title: title, artists: const [], language: '', type: '', tags: const [], pages: const []);
  }

  @override
  Future<GalleryBatch> list(GalleryQuery query, {required int offset, required int count}) async {
    lists += 1;
    return GalleryBatch(ids: works.keys.toList(), hasMore: false);
  }

  @override
  Future<Uint8List> image(GalleryPage page, {required int galleryID, required bool thumbnail}) async => Uint8List(0);
}

/// A PNG of one colour, written by hand so the test needs no image library.
Uint8List png(int width, int height) {
  List<int> u32(int value) => [value >> 24 & 255, value >> 16 & 255, value >> 8 & 255, value & 255];
  List<int> chunk(String type, List<int> data) {
    final body = [...type.codeUnits, ...data];
    return [...u32(data.length), ...body, ...u32(_crc(body))];
  }

  final raw = <int>[
    for (var y = 0; y < height; y++) ...[
      0,
      for (var x = 0; x < width; x++) ...[40, 160, 170],
    ],
  ];
  return Uint8List.fromList([
    0x89,
    0x50,
    0x4E,
    0x47,
    0x0D,
    0x0A,
    0x1A,
    0x0A,
    ...chunk('IHDR', [...u32(width), ...u32(height), 8, 2, 0, 0, 0]),
    ...chunk('IDAT', zlib.encode(raw)),
    ...chunk('IEND', const []),
  ]);
}

int _crc(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final byte in bytes) {
    crc ^= byte;
    for (var bit = 0; bit < 8; bit++) {
      crc = crc & 1 != 0 ? (crc >>> 1) ^ 0xEDB88320 : crc >>> 1;
    }
  }
  return crc ^ 0xFFFFFFFF;
}
