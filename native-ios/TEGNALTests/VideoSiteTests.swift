import XCTest
@testable import TEGNAL

/// The video website's pages and answers, cut down to the parts the parser reads.
/// The markup keeps the website's structure and attribute names; titles and names are stand-ins.
final class VideoSiteTests: XCTestCase {
    override func setUp() {
        super.setUp()
        TubeParser.base = URL(string: "https://www.tube.example")!
    }

    // MARK: Fixtures

    /// One video card of the browse layout.
    private func card(key: String, title: String = "Sample title", uploader: String = "<a rel=\"\" href=\"/model/sample-model\" title=\"Sample Model\" class=\"\">Sample Model</a> <span class=\"verified-icon main-sprite tooltipTrig\" data-title=\"Verified Model\"></span>",
                      preview: String = "https://kw.cdn.example/c1/videos/1/360P_360K_1_fb.mp4?hdnea=st=1~exp=2", extra: String = "", href: String? = nil) -> String {
        """
        <li class="pcVideoListItem js-pop videoblock videoBox  withKebabMenu" id="v100" data-video-id="100" data-video-vkey="\(key)" data-id="100">
          <div class="wrap flexibleHeight ">
            <div class="phimage">\(extra)
              <a href="\(href ?? "/view_video.php?viewkey=\(key)")" title="\(title)" class=" fade fadeUp videoPreviewBg linkVideoThumb js-linkVideoThumb img">
                <img src="data:image/gif;base64,R0lGODlhAQABAAAAACw="
                     alt="\(title)" data-pix="" loading="lazy"
                     data-mediumthumb="https://pix-fl.cdn.example/c1/videos/1/original/a.jpg/plain/rs:fit:320:180?hdnea=st=1~exp=2~hmac=ab"
                     data-mediabook="\(preview)"
                     class="js-pop js-videoThumb thumb js-videoPreview" width="320" height="180" title="\(title)" />
                <div class="marker-overlays js-noFade"><var class="duration">17:03</var></div>
              </a>
            </div>
            <div class="thumbnail-info-wrapper clearfix">
              <span class="title"><a href="/view_video.php?viewkey=\(key)" title="\(title)" class="gtm-event-thumb-click">\(title)</a></span>
              <div class="videoUploaderBlock clearfix"><div class="usernameWrap">\(uploader)</div></div>
              <div class="videoDetailsBlock"><div><span class="views"><var>4.4M</var> views</span></div><var class="added">2 days ago</var></div>
            </div>
          </div>
        </li>
        """
    }

    private let headerMenu = """
        <input id="searchInput" type="text" value="" placeholder="Search" name="search" data-token="MTc5NTkwTOKEN_abc-123." data-orientation="straight" autocomplete="off" />
        <search-list type="recent" label="Recent Searches" clear-btn-text="Clear all"></search-list>
        <search-list type="trending" label="Trending Searches" search-list='[{"id":0,"href":"\\/video\\/search?search=first+term","value":"first term"},{"id":1,"href":"\\/video\\/search?search=%EB%A0%88","value":"\\ub808\\uc988"},{"id":2,"href":"\\/video\\/search?search=a","value":"rock &amp; roll"}]'></search-list>
        <search-list type="pornstar" label="Trending Pornstars and Models" search-list='[{"id":0,"href":"\\/pornstar\\/sample-star","value":"Sample star"}]'></search-list>
        <ul id="headerMainMenu" class=""><li>Menu</li></ul>
        """

    private func browsePage() -> String {
        """
        <html><body>\(headerMenu)
        <ul class="dropdownHottestVideos videos" id="hottestMenuSection">\(card(key: "menu1"))</ul>
        <ul class="dropdownReccomendedVideos videos" id="recommMenuSection">\(card(key: "menu2"))</ul>
        <ul id="videoCategory" class="nf-videos videos search-video-thumbs">
          <li class="sniperModeEngaged"><div class="j2eep6pw"></div></li>
          \(card(key: "6aee3ff58a230", title: "Sample &amp; title &#39;one&#39;"))
          <li class="sniperModeEngaged"><div class="j2eep6pw"></div></li>
          \(card(key: "ph5dc5899df25a6", title: "Sample title two", uploader: "<a rel=\"\" href=\"/channels/sample-channel\" title=\"Sample Channel\" class=\"\">Sample Channel</a>", preview: "https://kw.cdn.example/c1/videos/2/180P_225K_2.webm?x=1"))
          \(card(key: "paid1", extra: "<span class=\"premiumIcon\"></span>"))
          \(card(key: "", href: "javascript:void(0)"))
          \(card(key: "6aee3ff58a230", title: "Sample title again"))
        </ul>
        <div id="inYourLanguageVideosSection"><ul class="videos premiumStyle"><li class="slideContainer"><ul class="display-grid col-4">\(card(key: "carousel1"))</ul></li></ul></div>
        <div class="pagination3 paginationGated"><ul class="firstPage">
          <li class="page_previous disabled"><a class="orangeButton" href=""></a></li>
          <li class="page_current"><span class="greyButton">1</span></li>
          <li class="page_next"> <a href="/video?o=mv&amp;page=2" class="orangeButton"><b>Next</b></a></li>
        </ul></div>
        <script>var VIDEOS_FILTER = {"newFiltersRedesign":true,"action":"browse","params":{"o":"mv"},"queryOnLoad":"o=mv","resultsText":"Results","resultsCount":9388,"isDesktopPage":true};</script>
        </body></html>
        """
    }

    /// One video card of the search layout, where the duration and the verified mark are written differently.
    private let searchCard = """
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
        </li>
        """

    private let videoPage = #"""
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
          <a class="add-btn-small" href="javascript:void(0)">Suggest</a></div></div>
        """#

    private let relatedJSON = #"""
        {"mostViewed":[["https:\/\/pix-fl.cdn.example\/c1\/videos\/5\/original_5.mp4\/plain\/rs:fit:160:120\/vts:608?hdnea=st=1","Sample most viewed","10:16",90,"https:\/\/www.tube.example\/view_video.php?viewkey=6aea0185cb51c",305699,"https:\/\/kw.cdn.example\/c1\/videos\/5\/360P_360K_5_fb.mp4?hdnea=st=1","Sample Model","https:\/\/www.tube.example\/model\/sample-model","https:\/\/ei.cdn.example\/www-static\/images\/verified-badge.svg",{"isWatched":false,"hasCheckmark":true,"isChannel":false,"highResThumb":"https:\/\/pix-fl.cdn.example\/c1\/videos\/5\/original_5.mp4\/plain\/rs:fit:323:182\/vts:608?hdnea=st=2"}]],
         "topRated":[],
         "related":[["https:\/\/pix-fl.cdn.example\/c1\/videos\/6\/a.jpg","Sample &amp; related","1:02:03",77,"https:\/\/www.tube.example\/view_video.php?viewkey=ph5dc5899df25a6",1200,"https:\/\/kw.cdn.example\/c1\/videos\/6\/preview.webm","Sample Channel","https:\/\/www.tube.example\/channels\/sample-channel","",{"hasCheckmark":false,"isChannel":true}],
                    ["https:\/\/pix-fl.cdn.example\/c1\/videos\/5\/b.jpg","Sample duplicate","10:16",90,"https:\/\/www.tube.example\/view_video.php?viewkey=6aea0185cb51c",305699,"","Sample Model","https:\/\/www.tube.example\/model\/sample-model","",{}]],
         "more":[["https:\/\/pix-fl.cdn.example\/c1\/videos\/7\/c.jpg","Sample more","0:45",50,"https:\/\/www.tube.example\/view_video.php?viewkey=more1",7,"","","","",{}]]}
        """#

    // MARK: Lists

    func testCardsComeOnlyFromThePagesOwnList() throws {
        let page = try TubeParser.page(browsePage(), scope: .browse)
        XCTAssertEqual(page.items.map(\.key), ["6aee3ff58a230", "ph5dc5899df25a6"])
        XCTAssertTrue(page.hasMore)
        XCTAssertEqual(page.total, 9388)

        let first = try XCTUnwrap(page.items.first)
        XCTAssertEqual(first.title, "Sample & title 'one'")
        XCTAssertEqual(first.id, "tube:6aee3ff58a230")
        XCTAssertEqual(first.thumbnailURL?.absoluteString, "https://pix-fl.cdn.example/c1/videos/1/original/a.jpg/plain/rs:fit:320:180?hdnea=st=1~exp=2~hmac=ab")
        XCTAssertEqual(first.previewURL?.absoluteString, "https://kw.cdn.example/c1/videos/1/360P_360K_1_fb.mp4?hdnea=st=1~exp=2")
        XCTAssertEqual(first.duration, 17 * 60 + 3)
        XCTAssertEqual(first.views, 4_400_000)
        XCTAssertEqual(first.added, "2 days ago")
        XCTAssertNil(first.rating)
        XCTAssertEqual(first.uploader?.kind, .model)
        XCTAssertEqual(first.uploader?.slug, "sample-model")
        XCTAssertEqual(first.uploader?.name, "Sample Model")
        XCTAssertEqual(first.uploader?.verified, true)

        let second = page.items[1]
        XCTAssertNil(second.previewURL, "a webm preview cannot be played")
        XCTAssertEqual(second.uploader?.kind, .channel)
        XCTAssertEqual(second.uploader?.slug, "sample-channel")
        XCTAssertEqual(second.uploader?.verified, false)
    }

    func testSearchLayoutAndPaging() throws {
        let html = """
            <html><body>\(headerMenu)
            <ul id="videoSearchResult" class="full-row-thumbs display-grid col-4 videos search-video-thumbs">\(searchCard)</ul>
            <ul class="videos search-video-thumbs clearfix" id="bottomVideos">\(card(key: "bottom1"))</ul>
            <div class="pagination3"><ul><li class="page_current"><span class="greyButton">5</span></li>
            <li class="page_next disabled"><a class="orangeButton" href=""></a></li></ul></div>
            <script>var VIDEOS_FILTER = {"action":"search","params":{"search":"sample"},"resultsCount":31};</script>
            </body></html>
            """
        let page = try TubeParser.page(html, scope: .search("sample"))
        XCTAssertEqual(page.items.map(\.key), ["6b0704d674c18"])
        XCTAssertFalse(page.hasMore)
        XCTAssertEqual(page.total, 31)
        let item = page.items[0]
        XCTAssertEqual(item.title, "Sample search title")
        XCTAssertEqual(item.duration, 3723)
        XCTAssertEqual(item.views, 197_000)
        XCTAssertEqual(item.thumbnailURL?.host, "pix-fl.cdn.example")
        XCTAssertEqual(item.previewURL?.pathExtension, "mp4")
        XCTAssertEqual(item.uploader?.kind, .pornstar)
        XCTAssertEqual(item.uploader?.verified, true)
    }

    func testSearchWithNoResultsIsEmptyAndForeignPagesAreUnreadable() throws {
        // The suggestions a page shows in place of results must not pass for results.
        let empty = "<html><body>\(headerMenu)<div class=\"noResultsWrapper\"></div><ul id=\"suggested\" class=\"videos\">\(card(key: "other1"))</ul></body></html>"
        let page = try TubeParser.page(empty, scope: .search("zzzz"))
        XCTAssertTrue(page.items.isEmpty)
        XCTAssertFalse(page.hasMore)
        XCTAssertThrowsError(try TubeParser.page("<html><body>Hello</body></html>", scope: .browse)) {
            XCTAssertEqual($0 as? VideoError, .unreadable)
        }
    }

    func testHomeAndPersonPages() throws {
        let home = """
            <html><body>\(headerMenu)
            <ul class="dropdownHottestVideos videos" id="hottestMenuSection">\(card(key: "menu1"))</ul>
            <ul class="full-row-thumbs display-grid col-4 videos" id="singleFeedSection">\(card(key: "home1"))<li class="emptyBlockSpace"></li>\(card(key: "home2"))</ul>
            <div class="pagination3"><ul><li class="page_next"><a href="/video" class="orangeButton"><b>Next</b></a></li></ul></div>
            </body></html>
            """
        let front = try TubeParser.page(home, scope: .home)
        XCTAssertEqual(front.items.map(\.key), ["home1", "home2"])
        XCTAssertFalse(front.hasMore, "a front page with no link to the featured list's second page ends there")
        let continuing = home.replacingOccurrences(of: "href=\"/video\"", with: "href=\"/video?page=2\"")
        XCTAssertTrue(try TubeParser.page(continuing, scope: .home).hasMore, "the front page goes on as the featured list, as its own link does")

        let channel = VideoPerson(kind: .channel, slug: "sample-channel", name: "Sample Channel")
        let profile = """
            <html><body>\(headerMenu)
            <ul class="full-row-thumbs videos row-5-thumbs" id="uploadedVideosSection">\(card(key: "own1"))</ul>
            <div class="showingInfo">Showing 1-<span class="videoSpan">5</span> of <span class="totalSpan">256</span> videos </div>
            <div class="sectionTitle"><h2>Videos</h2><div class="showingInfo" >Showing 1-40 of 1,775 </div></div>
            <ul class="full-row-thumbs videos row-5-thumbs"  id="mostRecentVideosSection">\(card(key: "p1", uploader: ""))\(card(key: "p2"))</ul>
            <div class="pagination3"><ul><li class="page_next"><a href="/channels/sample-channel/videos?page=2" class="orangeButton"></a></li></ul></div>
            </body></html>
            """
        let page = try TubeParser.page(profile, scope: .person(channel))
        XCTAssertEqual(page.items.map(\.key), ["p1", "p2"])
        XCTAssertTrue(page.hasMore)
        XCTAssertEqual(page.total, 1775)
        XCTAssertEqual(page.items[0].uploader, channel, "a card with no name under it belongs to the page's person")
        XCTAssertEqual(page.items[1].uploader?.slug, "sample-model")
    }

    // MARK: Addresses

    func testFeedAddresses() {
        func address(_ request: VideoFeedRequest, _ page: Int = 1) -> String { TubeParser.feedURL(request, page: page).absoluteString }
        let site = "https://www.tube.example"
        // The main feed: the front page, then the featured list from its page 2, as the website's own link goes.
        var request = VideoFeedRequest()
        XCTAssertEqual(address(request), TubeParser.base.absoluteString)
        XCTAssertEqual(address(request, 3), site + "/video?page=3")
        request.scope = .home
        XCTAssertEqual(address(request), TubeParser.base.absoluteString)
        XCTAssertEqual(address(request, 2), site + "/video?page=2")
        XCTAssertEqual(address(VideoFeedRequest(scope: .browse, hdOnly: true)), site + "/video?hd=1", "a filtered list is the browse list, not the front page")

        request.scope = .browse
        let browse: [(VideoSort, String)] = [(.hot, "o=ht"), (.newest, "o=cm"), (.longest, "o=lg"), (.mostViewed, "o=mv&t=a"), (.topRated, "o=tr&t=a")]
        for (sort, query) in browse {
            request.sort = sort
            XCTAssertEqual(address(request), site + "/video?" + query)
        }
        request.sort = .mostViewed
        let periods: [(VideoPeriod, String)] = [(.day, "t"), (.week, "w"), (.month, "m"), (.year, "y"), (.all, "a")]
        for (period, code) in periods {
            request.period = period
            XCTAssertEqual(address(request), site + "/video?o=mv&t=" + code)
        }

        request = VideoFeedRequest(scope: .browse, sort: .mostViewed, period: .week, length: .medium, production: .homemade, hdOnly: true)
        XCTAssertEqual(address(request, 2), site + "/video?p=homemade&o=mv&t=w&min_duration=10&max_duration=30&hd=1&page=2")
        request = VideoFeedRequest(scope: .browse, length: .short, production: .professional)
        XCTAssertEqual(address(request), site + "/video?p=professional&max_duration=10")
        request.length = .long
        request.production = .any
        XCTAssertEqual(address(request), site + "/video?min_duration=30")

        request = VideoFeedRequest(scope: .category(VideoCategory(id: "3", name: "Amateur")))
        XCTAssertEqual(address(request, 2), site + "/video?c=3&page=2")
        request.sort = .newest
        XCTAssertEqual(address(request), site + "/video?c=3&o=cm")
        request = VideoFeedRequest(scope: .category(VideoCategory(id: "teen", name: "18-25")), sort: .topRated, period: .month)
        XCTAssertEqual(address(request, 2), site + "/categories/teen?o=tr&t=m&page=2")

        request = VideoFeedRequest(scope: .search("massage oil"))
        XCTAssertEqual(address(request), site + "/video/search?search=massage+oil")
        request.sort = .newest
        XCTAssertEqual(address(request, 2), site + "/video/search?search=massage+oil&o=mr&page=2")
        request.sort = .hot
        XCTAssertEqual(address(request), site + "/video/search?search=massage+oil", "search has no hot order")
        request = VideoFeedRequest(scope: .search(" a+b & c "))
        XCTAssertEqual(address(request), site + "/video/search?search=a%2Bb+%26+c")

        let kinds: [(VideoPerson.Kind, String)] = [(.model, "model"), (.pornstar, "pornstar"), (.user, "users")]
        for (kind, segment) in kinds {
            request = VideoFeedRequest(scope: .person(VideoPerson(kind: kind, slug: "sample-name", name: "")), sort: .newest, hdOnly: true)
            XCTAssertEqual(address(request), site + "/\(segment)/sample-name/videos")
            request.sort = .mostViewed
            XCTAssertEqual(address(request, 2), site + "/\(segment)/sample-name/videos?o=mv&page=2")
            request.sort = .longest
            XCTAssertEqual(address(request), site + "/\(segment)/sample-name/videos?o=lg")
        }
        request = VideoFeedRequest(scope: .person(VideoPerson(kind: .channel, slug: "sample-channel", name: "")), sort: .mostViewed)
        XCTAssertEqual(address(request), site + "/channels/sample-channel/videos?o=vi")
        request.sort = .topRated
        XCTAssertEqual(address(request, 4), site + "/channels/sample-channel/videos?o=ra&page=4")
        request.sort = .newest
        XCTAssertEqual(address(request), site + "/channels/sample-channel/videos")
    }

    func testOtherAddresses() {
        XCTAssertEqual(TubeParser.videoURL(key: "ph5dc5899df25a6").absoluteString, "https://www.tube.example/view_video.php?viewkey=ph5dc5899df25a6")
        XCTAssertEqual(TubeParser.categoriesURL.absoluteString, "https://www.tube.example/categories")
        XCTAssertEqual(TubeParser.suggestionsURL("big te", token: "MTc5.abc-_").absoluteString,
                       "https://www.tube.example/api/v1/video/search_autocomplete?pornstars=true&token=MTc5.abc-_&orientation=straight&q=big+te&alt=0")
    }

    // MARK: One video

    func testPlayerSettings() throws {
        let detail = try TubeParser.detail(videoPage, key: "6aea0185cb51c")
        XCTAssertEqual(detail.streams.map(\.height), [1080, 480], "largest first; the entry with no address is dropped")
        XCTAssertEqual(detail.streams.map(\.kind), [.hls, .hls])
        XCTAssertEqual(detail.streams.first?.width, 1920)
        XCTAssertEqual(detail.streams.first?.url.absoluteString, "https://hv-h.cdn.example/hls/videos/1/1080P_4000K_1.mp4/master.m3u8?h=b&e=1&f=1")
        XCTAssertEqual(detail.filesURL?.absoluteString, "https://www.tube.example/video/get_media?s=eyJrIjoiNjQy&v=6aea0185cb51c&e=0&t=p")
        XCTAssertEqual(detail.relatedURL?.absoluteString, "https://www.tube.example/api/v1/video/player_related_datas?id=493911375")
        XCTAssertFalse(detail.isVertical)

        let board = try XCTUnwrap(detail.storyboard)
        XCTAssertEqual(board.sheets.count, 7)
        XCTAssertEqual(board.sheets.first?.absoluteString.hasSuffix("(m=eGCaiCObaaaa)(mh=8ls_mwpj)S0.jpg"), true)
        XCTAssertEqual(board.sheets.last?.absoluteString.hasSuffix("(m=eGCaiCObaaaa)(mh=8ls_mwpj)S6.jpg"), true)
        XCTAssertEqual(board.interval, 4)
        XCTAssertEqual(board.tileWidth, 160)
        XCTAssertEqual(board.tileHeight, 90)
        XCTAssertEqual(board.columns, 5)
        XCTAssertEqual(board.rows, 5)

        // The first value is far above the rest, so the second is the measure and the first is cut down to it.
        XCTAssertEqual(detail.heat.count, 6)
        XCTAssertEqual(detail.heat[0], 1, accuracy: 0.0001)
        XCTAssertEqual(detail.heat[1], 1, accuracy: 0.0001)
        XCTAssertEqual(detail.heat[2], 1151.0 / 1309.0, accuracy: 0.0001)
        XCTAssertEqual(detail.heat[3], 1082.0 / 1309.0, accuracy: 0.0001)
        XCTAssertEqual(detail.heat[5], 0, accuracy: 0.0001)
        XCTAssertEqual(detail.heatInterval, 5)

        XCTAssertEqual(detail.chapters, [VideoChapter(title: "First {part}", start: 0), VideoChapter(title: "Second part", start: 300), VideoChapter(title: "Last", start: 590)])
    }

    func testVideoWithoutSheetsOrHeat() throws {
        let page = videoPage
            .replacingOccurrences(of: #""urlPattern":"https:\/\/ei.cdn.example\/videos\/1\/timeline\/160x90\/(m=eGCaiCObaaaa)(mh=8ls_mwpj)S{6}.jpg""#, with: #""urlPattern":false"#)
            .replacingOccurrences(of: #""hotspots":[5036,1309,1151,"1082",654,0]"#, with: #""hotspots":[]"#)
            .replacingOccurrences(of: #""actionTags":"Second part:300,First {part}:0,Last:590""#, with: #""actionTags":"""#)
        let detail = try TubeParser.detail(page, key: "6aea0185cb51c")
        XCTAssertNil(detail.storyboard)
        XCTAssertTrue(detail.heat.isEmpty)
        XCTAssertTrue(detail.chapters.isEmpty)
        XCTAssertEqual(detail.streams.count, 2)
    }

    func testVideoFacts() throws {
        let page = videoPage + "<ul class=\"videos\" id=\"relatedVideosListing\">\(card(key: "rel1"))\(card(key: "6aea0185cb51c"))</ul>"
            + "<ul class=\"videos\" id=\"recommendedVideosListing\">\(card(key: "rel2"))\(card(key: "rel1"))</ul></body></html>"
        let detail = try TubeParser.detail(page, key: "6aea0185cb51c")
        XCTAssertEqual(detail.item.key, "6aea0185cb51c")
        XCTAssertEqual(detail.item.title, "Sample & title")
        XCTAssertEqual(detail.item.duration, 616)
        XCTAssertTrue(detail.item.isHD)
        XCTAssertEqual(detail.item.views, 354_000)
        XCTAssertEqual(detail.item.added, "1 week ago")
        XCTAssertEqual(detail.item.thumbnailURL?.absoluteString, "https://pix-egi.cdn.example/c1/videos/1/original_1.mp4/plain/rs:fit:640:360/vts:427?hash=WF%3D")
        XCTAssertEqual(detail.likes, 838)
        XCTAssertEqual(detail.dislikes, 89)
        XCTAssertEqual(detail.item.rating, 90)
        XCTAssertEqual(detail.uploaded, Date(timeIntervalSince1970: 1_793_720_841))

        let uploader = try XCTUnwrap(detail.item.uploader)
        XCTAssertEqual(uploader.kind, .model)
        XCTAssertEqual(uploader.slug, "sample-model")
        XCTAssertEqual(uploader.name, "Sample Model")
        XCTAssertTrue(uploader.verified)
        XCTAssertEqual(uploader.videoCount, "437")
        XCTAssertEqual(uploader.subscribers, "482K")
        XCTAssertEqual(uploader.avatarURL?.absoluteString, "https://ei.cdn.example/pics/users/1/avatar1/(m=ewILGCjadOf)(mh=n4)200x200.jpg")

        XCTAssertEqual(detail.performers.map(\.id), ["pornstar/sample-star"])
        XCTAssertEqual(detail.performers.first?.name, "Sample Star")
        XCTAssertEqual(detail.performers.first?.avatarURL?.absoluteString, "https://ei.cdn.example/pics/users/2/avatar2/(m=eidYGCjadOf)(mh=FS)200x200.jpg")
        XCTAssertEqual(detail.categories.map(\.id), ["teen", "3", "138"], "searches and special pages in the row are not categories")
        XCTAssertEqual(detail.categories.map(\.name), ["18-25", "Amateur", "Verified Amateurs"])
        XCTAssertEqual(detail.tags, ["first tag", "second"])
        XCTAssertEqual(detail.related.map(\.key), ["rel1", "rel2"], "no repeats, and never the video itself")
    }

    func testRelatedAnswer() throws {
        let items = try TubeParser.related(Data(relatedJSON.utf8))
        XCTAssertEqual(items.map(\.key), ["ph5dc5899df25a6", "6aea0185cb51c", "more1"])
        let first = items[0]
        XCTAssertEqual(first.title, "Sample & related")
        XCTAssertEqual(first.duration, 3723)
        XCTAssertEqual(first.rating, 77)
        XCTAssertEqual(first.views, 1200)
        XCTAssertNil(first.previewURL)
        XCTAssertEqual(first.thumbnailURL?.absoluteString, "https://pix-fl.cdn.example/c1/videos/6/a.jpg")
        XCTAssertEqual(first.uploader?.kind, .channel)
        XCTAssertEqual(first.uploader?.slug, "sample-channel")
        XCTAssertEqual(first.uploader?.verified, false)
        XCTAssertNil(items[2].uploader)
        XCTAssertEqual(items[2].duration, 45)

        // The same video listed under "most viewed" with a sharper picture, on its own.
        let single = try TubeParser.related(Data(relatedJSON.replacingOccurrences(of: "\"related\":", with: "\"skipped\":0,\"other\":").utf8))
        let viewed = try XCTUnwrap(single.first { $0.key == "6aea0185cb51c" })
        XCTAssertEqual(viewed.thumbnailURL?.absoluteString, "https://pix-fl.cdn.example/c1/videos/5/original_5.mp4/plain/rs:fit:323:182/vts:608?hdnea=st=2")
        XCTAssertEqual(viewed.previewURL?.absoluteString, "https://kw.cdn.example/c1/videos/5/360P_360K_5_fb.mp4?hdnea=st=1")
        XCTAssertEqual(viewed.views, 305_699)
        XCTAssertEqual(viewed.uploader?.verified, true)

        XCTAssertThrowsError(try TubeParser.related(Data("<html>".utf8))) { XCTAssertEqual($0 as? VideoError, .unreadable) }
    }

    func testFilesAnswer() throws {
        let json = #"[{"videoUrl":"https:\/\/ev.cdn.example\/videos\/1\/480P_2000K_1.mp4?x=1","height":"480","width":"854","quality":"480","format":"mp4"},{"videoUrl":"https:\/\/ev.cdn.example\/videos\/1\/1080P_4000K_1.mp4?x=1","height":1080,"width":1920,"quality":"1080","format":"mp4"},{"videoUrl":"https:\/\/ev.cdn.example\/videos\/1\/720P_4000K_1.mp4","quality":"720","format":"mp4"},{"videoUrl":"","quality":"240","format":"mp4"}]"#
        let files = try TubeParser.files(Data(json.utf8))
        XCTAssertEqual(files.map(\.height), [1080, 720, 480])
        XCTAssertEqual(files.map(\.kind), [.mp4, .mp4, .mp4])
        XCTAssertEqual(files.first?.width, 1920)
        XCTAssertEqual(files.first?.url.absoluteString, "https://ev.cdn.example/videos/1/1080P_4000K_1.mp4?x=1")
        XCTAssertEqual(try TubeParser.files(Data("[]".utf8)), [])
        XCTAssertThrowsError(try TubeParser.files(Data(#"{"error":"x"}"#.utf8))) { XCTAssertEqual($0 as? VideoError, .unreadable) }
        XCTAssertThrowsError(try TubeParser.files(Data(#"[{"field":"s","message":"Invalid"}]"#.utf8))) { XCTAssertEqual($0 as? VideoError, .unreadable) }
    }

    // MARK: Categories, search help, profiles

    func testCategories() throws {
        let html = """
            <html><body><ul id="categoriesListSection">
            <li class="catPic" data-category="103"> <div class="category-wrapper"> <div class="relativeWrapper phimage">
              <a href="/video?c=103" alt="Sample One" > <img class="" src="https://ei.cdn.example/static/images/categories/(m=qJ)(mh=KZ)roku_103.jpg?cache=1" loading="lazy" alt="Sample One Category" height="226" width="400" data-thumbs="16" /> <div class="thumbOverlay hideOnPreview " ></div> </a>
              <span class="categoryTitleWrapper"> <a href="/video?c=103" class=""> <strong>Sample One</strong> <span class="videoCount"> <var>5,129</var> Videos </span> </a> </span> </div> </div> </li>
            <li class="catPic" data-category="37"> <div class="category-wrapper"> <div class="relativeWrapper phimage">
              <a href="/categories/teen" alt="18-25" > <img class="" src="data:image/gif;base64,R0lGODlhAQABAAAAACw=" data-thumb_url="https://ei.cdn.example/static/images/categories/(m=q1)(mh=BB)roku_37.jpg?cache=2" loading="lazy" alt="18-25 Category" /> </a>
              <span class="categoryTitleWrapper"> <a href="/categories/teen" class=""> <strong>18-25</strong> <span class="videoCount"> <var>39,091</var> Videos </span> </a> </span> </div> </div> </li>
            <li class="catPic" data-category="103"> <div class="category-wrapper"> <span class="categoryTitleWrapper"> <a href="/video?c=103" class=""> <strong>Sample One</strong> </a> </span> </div> </li>
            </ul></body></html>
            """
        let categories = try TubeParser.categories(html)
        XCTAssertEqual(categories.map(\.id), ["103", "teen"])
        XCTAssertEqual(categories.map(\.name), ["Sample One", "18-25"])
        XCTAssertEqual(categories.map(\.count), [5129, 39091])
        XCTAssertEqual(categories[0].imageURL?.absoluteString, "https://ei.cdn.example/static/images/categories/(m=qJ)(mh=KZ)roku_103.jpg?cache=1")
        XCTAssertEqual(categories[1].imageURL?.absoluteString, "https://ei.cdn.example/static/images/categories/(m=q1)(mh=BB)roku_37.jpg?cache=2")
        XCTAssertThrowsError(try TubeParser.categories("<html><body></body></html>")) { XCTAssertEqual($0 as? VideoError, .unreadable) }
    }

    func testSuggestions() throws {
        let json = #"{"categorySuggestion":[],"experimentId":"x","queries":["Sample","Sample Two","Sample"],"albums":["Sample"],"models":[{"slug":"sample-model","name":"Sample Model","rank":0,"id":2243289171}],"pornstars":[{"slug":"sample-star","name":"Sample Star","rank":2339,"id":4940}],"channels":[{"slug":"SampleChannel","name":"Sample Channel","rank":18,"id":6211}],"isDdBannedWord":"false","popularSearches":["first term"]}"#
        let found = try TubeParser.suggestions(Data(json.utf8))
        XCTAssertEqual(found.queries, ["Sample", "Sample Two"])
        XCTAssertEqual(found.people.map(\.id), ["pornstar/sample-star", "model/sample-model", "channel/SampleChannel"])
        XCTAssertEqual(found.people.map(\.name), ["Sample Star", "Sample Model", "Sample Channel"])

        let refused = #"[{"field":"token","message":"Invalid token"}]"#
        XCTAssertThrowsError(try TubeParser.suggestions(Data(refused.utf8))) { XCTAssertEqual($0 as? VideoError, .blocked) }
        XCTAssertThrowsError(try TubeParser.suggestions(Data("<html>".utf8))) { XCTAssertEqual($0 as? VideoError, .unreadable) }
        let nothing = try TubeParser.suggestions(Data(#"{"queries":[]}"#.utf8))
        XCTAssertTrue(nothing.queries.isEmpty)
        XCTAssertTrue(nothing.people.isEmpty)
    }

    func testSearchTokenAndTrending() {
        XCTAssertEqual(TubeParser.searchToken(browsePage()), "MTc5NTkwTOKEN_abc-123.")
        XCTAssertNil(TubeParser.searchToken("<html><input id=\"other\" data-token=\"x\"></html>"))
        XCTAssertEqual(TubeParser.trending(browsePage()), ["first term", "레즈", "rock & roll"])
        XCTAssertEqual(TubeParser.trending("<html></html>"), [])
    }

    func testProfileHeaders() {
        let model = """
            <html><body><div class="withCover"> <section class="topProfileHeader"> <div id="avatarPicture"> <div class="previewAvatarPicture">
            <img id="getAvatar" src="https://ei.cdn.example/pics/users/1/avatar1/(m=ewILGCjadOf)(mh=n4)200x200.jpg" class="jcrop-preview" alt="Sample Model"/> </div> </div>
            <div class="coverImage"> <div class="nameSubscribe"> <div class="name"> <h1 itemprop="name"> Sample Model </h1>
            <div class="badge-username"> <span class="verifiedPornstar tooltipTrig" data-title="Verified Model"><i class="verifiedIcon"></i></span> </div> </div> </div> </div>
            <div class="infoBoxes"> <div class="tooltipTrig infoBox videoViews" data-title="Video views: 15,363,122"> <span class="big"> 15.4M </span> <div class="title"> Video views </div> </div>
            <div class="tooltipTrig infoBox" data-title="Subscribers: 140,837"> <span class="big"> 140K </span> <div class="title"> Subscribers </div> </div> </div> </section>
            <nav id="mainMenuProfile" class="iconsTabs"></nav>
            <div class="showingInfo" >Showing 1-40 of 775 </div>
            <ul class="full-row-thumbs videos row-5-thumbs"  id="mostRecentVideosSection">\(card(key: "p1"))</ul>
            </div></body></html>
            """
        let filled = TubeParser.profile(model, person: VideoPerson(kind: .model, slug: "sample-model", name: ""))
        XCTAssertEqual(filled.name, "Sample Model")
        XCTAssertEqual(filled.avatarURL?.absoluteString, "https://ei.cdn.example/pics/users/1/avatar1/(m=ewILGCjadOf)(mh=n4)200x200.jpg")
        XCTAssertTrue(filled.verified)
        XCTAssertEqual(filled.subscribers, "140K")
        XCTAssertEqual(filled.videoCount, "775")

        let channel = """
            <html><body><section id="channelsProfile"> <div class="header clearfix"> <div class="cover clearfix"> <section id="topProfileHeader">
            <div class="avatar" id="avatarPicture"> <img id="getAvatar" src="https://ei.cdn.example/(m=bLazqgK)(mh=Ie)bf7b2336.jpg" class="jcrop-preview" alt="Sample Channel avatar"/> </div> </section> </div>
            <div class="bottomExtendedWrapper clearfix"> <div class="title floatLeft"> <h1> Sample Channel <span class="bg-channel-badge producer-icon" data-title="Content Partner"></span> </h1> </div>
            <div id="stats" class="floatRight"> <div class="info floatRight">10,765,626,157 <br/><span>VIDEO VIEWS</span></div> <div class="info floatRight">8,529,192 <br/><span>SUBSCRIBERS</span></div> <div class="info floatRight">4,926 <br/><span>VIDEOS</span></div> <div class="info floatRight">1 <br/><span>RANK</span></div> </div> </div> </div>
            <div id="channelsBody" class="clearfix"><ul class="videos row-5-thumbs" id="showAllChanelVideos">\(card(key: "c1"))</ul></div></section></body></html>
            """
        let studio = TubeParser.profile(channel, person: VideoPerson(kind: .channel, slug: "sample-channel", name: "Kept Name"))
        XCTAssertEqual(studio.name, "Kept Name")
        XCTAssertEqual(studio.avatarURL?.absoluteString, "https://ei.cdn.example/(m=bLazqgK)(mh=Ie)bf7b2336.jpg")
        XCTAssertFalse(studio.verified, "the marks on the video cards below are other people's")
        XCTAssertEqual(studio.subscribers, "8,529,192")
        XCTAssertEqual(studio.videoCount, "4,926")
    }

    // MARK: The are-you-a-browser page

    private let challengePage = """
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
        */else 	p-=	547782*	4;
        if ((s >> 0) & 1) p+= 11*7; else p-=5*9;/* p+=5; */
        	p-=305123;
        if ((s >> 2) & 1)	p+=31*	9;else p-= 17*3;
        p+=1000;
        n=leastFactor(p);
        { document.cookie="KEY="+n+"*"+p/n+":"+s+":3025753160:1";
        document.location.reload(true); } }
        //--></script></body></html>
        """

    func testChallengeAnswer() throws {
        // The same sum, worked out here step by step from the numbers in the page above.
        let s: Int64 = 1_830_172
        var p: Int64 = 2_573_243
        p = (s >> 3) & 1 == 1 ? p + 1_917_627 * 4 : p - 547_782 * 4
        p = (s >> 0) & 1 == 1 ? p + 11 * 7 : p - 5 * 9
        p -= 305_123
        p = (s >> 2) & 1 == 1 ? p + 31 * 9 : p - 17 * 3
        p += 1000
        var factor: Int64 = 2
        while p % factor != 0 { factor += 1 }

        XCTAssertTrue(TubeParser.isChallenge(challengePage))
        let cookie = try XCTUnwrap(TubeParser.challengeCookie(challengePage))
        XCTAssertEqual(cookie.name, "KEY")
        XCTAssertEqual(cookie.value, "\(factor)*\(p / factor):\(s):3025753160:1")

        let older = try XCTUnwrap(TubeParser.challengeCookie(challengePage.replacingOccurrences(of: "\"KEY=\"", with: "\"RNKEY=\"")))
        XCTAssertEqual(older.name, "RNKEY")
        XCTAssertEqual(older.value, cookie.value)

        XCTAssertFalse(TubeParser.isChallenge(browsePage()))
        XCTAssertNil(TubeParser.challengeCookie(browsePage()))
    }

    func testChallengePageIsBlockedEverywhere() {
        XCTAssertThrowsError(try TubeParser.page(challengePage, scope: .browse)) { XCTAssertEqual($0 as? VideoError, .blocked) }
        XCTAssertThrowsError(try TubeParser.detail(challengePage, key: "x")) { XCTAssertEqual($0 as? VideoError, .blocked) }
        XCTAssertThrowsError(try TubeParser.categories(challengePage)) { XCTAssertEqual($0 as? VideoError, .blocked) }
    }

    // MARK: Videos that cannot be played

    func testVideoErrors() {
        func error(_ html: String) -> VideoError? {
            do { _ = try TubeParser.detail(html, key: "x"); return nil } catch { return error as? VideoError }
        }
        let shell = { (inner: String) in "<html><body>\(self.headerMenu)\(inner)</body></html>" }
        let noStreams = #"<script>var flashvars_1 = {"video_unavailable":"false","video_unavailable_country":"false","mediaDefinitions":[],"video_duration":10};</script>"#

        XCTAssertEqual(error(shell("<div class=\"geoBlocked\"><h1>This content is unavailable in your country</h1></div>")), .regionBlocked)
        XCTAssertEqual(error(shell(#"<script>var flashvars_1 = {"video_unavailable":"false","video_unavailable_country":"true","mediaDefinitions":[]};</script>"#)), .regionBlocked)

        XCTAssertEqual(error(shell("<div class=\"removed\"><div class=\"notice video-notice\">This video has been removed</div></div>")), .removed)
        XCTAssertEqual(error(shell("<section class=\"noVideo\"><h1>Sample</h1></section>")), .removed)
        XCTAssertEqual(error(shell("<div class=\"userMessageSection\">This video has been disabled</div>" + noStreams)), .removed)
        XCTAssertEqual(error(shell(#"<script>var flashvars_1 = {"video_unavailable":"true","video_unavailable_country":"false","mediaDefinitions":[]};</script>"#)), .removed)
        XCTAssertEqual(error(shell("<h1><span>Error Page Not Found</span></h1><ul class=\"videos full-row-thumbs\">\(card(key: "a1"))</ul>")), .removed)
        XCTAssertEqual(error(shell("<div>Nothing about a player here</div>")), .removed, "a normal page of the website with no player")

        XCTAssertEqual(error(shell("<div id=\"lockedPlayer\"><a>Upgrade to Tube Premium</a></div>")), .membersOnly)
        XCTAssertEqual(error(shell("<script>var VIDEO_SHOW = {\"showmoreText\":\"View more\",\"isPremium\":1,\"isUserLogged\":false};</script>" + noStreams)), .membersOnly)
        XCTAssertEqual(error(shell("<script>var WIDGET_RATINGS_LIKE_FAV = {\"currentUp\":1,\"currentDown\":0,\"saleVideo\":true};</script>" + noStreams)), .membersOnly)

        XCTAssertEqual(error(shell(noStreams)), .unreadable)
        XCTAssertEqual(error("<html><body>Bad gateway</body></html>"), .unreadable)
        XCTAssertEqual(error(""), .unreadable)
        XCTAssertNil(error(videoPage))
    }
}
