import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/booru/booru_store.dart';
import 'package:tegnal/core/content/manga_urls.dart';
import 'package:tegnal/core/storage/app_database.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/core/support/sql_database.dart';
import 'package:tegnal/core/support/swift_json.dart';
import 'package:tegnal/core/sync/library_sync_adapter.dart';
import 'package:tegnal/core/sync/library_sync_record.dart';
import 'package:tegnal/core/video/tube_parser.dart';
import 'package:tegnal/core/video/video_account.dart';
import 'package:tegnal/core/video/video_models.dart';
import 'package:tegnal/core/video/video_store.dart';

/// Ported from the website and account parts of `VideoTests.swift`.
void main() {
  late String savedBase;
  setUp(() {
    savedBase = TubeParser.base;
    TubeParser.base = 'https://www.tube.example';
    ContentPreferences.defaults = MemoryPreferences();
  });
  tearDown(() => TubeParser.base = savedBase);

  VideoItem item(String key) => VideoItem(key: key, title: 'Sample $key', duration: 600);

  SqlDatabase newDatabase() {
    final database = SqlDatabase.inMemory();
    VideoStore.migrate(database);
    VideoStore.migrateLibrary(database);
    VideoStore.migrateSites(database);
    VideoStore.migrateFolderSites(database);
    return database;
  }

  test('account pages give the name and who is subscribed to', () {
    expect(TubeParser.accountNameFromLink('/users/night_owl'), 'night_owl');
    expect(TubeParser.accountNameFromLink('https://www.tube.example/users/night%20owl/videos'), 'night owl');
    expect(TubeParser.accountNameFromLink('/model/someone'), isNull);
    expect(TubeParser.accountName('<div id="menu"><a href="/users/night_owl" class="profile">Me</a></div>'), 'night_owl');
    expect(TubeParser.favoritesURL('night owl', 2), 'https://www.tube.example/users/night%20owl/videos/favorites?page=2');
    expect(TubeParser.subscriptionsURL('night owl'), 'https://www.tube.example/users/night%20owl/subscriptions');
    const page = '''
<a href="/model/harbor-films"><img src="x.jpg"> Harbor Films </a><a href="/model/harbor-films">again</a>
<a class="c" href="https://www.tube.example/channels/sample-studio"></a>
<a href="/pornstar/mira-sato">Mira Sato</a><a href="/users/night_owl">me</a><a href="/video/search?search=x">not a person</a>
''';
    final people = TubeParser.subscriptions(page, 'night_owl');
    expect([for (final person in people) person.id], ['model/harbor-films', 'channel/sample-studio', 'pornstar/mira-sato']);
    expect([for (final person in people) person.name], ['Harbor Films', 'Sample Studio', 'Mira Sato'], reason: 'A link with no words is named from its address');
  });

  test('account import saves favorites and follows subscriptions once', () async {
    final store = VideoStore(database: newDatabase());
    final performer = VideoPerson(kind: VideoPersonKind.pornstar, slug: 'mira', name: 'Mira');
    store.save(item('a'));
    final asked = <int>[];
    final result = await VideoAccountImport.run(
      store: store,
      folderName: 'From the Website',
      pause: Duration.zero,
      favorites: (page) async {
        asked.add(page);
        return page == 1 ? VideoPage(items: [item('a'), item('b')], hasMore: true) : VideoPage(items: [item('c')], hasMore: false);
      },
      subscriptions: () async => [performer],
    );
    expect(asked, [1, 2], reason: 'Pages are read in order, and reading stops at the last');
    expect(result, (videos: 2, people: 1), reason: 'A video already saved is not saved again');
    final folder = store.folders.firstWhere((folder) => folder.name == 'From the Website');
    expect({for (final entry in store.savedIn(folder.id)) entry.item.key}, {'b', 'c'});
    expect(store.folderID(item('a')), '', reason: 'What was saved before stays where it was');
    expect(store.isFollowing(performer), isTrue);
    final again = await VideoAccountImport.run(
      store: store,
      folderName: 'From the Website',
      pause: Duration.zero,
      favorites: (_) async => VideoPage(items: [item('a'), item('b')], hasMore: false),
      subscriptions: () async => [performer],
    );
    expect(again, (videos: 0, people: 0), reason: 'A second import adds nothing');
  });

  test('a favorite kept only in Downloads is saved by an account import', () async {
    final store = VideoStore(database: newDatabase());
    store.isDownloaded = (_) => true;
    store.keepDownloaded(item('a'));
    expect(store.isSaved(item('a')), isFalse);
    final result = await VideoAccountImport.run(
      store: store,
      folderName: 'From the Website',
      pause: Duration.zero,
      favorites: (_) async => VideoPage(items: [item('a')], hasMore: false),
      subscriptions: () async => [],
    );
    expect(result.videos, 1);
    expect(store.isSaved(item('a')), isTrue);
    expect(store.folderID(item('a')), store.folders.firstWhere((folder) => folder.name == 'From the Website').id);
  });

  // An import asked for while one runs is not dropped: it waits, then runs, and the two never read at once.
  test('an account import asked for during one runs after it', () async {
    final store = VideoStore(database: newDatabase());
    final events = <String>[];
    final first = VideoAccountImport.run(
      site: 's',
      store: store,
      folderName: 'F',
      pause: Duration.zero,
      favorites: (_) async {
        events.add('first');
        await Future<void>.delayed(const Duration(milliseconds: 100));
        events.add('first done');
        return VideoPage(items: [item('a')], hasMore: false);
      },
      subscriptions: () async => [],
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final second = await VideoAccountImport.run(
      site: 's',
      store: store,
      folderName: 'F',
      pause: Duration.zero,
      favorites: (_) async {
        events.add('second');
        return VideoPage(items: [item('b')], hasMore: false);
      },
      subscriptions: () async => [],
    );
    expect((await first).videos, 1);
    expect(events, ['first', 'first done', 'second']);
    expect(second.videos, 1, reason: 'The second request ran, rather than being dropped');
    expect(store.isSaved(item('b')), isTrue);
  });

  // Pull to refresh reads only what is new, and a website at most once in half a minute.
  test('refresh reads new favorites at most every half minute', () async {
    final refresh = VideoLibraryRefresh();
    final now = DateTime(2026, 12, 3, 12);
    expect(refresh.mayRead('s', now: now), isTrue);
    expect(refresh.mayRead('s', now: now.add(const Duration(seconds: 10))), isFalse, reason: 'Pulled again soon: not read');
    expect(refresh.mayRead('t', now: now.add(const Duration(seconds: 10))), isTrue, reason: 'Each website on its own');
    expect(refresh.mayRead('s', now: now.add(const Duration(seconds: 31))), isTrue);

    final store = VideoStore(database: newDatabase());
    store.save(item('old'));
    final asked = <int>[];
    var subscriptions = 0;
    final result = await VideoAccountImport.run(
      newOnly: true,
      store: store,
      folderName: 'F',
      pause: Duration.zero,
      favorites: (page) async {
        asked.add(page);
        return page == 1 ? VideoPage(items: [item('new'), item('old')], hasMore: true) : VideoPage(items: [item('old')], hasMore: true);
      },
      subscriptions: () async {
        subscriptions++;
        return [];
      },
    );
    expect(asked, [1, 2], reason: 'Reading stops at the first page that brings nothing new');
    expect(result.videos, 1);
    expect(subscriptions, 0, reason: 'A refresh leaves subscriptions alone');
  });

  test('connected sites are chosen by address and old videos keep their place', () {
    final database = SqlDatabase.inMemory();
    VideoStore.migrate(database);
    VideoStore.migrateLibrary(database);
    // A video kept before websites were connected by address: its id named its website.
    final payload = encodeJson(VideoItem(site: 'oldsite', key: 'k1', title: 'Old').toJson());
    database.execute("INSERT INTO video_saved VALUES ('oldsite:k1', ?, 1, '')", [payload]);
    VideoStore.migrateSites(database);
    VideoStore.migrateFolderSites(database);
    final store = VideoStore(database: database);
    expect([for (final entry in store.saved) entry.id], ['tube:k1'], reason: 'It is filed under its kind of website');
    expect(store.isSaved(VideoItem(key: 'k1', title: 'Old')), isTrue);
    expect(store.selectedSite, isNull);
    expect(store.connect('http://plain.example'), isNull, reason: 'Only secure addresses connect');

    final first = store.connect('https://www.tube.example/some/path?x=1')!;
    expect(first.baseURL, 'https://www.tube.example');
    expect(first.domain, 'tube.example');
    expect(TubeParser.base, 'https://www.tube.example');
    expect(TubeParser.playbackHeaders['Origin'], 'https://www.tube.example');
    final second = store.connect('https://second.example')!;
    expect(store.selectedSite?.id, second.id);
    expect(TubeParser.base, 'https://second.example');
    expect(store.connect('https://www.tube.example')?.id, first.id, reason: 'The same address is not connected twice');
    expect(store.selectedSite?.id, first.id);
    expect(TubeParser.base, 'https://www.tube.example');
    expect([for (final site in VideoStore(database: database).sites) site.domain], ['tube.example', 'second.example']);
    store.select(second);
    expect(TubeParser.base, 'https://second.example');
    store.disconnect(first);
    expect(store.selectedSite?.id, second.id);
    expect(TubeParser.isOwn('www.second.example'), isTrue);
    expect(TubeParser.isOwn('notsecond.example'), isFalse);
    store.disconnect(second);
    expect(store.sites, isEmpty);
    expect(TubeParser.base, 'https://video.invalid');
  });

  test('the sync accepts only a site at its home address, and connected sites reach another device', () {
    SyncValue row(String address) => SyncValue.blob(encodeJson(VideoSite(id: 's', name: 'Site', baseURL: address, engine: VideoEngine.tube).toJson()));
    expect(VideoStore.accepts('video_sites', {'id': const SyncValue.text('s'), 'payload': row('https://www.tube.example'), 'position': const SyncValue.integer(0)}), isTrue);
    expect(VideoStore.accepts('video_sites', {'id': const SyncValue.text('s'), 'payload': row('https://www.tube.example/path'), 'position': const SyncValue.integer(0)}), isFalse);
    expect(VideoStore.accepts('video_sites', {'id': const SyncValue.text('s'), 'payload': row('http://www.tube.example'), 'position': const SyncValue.integer(0)}), isFalse);
    expect(VideoStore.accepts('video_sites', {'id': const SyncValue.text('s'), 'payload': SyncValue.blob('nope'.codeUnits), 'position': const SyncValue.integer(0)}), isFalse);

    LibrarySyncAdapter adapter() {
      final preferences = AppPreferences.memory();
      return LibrarySyncAdapter(
        manga: AppDatabase.inMemory(preferences: preferences),
        booru: BooruStore.inMemory(preferences: preferences),
        mangaDefaults: preferences.defaults,
        booruDefaults: preferences.booruDefaults,
      );
    }

    final a = adapter(), b = adapter();
    final site = VideoStore(database: a.booru.database).connect('https://www.tube.example/x')!;
    final la = LibrarySyncLedger(), lb = LibrarySyncLedger();
    la.capture(a.snapshot(), device: 'A');
    lb.capture(b.snapshot(), device: 'B');
    la.merge(lb.changes);
    lb.merge(la.changes);
    b.apply(lb.changes);
    expect([for (final other in VideoStore(database: b.booru.database).sites) other.baseURL], [site.baseURL]);
  });

  test('each website keeps its own library and global folders show under all', () {
    final database = newDatabase();
    final store = VideoStore(database: database);
    // Kept before any website was connected: the first one connected takes it.
    store.save(item('early'));
    final first = store.connect('https://first.example')!;
    final trips = store.addFolder('Trips')!;
    expect(trips.site, first.id);
    store.save(item('a'), folderID: trips.id);
    store.record(item('a'), position: 100, duration: 600);
    store.enqueue(item('q'));
    expect({for (final entry in store.saved) entry.item.key}, {'early', 'a'});

    final second = store.connect('https://second.example')!;
    expect(store.selectedSite?.id, second.id);
    expect(store.saved, isEmpty, reason: 'Another website, another library');
    expect(store.folders, isEmpty);
    expect(store.history, isEmpty);
    expect(store.queue, isEmpty);
    expect(store.popQueue(), isNull);
    final other = store.addFolder('Trips')!;
    expect(other.id, isNot(trips.id), reason: 'The same name may be used again under another website');
    store.save(item('b'), folderID: other.id);
    store.setGlobal(other, true);

    store.select(first);
    expect({for (final entry in store.saved) entry.item.key}, {'early', 'a'});
    expect({for (final folder in store.folders) folder.id}, {trips.id, other.id}, reason: 'A global folder shows under every website');
    expect(store.savedIn(other.id), isEmpty, reason: 'but holds only the chosen website\'s videos there');
    expect([for (final queued in store.queue) queued.key], ['q']);
    expect(store.resumePosition(item('a')), 97);
    store.clearHistory();
    store.select(second);
    final reopened = VideoStore(database: database);
    reopened.select(second);
    expect([for (final entry in reopened.saved) entry.item.key], ['b']);
    expect([for (final folder in reopened.folders) folder.id], [other.id]);
    store.disconnect(first);
    store.disconnect(second);
  });
}
