import XCTest
import GRDB
@testable import TEGNAL

/// The scripted and hydrated video engines, the polite transport and list-aware favorites import.
/// Pages here are made up in the shape the websites write; `testSamplePages` also reads the saved
/// pages kept beside the design notes when they are on this machine.
@MainActor
final class VideoEngineTests: XCTestCase {
    private let scriptedBase = URL(string: "https://www.scripted.example")!
    private let hydratedBase = URL(string: "https://state.example")!

    // MARK: Hydrated cipher

    func testCipherDecodesEveryGenerator() {
        let plain = "https://media.example/abc,123/001/509/445/_TPL_.h264.mp4.m3u8"
        let vectors = [
            "01370d9ea642f5982b8d7fcf907f2c700a07a3ed3f9b7c4c07abfa51ad81f555410532e867fb8eb94ba74ab4eb8746ebd756e17749f203eabf4098a0dbac9437e6ee",
            "0250a4a326ace0334c38a841528f3375f652512b2912ca0f85e038961b6e5aef6c32d7bee671062ea0682b285fbfd450a0425820a03566c1300462e475f5b54f0d31",
            "032b902f09fc21756ce91c2653eec34775937c593a43de3f5c3653dca39be472520ba16832c4ee60731d000f9cf6cd76fa938b29233699f89dc0389a795a84533a10",
            "04f54ee701a1c67913ee8502043439652fa3d49dc86eb7ce85116ec28704f921f769f1e3c4e5096bcaa1bf01ee04ec7e2b19721281d8c1ec9682990c1ed060cc85bb",
            "05d8509989838391dc33c00324a229c392d17bf24b981102a47365408f333447a7b352bb74ee60f353aed163fb3f8604d4794a465bec097260e13e3c16d018e456b5",
            "065a6703ef2814fb027491966173662a6a603aa47fa15c293f3888d96570fc409a94414257eb34e2fede344a63042104210d7125a766b0389b4aa0451f2f63cca846",
            "078f0be2915539589e92a86205300a31f3b5d2cdeaf337d50f3842896fdfce233f9af4e55bed1d78b7742c27dea21bd7adf47ff562a270e6d21c4f005406306c6272",
        ]
        for (index, hex) in vectors.enumerated() {
            XCTAssertEqual(HydratedCipher.decode(hex), plain, "generator \(index + 1)")
            XCTAssertEqual(HydratedCipher.address(hex), plain)
        }
        XCTAssertNil(HydratedCipher.decode("068b85124b"), "Hex shorter than twelve is a decoy")
        XCTAssertNil(HydratedCipher.decode("09" + String(repeating: "00", count: 10)), "An unknown generator is not decoded")
        XCTAssertEqual(HydratedCipher.address("https://media.example/plain/video.m3u8"), "https://media.example/plain/video.m3u8")
        let inPath = "https://media.example/" + vectors[0] + "/rest.m3u8?x=1"
        XCTAssertEqual(HydratedCipher.address(inPath), "https://media.example/" + plain + "/rest.m3u8?x=1")
    }

    // MARK: HLS

    func testMasterPlaylistOpensIntoOneStreamPerHeight() async {
        let master = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=400000,RESOLUTION=426x240,NAME="240p"
        hls-240p-a1.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=3000000,NAME="1080p"
        hls-1080p-b2.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=1200000
        https://media.example/x/480p.h264.mp4.m3u8
        """
        let base = URL(string: "https://media.example/v/0/hls.m3u8")!
        let variants = VideoHLS.variants(master, base: base)
        XCTAssertEqual(variants.map(\.height), [1080, 480, 240])
        XCTAssertEqual(variants.last?.url.absoluteString, "https://media.example/v/0/hls-240p-a1.m3u8")
        XCTAssertEqual(variants.last?.width, 426)
        var detail = VideoDetail(item: VideoItem(key: "k", title: "t"))
        detail.streams = [VideoStream(kind: .hls, height: 0, width: 0, url: base), VideoStream(kind: .mp4, height: 360, width: 0, url: URL(string: "https://media.example/v.mp4")!)]
        let expanded = await VideoHLS.expand(detail) { _ in master }
        XCTAssertEqual(expanded.streams.filter { $0.kind == .hls }.map(\.height), [1080, 480, 240])
        XCTAssertEqual(expanded.streams.last?.kind, .mp4)
        let kept = await VideoHLS.expand(detail) { _ in throw URLError(.timedOut) }
        XCTAssertEqual(kept.streams.first?.height, 0, "A master that cannot be read plays as it is")
        XCTAssertEqual(VideoDownloads.pickStream(expanded.streams, limit: 720)?.height, 480)
        XCTAssertEqual(VideoDownloads.pickStream(expanded.streams, limit: 100)?.height, 240)
        XCTAssertEqual(VideoDownloads.pickStream(detail.streams, limit: 720)?.height, 0)
    }

    // MARK: Scripted

    private let scriptedList = """
    <html><head><script>var xv = {}; xv.conf = {};</script></head><body><div id="content"><div class="mozaique cust-nb-cols">
    <div id="video_abc12" data-id="111" data-eid="abc12" data-is-channel="1" class="frame-block thumb-block "><div class="thumb-inside"><div class="thumb"><a href="/video.abc12/first_title"><img src="https://assets.example/lightbox-blank.gif"
    data-src="https://thumbs.example/u1/6/xv_3_t.jpg" data-pvv="https://thumbs.example/u1/6/preview.mp4" id="pic_111"/><span class="top-right-tags"><span class="video-hd-mark">1080p</span></span></a></div></div><div class="thumb-under"><p class="title"><a href="/video.abc12/first_title" title="First &amp; Title">First &amp; Title <span class="duration">10 min</span></a></p><p class="metadata"><span class="bg"><span class="duration">10 min</span><span><a href="/harbor_films"><span class="name">Harbor Films </span></a><span><span class="sprfluous"> - </span> 2.6k <span class="sprfluous">Views</span></span><span class="text-disabled"><span class="sprfluous"> - </span> 19 hours ago</span><span class="sprfluous"> - </span></span></span></p></div><script>xv.thumbs.prepareVideo('abc12');</script></div>
    <div id="video_def34" data-id="222" data-eid="def34" class="frame-block thumb-block "><div class="thumb"><a href="/video.def34/THUMBNUM/second"><img src="https://assets.example/lightbox-blank.gif" data-src="https://thumbs.example/u2/6/xv_THUMBNUM_t.jpg" data-sfwthumb="https://thumbs.example/u2/6/xv_1_t.jpg"/></a></div><div class="thumb-under"><p class="title"><a href="/video.def34/THUMBNUM/second" title="Second">Second</a></p><p class="metadata"><span class="bg"><span class="duration">1 h 5 min</span></span></p></div></div>
    </div></div><div class="pagination "><ul><li><a class="active" href="">1</a></li><li><a href="/?k=x&amp;p=1" class="no-page next-page">Next</a></li></ul></div>
    <ul><li class="dyntop-cat"><a href="/c/Amateur-65">Amateur</a></li><li class="dyntop-cat"><a href="/c/Big_Ass-24">Big Ass</a></li></ul></body></html>
    """

    func testScriptedListsCardsAddressesAndCategories() throws {
        let parser = ScriptedParser(base: scriptedBase)
        let page = try parser.page(scriptedList)
        XCTAssertEqual(page.items.map(\.key), ["abc12", "def34"])
        XCTAssertTrue(page.hasMore)
        let first = page.items[0]
        XCTAssertEqual(first.id, "scripted:abc12")
        XCTAssertEqual(first.title, "First & Title")
        XCTAssertEqual(first.duration, 600)
        XCTAssertEqual(first.views, 2600)
        XCTAssertTrue(first.isHD)
        XCTAssertEqual(first.added, "19 hours ago")
        XCTAssertEqual(first.uploader?.id, "channel/harbor_films")
        XCTAssertEqual(first.uploader?.name, "Harbor Films")
        XCTAssertEqual(first.previewURL?.lastPathComponent, "preview.mp4")
        XCTAssertEqual(first.thumbnailURL?.absoluteString, "https://thumbs.example/u1/6/xv_3_t.jpg", "The real picture, not the blank placeholder")
        XCTAssertEqual(page.items[1].thumbnailURL?.lastPathComponent, "xv_1_t.jpg", "A rotating picture's fixed one")
        XCTAssertEqual(page.items[1].duration, 3900)
        XCTAssertEqual(try parser.categories(scriptedList).map(\.id), ["Amateur-65", "Big_Ass-24"])
        XCTAssertTrue(ScriptedParser.isPage(scriptedList))
        XCTAssertEqual(VideoEngine.recognizing(scriptedList), .scripted)

        var request = VideoFeedRequest(scope: .search("red head"), sort: .newest, period: .week, length: .medium, hdOnly: true)
        XCTAssertEqual(parser.feedURL(request, page: 1).absoluteString, "https://www.scripted.example/?k=red+head&sort=uploaddate&datef=week&durf=10-20min&quality=hd")
        XCTAssertTrue(parser.feedURL(request, page: 3).absoluteString.hasSuffix("&p=2"), "The website counts pages from 0")
        request = VideoFeedRequest(scope: .browse)
        XCTAssertEqual(parser.feedURL(request, page: 1), scriptedBase)
        XCTAssertEqual(parser.feedURL(request, page: 2).path, "/new/1")
        XCTAssertEqual(parser.feedURL(VideoFeedRequest(scope: .category(VideoCategory(id: "Amateur-65", name: "Amateur"))), page: 2).path, "/c/Amateur-65/1")
        let person = VideoPerson(kind: .pornstar, slug: "mira-sato", name: "Mira")
        XCTAssertEqual(parser.feedURL(VideoFeedRequest(scope: .person(person), sort: .newest), page: 1).path, "/pornstars/mira-sato/videos/new/0")
        XCTAssertEqual(parser.videoURL(key: "abc12").path, "/video.abc12/_")
    }

    func testScriptedReadsAVideoPageAndPeoplesLists() throws {
        let html = """
        <html><head><meta property="og:duration" content="1238" />
        <script type="application/ld+json">{"@type": "VideoObject", "name": "A Title&comma; Here", "uploadDate": "2024-02-09T23:00:00+00:00", "duration": "PT00H20M38S", "interactionStatistic": {"userInteractionCount": 4537946}}</script></head><body>
        <h2 class="page-title">A Title, Here <span class="duration">20 min</span><span class="video-hd-mark">1440p</span></h2>
        <div class="video-metadata video-tags-list ordered-label-list cropped"><ul><li class="main-uploader"><a href="/sample_studio" class="btn"><span class="name"><span class="icon-f icf-device-tv-v2"></span> Sample Studio</span><span class="user-subscribe"><span class="count">2M</span></span></a></li><li class="model"><a href="/pornstars/mira-sato" class="btn btn-default label profile hover-name is-pornstar" data-id="7"><span class="name">Mira Sato</span></a></li> <li><a href="/tags/sexy" class="is-keyword btn btn-default">sexy</a></li><li><a href="/tags/babe" class="is-keyword btn btn-default">babe</a></li></ul></div>
        <script>var video_related=[{"id":1,"eid":"rel01","u":"\\/video.rel01\\/x","i":"https:\\/\\/thumbs.example\\/r\\/xv_1_t.jpg","ipu":"https:\\/\\/thumbs.example\\/r\\/preview.mp4","tf":"Related One","d":"21 min","r":"99%","n":"2.9M","p":"sample_studio","pn":"Sample Studio","pu":"\\/sample_studio","ch":true}];</script>
        <div id="v-views"><strong class="mobile-hide">4,563,987</strong></div><span class="rating-good-nbr">14.4k</span><span class="rating-bad-nbr">5.3k</span>
        <script>if (html5player) {
            html5player.setVideoTitle('A Title, Here');
            html5player.setVideoUrlLow('https://files.example/u/0/video_240p.mp4?secure=a,1');
            html5player.setVideoUrlHigh('https://files.example/u/0/video_360p.mp4?secure=b,1');
            html5player.setVideoHLS('https://streams.example/s,1/u/0/hls.m3u8');
            html5player.setThumbUrl169('https://thumbs.example/u/0/xv_2_p.jpg');
            html5player.setUploaderName('sample_studio');
        }</script></body></html>
        """
        let parser = ScriptedParser(base: scriptedBase)
        let detail = try parser.detail(html, key: "abc12")
        XCTAssertEqual(detail.streams.map(\.kind), [.hls, .mp4, .mp4])
        XCTAssertEqual(detail.streams.compactMap { $0.kind == .mp4 ? $0.height : nil }, [360, 240])
        XCTAssertEqual(detail.item.title, "A Title, Here")
        XCTAssertEqual(detail.item.duration, 1238)
        XCTAssertEqual(detail.item.views, 4_563_987)
        XCTAssertTrue(detail.item.isHD)
        XCTAssertEqual(detail.likes, 14_400)
        XCTAssertEqual(detail.item.rating, 73)
        XCTAssertEqual(detail.item.uploader?.id, "channel/sample_studio")
        XCTAssertEqual(detail.item.uploader?.subscribers, "2M")
        XCTAssertEqual(detail.performers.map(\.id), ["pornstar/mira-sato"])
        XCTAssertEqual(detail.tags, ["sexy", "babe"])
        XCTAssertEqual(detail.related.map(\.key), ["rel01"])
        XCTAssertEqual(detail.related.first?.duration, 1260)
        XCTAssertEqual(detail.related.first?.rating, 99)
        XCTAssertNotNil(detail.uploaded)
        XCTAssertThrowsError(try parser.detail("<h1 class=\"inlineError\">Sorry</h1>", key: "x")) { XCTAssertEqual($0 as? VideoError, .removed) }

        let json = #"{"nb_videos":40,"nb_per_page":36,"current_page":0,"videos":[{"eid":"p1","u":"\/prof-video-click\/upload\/x\/p1\/t","tf":"Person One","d":"5 min","n":"10k","i":"https:\/\/thumbs.example\/p\/xv_1_t.jpg"}]}"#
        let person = VideoPerson(kind: .channel, slug: "sample_studio", name: "Sample Studio")
        let page = try parser.personPage(Data(json.utf8), person: person)
        XCTAssertEqual(page.items.map(\.key), ["p1"])
        XCTAssertEqual(page.items.first?.uploader?.id, person.id)
        XCTAssertTrue(page.hasMore)
        XCTAssertEqual(page.total, 40)
        let suggest = try parser.suggestions(Data(#"{"result":true,"data":{"keywords":[{"N":"red","R":"1"},{"N":"redhead","R":"2"}]}}"#.utf8))
        XCTAssertEqual(suggest.queries, ["red", "redhead"])
        let lists = parser.favoriteLists(#"<a href="/favorite/123/my_list">My List</a><a href="/favorite/456/x"><img></a><a href="/favorite/123/my_list">again</a>"#)
        XCTAssertEqual(lists.map(\.id), ["123", "456"])
        XCTAssertEqual(lists.map(\.name), ["My List", "x"])
        XCTAssertEqual(parser.favoritesURL(lists[0], page: 2).path, "/favorite/123/my_list/1")
    }

    // MARK: Hydrated

    private func hydratedPage(_ state: [String: Any]) -> String {
        let json = String(decoding: try! JSONSerialization.data(withJSONObject: state), as: UTF8.self)
        return "<html><body><div class=\"thumb-list__item\"></div><script id=\"initials-script\">window.initials = \(json);</script></body></html>"
    }

    private func thumb(_ id: String, title: String) -> [String: Any] {
        ["id": 1, "duration": 672, "created": 1_700_000_000, "title": title, "pageURL": "https://state.example/videos/some-title-\(id)",
         "thumbURL": "https://pictures.example/526x298.webp", "trailerURL": "https://clips.example/t.av1.mp4", "trailerFallbackUrl": "https://clips.example/t.mp4",
         "views": 613_467, "landing": ["type": "channel", "name": "Sample Studio", "link": "https://state.example/channels/sample-studio"]]
    }

    func testHydratedListsFromThePageState() throws {
        let parser = HydratedParser(base: hydratedBase)
        let html = hydratedPage(["layoutPage": ["videoListProps": ["videoThumbProps": [thumb("xhA1", title: "One"), thumb("xhB2", title: "Two &amp; More")]],
                                                "paginationProps": ["currentPageNumber": 1, "lastPageNumber": 9]]])
        let page = try parser.page(html)
        XCTAssertEqual(page.items.map(\.id), ["hydrated:xhA1", "hydrated:xhB2"])
        XCTAssertEqual(page.items[1].title, "Two & More")
        XCTAssertTrue(page.hasMore)
        XCTAssertEqual(page.items[0].previewURL?.absoluteString, "https://clips.example/t.mp4", "The clip the system player plays, not AV1")
        XCTAssertEqual(page.items[0].uploader?.id, "channel/sample-studio")
        XCTAssertEqual(page.items[0].duration, 672)
        XCTAssertEqual(VideoEngine.recognizing(html), .hydrated)

        let search = hydratedPage(["searchResult": ["videoThumbProps": [thumb("xhC3", title: "Three")]], "pagination": ["active": 2, "next": NSNull(), "maxPages": 2]])
        XCTAssertFalse(try parser.page(search).hasMore)
        XCTAssertEqual(HydratedParser.key("https://state.example/movies/1509445/old-title.html"), "1509445")

        let request = VideoFeedRequest(scope: .search("red head"), sort: .newest, period: .week, length: .medium, hdOnly: true)
        XCTAssertEqual(parser.feedURL(request, page: 2).absoluteString,
                       "https://state.example/search/red+head?sort=newest&date=weekly&min-duration=10&max-duration=30&quality=720p&page=2")
        XCTAssertEqual(parser.feedURL(VideoFeedRequest(scope: .browse, sort: .topRated, period: .month), page: 2).path, "/best/monthly/2")
        XCTAssertEqual(parser.feedURL(VideoFeedRequest(scope: .person(VideoPerson(kind: .user, slug: "night_owl", name: "n"))), page: 2).path, "/users/night_owl/videos/2")
        XCTAssertEqual(parser.feedURL(VideoFeedRequest(scope: .person(VideoPerson(kind: .model, slug: "mira", name: "m")), sort: .newest), page: 1).path, "/creators/mira/newest")
    }

    func testHydratedReadsAVideoWithHiddenStreams() throws {
        let hidden = "01370d9ea642f5982b8d7fcf907f2c700a07a3ed3f9b7c4c07abfa51ad81f555410532e867fb8eb94ba74ab4eb8746ebd756e17749f203eabf4098a0dbac9437e6ee"
        let state: [String: Any] = [
            "videoModel": ["title": "A Video", "duration": 893, "views": 966_811, "created": 1_350_194_821, "isHD": true, "status": 2,
                           "thumbURL": "https://pictures.example/1280x720.jpg",
                           "channelModel": ["channelURL": "https://state.example/channels/sample-studio", "channelName": "Sample Studio"]],
            "xplayerSettings": ["sources": ["hls": ["h264": ["url": hidden, "fallback": "068b85124b"]],
                                            "standard": ["h264": [["url": hidden, "quality": "auto"], ["url": "05415818d7ca39f0ceab", "quality": "144p"]]]]],
            "ratingComponent": ["ratingModel": ["likes": 842, "dislikes": 40, "value": 96]],
            "videoTagsComponent": ["tags": [
                ["name": "Mira Sato", "url": "https://state.example/pornstars/mira-sato", "isPornstar": true],
                ["name": "Amateur", "nameEn": "Amateur", "slug": "amateur", "url": "https://state.example/categories/amateur", "isCategory": true],
                ["name": "Redhead", "nameEn": "Redhead", "url": "https://state.example/tags/redhead", "isTag": true],
                ["name": "Fake Brand", "url": "https://state.example/channels/fake-brand", "isBrand": true]]],
            "relatedVideosComponent": ["videoTabInitialData": ["videoListProps": ["videoThumbProps": [thumb("xhR1", title: "Related")]]]],
        ]
        let detail = try HydratedParser(base: hydratedBase).detail(hydratedPage(state), key: "xhV1")
        XCTAssertEqual(detail.streams.map(\.url.absoluteString), ["https://media.example/abc,123/001/509/445/_TPL_.h264.mp4.m3u8"], "One master, read once")
        XCTAssertEqual(detail.streams.first?.kind, .hls)
        XCTAssertEqual(detail.item.title, "A Video")
        XCTAssertEqual(detail.likes, 842)
        XCTAssertEqual(detail.item.rating, 96)
        XCTAssertEqual(detail.item.uploader?.id, "channel/sample-studio")
        XCTAssertEqual(detail.performers.map(\.id), ["pornstar/mira-sato"])
        XCTAssertEqual(detail.categories.map(\.id), ["amateur"])
        XCTAssertEqual(detail.tags, ["Redhead"])
        XCTAssertEqual(detail.related.map(\.key), ["xhR1"])
        XCTAssertThrowsError(try HydratedParser(base: hydratedBase).detail("<div id=\"videoClosed\"></div>", key: "x")) { XCTAssertEqual($0 as? VideoError, .removed) }
        let suggestions = try HydratedParser(base: hydratedBase).suggestions(Data(#"[{"type2":"search","plainText":"Redhead"},{"type2":"pornstar","plainText":"Mira","link":"https://state.example/pornstars/mira"}]"#.utf8))
        XCTAssertEqual(suggestions.queries, ["Redhead"])
        XCTAssertEqual(suggestions.people.map(\.id), ["pornstar/mira"])
    }

    // MARK: Transport

    func testTransportRetriesWhatMayPassAndPausesTheWebsite() async throws {
        let calls = Counter()
        let cooldown = SiteCooldown(notifies: false)
        let politeness = VideoTransport.Politeness(concurrent: 2, gap: 0...0, retries: 2, retryBase: 0)
        let base = hydratedBase
        let transport = VideoTransport(base: { base }, send: { request in
            let count = await calls.add()
            let path = request.url?.path ?? ""
            let status = path == "/busy" ? (count < 3 ? 503 : 200) : path == "/limit" ? 429 : path == "/denied" ? 403 : 200
            return (Data("ok \(count)".utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Retry-After": "0"])!)
        }, politeness: politeness, cooldown: cooldown, account: { ["session": "a"] })
        let busy = try await transport.text(base.appendingPathComponent("busy"))
        XCTAssertEqual(busy, "ok 3", "A busy answer is asked again, and the third time it answers")
        do { _ = try await transport.text(base.appendingPathComponent("denied")); XCTFail() } catch { XCTAssertEqual(error as? VideoError, .blocked) }
        let afterDenied = await calls.count
        XCTAssertEqual(afterDenied, 4, "A refusal is not repeated blind")
        do { _ = try await transport.text(base.appendingPathComponent("limit")); XCTFail() } catch { XCTAssertEqual(error as? VideoError, .blocked) }
        let paused = cooldown.cooling(base.host)
        XCTAssertNotNil(paused, "Too many requests pauses the website")
        do { _ = try await transport.text(base.appendingPathComponent("other")); XCTFail() } catch { XCTAssertTrue(error is SiteCooldown.Refusing, "Nothing is asked while it is paused") }
    }

    func testTransportSpeaksAsOneBrowserAndRemembersShortly() async throws {
        let requests = Requests()
        let base = scriptedBase
        let transport = VideoTransport(base: { base }, send: { request in
            await requests.add(request)
            return (Data("<html></html>".utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Set-Cookie": "visit=1; Path=/"])!)
        }, cookies: ["age": "1"], account: { ["session": "a"] })
        let url = base.appendingPathComponent("list")
        _ = try await transport.text(url, cacheFor: 60)
        _ = try await transport.text(url, cacheFor: 60)
        _ = try await transport.text(base.appendingPathComponent("suggest"), kind: .xhr(requestedWith: true))
        let sent = await requests.all
        XCTAssertEqual(sent.count, 2, "A page asked for again within its time comes from memory")
        XCTAssertEqual(sent[0].value(forHTTPHeaderField: "User-Agent"), VideoTransport.userAgent)
        XCTAssertEqual(sent[0].value(forHTTPHeaderField: "Sec-Fetch-Mode"), "navigate")
        XCTAssertEqual(sent[0].value(forHTTPHeaderField: "Referer"), "https://www.scripted.example/")
        XCTAssertNil(sent[0].value(forHTTPHeaderField: "sec-ch-ua"), "Safari sends no client hints")
        XCTAssertEqual(sent[1].value(forHTTPHeaderField: "X-Requested-With"), "XMLHttpRequest")
        XCTAssertEqual(sent[1].value(forHTTPHeaderField: "Sec-Fetch-Mode"), "cors")
        XCTAssertTrue(sent[1].value(forHTTPHeaderField: "Cookie")?.contains("visit=1") == true)
        XCTAssertTrue(sent[0].value(forHTTPHeaderField: "Cookie")?.contains("session=a") == true)
        XCTAssertTrue(sent[0].value(forHTTPHeaderField: "Cookie")?.contains("age=1") == true)
    }

    func testPullToRefreshAsksTheWebsiteAgain() async throws {
        let requests = Requests()
        let client = ScriptedClient(base: scriptedBase, send: { request in
            await requests.add(request)
            let card = #"<div id="video_1" class="thumb-block" data-id="1" data-eid="e1"><p class="title"><a href="/video.e1/one" title="One">One</a></p></div>"#
            return (Data("<html><div class=\"mozaique\">\(card)</div></html>".utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: [:])!)
        }, account: { [:] })
        let request = VideoFeedRequest(scope: .browse)
        _ = try await client.feed(request, page: 1)
        _ = try await client.feed(request, page: 1)
        var sent = await requests.all
        XCTAssertEqual(sent.count, 1, "Going back to a list within a few minutes reads it from memory")
        let loader = VideoFeedLoader()
        await loader.load(request, source: client)
        await loader.refresh(request, source: client)
        sent = await requests.all
        XCTAssertEqual(sent.count, 2, "A pull to refresh reads the website's page again")
    }

    func testBotCheckPagesAreToldApart() {
        let url = URL(string: "https://state.example/")!
        let check = HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: ["cf-mitigated": "challenge"])!
        XCTAssertTrue(VideoTransport.isBotCheck(check, Data()))
        let page = HTTPURLResponse(url: url, statusCode: 503, httpVersion: nil, headerFields: [:])!
        XCTAssertTrue(VideoTransport.isBotCheck(page, Data("<html><title>Just a moment...</title></html>".utf8)))
        XCTAssertFalse(VideoTransport.isBotCheck(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [:])!, Data("<html>videos</html>".utf8)))
        let dated = HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "Wed, 21 Oct 2015 07:28:30 GMT"])!
        XCTAssertEqual(VideoTransport.retryAfter(dated, now: Date(timeIntervalSince1970: 1_445_412_480)), 30)
    }

    // MARK: Import

    func testImportFillsOneFolderPerListAndTheSameOneNextTime() async throws {
        let database = try DatabaseQueue()
        try await database.write { try VideoStore.migrate($0); try VideoStore.migrateLibrary($0); try VideoStore.migrateSites($0); try VideoStore.migrateFolderSites($0) }
        let store = VideoStore(database: database)
        let defaults = UserDefaults(suiteName: "video-engine-tests-\(UUID().uuidString)")!
        let client = FakeListsClient(lists: [VideoFavoriteList(id: "d", name: "", path: "/d", isDefault: true), VideoFavoriteList(id: "7", name: "Road Trip", path: "/7")],
                                     pages: ["d": [VideoItem(site: "scripted", key: "a", title: "A")], "7": [VideoItem(site: "scripted", key: "b", title: "B")]])
        let first = try await VideoAccountImport.run(site: "s", client: client, store: store, folderName: "Website Favorites", pause: .zero, defaults: defaults)
        XCTAssertEqual(first.videos, 2)
        XCTAssertEqual(Set(store.folders.map(\.name)), ["Website Favorites", "Road Trip"])
        let roadTrip = try XCTUnwrap(store.folders.first { $0.name == "Road Trip" })
        await client.add(VideoItem(site: "scripted", key: "c", title: "C"), to: "7")
        _ = try await VideoAccountImport.run(site: "s", client: client, store: store, folderName: "Website Favorites", pause: .zero, defaults: defaults)
        XCTAssertEqual(store.folders.filter { $0.name == "Road Trip" }.count, 1)
        XCTAssertEqual(store.saved.first { $0.item.key == "c" }?.folderID, roadTrip.id, "A list keeps filling its own folder")
    }

    // MARK: Saved pages (this machine only)

    /// The pages saved beside the design notes (`docs/`, never in the repository): the readers read the real thing.
    func testSamplePages() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/features/video-engines-samples")
        guard FileManager.default.fileExists(atPath: folder.path) else { throw XCTSkip("No saved pages on this machine") }
        func page(_ name: String) throws -> String { try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8) }
        let scripted = ScriptedParser(base: scriptedBase)
        XCTAssertEqual(VideoEngine.recognizing(try page("scripted_home.html")), .scripted)
        XCTAssertGreaterThan(try scripted.page(page("scripted_search.html")).items.count, 20)
        XCTAssertTrue(try scripted.page(page("scripted_search.html")).hasMore)
        XCTAssertGreaterThan(try scripted.categories(page("scripted_home.html")).count, 20)
        let video = try scripted.detail(page("scripted_video.html"), key: "k")
        XCTAssertEqual(video.streams.first?.kind, .hls)
        XCTAssertGreaterThan(video.tags.count, 5)
        XCTAssertFalse(video.performers.isEmpty)
        XCTAssertGreaterThan(video.related.count, 20)
        XCTAssertEqual(video.item.duration, 1238)

        let hydrated = HydratedParser(base: hydratedBase)
        XCTAssertEqual(VideoEngine.recognizing(try page("hydrated_search.html")), .hydrated)
        let search = try hydrated.page(page("hydrated_search.html"))
        XCTAssertGreaterThan(search.items.count, 20)
        XCTAssertTrue(search.hasMore)
        let detail = try hydrated.detail(page("hydrated_video.html"), key: "k")
        XCTAssertFalse(detail.streams.isEmpty)
        XCTAssertTrue(detail.streams.allSatisfy { $0.url.absoluteString.contains(".m3u8") }, "Every stream decodes to a playlist")
        XCTAssertFalse(detail.tags.isEmpty)
        XCTAssertFalse(detail.related.isEmpty)
        XCTAssertNotNil(detail.likes)
    }
}

private actor Counter {
    private(set) var count = 0
    func add() -> Int { count += 1; return count }
}

private actor Requests {
    private(set) var all: [URLRequest] = []
    func add(_ request: URLRequest) { all.append(request) }
}

private actor FakeListsClient: VideoSiteClient {
    let lists: [VideoFavoriteList]
    var pages: [String: [VideoItem]]
    init(lists: [VideoFavoriteList], pages: [String: [VideoItem]]) { self.lists = lists; self.pages = pages }
    func add(_ item: VideoItem, to list: String) { pages[list, default: []].insert(item, at: 0) }

    nonisolated var engine: VideoEngine { .scripted }
    nonisolated func shareURL(key: String) -> URL { URL(string: "https://www.scripted.example/")! }
    nonisolated var signInURL: URL { URL(string: "https://www.scripted.example/account")! }
    nonisolated func isOwn(host: String?) -> Bool { false }
    nonisolated func accountName(link: String) -> String? { nil }
    nonisolated var playbackHeaders: [String: String] { [:] }
    func favoriteLists() async throws -> [VideoFavoriteList] { lists }
    func favorites(_ list: VideoFavoriteList, page: Int) async throws -> VideoPage { VideoPage(items: pages[list.id] ?? [], hasMore: false, total: nil) }
    func subscriptions() async throws -> [VideoPerson] { [] }
    func accountChanged() async {}
    func feed(_ request: VideoFeedRequest, page: Int) async throws -> VideoPage { VideoPage(items: [], hasMore: false, total: nil) }
    func detail(key: String) async throws -> VideoDetail { throw VideoError.unreadable }
    func related(_ detail: VideoDetail) async throws -> [VideoItem] { [] }
    func files(_ detail: VideoDetail) async throws -> [VideoStream] { [] }
    func categories() async throws -> [VideoCategory] { [] }
    func suggestions(_ text: String) async throws -> VideoSuggestions { VideoSuggestions() }
    func trending() async throws -> [String] { [] }
    func profile(_ person: VideoPerson) async throws -> VideoPerson { person }
}
