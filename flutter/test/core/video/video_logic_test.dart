import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/content/content_transport.dart';
import 'package:tegnal/core/video/tube_client.dart';
import 'package:tegnal/core/video/tube_parser.dart';
import 'package:tegnal/core/video/video_models.dart';
import 'package:tegnal/core/video/video_playback.dart';
import 'package:tegnal/core/video/video_thumbnail_cache.dart';

/// Ported from the logic parts of `VideoTests.swift`.
void main() {
  late String savedBase;
  setUp(() {
    savedBase = TubeParser.base;
    TubeParser.base = 'https://www.tube.example';
  });
  tearDown(() => TubeParser.base = savedBase);

  test('picks a picture size for the connection', () {
    final streams = [
      for (final height in [240, 480, 720, 1080])
        VideoStream(kind: VideoStreamKind.hls, height: height, width: height * 16 ~/ 9, url: 'https://media.example/$height.m3u8'),
    ];
    int? pick(int limit, {bool expensive = false, bool constrained = false, bool lowPower = false}) =>
        VideoPlayback.pick(streams, limit: limit, expensive: expensive, constrained: constrained, lowPower: lowPower)?.height;
    expect(pick(0), 1080);
    expect(pick(0, expensive: true), 480);
    expect(pick(0, constrained: true), 240);
    expect(pick(0, lowPower: true), 720);
    expect(pick(720, expensive: true), 720, reason: "The person's own limit wins over the connection");
    expect(pick(360), 240);
    expect(pick(144), 240, reason: 'With nothing small enough, the smallest plays');
    expect(VideoPlayback.pick(const [], limit: 0, expensive: false, constrained: false, lowPower: false), isNull);
  });

  test('Most Replayed peaks', () {
    final heat = List<double>.filled(60, 0.2);
    for (var index = 20; index <= 22; index++) {
      heat[index] = 0.9;
    }
    heat[21] = 1;
    for (var index = 40; index <= 42; index++) {
      heat[index] = 0.7;
    }
    heat[41] = 0.8;
    heat[23] = 0.85; // Part of the first rise, not a second peak.
    final peaks = VideoHeat.peaks(heat, 5);
    expect(peaks.length, 2);
    expect(peaks[0], closeTo(105, 10));
    expect(peaks[1], closeTo(205, 10));
    expect(VideoHeat.peaks(List<double>.filled(60, 0.5), 5), isEmpty, reason: 'A flat video has no peaks');
    expect(VideoHeat.peaks([0.1, 0.9], 5), isEmpty);
  });

  test('storyboard tile placement', () {
    final sheets = [for (var index = 0; index < 3; index++) 'https://pictures.example/S$index.jpg'];
    final board = VideoStoryboard(sheets: sheets, interval: 4, tileWidth: 160, tileHeight: 90);
    final first = board.tile(0)!;
    expect(first.sheet, sheets[0]);
    expect(first.rect, const VideoTileRect(0, 0, 160, 90));
    final seventh = board.tile(27)!; // index 6: second row, second column
    expect(seventh.rect, const VideoTileRect(160, 90, 160, 90));
    final nextSheet = board.tile(100)!; // index 25
    expect(nextSheet.sheet, sheets[1]);
    expect(nextSheet.rect, const VideoTileRect(0, 0, 160, 90));
    expect(board.tile(99999)?.sheet, sheets[2], reason: 'Past the end, the last picture');
    expect(VideoStoryboard(sheets: const [], interval: 4, tileWidth: 160, tileHeight: 90).tile(3), isNull);
  });

  test('formats and picture addresses', () {
    expect(VideoFormat.duration(754), '12:34');
    expect(VideoFormat.duration(3723), '1:02:03');
    expect(VideoFormat.seconds('1:02:03'), 3723);
    expect(VideoFormat.count('2.8M'), 2800000);
    expect(VideoFormat.count('305,699'), 305699);
    const signed = 'https://pictures.example/v/1/original.jpg/plain/rs:fit:320:180?hdnea=st=1~exp=2~hmac=abc';
    expect(VideoThumbnailCache.sharp(signed), 'https://pictures.example/v/1/original.jpg/plain/rs:fit:640:360?hdnea=st=1~exp=2~hmac=abc');
    const again = 'https://pictures.example/v/1/original.jpg/plain/rs:fit:320:180?hdnea=st=9~exp=10~hmac=xyz';
    expect(VideoThumbnailCache.key(signed), VideoThumbnailCache.key(again), reason: 'The same picture under a new signature');
  });

  test('the client sends browser headers, keeps cookies and maps failures', () async {
    final sent = <({Uri url, Map<String, String> headers})>[];
    final client = TubeClient(
      transport: (url, headers) async {
        sent.add((url: url, headers: headers));
        final status = url.path.contains('categories') ? 429 : 200;
        return (status: status, cookies: ['ss=visit1; Path=/'], body: utf8.encode('<html><body><ul id="videoCategory"></ul></body></html>'));
      },
      challengeDelay: Duration.zero,
    );
    await client.feed(const VideoFeedRequest(sort: VideoSort.hot), 1);
    await client.feed(const VideoFeedRequest(sort: VideoSort.hot), 2);
    expect(sent.length, 2);
    expect(sent[0].headers['Referer'], 'https://www.tube.example/');
    expect(sent[0].headers['Cookie'], contains('age_verified=1'));
    expect(sent[0].headers['Cookie'], isNot(contains('ss=')));
    expect(sent[1].headers['Cookie'], contains('ss=visit1'), reason: "The visit's cookie goes back with the next request");
    await expectLater(client.categories(), throwsA(VideoError.blocked));
    expect(client.playbackHeaders['Origin'], 'https://www.tube.example');
  });

  test('a page of over a megabyte is read on another thread and gives the same list', () async {
    TubeParser.base = 'https://www.tube.example';
    const list = '<ul id="videoCategory"><li class="pcVideoListItem" data-video-vkey="k1"><a href="/view_video.php?viewkey=k1" title="One"></a></li></ul>';
    Future<VideoPage> read(String html) => TubeClient(
      transport: (url, headers) async => (status: 200, cookies: const <String>[], body: utf8.encode(html)),
      challengeDelay: Duration.zero,
    ).feed(const VideoFeedRequest(sort: VideoSort.hot), 1);
    final small = await read('<html><body>$list</body></html>');
    final large = await read('<html><body>$list<!-- ${'x' * 1200000} --></body></html>');
    expect(large.items.map((item) => item.key), small.items.map((item) => item.key));
    expect(large.items, isNotEmpty);
  });

  test('a website typed without www follows its redirect to the front page', () async {
    TubeParser.base = 'https://tube.example';
    final fetcher = _RedirectingFetcher();
    final client = TubeClient(transport: TubeClient.routed(fetcher), challengeDelay: Duration.zero);
    final html = '<html><body><ul id="videoCategory"></ul>${'<li class="pcVideoListItem" data-video-vkey="k1"></li>' * 40}</body></html>';
    fetcher.pages['https://www.tube.example'] = html;
    await client.feed(const VideoFeedRequest(scope: VideoHomeScope()), 1);
    expect(fetcher.asked.map((url) => url.toString()), ['https://tube.example', 'https://www.tube.example/']);
    expect(fetcher.headers.last['Cookie'], contains('age_verified=1'), reason: 'The redirected request keeps its headers');
    await client.feed(const VideoFeedRequest(scope: VideoHomeScope()), 1);
    expect(fetcher.headers.last['Cookie'], contains('rp=hop'), reason: 'A cookie set by the redirect is kept for the visit');
    expect(fetcher.headers.last['Cookie'], contains('ss=page'));
  });
}

/// Answers the bare host with a permanent redirect to its "www." address, as many websites do.
class _RedirectingFetcher implements HttpFetcher {
  final pages = <String, String>{};
  final asked = <Uri>[];
  final headers = <Map<String, String>>[];

  @override
  Future<HttpReply> send(HttpExchange request) async {
    asked.add(request.url);
    headers.add(request.headers);
    if (!request.url.host.startsWith('www.')) {
      return HttpReply(
        statusCode: 301,
        headers: {
          'location': ['https://www.${request.url.host}${request.url.path.isEmpty ? '/' : request.url.path}'],
          'set-cookie': ['rp=hop;path=/;HttpOnly'],
        },
        body: const Stream.empty(),
      );
    }
    final key = '${request.url.scheme}://${request.url.host}${request.url.path == '/' ? '' : request.url.path}';
    final page = pages[key];
    return HttpReply(
      statusCode: page == null ? 404 : 200,
      headers: {
        'set-cookie': ['ss=page; path=/; domain=tube.example; secure'],
      },
      body: Stream.value(utf8.encode(page ?? '')),
    );
  }
}
