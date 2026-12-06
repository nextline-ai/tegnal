import XCTest
@testable import TEGNAL

/// A catalog whose front page is a script bundle's shell: discovery reads the bundle for its
/// interface, lists come a numbered page at a time, searches are posted as term lists.
final class PagedCatalogTests: XCTestCase {
    private let keys = ["manga.site_address", "manga.resolved_data_host", "manga.resolved_cdn_host", "manga.resolved_backend_site",
                        "manga.resolved_protocol", "manga.resolved_media_hosts", "manga.resolved_preview_base", "manga.resolved_api", "manga.expectedKinds"]
    private var saved: [String: Any] = [:]
    override func setUp() {
        super.setUp()
        for key in keys { saved[key] = MangaUrls.preferences.object(forKey: key) }
        MangaUrls.resetResolvedBackend()
        MangaUrls.preferences.removeObject(forKey: "manga.expectedKinds")
        MangaUrls.preferences.set("shelf.example", forKey: "manga.site_address")
    }
    override func tearDown() {
        PagedFixtureProtocol.install(nil)
        SiteAccount.signOut(host: "shelf.example")
        for key in keys { MangaUrls.preferences.set(saved[key], forKey: key) }
        super.tearDown()
    }
    private func fixture() -> PagedFixture {
        let fixture = PagedFixture()
        PagedFixtureProtocol.install(fixture)
        return fixture
    }

    func testDiscoveryReadsTheBundleAndLinksFollowTheWebsite() async throws {
        let fixture = fixture()
        let source = MangaContentSource(transport: fixture.transport())
        let batch = try await source.list(GalleryQuery(language: "all"), offset: 0, count: 3)
        XCTAssertEqual(MangaUrls.backend, .paged)
        XCTAssertEqual(batch.ids, [3000, 2999, 2998])
        XCTAssertEqual(batch.total, 40)
        XCTAssertEqual(MangaUrls.dataHost, "api.shelf.example")
        XCTAssertEqual(MangaUrls.preferences.string(forKey: "manga.resolved_api"), "https://pages.shelf.example/v1/list?id=")
        XCTAssertEqual(MangaUrls.preferences.string(forKey: "manga.resolved_preview_base"), "https://covers.media.example")
        // The lazily loaded part is found through the loader's map; the account host is never taken for the interface.
        XCTAssertEqual(fixture.count("/static/js/10.def456.chunk.js"), 1)
        XCTAssertEqual(MangaUrls.galleryUrl(for: 3000), "https://shelf.example/reader/3000")
        XCTAssertEqual(MangaUrls.readerUrl(for: 3000, page: 2), "https://shelf.example/reader/3000#2")
        XCTAssertEqual(ContentRoute.initial(MangaUrls.artistAllUrl(for: "sample_artist")), .query("artist:sample_artist"))
        XCTAssertEqual(ContentRoute.initial("https://shelf.example/search/female:big%20eyes|tag:color"), .query("female:big_eyes tag:color"))
        XCTAssertTrue(ContentTransport.allows(URL(string: "https://img-2.media.example/a.webp")!))
        XCTAssertTrue(ContentTransport.allows(URL(string: "https://covers.media.example/0/3/0")!))
        XCTAssertFalse(ContentTransport.allows(URL(string: "https://elsewhere.example/a.webp")!))
        XCTAssertEqual(GallerySort.available, [.popular, .latest])
    }

    func testListsAskForTheWebsitesOwnPagesAndShowCovers() async throws {
        let fixture = fixture()
        let source = MangaContentSource(transport: fixture.transport())
        let second = try await source.list(GalleryQuery(language: "all"), offset: 15, count: 15)
        XCTAssertEqual(second.ids.first, 2985)
        XCTAssertEqual(fixture.count("/list/2", host: "api.shelf.example"), 1)
        XCTAssertEqual(fixture.count("/list/1", host: "api.shelf.example"), 1, "Only discovery reads the first page")
        let preview = try XCTUnwrap(source.cachedPreview(2985))
        XCTAssertEqual(preview.pages.first?.thumbnailURL?.absoluteString, "https://covers.media.example/0/2/985")
        XCTAssertEqual(preview.displayedPageCount, 3)
        XCTAssertEqual(preview.type, "manga")
        XCTAssertEqual(preview.artists, ["sample artist"])
        XCTAssertTrue(preview.tags.contains("series:sample series"))
        XCTAssertTrue(try XCTUnwrap(source.cachedPreview(2984)).tags.contains("female:big eyes"))
        XCTAssertTrue(preview.tags.contains("tag:color"))
        let jump = await source.pageJump(for: GalleryQuery(language: "all"), pageSize: 15)
        XCTAssertEqual(jump, .numbered(lastPage: nil))
    }

    /// Explore's opening, Recommended + Popular: the website lists newest first in its one language, so Popular is its
    /// own list, read once, page by page, with page numbers to go to.
    func testTheOpeningReadsTheOneListNewestFirst() async throws {
        let fixture = fixture()
        let source = MangaContentSource(transport: fixture.transport())
        let opening = GalleryQuery(language: GalleryQuery.recommended, sort: .popular)
        XCTAssertEqual(GallerySort.order(.popular, for: .paged, language: GalleryQuery.recommended), .latest)
        let first = try await source.list(opening, offset: 0, count: 15)
        XCTAssertEqual(first.ids.first, 3000)
        XCTAssertEqual(first.ids.count, 15, "Every row: the website's one language is the one worth reading here")
        let second = try await source.list(opening, offset: 15, count: 15)
        XCTAssertEqual(second.ids.first, 2985)
        XCTAssertEqual(fixture.count("/list/2", host: "api.shelf.example"), 1, "Read once, not once a language")
        XCTAssertEqual(GallerySort.today.resolved(language: GalleryQuery.recommended), .latest)
        let jump = await source.pageJump(for: opening, pageSize: 15)
        XCTAssertEqual(jump, .numbered(lastPage: nil))
    }

    func testSearchesPostTermsInTheWebsitesWordsAndFilterTheRest() async throws {
        let fixture = fixture()
        let source = MangaContentSource(transport: fixture.transport())
        var query = GalleryQuery(language: "all")
        query.text = "artist:sample_artist parody:sample_series type:manga -female:big_eyes"
        let batch = try await source.list(query, offset: 0, count: 5)
        let body = try XCTUnwrap(fixture.searches.first)
        XCTAssertEqual(body["search"] as? [String], ["artist:sample artist", "series:sample series", "type:manga"])
        XCTAssertEqual(body["paging"] as? Int, 1)
        // Even numbers carry the excluded tag.
        XCTAssertTrue(batch.ids.allSatisfy { !$0.isMultiple(of: 2) })
        XCTAssertNil(batch.total, "Rows filtered here make the website's count wrong")

        let request = try PagedCatalogSource.request(GalleryQuery(language: "all", text: "type:manga type:doujinshi -type:photo tag:a"))
        XCTAssertEqual(request.terms, ["tag:a"])
        XCTAssertEqual(request.types, ["manga", "doujinshi"])
    }

    func testWorksReadTheirPagesFromTheBundlesEndpoint() async throws {
        let fixture = fixture()
        let source = MangaContentSource(transport: fixture.transport())
        let gallery = try await source.gallery(3000)
        XCTAssertEqual(gallery.title, "Sample 3000")
        XCTAssertEqual(gallery.pages.count, 3)
        XCTAssertEqual(gallery.pages[0].thumbnailURL?.absoluteString, "https://covers.media.example/0/3/0")
        XCTAssertEqual(gallery.pages[1].imageURL?.host, "img-2.media.example")
        let data = try await source.image(gallery.pages[1], galleryID: 3000, thumbnail: false)
        XCTAssertEqual(data, fixture.image)
        do {
            _ = try await source.gallery(4000)
            XCTFail("A number the website lacks is not a work")
        } catch ContentError.unavailable(404) {}
    }

    func testRecognitionAndAPickedKind() async throws {
        XCTAssertEqual(ServerType.recognizing(PagedFixture.shell), .comics)
        XCTAssertEqual(ServerType.comicsKind(in: PagedFixture.shell), .paged)
        XCTAssertNil(ServerType.recognizing(#"<script src="/static/js/main.abc123.chunk.js"></script>"#), "A bundle shell alone is any web app")
        // A kind picked by hand is the only one looked for.
        let fixture = fixture()
        ComicSites.setExpectedKind(.keyed, forSite: "shelf.example")
        XCTAssertEqual(ComicSites.expectedKind(forSite: "shelf.example"), .keyed)
        await MangaUrls.resolveBackend(transport: fixture.transport(), force: true)
        XCTAssertFalse(MangaUrls.hasResolvedBackend)
        ComicSites.setExpectedKind(.paged, forSite: "shelf.example")
        await MangaUrls.resolveBackend(transport: fixture.transport(), force: true)
        XCTAssertEqual(MangaUrls.backend, .paged)
        ComicSites.setExpectedKind(nil, forSite: "shelf.example")
        XCTAssertNil(ComicSites.expectedKind(forSite: "shelf.example"))
    }

    private func signIn() throws {
        let cookie = try XCTUnwrap(HTTPCookie(properties: [.domain: "shelf.example", .path: "/", .name: "token", .value: "sample-token",
                                                           .expires: Date().addingTimeInterval(86_400)]))
        XCTAssertTrue(SiteAccount.signIn(session: [cookie], host: "shelf.example"))
    }

    func testBookmarksComeInAsOneListAndSearchesAsSavedSearches() async throws {
        let fixture = fixture()
        let source = MangaContentSource(transport: fixture.transport())
        _ = try await source.list(GalleryQuery(language: "all"), offset: 0, count: 3)
        XCTAssertTrue(MangaUrls.usesSiteSession)
        XCTAssertEqual(MangaUrls.sessionCookie, "token")
        XCTAssertEqual(MangaUrls.signInURL?.absoluteString, "https://shelf.example/bookmark")
        XCTAssertTrue(MangaUrls.backend.keepsFavorites)
        // Signed out, the account's bookmarks ask for a sign-in and nothing is sent without a token.
        do { _ = try await source.accountFavoriteLists(); XCTFail("Needs an account") } catch ContentError.signInRequired {}
        XCTAssertEqual(fixture.count("/bookmark/1"), 0)

        try signIn()
        let favorites = try await source.accountFavoriteLists()
        XCTAssertEqual(favorites.categories.count, 1)
        XCTAssertEqual(favorites.categories.first?.count, 15)
        XCTAssertEqual(Set(favorites.members.keys), Set((2986...3000).map(Int64.init)))
        XCTAssertFalse(favorites.exclusive)
        XCTAssertEqual(favorites.searches, ["artist:sample_artist", "female:big_eyes series:sample_series"])
        XCTAssertEqual(fixture.count("/bookmark/1"), 1)
        XCTAssertEqual(fixture.count("/bookmark/2"), 1)
        XCTAssertEqual(fixture.count("/bookmark/3"), 0, "Paging stops at the website's count")
        XCTAssertEqual(fixture.authorizations, ["Bearer sample-token"])

        try await source.changeAccountFavorite(2900, category: 1, adds: true)
        try await source.changeAccountFavorite(2990, category: 1, adds: false)
        XCTAssertEqual(fixture.changes.map(\.0), ["POST /bookmark/add", "DELETE /bookmark/510"])
        XCTAssertEqual(fixture.changes.first?.1["galleryid"] as? Int, 2900)

        let database = try AppDatabase.inMemory()
        XCTAssertEqual(try database.addSavedSearches(favorites.searches + ["artist:sample_artist"]), 2)
        XCTAssertEqual(try database.addSavedSearches(favorites.searches), 0)
        XCTAssertEqual(try database.savedSearches(), ["artist:sample_artist", "female:big_eyes series:sample_series"])
    }

    func testAnExpiredAccountAsksForSignInAgain() throws {
        XCTAssertThrowsError(try PagedCatalogSource.parseBookmarks(Data(#"{"errorMsg":"sign in"}"#.utf8))) { error in
            XCTAssertEqual(error as? ContentError, .signInRequired)
        }
        let (rows, count) = try PagedCatalogSource.parseBookmarks(Data(#"{"list":[{"id":3,"galleryid":"12","search":null},{"id":4,"galleryid":null,"search":" "}],"count":2}"#.utf8))
        XCTAssertEqual(rows, [.init(id: 3, work: 12, search: nil)])
        XCTAssertEqual(count, 2)
    }

    func testTheNoticeNamesTheWebsiteItPointsTo() async throws {
        let memo = #"<p>Moving.</p><p>Old link <a href="https://shelf.example/x">here</a></p><p><strong>Go : <a href="https://next.example/?search=language%3Akorean" target="_blank"><strong>next.example</strong></a></strong>&nbsp;&amp; more</p>"#
        let reply = try JSONSerialization.data(withJSONObject: ["result": "ok", "data": ["title": "Please use the new website", "memo": memo]])
        let notice = try XCTUnwrap(PagedCatalogSource.parseNotice(reply, besides: "shelf.example"))
        XCTAssertEqual(notice.title, "Please use the new website")
        XCTAssertEqual(notice.link.absoluteString, "https://next.example/")
        XCTAssertEqual(notice.host, "next.example")
        XCTAssertEqual(notice.text, "Moving.\nOld link here\nGo : next.example & more")
        // A notice that changed shape, or links nowhere else, shows nothing.
        for broken: [String: Any] in [["result": "fail"], ["result": "ok", "data": ["title": "T", "memo": "<p>no link</p>"]],
                                      ["result": "ok", "data": ["title": "", "memo": memo]],
                                      ["result": "ok", "data": ["title": "T", "memo": #"<a href="http://plain.example/">x</a>"#]]] {
            XCTAssertNil(PagedCatalogSource.parseNotice(try JSONSerialization.data(withJSONObject: broken), besides: "shelf.example"))
        }

        let fixture = fixture()
        let source = MangaContentSource(transport: fixture.transport())
        _ = try await source.list(GalleryQuery(language: "all"), offset: 0, count: 3)
        let read = await source.siteNotice()
        XCTAssertEqual(read?.host, "next.example")
        _ = await source.siteNotice()
        XCTAssertEqual(fixture.count("/notice"), 1, "Read once per website")
    }

    func testConfiguredLivePagedCatalog() async throws {
        guard let address = ProcessInfo.processInfo.environment["TEGNAL_PAGED_ADDRESS"], let url = URL(string: address), let host = url.host else {
            throw XCTSkip("An explicit catalog address is required for live verification")
        }
        PagedFixtureProtocol.install(nil)
        // Networks that filter by website name need the app's own route, which isolated runs leave off.
        NetworkBypass.proxy.start()
        for _ in 0..<50 where NetworkBypass.proxy.port == nil { try await Task.sleep(for: .milliseconds(100)) }
        MangaUrls.preferences.set(host, forKey: "manga.site_address")
        let source = MangaContentSource()
        let batch = try await source.list(GalleryQuery(), offset: 0, count: 20)
        XCTAssertEqual(MangaUrls.backend, .paged)
        XCTAssertEqual(batch.ids.count, 20)
        let first = try XCTUnwrap(batch.ids.first)
        let preview = try XCTUnwrap(source.cachedPreview(first))
        let cover = try await source.image(preview.pages[0], galleryID: first, thumbnail: true)
        XCTAssertGreaterThan(cover.count, 32)
        let gallery = try await source.gallery(first)
        XCTAssertFalse(gallery.pages.isEmpty)
        let page = try await source.image(gallery.pages[1 % gallery.pages.count], galleryID: first, thumbnail: false)
        XCTAssertGreaterThan(page.count, 1000)
        var query = GalleryQuery()
        query.text = "type:manga"
        let manga = try await source.list(query, offset: 0, count: 5)
        XCTAssertFalse(manga.ids.isEmpty)
        let work = try await source.preview(try XCTUnwrap(manga.ids.first))
        XCTAssertEqual(work.type, "manga")
        // The pinned notice, if the website still keeps one in the shape the app reads.
        if let notice = await source.siteNotice() {
            XCTAssertFalse(notice.text.isEmpty)
            XCTAssertNotEqual(notice.link.host, MangaUrls.configuredHost)
            print("live notice:", notice.title, notice.link.absoluteString)
        }
        do { _ = try await source.accountFavoriteLists(); XCTFail("No account in the test") } catch ContentError.signInRequired {}
    }
}

private final class PagedFixture: @unchecked Sendable {
    static let shell = #"<!doctype html><html><head><link rel="preconnect" href="https://api.shelf.example:8443"></head><body><div id="root"></div>"#
        + #"<script>!function(e){f.e=function(e){u.src=function(e){return f.p+"static/js/"+({}[e]||e)+"."+{0:"aaa111",10:"def456"}[e]+".chunk.js"}(e)}}([])</script>"#
        + #"<script src="/static/js/0.aaa111.chunk.js"></script><script src="/static/js/main.abc123.chunk.js"></script></body></html>"#
    private let lock = NSLock()
    private var recorded: [URL] = []
    private var posted: [[String: Any]] = []
    private var tokens: [String] = []
    private var changed: [(String, [String: Any])] = []
    var authorizations: [String] { lock.withLock { Array(Set(tokens)) } }
    var changes: [(String, [String: Any])] { lock.withLock { changed } }
    private func body(_ request: URLRequest) -> [String: Any] {
        let data = request.httpBody ?? request.httpBodyStream.map { stream -> Data in
            stream.open(); defer { stream.close() }
            var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let read = stream.read(&buffer, maxLength: buffer.count); if read <= 0 { break }; data.append(buffer, count: read) }
            return data
        } ?? Data()
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
    let image = Data(repeating: 0x42, count: 64)
    var searches: [[String: Any]] { lock.withLock { posted } }
    func count(_ path: String, host: String? = nil) -> Int { lock.withLock { recorded.filter { $0.path == path && (host == nil || $0.host == host) }.count } }
    func transport() -> ContentTransport {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PagedFixtureProtocol.self]
        return ContentTransport(configuration: configuration)
    }
    private func row(_ id: Int64) -> [String: Any] {
        var tags: [[String: Any]] = [["value": "tag:color", "display": "color"]]
        if id.isMultiple(of: 2) { tags.append(["value": "female:big eyes", "display": "big eyes"]) }
        return ["id": id, "title": "Sample \(id)", "artists": [["value": "sample artist", "display": "sample artist"]], "groups": [],
                "parodys": [["value": "sample series", "display": "sample series"]], "characters": [], "tags": tags,
                "language": "korean", "type": 2, "category": 0, "filecount": 3]
    }
    private func json(_ object: Any) throws -> (Int, Data, [String: String]) {
        (200, try JSONSerialization.data(withJSONObject: object), ["Content-Type": "application/json"])
    }
    func reply(_ request: URLRequest) throws -> (Int, Data, [String: String]) {
        let url = request.url!
        lock.withLock { recorded.append(url) }
        switch (url.host ?? "", url.path) {
        case ("shelf.example", "/"): return (200, Data(Self.shell.utf8), ["Content-Type": "text/html"])
        case ("shelf.example", "/static/js/0.aaa111.chunk.js"): return (200, Data("var vendor=1;".utf8), [:])
        case ("shelf.example", "/static/js/main.abc123.chunk.js"):
            return (200, Data(#"var n="https://user.shelf.example",a="https://api.shelf.example",b="https://pages.shelf.example",c="https://covers.media.example";"#.utf8), [:])
        case ("shelf.example", "/static/js/10.def456.chunk.js"): return (200, Data(#"get({url:o.b+"/v1/list?id="+e})"#.utf8), [:])
        case ("api.shelf.example", let path) where path.hasPrefix("/list/"):
            let page = Int64(path.dropFirst(6)) ?? 1
            let start = 3000 - (page - 1) * 15
            return try json(["list": stride(from: start, to: max(2960, start - 15), by: -1).map(row), "count": 40])
        case ("api.shelf.example", "/notice"):
            return try json(["result": "ok", "data": ["title": "Notice", "memo": #"<p>Go <a href="https://next.example/">next.example</a></p>"#]])
        case ("api.shelf.example", let path) where path.hasPrefix("/bookmark"):
            guard let token = request.value(forHTTPHeaderField: "Authorization") else { return try json(["errorMsg": "sign in"]) }
            lock.withLock { tokens.append(token) }
            if path == "/bookmark/add" || request.httpMethod == "DELETE" {
                let object = body(request)
                lock.withLock { changed.append(("\(request.httpMethod ?? "") \(path)", object)) }
                return try json(["result": "ok"])
            }
            let page = Int(path.dropFirst(10)) ?? 1
            // 15 works and 2 searches, one of them twice.
            var rows: [[String: Any]] = (0..<15).map { ["id": 500 + $0, "galleryid": 3000 - $0, "search": NSNull()] }
            rows += [["id": 600, "galleryid": NSNull(), "search": "artist:sample artist"],
                     ["id": 601, "galleryid": NSNull(), "search": "female:big eyes|parody:sample series"],
                     ["id": 602, "galleryid": NSNull(), "search": "artist:sample artist"]]
            return try json(["list": Array(rows.dropFirst((page - 1) * 15).prefix(15)), "count": rows.count])
        case ("api.shelf.example", "/search"):
            let body = request.httpBody ?? request.httpBodyStream.map { stream -> Data in
                stream.open(); defer { stream.close() }
                var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable { let read = stream.read(&buffer, maxLength: buffer.count); if read <= 0 { break }; data.append(buffer, count: read) }
                return data
            } ?? Data()
            let object = try JSONSerialization.jsonObject(with: body) as? [String: Any] ?? [:]
            lock.withLock { posted.append(object) }
            let page = Int64(object["paging"] as? Int ?? 1)
            let start = 3000 - (page - 1) * 15
            return try json(["list": stride(from: start, to: max(2960, start - 15), by: -1).map(row), "count": 40])
        case ("api.shelf.example", let path) where path.hasPrefix("/gallery/"):
            let id = Int64(path.dropFirst(9)) ?? 0
            return try json(id == 4000 ? ["id": 0, "title": "", "artists": [], "tags": []] : row(id))
        case ("pages.shelf.example", "/v1/list"):
            let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "id" }?.value ?? ""
            if id == "4000" { return try json([[String: Any]]()) }
            return try json((1...3).map { ["url": "https://img-\($0).media.example/\(id)/\($0).webp?expires=4102444800", "name": "\($0).png", "width": 100, "height": 150] })
        case (let host, _) where host.hasSuffix("media.example"): return (200, image, ["Content-Type": "image/webp"])
        default: return (404, Data(), [:])
        }
    }
}

private final class PagedFixtureProtocol: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var fixture: PagedFixture?
    static func install(_ fixture: PagedFixture?) { lock.withLock { self.fixture = fixture } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let fixture = Self.lock.withLock({ Self.fixture }) else { client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost)); return }
        do {
            let (status, data, headers) = try fixture.reply(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
