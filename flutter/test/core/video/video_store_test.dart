import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/booru/booru_backup.dart';
import 'package:tegnal/core/booru/booru_store.dart';
import 'package:tegnal/core/content/manga_urls.dart';
import 'package:tegnal/core/storage/app_database.dart';
import 'package:tegnal/core/storage/folder_palette.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/core/support/privacy_settings.dart';
import 'package:tegnal/core/support/sql_database.dart';
import 'package:tegnal/core/support/swift_json.dart';
import 'package:tegnal/core/sync/library_sync_adapter.dart';
import 'package:tegnal/core/sync/library_sync_record.dart';
import 'package:tegnal/core/video/video_models.dart';
import 'package:tegnal/core/video/video_store.dart';

/// Ported from the library parts of `VideoTests.swift`.
void main() {
  SqlDatabase newDatabase() {
    final database = SqlDatabase.inMemory();
    VideoStore.migrate(database);
    VideoStore.migrateLibrary(database);
    VideoStore.migrateSites(database);
    VideoStore.migrateFolderSites(database);
    return database;
  }

  VideoStore freshStore() => VideoStore(database: newDatabase());
  VideoItem item(String key, {int duration = 600}) => VideoItem(key: key, title: 'Sample $key', duration: duration);

  setUp(() => ContentPreferences.defaults = MemoryPreferences());

  test('saved videos keep their tags for search', () async {
    final database = newDatabase();
    final store = VideoStore(database: database);
    final read = <String>[];
    store.readPage = (item) async {
      read.add(item.key);
      return VideoDetail(item: item)
        ..tags = ['mountain hike']
        ..categories = [VideoCategory(id: '7', name: 'Travel')];
    };
    store.save(item('a'));
    store.save(item('b'), readsPage: false);
    for (var tries = 0; tries < 100 && store.saved.firstWhere((entry) => entry.item.key == 'a').item.tags == null; tries++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(read, ['a'], reason: 'A video saved by hand has its page read once; one brought in from an account does not');
    expect([for (final entry in store.savedMatching(null, 'hike')) entry.item.key], ['a'], reason: 'Search finds a saved video by its tags');
    expect([for (final entry in store.savedMatching(null, 'travel')) entry.item.key], ['a'], reason: 'and by its categories');

    // Opening a saved video keeps what its page says, and it survives a relaunch.
    store.remember(VideoDetail(item: item('b'))..tags = ['city night']);
    final reopened = VideoStore(database: database);
    expect([for (final entry in reopened.savedMatching(null, 'city')) entry.item.key], ['b']);
    expect(reopened.saved.firstWhere((entry) => entry.item.key == 'a').item.categories, ['Travel']);
    // Saved again from a list without tags, it keeps them.
    reopened.save(item('a'), readsPage: false);
    expect(reopened.saved.firstWhere((entry) => entry.item.key == 'a').item.tags, ['mountain hike']);
    // Kept in the synced row with the iOS field names.
    final row = database.read((db) => db.value<List<int>>("SELECT payload FROM video_saved WHERE id = ?", [item('a').id]))!;
    expect(decodeJsonObject(row)['categories'], ['Travel']);
  });

  test('saved videos, folders and reload', () {
    final database = newDatabase();
    final store = VideoStore(database: database);
    final folder = store.addFolder(' Favorites ')!;
    expect(folder.name, 'Favorites');
    expect(store.addFolder('favorites')!.id, folder.id, reason: 'A folder of the same name is not made twice');
    expect(store.addFolder('  '), isNull);
    store.save(item('a'));
    store.save(item('b'), folderID: folder.id);
    expect(store.isSaved(item('a')), isTrue);
    expect([for (final entry in store.savedIn(folder.id)) entry.item.key], ['b']);
    store.move(item('a'), folder.id);
    expect({for (final entry in store.savedIn(folder.id)) entry.item.key}, {'a', 'b'});
    expect(store.toggleSaved(item('a')), isFalse);
    expect(store.isSaved(item('a')), isFalse);

    final reopened = VideoStore(database: database);
    expect([for (final entry in reopened.saved) entry.item.key], ['b']);
    expect([for (final folder in reopened.folders) folder.name], ['Favorites']);
    reopened.removeFolder(folder);
    expect(reopened.saved.first.folderID, '', reason: "A removed folder's videos stay saved");
    expect(VideoStore(database: database).folders, isEmpty);
  });

  test('folders keep colors, order and the unfiled folder', () {
    final database = newDatabase();
    final store = VideoStore(database: database);
    final first = store.addFolder('One')!, second = store.addFolder('Two')!;
    expect(first.color, isNot(second.color), reason: 'New folders take colors far apart');
    expect(first.color, isNot(FolderPalette.blue), reason: 'The unfiled folder holds the first color');
    store
      ..save(item('a'))
      ..save(item('b'), folderID: second.id);
    final shown = store.shownFolders('Unfiled');
    expect([for (final folder in shown) folder.name], ['Unfiled', 'One', 'Two']);
    expect(shown[0].isUnfiled, isTrue);
    expect([for (final entry in store.savedIn(shown[0].id)) entry.item.key], ['a'], reason: 'The unfiled folder lists videos filed nowhere');

    store
      ..recolor(second, FolderPalette.pink)
      ..recolor(shown[0], FolderPalette.gray)
      ..reorderFolders([second.id, first.id])
      ..moveAll([item('a')], first.id);
    final reopened = VideoStore(database: database);
    expect([for (final folder in reopened.folders) folder.name], ['Two', 'One']);
    expect(reopened.folders.first.color, FolderPalette.pink);
    expect(reopened.unfiledColor, FolderPalette.gray);
    expect([for (final entry in reopened.savedIn(first.id)) entry.item.key], ['a']);
    expect(
      [for (final entry in reopened.savedMatching(null, 'sample B')) entry.item.key],
      ['b'],
      reason: "Every word must be in the title or the uploader's name",
    );
    expect(reopened.savedMatching(first.id, 'b'), isEmpty);
    reopened.unsaveAll([item('a'), item('b')]);
    expect(reopened.saved, isEmpty);
  });

  test('saved tags, categories and searches', () {
    final database = newDatabase();
    final store = VideoStore(database: database);
    const tag = VideoTopic(kind: VideoTopicKind.tag, name: 'Harbor');
    const category = VideoTopic(kind: VideoTopicKind.category, name: 'Scenery', ref: '7');
    expect(store.toggleTopic(tag), isTrue);
    expect(store.toggleTopic(category), isTrue);
    expect(store.toggleTopic(const VideoTopic(kind: VideoTopicKind.tag, name: 'rooftop')), isTrue);
    expect(store.isTopicSaved(const VideoTopic(kind: VideoTopicKind.tag, name: 'harbor')), isTrue, reason: 'A tag is the same whatever its case');
    expect(store.isTopicSaved(const VideoTopic(kind: VideoTopicKind.search, name: 'harbor')), isFalse, reason: 'A search of the same words is kept apart');
    store.moveTopics(VideoTopicKind.tag, 1, 0);
    final reopened = VideoStore(database: database);
    expect([for (final topic in reopened.topicsOf(VideoTopicKind.tag)) topic.name], ['rooftop', 'Harbor']);
    expect(reopened.topicsOf(VideoTopicKind.category).first.ref, '7');
    expect(reopened.toggleTopic(tag), isFalse);
    expect([for (final topic in reopened.topicsOf(VideoTopicKind.tag)) topic.name], ['rooftop']);
  });

  test('Smart learns from what is watched', () {
    final database = newDatabase();
    final store = VideoStore(database: database);
    final performer = VideoPerson(kind: VideoPersonKind.pornstar, slug: 'mira', name: 'Mira');
    final detail = VideoDetail(item: item('a'))
      ..performers = [performer]
      ..categories = [VideoCategory(id: '3', name: 'Travel')]
      ..tags = ['harbor'];
    store
      ..learn(detail)
      ..learn(detail);
    expect(store.interests.first.name, 'Mira', reason: 'Who is in a video counts for most');
    expect({for (final interest in store.interests) interest.kind}, {VideoInterestKind.person, VideoInterestKind.category, VideoInterestKind.tag});
    final person = store.interests.first;
    expect(person.kind, VideoInterestKind.person);
    expect(VideoPerson.fromJson(decodeJsonObject(person.payload!)).id, performer.id, reason: "A person's list is asked for by the person");
    final tag = store.interests.firstWhere((interest) => interest.kind == VideoInterestKind.tag);
    expect(tag.name, 'harbor');

    expect(VideoStore(database: database).interests.length, 3);
    store.removeInterest(tag);
    expect(VideoStore(database: database).interests.length, 2);
    ContentPreferences.defaults.set(PrivacySettings.incognitoKey, true);
    final other = VideoDetail(item: item('b'))..tags = ['secret'];
    store.learn(other);
    expect(store.interests.any((interest) => interest.name == 'secret'), isFalse, reason: 'Nothing is learned in Incognito Mode');
    store.clearHistory();
    expect(store.interests, isEmpty, reason: 'Clearing the history forgets what was learned from it');
  });

  test('history remembers where a video was left', () {
    final store = freshStore();
    store.record(item('a'), position: 4, duration: 600);
    expect(store.resumePosition(item('a')), 0, reason: 'The first seconds are not worth resuming');
    store.record(item('a'), position: 200, duration: 600);
    expect(store.resumePosition(item('a')), 197, reason: 'Resumes a little before where it stopped');
    expect([for (final watch in store.continuing) watch.item.key], ['a']);
    store.record(item('a'), position: 592, duration: 600);
    expect(store.resumePosition(item('a')), 0, reason: 'A finished video starts over');
    expect(store.continuing, isEmpty);
    expect(store.history.length, 1, reason: 'One entry for each video');
    store.record(item('b'), position: 50, duration: 100, at: DateTime.now().millisecondsSinceEpoch / 1000 + 5);
    expect([for (final watch in store.history) watch.item.key], ['b', 'a']);
    store.forget(item('b'));
    expect(store.watch(item('b')), isNull);
    store.clearHistory();
    expect(store.history, isEmpty);
  });

  test('incognito records nothing', () {
    final store = freshStore();
    ContentPreferences.defaults.set(PrivacySettings.incognitoKey, true);
    store
      ..record(item('a'), position: 200, duration: 600)
      ..recordSearch('sample');
    expect(store.history, isEmpty);
    expect(store.searches, isEmpty);
    store.save(item('a'));
    expect(store.isSaved(item('a')), isTrue, reason: 'Saving is a deliberate choice and still works');
  });

  test('queue order and searches', () {
    final store = freshStore();
    store
      ..enqueue(item('a'))
      ..enqueue(item('b'))
      ..enqueue(item('c'), next: true);
    expect([for (final video in store.queue) video.key], ['c', 'a', 'b']);
    store.enqueue(item('b'), next: true);
    expect([for (final video in store.queue) video.key], ['b', 'c', 'a'], reason: 'Queued again, a video moves rather than doubling');
    expect(store.popQueue()?.key, 'b');
    store.dequeue(item('a'));
    expect([for (final video in store.queue) video.key], ['c']);

    store
      ..recordSearch('one', at: 1000)
      ..recordSearch('two', at: 2000)
      ..recordSearch('ONE', at: 3000);
    expect(store.searches, ['ONE', 'two']);
    store.removeSearch('two');
    expect(store.searches, ['ONE']);

    final person = VideoPerson(kind: VideoPersonKind.channel, slug: 'sample', name: 'Sample');
    expect(store.toggleFollow(person), isTrue);
    expect(store.isFollowing(person), isTrue);
    final fresh = person.copy()..subscribers = '12K';
    store.refresh(fresh);
    expect(store.follows.first.subscribers, '12K');
    expect(store.toggleFollow(person), isFalse);
  });

  // MARK: iCloud and backups

  LibrarySyncAdapter syncAdapter() {
    final preferences = AppPreferences.memory();
    return LibrarySyncAdapter(
      manga: AppDatabase.inMemory(preferences: preferences),
      booru: BooruStore.inMemory(preferences: preferences),
      mangaDefaults: preferences.defaults,
      booruDefaults: preferences.booruDefaults,
    );
  }

  void exchange(LibrarySyncAdapter a, LibrarySyncAdapter b, LibrarySyncLedger la, LibrarySyncLedger lb) {
    la.capture(a.snapshot(), device: 'A');
    lb.capture(b.snapshot(), device: 'B');
    la.merge(lb.changes);
    lb.merge(la.changes);
    a.apply(la.changes);
    b.apply(lb.changes);
    la.baseline = a.snapshot();
    lb.baseline = b.snapshot();
  }

  test('the video library travels through iCloud rows', () {
    final a = syncAdapter(), b = syncAdapter();
    final first = VideoStore(database: a.booru.database);
    final folder = first.addFolder('Trips')!;
    first
      ..recolor(folder, FolderPalette.pink)
      ..save(item('a'), folderID: folder.id)
      ..save(item('b'))
      ..record(item('a'), position: 120, duration: 600)
      ..enqueue(item('c'))
      ..toggleFollow(VideoPerson(kind: VideoPersonKind.channel, slug: 'harbor', name: 'Harbor'))
      ..toggleTopic(const VideoTopic(kind: VideoTopicKind.tag, name: 'harbor'))
      ..recordSearch('rooftop');
    first.learn(VideoDetail(item: item('a'))..tags = ['only-here']);
    final la = LibrarySyncLedger(), lb = LibrarySyncLedger();
    exchange(a, b, la, lb);

    final second = VideoStore(database: b.booru.database);
    expect([for (final folder in second.folders) folder.name], ['Trips']);
    expect(second.folders.first.color, FolderPalette.pink);
    expect([for (final entry in second.savedIn(folder.id)) entry.item.key], ['a']);
    expect({for (final entry in second.saved) entry.item.key}, {'a', 'b'});
    expect(second.resumePosition(item('a')), 117, reason: 'Where a video was left follows to the other device');
    expect([for (final video in second.queue) video.key], ['c']);
    expect([for (final person in second.follows) person.name], ['Harbor']);
    expect([for (final topic in second.topicsOf(VideoTopicKind.tag)) topic.name], ['harbor']);
    expect(second.searches, ['rooftop']);
    expect(second.interests, isEmpty, reason: 'What Smart learned stays on the device that learned it');

    // Removing a folder and a saved video on one device removes them on the other; the folder's video stays saved.
    second
      ..removeFolder(folder)
      ..unsave(item('b'));
    exchange(a, b, la, lb);
    final again = VideoStore(database: a.booru.database);
    expect(again.folders, isEmpty);
    expect([for (final entry in again.saved) entry.item.key], ['a']);
    expect(again.saved.first.folderID, '');
    // Nothing left to say: a settled library makes no new changes.
    final before = Map.of(la.changes);
    la.capture(a.snapshot(), device: 'A');
    expect(la.changes, before);
  });

  test('sync turns away rows the library cannot hold', () {
    final payload = SyncValue.blob(encodeJson(item('a').toJson()));
    expect(
      VideoStore.accepts('video_saved', {'id': const SyncValue.text('tube:a'), 'payload': payload, 'saved_at': const SyncValue.real(1), 'folder_id': const SyncValue.text('')}),
      isTrue,
    );
    expect(
      VideoStore.accepts('video_saved', {
        'id': const SyncValue.text('tube:a'),
        'payload': SyncValue.blob('not a video'.codeUnits),
        'saved_at': const SyncValue.real(1),
        'folder_id': const SyncValue.text(''),
      }),
      isFalse,
    );
    expect(VideoStore.accepts('video_saved', {'id': const SyncValue.text(''), 'payload': payload, 'saved_at': const SyncValue.real(1)}), isFalse);
    expect(
      VideoStore.accepts('video_history', {
        'id': const SyncValue.text('x'),
        'payload': payload,
        'watched_at': const SyncValue.real(1),
        'position': const SyncValue.real(5),
        'duration': const SyncValue.real(0),
      }),
      isFalse,
    );
    expect(
      VideoStore.accepts('video_folders', {'id': const SyncValue.text('f'), 'name': const SyncValue.text(''), 'position': const SyncValue.integer(0), 'color': const SyncValue.integer(1)}),
      isFalse,
    );
    expect(VideoStore.accepts('video_settings', {'key': const SyncValue.text('anything'), 'value': const SyncValue.text('1')}), isFalse);
    expect(VideoStore.accepts('video_interests', {'id': const SyncValue.text('x')}), isFalse);
  });

  test('the video library is in the image library backup', () {
    final source = BooruStore.inMemory();
    final library = VideoStore(database: source.database);
    final folder = library.addFolder('Trips')!;
    library
      ..save(item('a'), folderID: folder.id)
      ..record(item('b'), position: 90, duration: 300)
      ..toggleTopic(const VideoTopic(kind: VideoTopicKind.category, name: 'Scenery', ref: '7'));
    final backup = BooruBackup.decode(source.exportBackup().encoded());
    expect(backup.video, isNotNull);

    final destination = BooruStore.inMemory();
    VideoStore(database: destination.database).save(item('z'));
    destination
      ..restoreBackup(backup)
      ..restoreBackup(backup);
    final restored = VideoStore(database: destination.database);
    expect({for (final entry in restored.saved) entry.item.key}, {'a', 'z'}, reason: 'What was here stays, and a second restore adds nothing twice');
    expect([for (final entry in restored.savedIn(folder.id)) entry.item.key], ['a']);
    expect(restored.resumePosition(item('b')), 87);
    expect(restored.topicsOf(VideoTopicKind.category).first.ref, '7');
    expect(BooruStore.inMemory().exportBackup().video, isNull, reason: 'A library with no videos writes nothing for them');
  });
}
