import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/content/content_transport.dart' show HttpReply;
import 'package:tegnal/core/content/manga_urls.dart' show ContentPreferences;
import 'package:tegnal/core/content/website_detection.dart';
import 'package:tegnal/core/support/network_bypass.dart' show SiteCooldown, SiteRefusing;
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/core/support/sql_database.dart';
import 'package:tegnal/core/video/hydrated_parser.dart';
import 'package:tegnal/core/video/scripted_parser.dart';
import 'package:tegnal/core/video/video_account.dart';
import 'package:tegnal/core/video/video_downloads.dart';
import 'package:tegnal/core/video/video_hls_download.dart';
import 'package:tegnal/core/video/video_markup.dart';
import 'package:tegnal/core/video/video_site_clients.dart';
import 'package:tegnal/core/video/video_models.dart';
import 'package:tegnal/core/video/video_sources.dart';
import 'package:tegnal/core/video/video_store.dart';
import 'package:tegnal/core/video/video_transport.dart';
import 'package:tegnal/presentation/video/video_feed.dart' show VideoFeedLoader;

/// The scripted and hydrated video engines, the polite transport, list-aware favorites import and HLS
/// downloads (`VideoEngineTests.swift`). Pages here are made up in the shape the websites write; the
/// sample-page test also reads the saved pages kept beside the design notes when they are on this machine.
const _scriptedBase = 'https://www.scripted.example';
const _hydratedBase = 'https://state.example';

const _scriptedList = '''
<html><head><script>var xv = {}; xv.conf = {};</script></head><body><div id="content"><div class="mozaique cust-nb-cols">
<div id="video_abc12" data-id="111" data-eid="abc12" data-is-channel="1" class="frame-block thumb-block "><div class="thumb-inside"><div class="thumb"><a href="/video.abc12/first_title"><img src="https://assets.example/lightbox-blank.gif"
data-src="https://thumbs.example/u1/6/pic_3_t.jpg" data-pvv="https://thumbs.example/u1/6/preview.mp4" id="pic_111"/><span class="top-right-tags"><span class="video-hd-mark">1080p</span></span></a></div></div><div class="thumb-under"><p class="title"><a href="/video.abc12/first_title" title="First &amp; Title">First &amp; Title <span class="duration">10 min</span></a></p><p class="metadata"><span class="bg"><span class="duration">10 min</span><span><a href="/harbor_films"><span class="name">Harbor Films </span></a><span><span class="sprfluous"> - </span> 2.6k <span class="sprfluous">Views</span></span><span class="text-disabled"><span class="sprfluous"> - </span> 19 hours ago</span><span class="sprfluous"> - </span></span></span></p></div><script>xv.thumbs.prepareVideo('abc12');</script></div>
<div id="video_def34" data-id="222" data-eid="def34" class="frame-block thumb-block "><div class="thumb"><a href="/video.def34/THUMBNUM/second"><img src="https://assets.example/lightbox-blank.gif" data-src="https://thumbs.example/u2/6/pic_THUMBNUM_t.jpg" data-sfwthumb="https://thumbs.example/u2/6/pic_1_t.jpg"/></a></div><div class="thumb-under"><p class="title"><a href="/video.def34/THUMBNUM/second" title="Second">Second</a></p><p class="metadata"><span class="bg"><span class="duration">1 h 5 min</span></span></p></div></div>
</div></div><div class="pagination "><ul><li><a class="active" href="">1</a></li><li><a href="/?k=x&amp;p=1" class="no-page next-page">Next</a></li></ul></div>
<ul><li class="dyntop-cat"><a href="/c/Amateur-65">Amateur</a></li><li class="dyntop-cat"><a href="/c/Big_Ass-24">Big Ass</a></li></ul></body></html>
''';

String _hydratedPage(Map<String, Object?> state) =>
    '<html><body><div class="thumb-list__item"></div><script id="initials-script">window.initials = ${jsonEncode(state)};</script></body></html>';

Map<String, Object?> _thumb(String id, String title) => {
  'id': 1,
  'duration': 672,
  'created': 1700000000,
  'title': title,
  'pageURL': 'https://state.example/videos/some-title-$id',
  'thumbURL': 'https://pictures.example/526x298.webp',
  'trailerURL': 'https://clips.example/t.av1.mp4',
  'trailerFallbackUrl': 'https://clips.example/t.mp4',
  'views': 613467,
  'landing': {'type': 'channel', 'name': 'Sample Studio', 'link': 'https://state.example/channels/sample-studio'},
};

const _plain = 'https://media.example/abc,123/001/509/445/_TPL_.h264.mp4.m3u8';
const _vectors = [
  '01370d9ea642f5982b8d7fcf907f2c700a07a3ed3f9b7c4c07abfa51ad81f555410532e867fb8eb94ba74ab4eb8746ebd756e17749f203eabf4098a0dbac9437e6ee',
  '0250a4a326ace0334c38a841528f3375f652512b2912ca0f85e038961b6e5aef6c32d7bee671062ea0682b285fbfd450a0425820a03566c1300462e475f5b54f0d31',
  '032b902f09fc21756ce91c2653eec34775937c593a43de3f5c3653dca39be472520ba16832c4ee60731d000f9cf6cd76fa938b29233699f89dc0389a795a84533a10',
  '04f54ee701a1c67913ee8502043439652fa3d49dc86eb7ce85116ec28704f921f769f1e3c4e5096bcaa1bf01ee04ec7e2b19721281d8c1ec9682990c1ed060cc85bb',
  '05d8509989838391dc33c00324a229c392d17bf24b981102a47365408f333447a7b352bb74ee60f353aed163fb3f8604d4794a465bec097260e13e3c16d018e456b5',
  '065a6703ef2814fb027491966173662a6a603aa47fa15c293f3888d96570fc409a94414257eb34e2fede344a63042104210d7125a766b0389b4aa0451f2f63cca846',
  '078f0be2915539589e92a86205300a31f3b5d2cdeaf337d50f3842896fdfce233f9af4e55bed1d78b7742c27dea21bd7adf47ff562a270e6d21c4f005406306c6272',
];

/// A website's account with lists of favorites, read without the network.
class _ListsClient extends VideoSiteClient {
  _ListsClient(this.lists, this.pages);
  final List<VideoFavoriteList> lists;
  final Map<String, List<VideoItem>> pages;

  @override
  VideoEngine get engine => VideoEngine.scripted;
  @override
  String shareURL(String key) => '$_scriptedBase/';
  @override
  String get signInURL => '$_scriptedBase/account';
  @override
  bool isOwn(String? host) => false;
  @override
  String? accountName(String link) => null;
  @override
  Map<String, String> get playbackHeaders => const {'Referer': '$_scriptedBase/'};
  @override
  Future<List<VideoFavoriteList>> favoriteLists() async => lists;
  @override
  Future<VideoPage> favorites(VideoFavoriteList list, int page) async => VideoPage(items: pages[list.id] ?? [], hasMore: false);
  @override
  Future<List<VideoPerson>> subscriptions() async => [];
  @override
  void accountChanged() {}
  @override
  Future<VideoPage> feed(VideoFeedRequest request, int page) async => const VideoPage(items: [], hasMore: false);
  @override
  Future<VideoDetail> detail(String key) async => VideoDetail(item: VideoItem(site: 'scripted', key: key, title: key))
    ..streams = [
      const VideoStream(kind: VideoStreamKind.hls, height: 0, width: 0, url: 'https://media.example/v/master.m3u8'),
      const VideoStream(kind: VideoStreamKind.mp4, height: 240, width: 0, url: 'https://media.example/v/small.mp4'),
    ];
  @override
  Future<List<VideoItem>> related(VideoDetail detail) async => [];
  @override
  Future<List<VideoStream>> files(VideoDetail detail) async => detail.streams.where((stream) => stream.kind == VideoStreamKind.mp4).toList();
  @override
  Future<List<VideoCategory>> categories() async => [];
  @override
  Future<VideoSuggestions> suggestions(String text) async => VideoSuggestions();
  @override
  Future<List<String>> trending() async => [];
  @override
  Future<VideoPerson> profile(VideoPerson person) async => person;
}

/// Answers each address from [pages] (status 200), or with the status a function of the address gives.
VideoGet _server(Map<String, List<int>> pages, {List<String>? asked, int Function(String url)? status}) => (url, headers) async {
  asked?.add('${url.path}${headers['Range'] == null ? '' : ' ${headers['Range']}'}');
  final code = status?.call(url.toString()) ?? 200;
  final body = pages[url.toString()];
  if (code != 200 || body == null) return HttpReply(statusCode: body == null ? 404 : code, headers: const {}, body: const Stream.empty());
  return HttpReply(statusCode: 200, headers: {'content-length': ['${body.length}']}, body: Stream.value(body));
};

List<int> _ascii(String text) => utf8.encode(text);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    ContentPreferences.defaults = MemoryPreferences();
    VideoSources.reset();
  });

  // MARK: Hydrated cipher

  test('the cipher decodes every generator', () {
    for (final (index, hex) in _vectors.indexed) {
      expect(HydratedCipher.decode(hex), _plain, reason: 'generator ${index + 1}');
      expect(HydratedCipher.address(hex), _plain);
    }
    expect(HydratedCipher.decode('068b85124b'), isNull, reason: 'Hex shorter than twelve is a decoy');
    expect(HydratedCipher.decode('09${'00' * 10}'), isNull, reason: 'An unknown generator is not decoded');
    expect(HydratedCipher.address('https://media.example/plain/video.m3u8'), 'https://media.example/plain/video.m3u8');
    expect(HydratedCipher.address('https://media.example/${_vectors[0]}/rest.m3u8?x=1'), 'https://media.example/$_plain/rest.m3u8?x=1');
  });

  // MARK: HLS

  test('a master playlist opens into one stream per height', () async {
    const master = '''
#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=400000,RESOLUTION=426x240,NAME="240p"
hls-240p-a1.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=3000000,NAME="1080p"
hls-1080p-b2.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=1200000
https://media.example/x/480p.h264.mp4.m3u8
''';
    const base = 'https://media.example/v/0/hls.m3u8';
    final variants = VideoHLS.variants(master, base);
    expect(variants.map((variant) => variant.height), [1080, 480, 240]);
    expect(variants.last.url, 'https://media.example/v/0/hls-240p-a1.m3u8');
    expect(variants.last.width, 426);
    // Expanding changes the detail it is handed (as the readers hand theirs over), so each read gets its own.
    VideoDetail made() => VideoDetail(item: VideoItem(key: 'k', title: 't'))
      ..streams = [
        const VideoStream(kind: VideoStreamKind.hls, height: 0, width: 0, url: base),
        const VideoStream(kind: VideoStreamKind.mp4, height: 360, width: 0, url: 'https://media.example/v.mp4'),
      ];
    final detail = made();
    final expanded = await VideoHLS.expand(made(), (_) async => master);
    expect(expanded.streams.where((stream) => stream.kind == VideoStreamKind.hls).map((stream) => stream.height), [1080, 480, 240]);
    expect(expanded.streams.last.kind, VideoStreamKind.mp4);
    final kept = await VideoHLS.expand(made(), (_) async => throw TimeoutException('slow'));
    expect(kept.streams.first.height, 0, reason: 'A master that cannot be read plays as it is');
    expect(VideoDownloads.pickStream(expanded.streams, 720)?.height, 480);
    expect(VideoDownloads.pickStream(expanded.streams, 100)?.height, 240);
    expect(VideoDownloads.pickStream(detail.streams, 720)?.height, 0);
  });

  // MARK: Scripted

  test('the scripted reader lists cards, addresses and categories', () {
    const parser = ScriptedParser(base: _scriptedBase);
    final page = parser.page(_scriptedList);
    expect(page.items.map((item) => item.key), ['abc12', 'def34']);
    expect(page.hasMore, isTrue);
    final first = page.items[0];
    expect(first.id, 'scripted:abc12');
    expect(first.title, 'First & Title');
    expect(first.duration, 600);
    expect(first.views, 2600);
    expect(first.isHD, isTrue);
    expect(first.added, '19 hours ago');
    expect(first.uploader?.id, 'channel/harbor_films');
    expect(first.uploader?.name, 'Harbor Films');
    expect(first.previewURL?.split('/').last, 'preview.mp4');
    expect(first.thumbnailURL, 'https://thumbs.example/u1/6/pic_3_t.jpg', reason: 'The real picture, not the blank placeholder');
    expect(page.items[1].thumbnailURL?.split('/').last, 'pic_1_t.jpg', reason: "A rotating picture's fixed one");
    expect(page.items[1].duration, 3900);
    expect(parser.categories(_scriptedList).map((category) => category.id), ['Amateur-65', 'Big_Ass-24']);
    expect(ScriptedParser.isPage(_scriptedList), isTrue);
    expect(VideoEngine.recognizing(_scriptedList), VideoEngine.scripted);

    var request = const VideoFeedRequest(
      scope: VideoSearchScope('red head'),
      sort: VideoSort.newest,
      period: VideoPeriod.week,
      length: VideoLength.medium,
      hdOnly: true,
    );
    expect(parser.feedURL(request, 1), '$_scriptedBase/?k=red+head&sort=uploaddate&datef=week&durf=10-20min&quality=hd');
    expect(parser.feedURL(request, 3).endsWith('&p=2'), isTrue, reason: 'The website counts pages from 0');
    request = const VideoFeedRequest();
    expect(parser.feedURL(request, 1), _scriptedBase);
    expect(Uri.parse(parser.feedURL(request, 2)).path, '/new/1');
    expect(Uri.parse(parser.feedURL(VideoFeedRequest(scope: VideoCategoryScope(VideoCategory(id: 'Amateur-65', name: 'Amateur'))), 2)).path, '/c/Amateur-65/1');
    final person = VideoPerson(kind: VideoPersonKind.pornstar, slug: 'mira-sato', name: 'Mira');
    expect(Uri.parse(parser.feedURL(VideoFeedRequest(scope: VideoPersonScope(person), sort: VideoSort.newest), 1)).path, '/pornstars/mira-sato/videos/new/0');
    expect(Uri.parse(parser.videoURL('abc12')).path, '/video.abc12/_');
  });

  test("the scripted reader reads a video page and people's lists", () {
    const html = r'''
<html><head><meta property="og:duration" content="1238" />
<script type="application/ld+json">{"@type": "VideoObject", "name": "A Title&comma; Here", "uploadDate": "2024-02-09T23:00:00+00:00", "duration": "PT00H20M38S", "interactionStatistic": {"userInteractionCount": 4537946}}</script></head><body>
<h2 class="page-title">A Title, Here <span class="duration">20 min</span><span class="video-hd-mark">1440p</span></h2>
<div class="video-metadata video-tags-list ordered-label-list cropped"><ul><li class="main-uploader"><a href="/sample_studio" class="btn"><span class="name"><span class="icon-f icf-device-tv-v2"></span> Sample Studio</span><span class="user-subscribe"><span class="count">2M</span></span></a></li><li class="model"><a href="/pornstars/mira-sato" class="btn btn-default label profile hover-name is-pornstar" data-id="7"><span class="name">Mira Sato</span></a></li> <li><a href="/tags/sexy" class="is-keyword btn btn-default">sexy</a></li><li><a href="/tags/babe" class="is-keyword btn btn-default">babe</a></li></ul></div>
<script>var video_related=[{"id":1,"eid":"rel01","u":"\/video.rel01\/x","i":"https:\/\/thumbs.example\/r\/pic_1_t.jpg","ipu":"https:\/\/thumbs.example\/r\/preview.mp4","tf":"Related One","d":"21 min","r":"99%","n":"2.9M","p":"sample_studio","pn":"Sample Studio","pu":"\/sample_studio","ch":true}];</script>
<div id="v-views"><strong class="mobile-hide">4,563,987</strong></div><span class="rating-good-nbr">14.4k</span><span class="rating-bad-nbr">5.3k</span>
<script>if (html5player) {
    html5player.setVideoTitle('A Title, Here');
    html5player.setVideoUrlLow('https://files.example/u/0/video_240p.mp4?secure=a,1');
    html5player.setVideoUrlHigh('https://files.example/u/0/video_360p.mp4?secure=b,1');
    html5player.setVideoHLS('https://streams.example/s,1/u/0/hls.m3u8');
    html5player.setThumbUrl169('https://thumbs.example/u/0/pic_2_p.jpg');
    html5player.setUploaderName('sample_studio');
}</script></body></html>
''';
    const parser = ScriptedParser(base: _scriptedBase);
    final detail = parser.detail(html, 'abc12');
    expect(detail.streams.map((stream) => stream.kind), [VideoStreamKind.hls, VideoStreamKind.mp4, VideoStreamKind.mp4]);
    expect([for (final stream in detail.streams) if (stream.kind == VideoStreamKind.mp4) stream.height], [360, 240]);
    expect(detail.item.title, 'A Title, Here');
    expect(detail.item.duration, 1238);
    expect(detail.item.views, 4563987);
    expect(detail.item.isHD, isTrue);
    expect(detail.likes, 14400);
    expect(detail.item.rating, 73);
    expect(detail.item.uploader?.id, 'channel/sample_studio');
    expect(detail.item.uploader?.subscribers, '2M');
    expect(detail.performers.map((person) => person.id), ['pornstar/mira-sato']);
    expect(detail.tags, ['sexy', 'babe']);
    expect(detail.related.map((item) => item.key), ['rel01']);
    expect(detail.related.first.duration, 1260);
    expect(detail.related.first.rating, 99);
    expect(detail.uploaded, isNotNull);
    expect(() => parser.detail('<h1 class="inlineError">Sorry</h1>', 'x'), throwsA(VideoError.removed));

    const json =
        r'{"nb_videos":40,"nb_per_page":36,"current_page":0,"videos":[{"eid":"p1","u":"\/prof-video-click\/upload\/x\/p1\/t","tf":"Person One","d":"5 min","n":"10k","i":"https:\/\/thumbs.example\/p\/pic_1_t.jpg"}]}';
    final person = VideoPerson(kind: VideoPersonKind.channel, slug: 'sample_studio', name: 'Sample Studio');
    final page = parser.personPage(utf8.encode(json), person);
    expect(page.items.map((item) => item.key), ['p1']);
    expect(page.items.first.uploader?.id, person.id);
    expect(page.hasMore, isTrue);
    expect(page.total, 40);
    final suggest = parser.suggestions(utf8.encode('{"result":true,"data":{"keywords":[{"N":"red","R":"1"},{"N":"redhead","R":"2"}]}}'));
    expect(suggest.queries, ['red', 'redhead']);
    final lists = parser.favoriteLists('<a href="/favorite/123/my_list">My List</a><a href="/favorite/456/x"><img></a><a href="/favorite/123/my_list">again</a>');
    expect(lists.map((list) => list.id), ['123', '456']);
    expect(lists.map((list) => list.name), ['My List', 'x']);
    expect(Uri.parse(parser.favoritesURL(lists[0], 2)).path, '/favorite/123/my_list/1');
  });

  // MARK: Hydrated

  test('the hydrated reader lists from the page state', () {
    const parser = HydratedParser(base: _hydratedBase);
    final html = _hydratedPage({
      'layoutPage': {
        'videoListProps': {
          'videoThumbProps': [_thumb('kA1', 'One'), _thumb('kB2', 'Two &amp; More')],
        },
        'paginationProps': {'currentPageNumber': 1, 'lastPageNumber': 9},
      },
    });
    final page = parser.page(html);
    expect(page.items.map((item) => item.id), ['hydrated:kA1', 'hydrated:kB2']);
    expect(page.items[1].title, 'Two & More');
    expect(page.hasMore, isTrue);
    expect(page.items[0].previewURL, 'https://clips.example/t.mp4', reason: 'The clip the system player plays, not AV1');
    expect(page.items[0].uploader?.id, 'channel/sample-studio');
    expect(page.items[0].duration, 672);
    expect(VideoEngine.recognizing(html), VideoEngine.hydrated);

    final search = _hydratedPage({
      'searchResult': {
        'videoThumbProps': [_thumb('kC3', 'Three')],
      },
      'pagination': {'active': 2, 'next': null, 'maxPages': 2},
    });
    expect(parser.page(search).hasMore, isFalse);
    expect(HydratedParser.key('https://state.example/movies/1509445/old-title.html'), '1509445');

    const request = VideoFeedRequest(scope: VideoSearchScope('red head'), sort: VideoSort.newest, period: VideoPeriod.week, length: VideoLength.medium, hdOnly: true);
    expect(parser.feedURL(request, 2), '$_hydratedBase/search/red+head?sort=newest&date=weekly&min-duration=10&max-duration=30&quality=720p&page=2');
    expect(Uri.parse(parser.feedURL(const VideoFeedRequest(sort: VideoSort.topRated, period: VideoPeriod.month), 2)).path, '/best/monthly/2');
    expect(
      Uri.parse(parser.feedURL(VideoFeedRequest(scope: VideoPersonScope(VideoPerson(kind: VideoPersonKind.user, slug: 'night_owl', name: 'n'))), 2)).path,
      '/users/night_owl/videos/2',
    );
    expect(
      Uri.parse(
        parser.feedURL(VideoFeedRequest(scope: VideoPersonScope(VideoPerson(kind: VideoPersonKind.model, slug: 'mira', name: 'm')), sort: VideoSort.newest), 1),
      ).path,
      '/creators/mira/newest',
    );
  });

  test('the hydrated reader reads a video with hidden streams', () {
    final state = <String, Object?>{
      'videoModel': {
        'title': 'A Video',
        'duration': 893,
        'views': 966811,
        'created': 1350194821,
        'isHD': true,
        'status': 2,
        'thumbURL': 'https://pictures.example/1280x720.jpg',
        'channelModel': {'channelURL': 'https://state.example/channels/sample-studio', 'channelName': 'Sample Studio'},
      },
      'xplayerSettings': {
        'sources': {
          'hls': {
            'h264': {'url': _vectors[0], 'fallback': '068b85124b'},
          },
          'standard': {
            'h264': [
              {'url': _vectors[0], 'quality': 'auto'},
              {'url': '05415818d7ca39f0ceab', 'quality': '144p'},
            ],
          },
        },
      },
      'ratingComponent': {
        'ratingModel': {'likes': 842, 'dislikes': 40, 'value': 96},
      },
      'videoTagsComponent': {
        'tags': [
          {'name': 'Mira Sato', 'url': 'https://state.example/pornstars/mira-sato', 'isPornstar': true},
          {'name': 'Amateur', 'nameEn': 'Amateur', 'slug': 'amateur', 'url': 'https://state.example/categories/amateur', 'isCategory': true},
          {'name': 'Redhead', 'nameEn': 'Redhead', 'url': 'https://state.example/tags/redhead', 'isTag': true},
          {'name': 'Fake Brand', 'url': 'https://state.example/channels/fake-brand', 'isBrand': true},
        ],
      },
      'relatedVideosComponent': {
        'videoTabInitialData': {
          'videoListProps': {
            'videoThumbProps': [_thumb('kR1', 'Related')],
          },
        },
      },
    };
    const parser = HydratedParser(base: _hydratedBase);
    final detail = parser.detail(_hydratedPage(state), 'kV1');
    expect(detail.streams.map((stream) => stream.url), [_plain], reason: 'One master, read once');
    expect(detail.streams.first.kind, VideoStreamKind.hls);
    expect(detail.item.title, 'A Video');
    expect(detail.likes, 842);
    expect(detail.item.rating, 96);
    expect(detail.item.uploader?.id, 'channel/sample-studio');
    expect(detail.performers.map((person) => person.id), ['pornstar/mira-sato']);
    expect(detail.categories.map((category) => category.id), ['amateur']);
    expect(detail.tags, ['Redhead']);
    expect(detail.related.map((item) => item.key), ['kR1']);
    expect(() => parser.detail('<div id="videoClosed"></div>', 'x'), throwsA(VideoError.removed));
    final suggestions = parser.suggestions(
      utf8.encode('[{"type2":"search","plainText":"Redhead"},{"type2":"pornstar","plainText":"Mira","link":"https://state.example/pornstars/mira"}]'),
    );
    expect(suggestions.queries, ['Redhead']);
    expect(suggestions.people.map((person) => person.id), ['pornstar/mira']);
  });

  // MARK: Transport

  test('the transport retries what may pass and pauses the website', () async {
    var calls = 0;
    final cooldown = SiteCooldown(notifies: false);
    final transport = VideoTransport(
      base: () => _hydratedBase,
      send: (url, headers) async {
        final count = ++calls;
        final status = switch (url.path) {
          '/busy' => count < 3 ? 503 : 200,
          '/limit' => 429,
          '/denied' => 403,
          _ => 200,
        };
        return VideoReply(
          status: status,
          headers: {
            'Retry-After': ['0'],
          },
          body: utf8.encode('ok $count'),
          url: url,
        );
      },
      politeness: const VideoPoliteness(concurrent: 2, gapLow: 0, gapHigh: 0, retries: 2, retryBase: 0),
      cooldown: cooldown,
      account: () => {'session': 'a'},
    );
    expect(await transport.text('$_hydratedBase/busy'), 'ok 3', reason: 'A busy answer is asked again, and the third time it answers');
    await expectLater(transport.text('$_hydratedBase/denied'), throwsA(VideoError.blocked));
    expect(calls, 4, reason: 'A refusal is not repeated blind');
    await expectLater(transport.text('$_hydratedBase/limit'), throwsA(VideoError.blocked));
    expect(cooldown.cooling('state.example'), isNotNull, reason: 'Too many requests pauses the website');
    final before = calls;
    await expectLater(transport.text('$_hydratedBase/other'), throwsA(isA<SiteRefusing>()), reason: 'Nothing is asked while it is paused');
    expect(calls, before);
  });

  test('a pull to refresh asks the website again', () async {
    var sent = 0;
    final client = ScriptedClient(
      base: _scriptedBase,
      account: () => const {},
      send: (url, headers) async {
        sent++;
        const card = '<div id="video_1" class="thumb-block" data-id="1" data-eid="e1"><p class="title"><a href="/video.e1/one" title="One">One</a></p></div>';
        return VideoReply(status: 200, headers: const {}, body: utf8.encode('<html><div class="mozaique">$card</div></html>'), url: url);
      },
    );
    const request = VideoFeedRequest();
    await client.feed(request, 1);
    await client.feed(request, 1);
    expect(sent, 1, reason: 'going back to a list within a few minutes reads it from memory');
    final loader = VideoFeedLoader();
    await loader.load(request, client);
    await loader.refresh(request, client);
    expect(sent, 2, reason: "a pull to refresh reads the website's page again");
  });

  test('the transport speaks as one browser and remembers shortly', () async {
    final sent = <Map<String, String>>[];
    final transport = VideoTransport(
      base: () => _scriptedBase,
      send: (url, headers) async {
        sent.add(headers);
        return VideoReply(
          status: 200,
          headers: {
            'Set-Cookie': ['visit=1; Path=/'],
          },
          body: utf8.encode('<html></html>'),
          url: url,
        );
      },
      cookies: const {'age': '1'},
      account: () => {'session': 'a'},
    );
    await transport.text('$_scriptedBase/list', cacheFor: const Duration(seconds: 60));
    await transport.text('$_scriptedBase/list', cacheFor: const Duration(seconds: 60));
    await transport.text('$_scriptedBase/suggest', kind: VideoRequestKind.xhr(requestedWith: true));
    expect(sent, hasLength(2), reason: 'A page asked for again within its time comes from memory');
    expect(sent[0]['User-Agent'], VideoTransport.userAgent);
    expect(sent[0]['User-Agent'], contains('Chrome/'), reason: 'Android claims the Chrome its requests go out on');
    expect(sent[0]['Sec-Fetch-Mode'], 'navigate');
    expect(sent[0]['Referer'], '$_scriptedBase/');
    expect(sent[1]['X-Requested-With'], 'XMLHttpRequest');
    expect(sent[1]['Sec-Fetch-Mode'], 'cors');
    expect(sent[1]['Cookie'], contains('visit=1'));
    expect(sent[0]['Cookie'], contains('session=a'));
    expect(sent[0]['Cookie'], contains('age=1'));
  });

  test('a bot check is passed once, out of sight, and the page asked for again', () async {
    var checks = 0, solved = 0;
    String? agentSeen;
    final transport = VideoTransport(
      base: () => _hydratedBase,
      send: (url, headers) async {
        if (solved == 0) {
          checks++;
          return VideoReply(
            status: 403,
            headers: {
              'cf-mitigated': ['challenge'],
            },
            body: const [],
            url: url,
          );
        }
        return VideoReply(status: 200, body: utf8.encode('page'), url: url);
      },
      account: () => const {},
      solve: (url, agent) async {
        agentSeen = agent;
        solved++;
        return true;
      },
    );
    expect(await transport.text('$_hydratedBase/videos/k'), 'page');
    expect(checks, 1);
    expect(solved, 1);
    expect(agentSeen, VideoTransport.userAgent, reason: 'The hidden web view claims the same browser');
  });

  test('bot check pages are told apart', () {
    final url = Uri.parse('$_hydratedBase/');
    expect(
      VideoTransport.isBotCheck(
        VideoReply(
          status: 403,
          headers: {
            'cf-mitigated': ['challenge'],
          },
          body: const [],
          url: url,
        ),
      ),
      isTrue,
    );
    expect(VideoTransport.isBotCheck(VideoReply(status: 503, body: utf8.encode('<html><title>Just a moment...</title></html>'), url: url)), isTrue);
    expect(VideoTransport.isBotCheck(VideoReply(status: 200, body: utf8.encode('<html>videos</html>'), url: url)), isFalse);
    final dated = VideoReply(
      status: 429,
      headers: {
        'Retry-After': ['Wed, 21 Oct 2015 07:28:30 GMT'],
      },
      body: const [],
      url: url,
    );
    expect(VideoTransport.retryAfter(dated, now: DateTime.fromMillisecondsSinceEpoch(1445412480 * 1000, isUtc: true)), const Duration(seconds: 30));
  });

  // MARK: Recognition

  test('known video websites are recognized by digest, as their kind', () {
    expect(WebsiteDetection.knownVideoEngine('www.scripted.example'), isNull);
    expect(WebsiteDetection.known('www.scripted.example'), isNull);
  });

  // MARK: Import

  test('import fills one folder per list, and the same one next time', () async {
    final database = SqlDatabase.inMemory();
    VideoStore.migrate(database);
    VideoStore.migrateLibrary(database);
    VideoStore.migrateSites(database);
    VideoStore.migrateFolderSites(database);
    final store = VideoStore(database: database);
    final defaults = MemoryPreferences();
    final client = _ListsClient(
      [
        const VideoFavoriteList(id: 'd', name: '', path: '/d', isDefault: true),
        const VideoFavoriteList(id: '7', name: 'Road Trip', path: '/7'),
      ],
      {
        'd': [VideoItem(site: 'scripted', key: 'a', title: 'A')],
        '7': [VideoItem(site: 'scripted', key: 'b', title: 'B')],
      },
    );
    final first = await VideoAccountImport.run(site: 's', client: client, store: store, folderName: 'Website Favorites', pause: Duration.zero, defaults: defaults);
    expect(first.videos, 2);
    expect(store.folders.map((folder) => folder.name).toSet(), {'Website Favorites', 'Road Trip'});
    final roadTrip = store.folders.firstWhere((folder) => folder.name == 'Road Trip');
    client.pages['7']!.insert(0, VideoItem(site: 'scripted', key: 'c', title: 'C'));
    await VideoAccountImport.run(site: 's', client: client, store: store, folderName: 'Website Favorites', pause: Duration.zero, defaults: defaults);
    expect(store.folders.where((folder) => folder.name == 'Road Trip'), hasLength(1));
    expect(store.saved.firstWhere((entry) => entry.item.key == 'c').folderID, roadTrip.id, reason: 'A list keeps filling its own folder');
  });

  // MARK: HLS downloads

  group('HLS download', () {
    late Directory directory;
    setUp(() => directory = Directory.systemTemp.createTempSync('video-hls-'));
    tearDown(() => directory.deleteSync(recursive: true));

    test('a master picks its variant and transport-stream pieces join into one .ts', () async {
      final asked = <String>[];
      final pages = {
        'https://media.example/v/master.m3u8': _ascii(
          '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1,RESOLUTION=1920x1080\nhi/index.m3u8\n#EXT-X-STREAM-INF:BANDWIDTH=1,RESOLUTION=854x480\nlo/index.m3u8\n',
        ),
        'https://media.example/v/lo/index.m3u8': _ascii('#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4.0,\nseg0.ts\n#EXTINF:2.0,\nseg1.ts\n#EXT-X-ENDLIST\n'),
        'https://media.example/v/lo/seg0.ts': [1, 2, 3],
        'https://media.example/v/lo/seg1.ts': [4, 5],
      };
      final progress = <double>[];
      final kept = await VideoHLSDownloader(get: _server(pages, asked: asked), retryDelay: Duration.zero).download(
        'https://media.example/v/master.m3u8',
        const {'Referer': 'https://state.example/'},
        stem: '${directory.path}/one',
        limit: 720,
        report: progress.add,
      );
      expect(kept.extension, 'ts');
      expect(kept.bytes, 5);
      expect(File('${directory.path}/one.ts').readAsBytesSync(), [1, 2, 3, 4, 5]);
      expect(asked, contains('/v/lo/index.m3u8'), reason: 'The tallest variant no taller than the limit');
      expect(asked, isNot(contains('/v/hi/index.m3u8')));
      expect(progress.last, 1.0);
      expect(progress.first, closeTo(4 / 6, 0.001), reason: 'Progress follows the pieces’ durations');
      expect(File('${directory.path}/one.ts.part').existsSync(), isFalse);
    });

    test('AES-128 pieces are opened with the playlist key, the IV from the sequence when none is named', () async {
      final key = Uint8List.fromList(List.generate(16, (index) => index + 1));
      final named = Uint8List.fromList(List.generate(16, (index) => 0xA0 + index));
      final first = VideoHLSDownloader.encrypt(Uint8List.fromList(_ascii('first piece')), key, VideoHLSDownloader.sequenceIV(7));
      final second = VideoHLSDownloader.encrypt(Uint8List.fromList(_ascii('second')), key, named);
      final ivHex = named.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
      final pages = {
        'https://media.example/e/index.m3u8': _ascii(
          '#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:7\n#EXT-X-KEY:METHOD=AES-128,URI="key.bin"\n#EXTINF:1,\na.ts\n'
          '#EXT-X-KEY:METHOD=AES-128,URI="key.bin",IV=0x$ivHex\n#EXTINF:1,\nb.ts\n#EXT-X-KEY:METHOD=NONE\n#EXTINF:1,\nc.ts\n#EXT-X-ENDLIST\n',
        ),
        'https://media.example/e/key.bin': key,
        'https://media.example/e/a.ts': first,
        'https://media.example/e/b.ts': second,
        'https://media.example/e/c.ts': _ascii('!'),
      };
      final asked = <String>[];
      final kept = await VideoHLSDownloader(get: _server(pages, asked: asked), retryDelay: Duration.zero).download(
        'https://media.example/e/index.m3u8',
        const {},
        stem: '${directory.path}/two',
        limit: 0,
        report: (_) {},
      );
      expect(utf8.decode(File('${directory.path}/two.${kept.extension}').readAsBytesSync()), 'first piecesecond!');
      expect(asked.where((path) => path.endsWith('key.bin')), hasLength(1), reason: 'A key is read once');
    });

    test('fMP4 pieces follow their init section into one .mp4, byte ranges asked as ranges', () async {
      final asked = <String>[];
      final pages = {
        'https://media.example/f/index.m3u8': _ascii(
          '#EXTM3U\n#EXT-X-MAP:URI="init.mp4"\n#EXTINF:2,\n#EXT-X-BYTERANGE:3@0\nall.m4s\n#EXTINF:2,\n#EXT-X-BYTERANGE:2\nall.m4s\n#EXT-X-ENDLIST\n',
        ),
        'https://media.example/f/init.mp4': [9, 9],
        // The host ignores ranges: the named bytes are cut out of the whole file.
        'https://media.example/f/all.m4s': [1, 2, 3, 4, 5, 6],
      };
      final kept = await VideoHLSDownloader(get: _server(pages, asked: asked), retryDelay: Duration.zero).download(
        'https://media.example/f/index.m3u8',
        const {},
        stem: '${directory.path}/three',
        limit: 0,
        report: (_) {},
      );
      expect(kept.extension, 'mp4');
      expect(File('${directory.path}/three.mp4').readAsBytesSync(), [9, 9, 1, 2, 3, 4, 5]);
      expect(asked, containsAll(['/f/all.m4s bytes=0-2', '/f/all.m4s bytes=3-4']));
      expect(asked.where((path) => path.startsWith('/f/init.mp4')), hasLength(1), reason: 'One init section, written once');
    });

    test('a busy piece is asked again; a refused one stops the download and leaves nothing behind', () async {
      var tries = 0;
      final pages = {
        'https://media.example/r/index.m3u8': _ascii('#EXTM3U\n#EXTINF:1,\na.ts\n#EXTINF:1,\nb.ts\n#EXT-X-ENDLIST\n'),
        'https://media.example/r/a.ts': [1],
        'https://media.example/r/b.ts': [2],
      };
      final busy = VideoHLSDownloader(
        get: _server(pages, status: (url) => url.endsWith('a.ts') && tries++ < 2 ? 503 : 200),
        retryDelay: Duration.zero,
      );
      final kept = await busy.download('https://media.example/r/index.m3u8', const {}, stem: '${directory.path}/four', limit: 0, report: (_) {});
      expect(kept.bytes, 2);
      expect(tries, 3);
      final refused = VideoHLSDownloader(get: _server(pages, status: (url) => url.endsWith('b.ts') ? 403 : 200), retryDelay: Duration.zero);
      await expectLater(
        refused.download('https://media.example/r/index.m3u8', const {}, stem: '${directory.path}/five', limit: 0, report: (_) {}),
        throwsA(VideoError.blocked),
      );
      expect(directory.listSync().map((entry) => entry.path.split('/').last), ['four.ts']);
    });

    test('SAMPLE-AES is not one this reader opens', () {
      expect(() => HLSMediaPlaylist.parse('#EXTM3U\n#EXT-X-KEY:METHOD=SAMPLE-AES,URI="k"\n#EXTINF:1,\na.ts\n', 'https://media.example/'), throwsA(VideoError.unreadable));
    });

    test('cancelling stops the piece being read', () async {
      final gate = Completer<void>();
      final cancel = VideoDownloadCancel();
      final downloader = VideoHLSDownloader(
        get: (url, headers) async {
          if (url.path.endsWith('.m3u8')) {
            return HttpReply(statusCode: 200, headers: const {}, body: Stream.value(_ascii('#EXTM3U\n#EXTINF:1,\na.ts\n#EXT-X-ENDLIST\n')));
          }
          final body = StreamController<List<int>>();
          body.add([1]);
          gate.complete();
          return HttpReply(statusCode: 200, headers: const {}, body: body.stream, abort: () => body.close());
        },
        retryDelay: Duration.zero,
      );
      final task = downloader.download('https://media.example/c/index.m3u8', const {}, stem: '${directory.path}/six', limit: 0, report: (_) {}, cancel: cancel);
      await gate.future;
      cancel.cancel();
      await expectLater(task, throwsA(isA<VideoError>()));
      expect(directory.listSync(), isEmpty);
    });

    test('downloads keep the HLS stream where the website prefers it, and delete it with the download', () async {
      final database = SqlDatabase.inMemory();
      VideoDownloads.migrate(database);
      ContentPreferences.defaults.set('video.download.wifi', false);
      final fetched = <String>[];
      final downloads = VideoDownloads(
        database: database,
        directory: directory,
        fetch: (url, headers, destination, report) async {
          fetched.add('file ${url.path}');
          destination.writeAsBytesSync([1]);
          return 1;
        },
        fetchStream: (url, headers, stem, limit, report) async {
          fetched.add('stream ${url.path} $limit ${headers['Referer']}');
          File('$stem.ts').writeAsBytesSync([1, 2, 3]);
          return (bytes: 3, extension: 'ts');
        },
      )..pause = Duration.zero;
      downloads.source = _ListsClient(const [], const {});
      final item = VideoItem(site: 'scripted', key: 'k1', title: 'One');
      downloads.add(item);
      while (downloads.download(item)?.state != VideoDownloadState.done) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(fetched, ['stream /v/master.m3u8 720 $_scriptedBase/'], reason: 'On by default for this kind of website');
      expect(downloads.localFile(item)?.path, endsWith('.ts'));
      expect(downloads.download(item)?.bytes, 3);
      downloads.remove(item);
      expect(downloads.streamFile(item).existsSync(), isFalse);

      // Turned off for the website: the plain file again.
      VideoDownloadPreferences.setDownloadsHLS(false, 'site-x');
      expect(VideoDownloadPreferences.downloadsHLS('site-x', VideoEngine.scripted), isFalse);
      expect(VideoDownloadPreferences.downloadsHLS('site-y', VideoEngine.hydrated), isTrue);
      expect(VideoDownloadPreferences.downloadsHLS('site-y', VideoEngine.tube), isFalse);
    });
  });

  // MARK: Saved pages (this machine only)

  /// The pages saved beside the design notes (`docs/`, never in the repository): the readers read the real thing.
  test('sample pages', () {
    final folder = Directory(Platform.environment['TEGNAL_VIDEO_SAMPLES'] ?? '../docs/features/video-engines-samples');
    String page(String name) => File('${folder.path}/$name').readAsStringSync();
    const scripted = ScriptedParser(base: _scriptedBase);
    expect(VideoEngine.recognizing(page('scripted_home.html')), VideoEngine.scripted);
    final list = scripted.page(page('scripted_search.html'));
    expect(list.items.length, greaterThan(20));
    expect(list.hasMore, isTrue);
    expect(scripted.categories(page('scripted_home.html')).length, greaterThan(20));
    final video = scripted.detail(page('scripted_video.html'), 'k');
    expect(video.streams.first.kind, VideoStreamKind.hls);
    expect(video.tags.length, greaterThan(5));
    expect(video.performers, isNotEmpty);
    expect(video.related.length, greaterThan(20));
    expect(video.item.duration, 1238);

    const hydrated = HydratedParser(base: _hydratedBase);
    expect(VideoEngine.recognizing(page('hydrated_search.html')), VideoEngine.hydrated);
    final search = hydrated.page(page('hydrated_search.html'));
    expect(search.items.length, greaterThan(20));
    expect(search.hasMore, isTrue);
    final detail = hydrated.detail(page('hydrated_video.html'), 'k');
    expect(detail.streams, isNotEmpty);
    expect(detail.streams.every((stream) => stream.url.contains('.m3u8')), isTrue, reason: 'Every stream decodes to a playlist');
    expect(detail.tags, isNotEmpty);
    expect(detail.related, isNotEmpty);
    expect(detail.likes, isNotNull);
    final master = page('m.m3u8');
    expect(VideoHLS.variants(master, 'https://media.example/m.m3u8'), isNotEmpty);
  }, skip: Directory(Platform.environment['TEGNAL_VIDEO_SAMPLES'] ?? '../docs/features/video-engines-samples').existsSync() ? false : 'No saved pages on this machine');
}
