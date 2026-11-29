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
    await client.feed(const VideoFeedRequest(), 1);
    await client.feed(const VideoFeedRequest(), 2);
    expect(cookies[0], contains('il=session'));
    expect(cookies[0], contains('ss=old'), reason: 'Before the website answers, the account\'s own value goes');
    expect(cookies[1], contains('ss=visit1'), reason: 'The website\'s newer answer to the same name wins');
    expect(cookies[1], isNot(contains('ss=old')));
    account = {};
    client.accountChanged();
    await client.feed(const VideoFeedRequest(), 1);
    expect(cookies[2], isNot(contains('il=')));
    expect(cookies[2], isNot(contains('ss=')), reason: 'Signing out drops the visit\'s own cookies too');
    expect(cookies[2], contains('age_verified=1'));
  });
}
