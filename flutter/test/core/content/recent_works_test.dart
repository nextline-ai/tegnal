// `RecentWorksTests` and the Safe Mode server rule from native-ios/TEGNALTests.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/booru/booru_models.dart';
import 'package:tegnal/core/booru/booru_store.dart';
import 'package:tegnal/core/content/reading_queue.dart';
import 'package:tegnal/core/content/recent_works.dart';
import 'package:tegnal/core/storage/work_query.dart';
import 'package:tegnal/core/support/preferences.dart';

void main() {
  late Directory covers;
  setUp(() => covers = Directory.systemTemp.createTempSync('recent-works'));
  tearDown(() {
    if (covers.existsSync()) covers.deleteSync(recursive: true);
  });

  RecentWork work(int id, {String title = '', List<String> tags = const []}) => RecentWork(
    item: ReadingQueueItem(id: id, title: title.isEmpty ? 'Work $id' : title, artists: '', details: ''),
    openedAt: DateTime.fromMillisecondsSinceEpoch(id * 1000),
    language: 'korean',
    type: 'manga',
    tags: tags,
  );

  test('recent works keep the newest first up to the chosen count', () async {
    final preferences = MemoryPreferences();
    final recents = RecentWorks(preferences, covers: covers);
    expect(recents.limit, 50, reason: 'Fifty works unless changed');
    for (var id = 1; id <= 70; id++) {
      recents.opened(work(id));
    }
    expect(recents.entries.length, 50);
    expect(recents.entries.first.id, 70);
    expect(recents.entries.last.id, 21);

    recents.opened(work(30), cover: Future.value(Uint8List.fromList([1, 2, 3])));
    expect(recents.entries.first.id, 30, reason: 'Opening a work again moves it to the top');
    expect(recents.entries.where((entry) => entry.id == 30).length, 1);
    await Future<void>.delayed(Duration.zero);
    expect(recents.cover(30), [1, 2, 3]);

    recents.setLimit(20);
    expect(recents.entries.length, 20, reason: 'A lower count drops the oldest at once');
    expect(RecentWorks(preferences, covers: covers).entries.map((entry) => entry.id), recents.entries.map((entry) => entry.id));

    recents.setLimit(900);
    expect(recents.limit, 500, reason: 'Five hundred at most');

    recents.setLimit(0);
    expect(recents.entries, isEmpty, reason: "Don't Keep clears the list");
    recents.opened(work(99));
    expect(recents.entries, isEmpty, reason: 'and keeps nothing new');
  });

  test('recent works are searched as Saved is', () {
    final entry = work(7, title: 'Summer Trip', tags: ['female:glasses', 'artist:someone', 'tag:school']);
    expect(entry.matches(WorkQuery('summer')), isTrue);
    expect(entry.matches(WorkQuery('female:glasses')), isTrue);
    expect(entry.matches(WorkQuery('artist:someone summer')), isTrue);
    expect(entry.matches(WorkQuery('language:korean')), isTrue);
    expect(entry.matches(WorkQuery('7')), isTrue);
    expect(entry.matches(WorkQuery('-female:glasses')), isFalse);
    expect(entry.matches(WorkQuery('female:glass')), isFalse, reason: 'A namespaced term matches a whole tag');
    expect(entry.matches(WorkQuery('winter')), isFalse);
  });

  test('recent images keep their own count', () {
    final preferences = MemoryPreferences();
    final recents = RecentImages(preferences);
    expect(recents.limit, 50);
    recents.setLimit(0);
    expect(RecentImages(preferences).limit, 0);
  });

  test('Safe Mode keeps Saved and Explore to Safebooru and brings the servers back when it is off', () {
    final store = BooruStore.inMemory();
    var safe = false;
    store.safeMode = () => safe;
    final other = BooruServer(id: 'other', name: 'Other', baseURL: 'https://images.example', engine: BooruEngine.danbooru);
    store.saveServer(other);
    store.select(other);
    safe = true;
    store.enterSafeMode();
    expect(store.selectedServers.map((server) => server.isSafebooru), [true], reason: 'Safe Mode goes straight to Safebooru');
    expect(store.selectableServers.map((server) => server.isSafebooru), [true], reason: 'Explore offers Safebooru alone');
    store.select(other);
    store.toggleServer(other);
    expect(store.selectedServers.map((server) => server.isSafebooru), [true], reason: "Another server can't be chosen while it is on");

    // Saved shows only what came from Safebooru, whatever the other server's rating says.
    final safebooruID = store.servers.firstWhere((server) => server.isSafebooru).id;
    BooruPost post(String server, int id, String rating) =>
        BooruPost(serverID: server, postID: id, width: 1, height: 1, tags: ['scenery'], artists: const [], rating: rating, score: 0, fileExtension: 'jpg');
    final saved = [post('other', 1, 'g'), post('other', 2, 'explicit'), post('other', 3, 'general'), post(safebooruID, 4, 'q')];
    for (final item in saved) {
      store.saveFavorite(item);
    }
    expect(store.visibleFavorites().map((post) => post.postID).toSet(), {4});
    expect(saved.map(store.isShownInSafeMode), [false, false, false, true]);

    // A launch keeps it, even when another device or a backup chose other servers meanwhile.
    store.setSetting('selected_servers', '["other"]');
    store.reload();
    store.applySafeMode();
    expect(store.selectedServers.map((server) => server.isSafebooru), [true]);

    safe = false;
    store.leaveSafeMode();
    expect(store.selectedServerIDs, ['other'], reason: 'Turning it off chooses the servers chosen before');
    expect(store.visibleFavorites().map((post) => post.postID).toSet(), {
      1,
      2,
      3,
    }, reason: "Without Safe Mode the chosen server's saved images show, whatever their rating");
    expect(store.selectableServers, hasLength(2));
    safe = true;
    store.enterSafeMode();
    expect(store.servers.where((server) => server.isSafebooru).length, 1, reason: 'An existing Safebooru is reused');
  });

  test('a missing cover comes back from the website once a launch', () async {
    final red = Uint8List.fromList([7, 7, 7]);
    final recents = RecentWorks(MemoryPreferences(), covers: covers);
    recents.opened(work(5), cover: Future.value(red));
    recents.opened(work(6));
    await Future<void>.delayed(Duration.zero);
    expect(recents.hasCover(5), isTrue);
    var asked = 0;
    recents.websiteCover = (id) async {
      asked++;
      return red;
    };
    var notified = 0;
    recents.addListener(() => notified++);
    await recents.recoverCover(6);
    await recents.recoverCover(6);
    await recents.recoverCover(5);
    await recents.recoverCover(9);
    expect(recents.hasCover(6), isTrue);
    expect(recents.cover(6), red);
    expect(asked, 1, reason: 'Asked once, and never for a cover that is there or a work not in the list');
    expect(recents.coverRevision, 1);
    expect(notified, 1, reason: 'The card showing it redraws');
    expect(File('${covers.path}/6.jpg').existsSync(), isTrue, reason: 'Covers stay in the cache folder');
  });
}
