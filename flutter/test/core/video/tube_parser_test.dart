import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/video/tube_parser.dart';
import 'package:tegnal/core/video/video_models.dart';

// The video website's pages and answers, cut down to the parts the parser reads.
// The markup keeps the website's structure and attribute names; titles and names are stand-ins.
// Ported from `VideoSiteTests.swift`.

// MARK: Fixtures

const _modelUploader =
    '<a rel="" href="/model/sample-model" title="Sample Model" class="">Sample Model</a> <span class="verified-icon main-sprite tooltipTrig" data-title="Verified Model"></span>';

/// One video card of the browse layout.
String card({
  required String key,
  String title = 'Sample title',
  String uploader = _modelUploader,
  String preview = 'https://kw.cdn.example/c1/videos/1/360P_360K_1_fb.mp4?hdnea=st=1~exp=2',
  String extra = '',
  String? href,
}) {
  final link = href ?? '/view_video.php?viewkey=$key';
  return '''
<li class="pcVideoListItem js-pop videoblock videoBox  withKebabMenu" id="v100" data-video-id="100" data-video-vkey="$key" data-id="100">
  <div class="wrap flexibleHeight ">
    <div class="phimage">$extra
      <a href="$link" title="$title" class=" fade fadeUp videoPreviewBg linkVideoThumb js-linkVideoThumb img">
        <img src="data:image/gif;base64,R0lGODlhAQABAAAAACw="
             alt="$title" data-pix="" loading="lazy"
             data-mediumthumb="https://pix-fl.cdn.example/c1/videos/1/original/a.jpg/plain/rs:fit:320:180?hdnea=st=1~exp=2~hmac=ab"
             data-mediabook="$preview"
             class="js-pop js-videoThumb thumb js-videoPreview" width="320" height="180" title="$title" />
        <div class="marker-overlays js-noFade"><var class="duration">17:03</var></div>
      </a>
    </div>
    <div class="thumbnail-info-wrapper clearfix">
      <span class="title"><a href="/view_video.php?viewkey=$key" title="$title" class="gtm-event-thumb-click">$title</a></span>
      <div class="videoUploaderBlock clearfix"><div class="usernameWrap">$uploader</div></div>
      <div class="videoDetailsBlock"><div><span class="views"><var>4.4M</var> views</span></div><var class="added">2 days ago</var></div>
    </div>
  </div>
</li>''';
}

final String headerMenu = r'''
<input id="searchInput" type="text" value="" placeholder="Search" name="search" data-token="MTc5NTkwTOKEN_abc-123." data-orientation="straight" autocomplete="off" />
<search-list type="recent" label="Recent Searches" clear-btn-text="Clear all"></search-list>
<search-list type="trending" label="Trending Searches" search-list='[{"id":0,"href":"\/video\/search?search=first+term","value":"first term"},{"id":1,"href":"\/video\/search?search=%EB%A0%88","value":"레즈"},{"id":2,"href":"\/video\/search?search=a","value":"rock &amp; roll"}]'></search-list>
<search-list type="pornstar" label="Trending Pornstars and Models" search-list='[{"id":0,"href":"\/pornstar\/sample-star","value":"Sample star"}]'></search-list>
<ul id="headerMainMenu" class=""><li>Menu</li></ul>''';

String browsePage() {
  final channelCard = card(
    key: 'ph5dc5899df25a6',
    title: 'Sample title two',
    uploader: '<a rel="" href="/channels/sample-channel" title="Sample Channel" class="">Sample Channel</a>',
    preview: 'https://kw.cdn.example/c1/videos/2/180P_225K_2.webm?x=1',
  );
  return '''
<html><body>$headerMenu
<ul class="dropdownHottestVideos videos" id="hottestMenuSection">${card(key: 'menu1')}</ul>
<ul class="dropdownReccomendedVideos videos" id="recommMenuSection">${card(key: 'menu2')}</ul>
<ul id="videoCategory" class="nf-videos videos search-video-thumbs">
  <li class="sniperModeEngaged"><div class="j2eep6pw"></div></li>
  ${card(key: '6aee3ff58a230', title: 'Sample &amp; title &#39;one&#39;')}
  <li class="sniperModeEngaged"><div class="j2eep6pw"></div></li>
  $channelCard
  ${card(key: 'paid1', extra: '<span class="premiumIcon"></span>')}
  ${card(key: '', href: 'javascript:void(0)')}
  ${card(key: '6aee3ff58a230', title: 'Sample title again')}
</ul>
<div id="inYourLanguageVideosSection"><ul class="videos premiumStyle"><li class="slideContainer"><ul class="display-grid col-4">${card(key: 'carousel1')}</ul></li></ul></div>
<div class="pagination3 paginationGated"><ul class="firstPage">
  <li class="page_previous disabled"><a class="orangeButton" href=""></a></li>
  <li class="page_current"><span class="greyButton">1</span></li>
  <li class="page_next"> <a href="/video?o=mv&amp;page=2" class="orangeButton"><b>Next</b></a></li>
</ul></div>
<script>var VIDEOS_FILTER = {"newFiltersRedesign":true,"action":"browse","params":{"o":"mv"},"queryOnLoad":"o=mv","resultsText":"Results","resultsCount":9388,"isDesktopPage":true};</script>
</body></html>''';
}

/// One video card of the search layout, where the duration and the verified mark are written differently.
const String searchCard = '''
<li class="pcVideoListItem js-pop videoblock videoBox videoBoxesSearch" id="v200" data-video-id="200" data-type="video" data-video-vkey="6b0704d674c18" data-id="200">
  <div class="wrap flexibleHeight"><div class="phimage">
    <a href="/view_video.php?viewkey=6b0704d674c18" title="Sample search title" class="latestThumb fade videoPreviewBg linkVideoThumb js-linkVideoThumb img " data-video-id="200">
      <img src="https://pix-fl.cdn.example/c2/videos/3/original_3.mp4/plain/ex:1:no/bg:0:0:0/rs:fit:320:180/vts:258?hdnea=st=1~exp=2"
           alt="Sample search title" data-pix="" loading="lazy"
           data-mediabook="https://ew.cdn.example/c2/videos/3/360P_360K_3_fb.mp4?validfrom=1&validto=2&hash=IQ%3D"
           class=" js-pop js-videoThumb thumb js-videoPreview" width="320" height="180" title="Sample search title" />
      <div class="marker-overlays js-noFade"><var class="bgShadeEffect duration tooltipTrig" data-title="Video Duration">1:02:03</var></div>
    </a></div>
    <div class="thumbnail-info-wrapper clearfix">
      <div class="videoUploaderBlock"><div class="usernameWrapper">
        <div class="usernameWrap"><a rel="" href="/pornstar/sample-star" title="Sample Star" class="">Sample Star</a> </div>
        <span class="verified-icon main-sprite tooltipTrig" data-title="Verified Model"></span> </div>
        <div class="videoDetailBlock"><span class="views"><i class="ph-icon-view-on tooltipTrig" data-title="Total Views"></i><var>197K</var></span><var class="added">2 days ago</var></div>
      </div>
      <div class="vidTitleWrapper"><span class="title"><a href="/view_video.php?viewkey=6b0704d674c18" title="Sample search title" class="thumbnailTitle ">Sample search title </a></span></div>
    </div>
  </div>
</li>''';

const String videoPage = r'''
<html><body>
<input id="searchInput" type="text" name="search" data-token="TOKEN2" />
<script type="application/ld+json">
{ "@context": "https://schema.org/", "@type": "VideoObject", "name": "Sample title", "duration": "PT00H10M16S",
  "uploadDate": "2026-11-03T15:47:21+00:00", "description": "Sample" }
</script>
<div class="title-container"><h1 class="title"><span class="inlineFree">Sample title</span></h1></div>
<div class="ratingInfo"><div class="views"><span class="count">354K</span> Views</div> <div class="videoInfo">1 week ago</div></div>
<script type="text/javascript">
var WIDGET_RATINGS_LIKE_FAV = {"controller":"video","itemId":493911375,"vkey":"6aea0185cb51c","currentUp":838,"currentDown":89,"canVote":true,"saleVideo":false,"isPremium":false};
</script>
<script>var VIDEO_SHOW = {"showlessText":"View less","isPremium":0,"isUserLogged":false,"videoId":"playerDiv_493911375"};</script>
<script type="text/javascript">
	var flashvars_493911375 = {"isVR":0,"video_unavailable":"false","isHD":"true","video_duration":616,"actionTags":"Second part:300,First {part}:0,Last:590","related_url":"https:\/\/www.tube.example\/api\/v1\/video\/player_related_datas?id=493911375","video_title":"Sample &amp; title","image_url":"https:\/\/pix-egi.cdn.example\/c1\/videos\/1\/original_1.mp4\/plain\/rs:fit:640:360\/vts:427?hash=WF%3D","mediaDefinitions":[{"group":1,"height":480,"width":852,"defaultQuality":false,"format":"hls","videoUrl":"https:\/\/hv-h.cdn.example\/hls\/videos\/1\/480P_2000K_1.mp4\/master.m3u8?h=a%3D&e=1&f=1","quality":"480"},{"group":1,"height":1080,"width":1920,"defaultQuality":false,"format":"hls","videoUrl":"https:\/\/hv-h.cdn.example\/hls\/videos\/1\/1080P_4000K_1.mp4\/master.m3u8?h=b&e=1&f=1","quality":"1080"},{"group":1,"height":720,"width":1280,"defaultQuality":true,"format":"hls","videoUrl":"","quality":"720"},{"group":1,"height":2160,"width":3840,"defaultQuality":false,"format":"mp4","videoUrl":"https:\/\/www.tube.example\/video\/get_media?s=eyJrIjoiNjQy&v=6aea0185cb51c&e=0&t=p","quality":[],"remote":true}],"isVertical":"false","video_unavailable_country":"false","hotspots":[5036,1309,1151,"1082",654,0],"thumbs":{"samplingFrequency":4,"type":"normal","urlPattern":"https:\/\/ei.cdn.example\/videos\/1\/timeline\/160x90\/(m=eGCaiCObaaaa)(mh=8ls_mwpj)S{6}.jpg","spritePatterns":["https:\/\/ei.cdn.example\/videos\/1\/timeline\/160x90\/(m=eGCaiCObaaaa)(mh=8ls_mwpj)S0.jpg","https:\/\/ei.cdn.example\/videos\/1\/timeline\/160x90\/(m=other)(mh=bgoG)S0.jpg"],"thumbHeight":"90","thumbWidth":"160","format":"5x5","vertical":false},"nextVideo":{"type":1,"duration":2541,"title":"Next {one}"}};
	var player_mp4_seek = "ms";
</script>
<div class="video-info-row userRow"><div class="userInfoBlock">
  <div class="userAvatar"><a href="/model/sample-model" class="userAvatarLink"><img loading="lazy" src="https://ei.cdn.example/pics/users/1/avatar1/(m=ewILGCjadOf)(mh=n4)200x200.jpg" alt="avatar"></a></div>
  <div class="userInfo">
    <div class="usernameWrap clearfix" data-type="user" data-userid="1"><span class="usernameBadgesWrapper"><a rel="" href="/model/sample-model" class="bolded">Sample Model</a><span class="bg-sprite-icons-profile verified-icon flag tooltipTrig userBadges" data-title="Verified Model"></span></span></div>
    <span>437 Videos</span> <span class="line"></span> <span>482K Subscribers</span>
  </div></div>
  <div class="userActions"><div class="subscribeButton"></div></div>
</div>
<div class="video-info-row"><div class="pornstarsWrapper js-pornstarsWrapper"><p>Pornstars&nbsp;</p>
  <a class="gtm-event-video-underplayer pstar-list-btn" data-label="pornstar" data-id="58311" data-type="pornstar" href="/pornstar/sample-star"><img loading="lazy" class="avatar" src="https://ei.cdn.example/pics/users/2/avatar2/(m=eidYGCjadOf)(mh=FS)200x200.jpg" alt="avatar"> Sample Star <span class="psbox-link-container display-none"></span></a>
  <div id="deletePornstarResult" class="suggest-result"></div></div></div>
<div class="video-info-row js-suggestionsRow showLess"><div class="categoriesWrapper"><p>Categories&nbsp;</p>
  <a class="gtm-event-video-underplayer item" data-label="category" href="/categories/teen">18-25</a>
  <a class="gtm-event-video-underplayer item" data-label="category" href="/video?c=3">Amateur</a>
  <a class="gtm-event-video-underplayer item" data-label="category" href="/video/search?search=sample">Sample search</a>
  <a class="gtm-event-video-underplayer item" data-label="category" href="/hd">HD Porn</a>
  <a class="gtm-event-video-underplayer item" data-label="category" href="/video?c=138">Verified Amateurs</a></div>
  <div class="tagsWrapper"><p>Tags</p>
  <a data-event="video_underplayer" data-label="tag" class="gtm-event-video-underplayer item isTag" href="/video/search?search=first+tag"><span>first tag</span></a>
  <a data-event="video_underplayer" data-label="tag" class="gtm-event-video-underplayer item isTag" href="/video/search?search=second"><span>second</span></a>
  <a class="add-btn-small" href="javascript:void(0)">Suggest</a></div></div>''';

const String relatedJSON = r'''
{"mostViewed":[["https:\/\/pix-fl.cdn.example\/c1\/videos\/5\/original_5.mp4\/plain\/rs:fit:160:120\/vts:608?hdnea=st=1","Sample most viewed","10:16",90,"https:\/\/www.tube.example\/view_video.php?viewkey=6aea0185cb51c",305699,"https:\/\/kw.cdn.example\/c1\/videos\/5\/360P_360K_5_fb.mp4?hdnea=st=1","Sample Model","https:\/\/www.tube.example\/model\/sample-model","https:\/\/ei.cdn.example\/www-static\/images\/verified-badge.svg",{"isWatched":false,"hasCheckmark":true,"isChannel":false,"highResThumb":"https:\/\/pix-fl.cdn.example\/c1\/videos\/5\/original_5.mp4\/plain\/rs:fit:323:182\/vts:608?hdnea=st=2"}]],
 "topRated":[],
 "related":[["https:\/\/pix-fl.cdn.example\/c1\/videos\/6\/a.jpg","Sample &amp; related","1:02:03",77,"https:\/\/www.tube.example\/view_video.php?viewkey=ph5dc5899df25a6",1200,"https:\/\/kw.cdn.example\/c1\/videos\/6\/preview.webm","Sample Channel","https:\/\/www.tube.example\/channels\/sample-channel","",{"hasCheckmark":false,"isChannel":true}],
            ["https:\/\/pix-fl.cdn.example\/c1\/videos\/5\/b.jpg","Sample duplicate","10:16",90,"https:\/\/www.tube.example\/view_video.php?viewkey=6aea0185cb51c",305699,"","Sample Model","https:\/\/www.tube.example\/model\/sample-model","",{}]],
 "more":[["https:\/\/pix-fl.cdn.example\/c1\/videos\/7\/c.jpg","Sample more","0:45",50,"https:\/\/www.tube.example\/view_video.php?viewkey=more1",7,"","","","",{}]]}''';

const String challengePage = '''
<html><head></head><body onload="go()">Loading ...
<script type="text/javascript"><!--
function leastFactor(n) { if (isNaN(n) || !isFinite(n)) return NaN; if (n==0) return 0; if (n%1 || n*n<2) return 1; return n; }
function go() { var p=2573243; var s=1830172; var n;
if ((s >> 3) & 1)/*
*13:
*/p+=/* 120886108*
*/1917627*/* 120886108*
*/4;/*
else p-=
*/else \tp-=\t547782*\t4;
if ((s >> 0) & 1) p+= 11*7; else p-=5*9;/* p+=5; */
\tp-=305123;
if ((s >> 2) & 1)\tp+=31*\t9;else p-= 17*3;
p+=1000;
n=leastFactor(p);
{ document.cookie="KEY="+n+"*"+p/n+":"+s+":3025753160:1";
document.location.reload(true); } }
//--></script></body></html>''';

String _search(String text) => '''
<html><body>$headerMenu
<ul id="videoSearchResult" class="full-row-thumbs display-grid col-4 videos search-video-thumbs">$text</ul>
<ul class="videos search-video-thumbs clearfix" id="bottomVideos">${card(key: 'bottom1')}</ul>
<div class="pagination3"><ul><li class="page_current"><span class="greyButton">5</span></li>
<li class="page_next disabled"><a class="orangeButton" href=""></a></li></ul></div>
<script>var VIDEOS_FILTER = {"action":"search","params":{"search":"sample"},"resultsCount":31};</script>
</body></html>''';

List<int> _bytes(String text) => utf8.encode(text);

void main() {
  late String savedBase;
  setUp(() {
    savedBase = TubeParser.base;
    TubeParser.base = 'https://www.tube.example';
  });
  tearDown(() => TubeParser.base = savedBase);

  // MARK: Lists
  group('lists', () {
    test('cards come only from the pages own list', () {
      final page = TubeParser.page(browsePage(), const VideoBrowseScope());
      expect(page.items.map((item) => item.key).toList(), ['6aee3ff58a230', 'ph5dc5899df25a6']);
      expect(page.hasMore, isTrue);
      expect(page.total, 9388);

      final first = page.items.first;
      expect(first.title, "Sample & title 'one'");
      expect(first.id, 'tube:6aee3ff58a230');
      expect(first.thumbnailURL, 'https://pix-fl.cdn.example/c1/videos/1/original/a.jpg/plain/rs:fit:320:180?hdnea=st=1~exp=2~hmac=ab');
      expect(first.previewURL, 'https://kw.cdn.example/c1/videos/1/360P_360K_1_fb.mp4?hdnea=st=1~exp=2');
      expect(first.duration, 17 * 60 + 3);
      expect(first.views, 4400000);
      expect(first.added, '2 days ago');
      expect(first.rating, isNull);
      expect(first.uploader?.kind, VideoPersonKind.model);
      expect(first.uploader?.slug, 'sample-model');
      expect(first.uploader?.name, 'Sample Model');
      expect(first.uploader?.verified, isTrue);

      final second = page.items[1];
      expect(second.previewURL, isNull, reason: 'a webm preview cannot be played');
      expect(second.uploader?.kind, VideoPersonKind.channel);
      expect(second.uploader?.slug, 'sample-channel');
      expect(second.uploader?.verified, isFalse);
    });

    test('search layout and paging', () {
      final html = _search(searchCard);
      final page = TubeParser.page(html, const VideoSearchScope('sample'));
      expect(page.items.map((item) => item.key).toList(), ['6b0704d674c18']);
      expect(page.hasMore, isFalse);
      expect(page.total, 31);
      final item = page.items[0];
      expect(item.title, 'Sample search title');
      expect(item.duration, 3723);
      expect(item.views, 197000);
      expect(Uri.parse(item.thumbnailURL!).host, 'pix-fl.cdn.example');
      expect(Uri.parse(item.previewURL!).path.endsWith('.mp4'), isTrue);
      expect(item.uploader?.kind, VideoPersonKind.pornstar);
      expect(item.uploader?.verified, isTrue);
    });

    test('search with no results is empty and foreign pages are unreadable', () {
      // The suggestions a page shows in place of results must not pass for results.
      final empty = '<html><body>$headerMenu<div class="noResultsWrapper"></div><ul id="suggested" class="videos">${card(key: 'other1')}</ul></body></html>';
      final page = TubeParser.page(empty, const VideoSearchScope('zzzz'));
      expect(page.items, isEmpty);
      expect(page.hasMore, isFalse);
      expect(() => TubeParser.page('<html><body>Hello</body></html>', const VideoBrowseScope()), throwsA(VideoError.unreadable));
    });

    test('home and person pages', () {
      final home =
          '''
<html><body>$headerMenu
<ul class="dropdownHottestVideos videos" id="hottestMenuSection">${card(key: 'menu1')}</ul>
<ul class="full-row-thumbs display-grid col-4 videos" id="singleFeedSection">${card(key: 'home1')}<li class="emptyBlockSpace"></li>${card(key: 'home2')}</ul>
<div class="pagination3"><ul><li class="page_next"><a href="/video" class="orangeButton"><b>Next</b></a></li></ul></div>
</body></html>''';
      final front = TubeParser.page(home, const VideoHomeScope());
      expect(front.items.map((item) => item.key).toList(), ['home1', 'home2']);
      expect(front.hasMore, isFalse, reason: "a front page with no link to the featured list's second page ends there");
      final continuing = home.replaceAll('href="/video"', 'href="/video?page=2"');
      expect(TubeParser.page(continuing, const VideoHomeScope()).hasMore, isTrue, reason: 'the front page goes on as the featured list, as its own link does');

      final channel = VideoPerson(kind: VideoPersonKind.channel, slug: 'sample-channel', name: 'Sample Channel');
      final profile =
          '''
<html><body>$headerMenu
<ul class="full-row-thumbs videos row-5-thumbs" id="uploadedVideosSection">${card(key: 'own1')}</ul>
<div class="showingInfo">Showing 1-<span class="videoSpan">5</span> of <span class="totalSpan">256</span> videos </div>
<div class="sectionTitle"><h2>Videos</h2><div class="showingInfo" >Showing 1-40 of 1,775 </div></div>
<ul class="full-row-thumbs videos row-5-thumbs"  id="mostRecentVideosSection">${card(key: 'p1', uploader: '')}${card(key: 'p2')}</ul>
<div class="pagination3"><ul><li class="page_next"><a href="/channels/sample-channel/videos?page=2" class="orangeButton"></a></li></ul></div>
</body></html>''';
      final page = TubeParser.page(profile, VideoPersonScope(channel));
      expect(page.items.map((item) => item.key).toList(), ['p1', 'p2']);
      expect(page.hasMore, isTrue);
      expect(page.total, 1775);
      expect(page.items[0].uploader, channel, reason: "a card with no name under it belongs to the page's person");
      expect(page.items[1].uploader?.slug, 'sample-model');
    });
  });

  // MARK: Addresses
  group('addresses', () {
    test('feed addresses', () {
      String address(VideoFeedRequest request, [int page = 1]) => TubeParser.feedURL(request, page);
      const site = 'https://www.tube.example';
      // The main feed: the front page, then the featured list from its page 2, as the website's own link goes.
      var request = const VideoFeedRequest();
      expect(address(request), TubeParser.base);
      expect(address(request, 3), '$site/video?page=3');
      request = request.copyWith(scope: const VideoHomeScope());
      expect(address(request), TubeParser.base);
      expect(address(request, 2), '$site/video?page=2');
      expect(address(const VideoFeedRequest(hdOnly: true)), '$site/video?hd=1', reason: 'a filtered list is the browse list, not the front page');

      request = request.copyWith(scope: const VideoBrowseScope());
      final browse = <(VideoSort, String)>[
        (VideoSort.hot, 'o=ht'),
        (VideoSort.newest, 'o=cm'),
        (VideoSort.longest, 'o=lg'),
        (VideoSort.mostViewed, 'o=mv&t=a'),
        (VideoSort.topRated, 'o=tr&t=a'),
      ];
      for (final (sort, query) in browse) {
        request = request.copyWith(sort: sort);
        expect(address(request), '$site/video?$query');
      }
      request = request.copyWith(sort: VideoSort.mostViewed);
      final periods = <(VideoPeriod, String)>[
        (VideoPeriod.day, 't'),
        (VideoPeriod.week, 'w'),
        (VideoPeriod.month, 'm'),
        (VideoPeriod.year, 'y'),
        (VideoPeriod.all, 'a'),
      ];
      for (final (period, code) in periods) {
        request = request.copyWith(period: period);
        expect(address(request), '$site/video?o=mv&t=$code');
      }

      request = const VideoFeedRequest(
        scope: VideoBrowseScope(),
        sort: VideoSort.mostViewed,
        period: VideoPeriod.week,
        length: VideoLength.medium,
        production: VideoProduction.homemade,
        hdOnly: true,
      );
      expect(address(request, 2), '$site/video?p=homemade&o=mv&t=w&min_duration=10&max_duration=30&hd=1&page=2');
      request = const VideoFeedRequest(scope: VideoBrowseScope(), length: VideoLength.short, production: VideoProduction.professional);
      expect(address(request), '$site/video?p=professional&max_duration=10');
      request = request.copyWith(length: VideoLength.long, production: VideoProduction.any);
      expect(address(request), '$site/video?min_duration=30');

      request = VideoFeedRequest(scope: VideoCategoryScope(VideoCategory(id: '3', name: 'Amateur')));
      expect(address(request, 2), '$site/video?c=3&page=2');
      request = request.copyWith(sort: VideoSort.newest);
      expect(address(request), '$site/video?c=3&o=cm');
      request = VideoFeedRequest(
        scope: VideoCategoryScope(VideoCategory(id: 'teen', name: '18-25')),
        sort: VideoSort.topRated,
        period: VideoPeriod.month,
      );
      expect(address(request, 2), '$site/categories/teen?o=tr&t=m&page=2');

      request = const VideoFeedRequest(scope: VideoSearchScope('massage oil'));
      expect(address(request), '$site/video/search?search=massage+oil');
      request = request.copyWith(sort: VideoSort.newest);
      expect(address(request, 2), '$site/video/search?search=massage+oil&o=mr&page=2');
      request = request.copyWith(sort: VideoSort.hot);
      expect(address(request), '$site/video/search?search=massage+oil', reason: 'search has no hot order');
      request = const VideoFeedRequest(scope: VideoSearchScope(' a+b & c '));
      expect(address(request), '$site/video/search?search=a%2Bb+%26+c');

      final kinds = <(VideoPersonKind, String)>[
        (VideoPersonKind.model, 'model'),
        (VideoPersonKind.pornstar, 'pornstar'),
        (VideoPersonKind.user, 'users'),
      ];
      for (final (kind, segment) in kinds) {
        request = VideoFeedRequest(
          scope: VideoPersonScope(VideoPerson(kind: kind, slug: 'sample-name', name: '')),
          sort: VideoSort.newest,
          hdOnly: true,
        );
        expect(address(request), '$site/$segment/sample-name/videos');
        request = request.copyWith(sort: VideoSort.mostViewed);
        expect(address(request, 2), '$site/$segment/sample-name/videos?o=mv&page=2');
        request = request.copyWith(sort: VideoSort.longest);
        expect(address(request), '$site/$segment/sample-name/videos?o=lg');
      }
      request = VideoFeedRequest(
        scope: VideoPersonScope(VideoPerson(kind: VideoPersonKind.channel, slug: 'sample-channel', name: '')),
        sort: VideoSort.mostViewed,
      );
      expect(address(request), '$site/channels/sample-channel/videos?o=vi');
      request = request.copyWith(sort: VideoSort.topRated);
      expect(address(request, 4), '$site/channels/sample-channel/videos?o=ra&page=4');
      request = request.copyWith(sort: VideoSort.newest);
      expect(address(request), '$site/channels/sample-channel/videos');
    });

    test('other addresses', () {
      expect(TubeParser.videoURL('ph5dc5899df25a6'), 'https://www.tube.example/view_video.php?viewkey=ph5dc5899df25a6');
      expect(TubeParser.categoriesURL, 'https://www.tube.example/categories');
      expect(
        TubeParser.suggestionsURL('big te', 'MTc5.abc-_'),
        'https://www.tube.example/api/v1/video/search_autocomplete?pornstars=true&token=MTc5.abc-_&orientation=straight&q=big+te&alt=0',
      );
    });
  });

  // MARK: One video
  group('one video', () {
    test('player settings', () {
      final detail = TubeParser.detail(videoPage, '6aea0185cb51c');
      expect(detail.streams.map((stream) => stream.height).toList(), [1080, 480], reason: 'largest first; the entry with no address is dropped');
      expect(detail.streams.map((stream) => stream.kind).toList(), [VideoStreamKind.hls, VideoStreamKind.hls]);
      expect(detail.streams.first.width, 1920);
      expect(detail.streams.first.url, 'https://hv-h.cdn.example/hls/videos/1/1080P_4000K_1.mp4/master.m3u8?h=b&e=1&f=1');
      expect(detail.filesURL, 'https://www.tube.example/video/get_media?s=eyJrIjoiNjQy&v=6aea0185cb51c&e=0&t=p');
      expect(detail.relatedURL, 'https://www.tube.example/api/v1/video/player_related_datas?id=493911375');
      expect(detail.isVertical, isFalse);

      final board = detail.storyboard!;
      expect(board.sheets.length, 7);
      expect(board.sheets.first.endsWith('(m=eGCaiCObaaaa)(mh=8ls_mwpj)S0.jpg'), isTrue);
      expect(board.sheets.last.endsWith('(m=eGCaiCObaaaa)(mh=8ls_mwpj)S6.jpg'), isTrue);
      expect(board.interval, 4);
      expect(board.tileWidth, 160);
      expect(board.tileHeight, 90);
      expect(board.columns, 5);
      expect(board.rows, 5);

      // The first value is far above the rest, so the second is the measure and the first is cut down to it.
      expect(detail.heat.length, 6);
      expect(detail.heat[0], closeTo(1, 0.0001));
      expect(detail.heat[1], closeTo(1, 0.0001));
      expect(detail.heat[2], closeTo(1151.0 / 1309.0, 0.0001));
      expect(detail.heat[3], closeTo(1082.0 / 1309.0, 0.0001));
      expect(detail.heat[5], closeTo(0, 0.0001));
      expect(detail.heatInterval, 5);

      expect(detail.chapters, [
        const VideoChapter(title: 'First {part}', start: 0),
        const VideoChapter(title: 'Second part', start: 300),
        const VideoChapter(title: 'Last', start: 590),
      ]);
    });

    test('video without sheets or heat', () {
      final page = videoPage
          .replaceAll(
            r'"urlPattern":"https:\/\/ei.cdn.example\/videos\/1\/timeline\/160x90\/(m=eGCaiCObaaaa)(mh=8ls_mwpj)S{6}.jpg"',
            '"urlPattern":false',
          )
          .replaceAll(r'"hotspots":[5036,1309,1151,"1082",654,0]', '"hotspots":[]')
          .replaceAll('"actionTags":"Second part:300,First {part}:0,Last:590"', '"actionTags":""');
      final detail = TubeParser.detail(page, '6aea0185cb51c');
      expect(detail.storyboard, isNull);
      expect(detail.heat, isEmpty);
      expect(detail.chapters, isEmpty);
      expect(detail.streams.length, 2);
    });

    test('video facts', () {
      final page =
          '$videoPage<ul class="videos" id="relatedVideosListing">${card(key: 'rel1')}${card(key: '6aea0185cb51c')}</ul>'
          '<ul class="videos" id="recommendedVideosListing">${card(key: 'rel2')}${card(key: 'rel1')}</ul></body></html>';
      final detail = TubeParser.detail(page, '6aea0185cb51c');
      expect(detail.item.key, '6aea0185cb51c');
      expect(detail.item.title, 'Sample & title');
      expect(detail.item.duration, 616);
      expect(detail.item.isHD, isTrue);
      expect(detail.item.views, 354000);
      expect(detail.item.added, '1 week ago');
      expect(detail.item.thumbnailURL, 'https://pix-egi.cdn.example/c1/videos/1/original_1.mp4/plain/rs:fit:640:360/vts:427?hash=WF%3D');
      expect(detail.likes, 838);
      expect(detail.dislikes, 89);
      expect(detail.item.rating, 90);
      expect(detail.uploaded, DateTime.fromMillisecondsSinceEpoch(1793720841 * 1000, isUtc: true));

      final uploader = detail.item.uploader!;
      expect(uploader.kind, VideoPersonKind.model);
      expect(uploader.slug, 'sample-model');
      expect(uploader.name, 'Sample Model');
      expect(uploader.verified, isTrue);
      expect(uploader.videoCount, '437');
      expect(uploader.subscribers, '482K');
      expect(uploader.avatarURL, 'https://ei.cdn.example/pics/users/1/avatar1/(m=ewILGCjadOf)(mh=n4)200x200.jpg');

      expect(detail.performers.map((person) => person.id).toList(), ['pornstar/sample-star']);
      expect(detail.performers.first.name, 'Sample Star');
      expect(detail.performers.first.avatarURL, 'https://ei.cdn.example/pics/users/2/avatar2/(m=eidYGCjadOf)(mh=FS)200x200.jpg');
      expect(detail.categories.map((category) => category.id).toList(), ['teen', '3', '138'], reason: 'searches and special pages in the row are not categories');
      expect(detail.categories.map((category) => category.name).toList(), ['18-25', 'Amateur', 'Verified Amateurs']);
      expect(detail.tags, ['first tag', 'second']);
      expect(detail.related.map((item) => item.key).toList(), ['rel1', 'rel2'], reason: 'no repeats, and never the video itself');
    });

    test('related answer', () {
      final items = TubeParser.related(_bytes(relatedJSON));
      expect(items.map((item) => item.key).toList(), ['ph5dc5899df25a6', '6aea0185cb51c', 'more1']);
      final first = items[0];
      expect(first.title, 'Sample & related');
      expect(first.duration, 3723);
      expect(first.rating, 77);
      expect(first.views, 1200);
      expect(first.previewURL, isNull);
      expect(first.thumbnailURL, 'https://pix-fl.cdn.example/c1/videos/6/a.jpg');
      expect(first.uploader?.kind, VideoPersonKind.channel);
      expect(first.uploader?.slug, 'sample-channel');
      expect(first.uploader?.verified, isFalse);
      expect(items[2].uploader, isNull);
      expect(items[2].duration, 45);

      // The same video listed under "most viewed" with a sharper picture, on its own.
      final single = TubeParser.related(_bytes(relatedJSON.replaceAll('"related":', '"skipped":0,"other":')));
      final viewed = single.firstWhere((item) => item.key == '6aea0185cb51c');
      expect(viewed.thumbnailURL, 'https://pix-fl.cdn.example/c1/videos/5/original_5.mp4/plain/rs:fit:323:182/vts:608?hdnea=st=2');
      expect(viewed.previewURL, 'https://kw.cdn.example/c1/videos/5/360P_360K_5_fb.mp4?hdnea=st=1');
      expect(viewed.views, 305699);
      expect(viewed.uploader?.verified, isTrue);

      expect(() => TubeParser.related(_bytes('<html>')), throwsA(VideoError.unreadable));
    });

    test('files answer', () {
      const json =
          r'[{"videoUrl":"https:\/\/ev.cdn.example\/videos\/1\/480P_2000K_1.mp4?x=1","height":"480","width":"854","quality":"480","format":"mp4"},{"videoUrl":"https:\/\/ev.cdn.example\/videos\/1\/1080P_4000K_1.mp4?x=1","height":1080,"width":1920,"quality":"1080","format":"mp4"},{"videoUrl":"https:\/\/ev.cdn.example\/videos\/1\/720P_4000K_1.mp4","quality":"720","format":"mp4"},{"videoUrl":"","quality":"240","format":"mp4"}]';
      final files = TubeParser.files(_bytes(json));
      expect(files.map((stream) => stream.height).toList(), [1080, 720, 480]);
      expect(files.map((stream) => stream.kind).toList(), [VideoStreamKind.mp4, VideoStreamKind.mp4, VideoStreamKind.mp4]);
      expect(files.first.width, 1920);
      expect(files.first.url, 'https://ev.cdn.example/videos/1/1080P_4000K_1.mp4?x=1');
      expect(TubeParser.files(_bytes('[]')), isEmpty);
      expect(() => TubeParser.files(_bytes('{"error":"x"}')), throwsA(VideoError.unreadable));
      expect(() => TubeParser.files(_bytes('[{"field":"s","message":"Invalid"}]')), throwsA(VideoError.unreadable));
    });
  });

  // MARK: Categories, search help, profiles
  group('categories, search help, profiles', () {
    test('categories', () {
      const html = '''
<html><body><ul id="categoriesListSection">
<li class="catPic" data-category="103"> <div class="category-wrapper"> <div class="relativeWrapper phimage">
  <a href="/video?c=103" alt="Sample One" > <img class="" src="https://ei.cdn.example/static/images/categories/(m=qJ)(mh=KZ)roku_103.jpg?cache=1" loading="lazy" alt="Sample One Category" height="226" width="400" data-thumbs="16" /> <div class="thumbOverlay hideOnPreview " ></div> </a>
  <span class="categoryTitleWrapper"> <a href="/video?c=103" class=""> <strong>Sample One</strong> <span class="videoCount"> <var>5,129</var> Videos </span> </a> </span> </div> </div> </li>
<li class="catPic" data-category="37"> <div class="category-wrapper"> <div class="relativeWrapper phimage">
  <a href="/categories/teen" alt="18-25" > <img class="" src="data:image/gif;base64,R0lGODlhAQABAAAAACw=" data-thumb_url="https://ei.cdn.example/static/images/categories/(m=q1)(mh=BB)roku_37.jpg?cache=2" loading="lazy" alt="18-25 Category" /> </a>
  <span class="categoryTitleWrapper"> <a href="/categories/teen" class=""> <strong>18-25</strong> <span class="videoCount"> <var>39,091</var> Videos </span> </a> </span> </div> </div> </li>
<li class="catPic" data-category="103"> <div class="category-wrapper"> <span class="categoryTitleWrapper"> <a href="/video?c=103" class=""> <strong>Sample One</strong> </a> </span> </div> </li>
</ul></body></html>''';
      final categories = TubeParser.categories(html);
      expect(categories.map((category) => category.id).toList(), ['103', 'teen']);
      expect(categories.map((category) => category.name).toList(), ['Sample One', '18-25']);
      expect(categories.map((category) => category.count).toList(), [5129, 39091]);
      expect(categories[0].imageURL, 'https://ei.cdn.example/static/images/categories/(m=qJ)(mh=KZ)roku_103.jpg?cache=1');
      expect(categories[1].imageURL, 'https://ei.cdn.example/static/images/categories/(m=q1)(mh=BB)roku_37.jpg?cache=2');
      expect(() => TubeParser.categories('<html><body></body></html>'), throwsA(VideoError.unreadable));
    });

    test('suggestions', () {
      const json =
          r'{"categorySuggestion":[],"experimentId":"x","queries":["Sample","Sample Two","Sample"],"albums":["Sample"],"models":[{"slug":"sample-model","name":"Sample Model","rank":0,"id":2243289171}],"pornstars":[{"slug":"sample-star","name":"Sample Star","rank":2339,"id":4940}],"channels":[{"slug":"SampleChannel","name":"Sample Channel","rank":18,"id":6211}],"isDdBannedWord":"false","popularSearches":["first term"]}';
      final found = TubeParser.suggestions(_bytes(json));
      expect(found.queries, ['Sample', 'Sample Two']);
      expect(found.people.map((person) => person.id).toList(), ['pornstar/sample-star', 'model/sample-model', 'channel/SampleChannel']);
      expect(found.people.map((person) => person.name).toList(), ['Sample Star', 'Sample Model', 'Sample Channel']);

      const refused = '[{"field":"token","message":"Invalid token"}]';
      expect(() => TubeParser.suggestions(_bytes(refused)), throwsA(VideoError.blocked));
      expect(() => TubeParser.suggestions(_bytes('<html>')), throwsA(VideoError.unreadable));
      final nothing = TubeParser.suggestions(_bytes('{"queries":[]}'));
      expect(nothing.queries, isEmpty);
      expect(nothing.people, isEmpty);
    });

    test('search token and trending', () {
      expect(TubeParser.searchToken(browsePage()), 'MTc5NTkwTOKEN_abc-123.');
      expect(TubeParser.searchToken('<html><input id="other" data-token="x"></html>'), isNull);
      expect(TubeParser.trending(browsePage()), ['first term', '레즈', 'rock & roll']);
      expect(TubeParser.trending('<html></html>'), isEmpty);
    });

    test('profile headers', () {
      final model =
          '''
<html><body><div class="withCover"> <section class="topProfileHeader"> <div id="avatarPicture"> <div class="previewAvatarPicture">
<img id="getAvatar" src="https://ei.cdn.example/pics/users/1/avatar1/(m=ewILGCjadOf)(mh=n4)200x200.jpg" class="jcrop-preview" alt="Sample Model"/> </div> </div>
<div class="coverImage"> <div class="nameSubscribe"> <div class="name"> <h1 itemprop="name"> Sample Model </h1>
<div class="badge-username"> <span class="verifiedPornstar tooltipTrig" data-title="Verified Model"><i class="verifiedIcon"></i></span> </div> </div> </div> </div>
<div class="infoBoxes"> <div class="tooltipTrig infoBox videoViews" data-title="Video views: 15,363,122"> <span class="big"> 15.4M </span> <div class="title"> Video views </div> </div>
<div class="tooltipTrig infoBox" data-title="Subscribers: 140,837"> <span class="big"> 140K </span> <div class="title"> Subscribers </div> </div> </div> </section>
<nav id="mainMenuProfile" class="iconsTabs"></nav>
<div class="showingInfo" >Showing 1-40 of 775 </div>
<ul class="full-row-thumbs videos row-5-thumbs"  id="mostRecentVideosSection">${card(key: 'p1')}</ul>
</div></body></html>''';
      final filled = TubeParser.profile(model, VideoPerson(kind: VideoPersonKind.model, slug: 'sample-model', name: ''));
      expect(filled.name, 'Sample Model');
      expect(filled.avatarURL, 'https://ei.cdn.example/pics/users/1/avatar1/(m=ewILGCjadOf)(mh=n4)200x200.jpg');
      expect(filled.verified, isTrue);
      expect(filled.subscribers, '140K');
      expect(filled.videoCount, '775');

      final channel =
          '''
<html><body><section id="channelsProfile"> <div class="header clearfix"> <div class="cover clearfix"> <section id="topProfileHeader">
<div class="avatar" id="avatarPicture"> <img id="getAvatar" src="https://ei.cdn.example/(m=bLazqgK)(mh=Ie)bf7b2336.jpg" class="jcrop-preview" alt="Sample Channel avatar"/> </div> </section> </div>
<div class="bottomExtendedWrapper clearfix"> <div class="title floatLeft"> <h1> Sample Channel <span class="bg-channel-badge producer-icon" data-title="Content Partner"></span> </h1> </div>
<div id="stats" class="floatRight"> <div class="info floatRight">10,765,626,157 <br/><span>VIDEO VIEWS</span></div> <div class="info floatRight">8,529,192 <br/><span>SUBSCRIBERS</span></div> <div class="info floatRight">4,926 <br/><span>VIDEOS</span></div> <div class="info floatRight">1 <br/><span>RANK</span></div> </div> </div> </div>
<div id="channelsBody" class="clearfix"><ul class="videos row-5-thumbs" id="showAllChanelVideos">${card(key: 'c1')}</ul></div></section></body></html>''';
      final studio = TubeParser.profile(channel, VideoPerson(kind: VideoPersonKind.channel, slug: 'sample-channel', name: 'Kept Name'));
      expect(studio.name, 'Kept Name');
      expect(studio.avatarURL, 'https://ei.cdn.example/(m=bLazqgK)(mh=Ie)bf7b2336.jpg');
      expect(studio.verified, isFalse, reason: "the marks on the video cards below are other people's");
      expect(studio.subscribers, '8,529,192');
      expect(studio.videoCount, '4,926');
    });
  });

  // MARK: The are-you-a-browser page
  group('challenge page', () {
    test('challenge answer', () {
      // The same sum, worked out here step by step from the numbers in the page above.
      const s = 1830172;
      var p = 2573243;
      p = (s >> 3) & 1 == 1 ? p + 1917627 * 4 : p - 547782 * 4;
      p = (s >> 0) & 1 == 1 ? p + 11 * 7 : p - 5 * 9;
      p -= 305123;
      p = (s >> 2) & 1 == 1 ? p + 31 * 9 : p - 17 * 3;
      p += 1000;
      var factor = 2;
      while (p % factor != 0) {
        factor += 1;
      }

      expect(TubeParser.isChallenge(challengePage), isTrue);
      final cookie = TubeParser.challengeCookie(challengePage)!;
      expect(cookie.name, 'KEY');
      expect(cookie.value, '$factor*${p ~/ factor}:$s:3025753160:1');

      final older = TubeParser.challengeCookie(challengePage.replaceAll('"KEY="', '"RNKEY="'))!;
      expect(older.name, 'RNKEY');
      expect(older.value, cookie.value);

      expect(TubeParser.isChallenge(browsePage()), isFalse);
      expect(TubeParser.challengeCookie(browsePage()), isNull);
    });

    test('challenge page is blocked everywhere', () {
      expect(() => TubeParser.page(challengePage, const VideoBrowseScope()), throwsA(VideoError.blocked));
      expect(() => TubeParser.detail(challengePage, 'x'), throwsA(VideoError.blocked));
      expect(() => TubeParser.categories(challengePage), throwsA(VideoError.blocked));
    });
  });

  // MARK: Videos that cannot be played
  group('videos that cannot be played', () {
    test('video errors', () {
      VideoError? error(String html) {
        try {
          TubeParser.detail(html, 'x');
          return null;
        } on VideoError catch (e) {
          return e;
        }
      }

      String shell(String inner) => '<html><body>$headerMenu$inner</body></html>';
      const noStreams = r'<script>var flashvars_1 = {"video_unavailable":"false","video_unavailable_country":"false","mediaDefinitions":[],"video_duration":10};</script>';

      expect(error(shell('<div class="geoBlocked"><h1>This content is unavailable in your country</h1></div>')), VideoError.regionBlocked);
      expect(
        error(shell(r'<script>var flashvars_1 = {"video_unavailable":"false","video_unavailable_country":"true","mediaDefinitions":[]};</script>')),
        VideoError.regionBlocked,
      );

      expect(error(shell('<div class="removed"><div class="notice video-notice">This video has been removed</div></div>')), VideoError.removed);
      expect(error(shell('<section class="noVideo"><h1>Sample</h1></section>')), VideoError.removed);
      expect(error(shell('<div class="userMessageSection">This video has been disabled</div>$noStreams')), VideoError.removed);
      expect(
        error(shell(r'<script>var flashvars_1 = {"video_unavailable":"true","video_unavailable_country":"false","mediaDefinitions":[]};</script>')),
        VideoError.removed,
      );
      expect(error(shell('<h1><span>Error Page Not Found</span></h1><ul class="videos full-row-thumbs">${card(key: 'a1')}</ul>')), VideoError.removed);
      expect(error(shell('<div>Nothing about a player here</div>')), VideoError.removed, reason: 'a normal page of the website with no player');

      expect(error(shell('<div id="lockedPlayer"><a>Upgrade to Tube Premium</a></div>')), VideoError.membersOnly);
      expect(
        error(shell('<script>var VIDEO_SHOW = {"showmoreText":"View more","isPremium":1,"isUserLogged":false};</script>$noStreams')),
        VideoError.membersOnly,
      );
      expect(
        error(shell('<script>var WIDGET_RATINGS_LIKE_FAV = {"currentUp":1,"currentDown":0,"saleVideo":true};</script>$noStreams')),
        VideoError.membersOnly,
      );

      expect(error(shell(noStreams)), VideoError.unreadable);
      expect(error('<html><body>Bad gateway</body></html>'), VideoError.unreadable);
      expect(error(''), VideoError.unreadable);
      expect(error(videoPage), isNull);
    });
  });
}
