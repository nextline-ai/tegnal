import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/content/manga_urls.dart' show ContentPreferences;
import 'package:tegnal/core/content/site_account.dart' show MemorySecretStore;
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/core/support/sql_database.dart';
import 'package:tegnal/core/video/tube_client.dart';
import 'package:tegnal/core/video/video_account.dart';
import 'package:tegnal/core/video/video_downloads.dart';
import 'package:tegnal/core/video/tube_parser.dart';
import 'package:tegnal/core/video/video_models.dart';
import 'package:tegnal/core/video/video_store.dart';

/// A website that offers one plain file per video, at 240p.
class _Source extends VideoProviding {
  int details = 0;
  @override
  Future<VideoDetail> detail(String key) async {
    details++;
    return VideoDetail(item: VideoItem(key: key, title: key))..filesURL = 'https://media.example/$key';
  }

  @override
  Future<List<VideoStream>> files(VideoDetail detail) async => [
    VideoStream(kind: VideoStreamKind.mp4, height: 240, width: 426, url: 'https://media.example/${detail.item.key}.mp4'),
  ];

  @override
  Map<String, String> get playbackHeaders => const {'Referer': 'https://www.tube.example/', 'Origin': 'https://www.tube.example'};
  @override
  Future<VideoPage> feed(VideoFeedRequest request, int page) async => const VideoPage(items: [], hasMore: false);
  @override
  Future<List<VideoItem>> related(VideoDetail detail) async => [];
  @override
  Future<List<VideoCategory>> categories() async => [];
  @override
  Future<VideoSuggestions> suggestions(String text) async => VideoSuggestions();
  @override
  Future<List<String>> trending() async => [];
  @override
  Future<VideoPerson> profile(VideoPerson person) async => person;
}

SqlDatabase _database() {
  final db = SqlDatabase.inMemory();
  VideoDownloads.migrate(db);
  return db;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;

  late String savedBase;
  setUp(() {
    savedBase = TubeParser.base;
    TubeParser.base = 'https://www.tube.example';
    ContentPreferences.defaults = MemoryPreferences();
    ContentPreferences.defaults.set('video.download.wifi', false);
    directory = Directory.systemTemp.createTempSync('video-downloads-');
  });

  tearDown(() {
    TubeParser.base = savedBase;
    if (directory.existsSync()) directory.deleteSync(recursive: true);
  });

  test('downloads fetch one file at a time and keep what they fetched', () async {
    final database = _database();
    var running = 0;
    final headers = <Map<String, String>>[];
    final downloads = VideoDownloads(
      database: database,
      directory: directory,
      fetch: (url, sent, destination, report) async {
        running++;
        expect(running, 1, reason: 'Never two files at once');
        headers.add(sent);
        report(0.5);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        destination.writeAsBytesSync(List.filled(1234, 7));
        running--;
        return 1234;
      },
    );
    downloads.pause = Duration.zero;
    downloads.source = _Source();
    final first = VideoItem(key: 'one', title: 'Sample one'), second = VideoItem(key: 'two', title: 'Sample two');
    downloads.add(first);
    downloads.add(second);
    downloads.add(first);
    expect(downloads.entries.length, 2, reason: 'A video already waiting is not queued twice');
    for (var tries = 0; tries < 200 && downloads.finished.length < 2; tries++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(downloads.finished.length, 2);
    expect(downloads.totalBytes, 2468);
    expect(downloads.localFile(first), isNotNull);
    expect(downloads.download(first)?.height, 240, reason: 'The file kept is the one the website listed');
    expect(headers.first['Referer'], 'https://www.tube.example/');
    expect(headers.first['Origin'], 'https://www.tube.example');

    final reopened = VideoDownloads(database: database, directory: directory, fetch: (_, _, _, _) async => 0);
    expect(reopened.finished.length, 2, reason: 'Kept across launches');
    reopened.file(second).deleteSync();
    reopened.reload();
    expect(reopened.download(second)?.state, VideoDownloadState.failed, reason: 'A file gone missing is no download');
    reopened.remove(first);
    expect(reopened.localFile(first), isNull);
    expect(reopened.file(first).existsSync(), isFalse);
  });

  // As comics keeps its Downloads folder: a finished download saved nowhere lands in Downloads (not
  // counted as saved), another folder takes it out, deleting it elsewhere brings it back with what is
  // known of it, and deleting it from Downloads deletes the file too.
  test('a downloaded video is kept in Downloads until deleted there', () async {
    final database = _database();
    VideoStore.migrate(database);
    VideoStore.migrateLibrary(database);
    VideoStore.migrateSites(database);
    VideoStore.migrateFolderSites(database);
    final store = VideoStore(database: database);
    final downloads = VideoDownloads(
      database: database,
      directory: directory,
      fetch: (url, sent, destination, report) async {
        destination.writeAsBytesSync(List.filled(10, 7));
        return 10;
      },
    );
    downloads.pause = Duration.zero;
    downloads.source = _Source();
    Future<void> finish(int count) async {
      for (var tries = 0; tries < 300 && downloads.finished.length < count; tries++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(downloads.finished.length, count);
    }

    bool showsDownloads({int coming = 0}) =>
        store.shownFolders('Unfiled', downloadsName: 'Downloads', downloads: coming).any((folder) => folder.isDownloads);
    final one = VideoItem(key: 'one', title: 'Sample one'), two = VideoItem(key: 'two', title: 'Sample two');
    final three = VideoItem(key: 'three', title: 'Sample three'), four = VideoItem(key: 'four', title: 'Sample four');
    // A download finished before the folder existed is brought in once.
    downloads.add(one);
    await finish(1);
    expect(store.isKept(one), isFalse);
    downloads.connect(store);
    expect(store.isOnlyInDownloads(one), isTrue);
    expect(store.isSaved(one), isFalse, reason: 'Kept only for its download, it is not saved');
    expect([for (final folder in store.shownFolders('Unfiled', downloadsName: 'Downloads')) folder.id], [VideoFolder.unfiledID, VideoFolder.downloadsID]);
    expect([for (final folder in store.shownFolders('Unfiled')) folder.id], [VideoFolder.unfiledID], reason: 'Only where Downloads is asked for');
    // A finished download saved nowhere lands in Downloads; a saved one stays where it is.
    store.save(three);
    downloads.add(two);
    downloads.add(three);
    await finish(3);
    expect(store.isOnlyInDownloads(two), isTrue);
    expect(store.folderID(three), VideoFolder.unfiledID);
    // Put in another folder, it leaves Downloads and counts as saved.
    final other = store.addFolder('Other')!;
    store.move(two, other.id);
    expect(store.isSaved(two), isTrue);
    expect(store.isOnlyInDownloads(two), isFalse);
    // Deleted from there, it comes back to Downloads with what is known of it.
    store.unsave(two);
    expect(store.isOnlyInDownloads(two), isTrue);
    expect(downloads.isDownloaded(two), isTrue);
    // Saving it again files it out of Downloads.
    expect(store.toggleSaved(two), isTrue);
    expect(store.folderID(two), VideoFolder.unfiledID);
    store.unsave(two);
    // Deleted from Downloads, it leaves the library and its file goes too.
    store.unsave(two);
    expect(store.isKept(two), isFalse);
    expect(downloads.download(two), isNull);
    expect(downloads.file(two).existsSync(), isFalse);
    // A download deleted elsewhere takes its video out of Downloads; a saved one stays saved.
    downloads.remove(one);
    expect(store.isKept(one), isFalse);
    downloads.remove(three);
    expect(store.isSaved(three), isTrue);
    // A video that is not downloaded is deleted as before.
    store.save(four);
    store.unsave(four);
    expect(store.isKept(four), isFalse);
    expect(showsDownloads(), isFalse, reason: 'Empty, it goes away');
    expect(showsDownloads(coming: 1), isTrue, reason: 'Shown while a download of a video saved nowhere is still coming');
    // Downloads finished before are brought in once only.
    downloads.finishedDownload = null;
    downloads.add(one);
    await finish(1);
    downloads.connect(store);
    expect(store.isKept(one), isFalse, reason: 'Not brought in a second time');
    // Kept across a restart, and a restored backup keeps Downloads as it is.
    store.keepDownloaded(one);
    expect(VideoStore(database: database).isOnlyInDownloads(one), isTrue);
    VideoStore.restoreBackup(const {}, database);
    expect(VideoStore(database: database).isOnlyInDownloads(one), isTrue);
  });

  test('a download tapped while it runs can be cancelled or, once stopped, resumed', () async {
    final database = _database();
    var fail = true;
    final downloads = VideoDownloads(
      database: database,
      directory: directory,
      fetch: (url, sent, destination, report) async {
        if (fail) throw const VideoError(VideoErrorKind.http, 500);
        destination.writeAsBytesSync(List.filled(10, 7));
        return 10;
      },
    );
    downloads.pause = Duration.zero;
    downloads.source = _Source();
    final item = VideoItem(key: 'one', title: 'Sample one');
    expect(downloads.unfinishedProgress(item), isNull);
    downloads.add(item);
    expect(downloads.unfinishedProgress(item), isNotNull, reason: 'Waiting or coming: the ring shows');
    for (var tries = 0; tries < 200 && !downloads.isStalled(item); tries++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(downloads.isStalled(item), isTrue, reason: 'A failed download has stopped');
    expect(downloads.unfinishedProgress(item), 0);
    fail = false;
    downloads.add(item);
    for (var tries = 0; tries < 200 && !downloads.isDownloaded(item); tries++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(downloads.isDownloaded(item), isTrue, reason: 'Resumed, it finishes');
    expect(downloads.unfinishedProgress(item), isNull);
  });

  test('a download picks the tallest file within the limit', () {
    const url = 'https://example.com/v.mp4';
    final files = [
      for (final height in [1080, 720, 480, 240]) VideoStream(kind: VideoStreamKind.mp4, height: height, width: 0, url: url),
      const VideoStream(kind: VideoStreamKind.hls, height: 2160, width: 0, url: url),
    ];
    expect(VideoDownloads.pick(files, 720)?.height, 720);
    expect(VideoDownloads.pick(files, 600)?.height, 480);
    expect(VideoDownloads.pick(files, 100)?.height, 240, reason: 'Nothing small enough: the smallest there is');
    expect(VideoDownloads.pick(files, 0)?.height, 1080);
    expect(VideoDownloads.pick([files[4]], 720), isNull, reason: 'A stream alone cannot be kept as a file');
  });

  test('downloads wait for Wi-Fi and keep 720p unless changed', () async {
    ContentPreferences.defaults.remove('video.download.wifi');
    expect(VideoDownloadPreferences.onWiFiOnly, isTrue);
    expect(VideoDownloadPreferences.quality, 720, reason: '720p unless changed');
  });

  test('the account keeps only the website\'s own live cookies', () {
    VideoAccount.reset(to: MemorySecretStore());
    final now = DateTime.utc(2026, 11, 29);
    final kept = VideoAccount.usable([
      VideoCookie(name: 'il', value: 'session', domain: '.tube.example', expires: now.add(const Duration(days: 30))),
      const VideoCookie(name: 'ss', value: 'visit', domain: 'www.tube.example'),
      VideoCookie(name: 'old', value: 'x', domain: '.tube.example', expires: now.subtract(const Duration(days: 1))),
      const VideoCookie(name: 'gone', value: 'deleted', domain: '.tube.example'),
      const VideoCookie(name: 'empty', value: '', domain: '.tube.example'),
      const VideoCookie(name: 'other', value: 'y', domain: '.example.com'),
      const VideoCookie(name: 'look', value: 'z', domain: 'tube.example.example.com'),
    ], now: now);
    expect(kept, {'il': 'session', 'ss': 'visit'});
    expect(VideoAccount.isSignedIn, isFalse);
    expect(VideoAccount.signIn([const VideoCookie(name: 'other', value: 'y', domain: '.example.com')]), isFalse, reason: 'Nothing of the website: no sign-in');
    expect(VideoAccount.signIn(VideoAccount.fromHeader('il=session; ss=visit')), isTrue);
    expect(VideoAccount.cookies, {'il': 'session', 'ss': 'visit'});
    final store = VideoAccount.store;
    VideoAccount.reset(to: store);
    expect(VideoAccount.cookies, {'il': 'session', 'ss': 'visit'}, reason: 'Kept in secure storage');
    VideoAccount.signOut();
    expect(VideoAccount.isSignedIn, isFalse);
    VideoAccount.reset();
  });

  test('the client sends the account with every request and the visit\'s own cookies win', () async {
    final cookies = <String>[];
    var account = {'il': 'session', 'ss': 'old'};
    final client = TubeClient(
      challengeDelay: Duration.zero,
      account: () => account,
      transport: (url, headers) async {
        cookies.add(headers['Cookie'] ?? '');
        return (status: 200, cookies: ['ss=visit1; Path=/'], body: utf8.encode('<html><body><ul id="videoCategory"></ul></body></html>'));
      },
    );
    await client.feed(const VideoFeedRequest(sort: VideoSort.hot), 1);
    await client.feed(const VideoFeedRequest(sort: VideoSort.hot), 2);
    expect(cookies[0], contains('il=session'));
    expect(cookies[0], contains('ss=old'), reason: 'Before the website answers, the account\'s own value goes');
    expect(cookies[1], contains('ss=visit1'), reason: 'The website\'s newer answer to the same name wins');
    expect(cookies[1], isNot(contains('ss=old')));
    account = {};
    client.accountChanged();
    await client.feed(const VideoFeedRequest(sort: VideoSort.hot), 1);
    expect(cookies[2], isNot(contains('il=')));
    expect(cookies[2], isNot(contains('ss=')), reason: 'Signing out drops the visit\'s own cookies too');
    expect(cookies[2], contains('age_verified=1'));
  });
}
