import XCTest
@testable import TEGNAL

final class BooruTests: XCTestCase {
    func testDanbooruRemovalFlagsAndPost451DoNotMisclassifyGenericFailures() async throws {
        let flags = try BooruDecoder.post(["id": 12_466_874, "is_deleted": true, "is_banned": true], server: dan)
        XCTAssertTrue(flags.isRemoved)
        XCTAssertTrue(try JSONDecoder().decode(BooruPost.self, from: JSONEncoder().encode(flags)).isRemoved)
        let legacy = try BooruDecoder.post(["id": 101], server: dan)
        XCTAssertFalse(legacy.isRemoved)
        XCTAssertEqual(BooruPostAccessError.detect(["id": 12_466_874, "is_deleted": true], server: dan), .removed)
        XCTAssertEqual(BooruPostAccessError.detect(Data("<meta name='post-is-banned' content='true'>".utf8), server: dan), .removed)
        XCTAssertNil(BooruPostAccessError.detect(["file_url": NSNull(), "is_deleted": false, "is_banned": false], server: dan))
        let removed = mocked { request in
            XCTAssertTrue(request.url!.path.hasSuffix("posts/12466874.json"))
            return (200, #"{"id":12466874,"is_deleted":true}"#)
        }
        let saved = try BooruDecoder.post(["id": 12_466_874, "file_url": "https://cdn.example.com/old.jpg"], server: dan)
        do { _ = try await removed.details(server: dan, post: saved); XCTFail("Refresh stale saved media metadata") }
        catch { XCTAssertEqual(error as? BooruPostAccessError, .removed) }
        let takedown = mocked { _ in (451, "This page has been removed because of a takedown request") }
        do { _ = try await takedown.details(server: dan, post: legacy); XCTFail("Expected removal") }
        catch { XCTAssertEqual(error as? BooruPostAccessError, .removed) }
        do { _ = try await takedown.posts(server: dan, query: "", page: 0); XCTFail("Expected feed error") }
        catch { XCTAssertNil(error as? BooruPostAccessError, "A feed-wide HTTP error must not silently remove a post") }
        let forbidden = mocked { _ in (403, "Forbidden") }
        do { _ = try await forbidden.details(server: dan, post: legacy); XCTFail("Expected verification error") }
        catch { XCTAssertNil(error as? BooruPostAccessError) }
    }

    func testViewerReturnUsesTheLastLoadedPostWithoutJumpingOnAnUnchangedOrRemovedPost() {
        let initial = ["first:101", "first:102", "second:101"]
        XCTAssertNil(BooruViewerReturn.targetID(openedID: "first:101", viewedID: "first:101", availableIDs: initial))
        XCTAssertNil(BooruViewerReturn.targetID(openedID: nil, viewedID: "first:102", availableIDs: initial))
        XCTAssertEqual(BooruViewerReturn.targetID(openedID: "first:101", viewedID: "second:101", availableIDs: initial), "second:101")
        let paginated = initial + ["second:102", "second:103"]
        XCTAssertEqual(BooruViewerReturn.targetID(openedID: "first:101", viewedID: "second:103", availableIDs: paginated.lazy), "second:103")
        XCTAssertNil(BooruViewerReturn.targetID(openedID: "first:101", viewedID: "second:103", availableIDs: initial))
    }

    @MainActor func testSafeModeKeepsSavedAndExploreToSafebooruAndLeavesComicsModeOpen() throws {
        let suite = "safe-mode-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let database = try AppDatabase.inMemory(), store = try BooruStore()
        let env = AppEnvironment(database: database, browserPreferences: defaults, booru: store)
        XCTAssertFalse(env.booruSafeMode)
        XCTAssertEqual(env.booruSearchRevision, 0)
        let other = BooruServer(id: "other", name: "Other", baseURL: URL(string: "https://images.example")!, engine: .danbooru)
        try store.saveServer(other)
        try store.select(other)
        env.mode = .manga
        env.booruSafeMode = true
        XCTAssertEqual(env.booruSearchRevision, 1)
        env.booruSafeMode = true
        XCTAssertEqual(env.booruSearchRevision, 1, "An unchanged switch must not schedule another refresh")
        XCTAssertEqual(env.mode, .manga, "Comics Mode stays open and browses Safebooru's pools")
        XCTAssertEqual(store.selectedServers.map(\.isSafebooru), [true], "Safe Mode goes straight to Safebooru")
        XCTAssertEqual(store.selectableServers.map(\.isSafebooru), [true], "Explore offers Safebooru alone")
        try store.select(other)
        try store.toggleServer(other)
        XCTAssertEqual(store.selectedServers.map(\.isSafebooru), [true], "Another server can't be chosen while it is on")
        // Saved shows only what came from Safebooru, whatever the other server's rating says.
        let safebooruID = try XCTUnwrap(store.servers.first(where: \.isSafebooru)?.id)
        func post(_ server: String, _ id: Int64, _ rating: String) -> BooruPost {
            BooruPost(serverID: server, postID: id, width: 1, height: 1, tags: ["scenery"], artists: [], rating: rating, score: 0, fileExtension: "jpg")
        }
        let saved = [post("other", 1, "g"), post("other", 2, "explicit"), post("other", 3, "general"), post(safebooruID, 4, "q")]
        for item in saved { try store.saveFavorite(item) }
        XCTAssertEqual(Set(store.visibleFavorites().map(\.postID)), [4])
        XCTAssertEqual(saved.map(store.isShownInSafeMode), [false, false, false, true])
        // A restart keeps it, even when another device or a backup chose other servers meanwhile.
        try store.setSetting("selected_servers", value: "[\"other\"]")
        defaults.set("manga", forKey: "content_mode")
        let restored = AppEnvironment(database: database, browserPreferences: defaults, booru: store)
        XCTAssertTrue(restored.booruSafeMode)
        XCTAssertEqual(restored.mode, .manga)
        XCTAssertEqual(store.selectedServers.map(\.isSafebooru), [true])
        restored.booruSafeMode = false
        XCTAssertEqual(store.selectedServerIDs, ["other"], "Turning it off chooses the servers chosen before")
        XCTAssertEqual(Set(store.visibleFavorites().map(\.postID)), [1, 2, 3], "Without Safe Mode the chosen server's saved images show, whatever their rating")
        XCTAssertEqual(store.selectableServers.count, 2)
        restored.booruSafeMode = true
        XCTAssertEqual(store.servers.filter(\.isSafebooru).count, 1, "An existing Safebooru is reused")
        restored.resetModeSettings(booru: true)
        XCTAssertFalse(restored.booruSafeMode)
        XCTAssertEqual(store.selectedServerIDs, ["other"])
    }

    @MainActor func testManualServerQueriesSurviveWarmupPaginationAndRefresh() async throws {
        let defaults = ReaderPreferences.booruDefaults
        let previous = defaults.object(forKey: "booru.rating")
        defer { defaults.set(previous, forKey: "booru.rating") }
        defaults.set("explicit", forKey: "booru.rating") // Obsolete preferences have no effect.
        for engine in BooruEngine.allCases {
            let server = BooruServer(id: engine.rawValue, name: "Custom", baseURL: URL(string: "https://images.example")!, engine: engine)
            let source = LaunchBooruSource(nativeCounts: [server.id: 2])
            let warmup = LaunchFeedWarmup(manga: FixtureContentSource(), booru: source, thumbnail: { _, _ in })
            let query = "scenery  rating:custom -rating:other"
            _ = try await warmup.booruPage(server: server, query: query, sort: .latest)
            let loader = BooruFeedLoader()
            await loader.load(servers: [server], source: source, query: query, reset: true, startup: warmup, useLaunchPage: true)
            await loader.load(servers: [server], source: source, query: query, reset: false, startup: warmup)
            await loader.load(servers: [server], source: source, query: query, reset: true, startup: warmup)
            let requests = await source.requests
            XCTAssertEqual(requests.map(\.query), [query, query, query])
            XCTAssertEqual(requests.map(\.page), [0, 1, 0])
            let items = URLComponents(url: server.browsingURL(query: query), resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(items?.first { $0.name == "tags" }?.value, query)
        }
    }

    func testMediaRedirectsDropCredentialsWhileAPIRedirectsStayScoped() throws {
        let original = URL(string: "https://example.com/image")!
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: original)
        let response = try XCTUnwrap(HTTPURLResponse(url: original, statusCode: 302, httpVersion: nil, headerFields: nil))
        var redirected = URLRequest(url: URL(string: "https://cdn.example.net/image")!)
        redirected.setValue("clearance=private", forHTTPHeaderField: "Cookie")
        redirected.setValue("Basic private", forHTTPHeaderField: "Authorization")
        BooruRedirectPolicy().urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: redirected) { XCTAssertNil($0) }
        BooruRedirectPolicy(publicMedia: true).urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: redirected) {
            XCTAssertEqual($0?.url, redirected.url)
            XCTAssertNil($0?.value(forHTTPHeaderField: "Cookie"))
            XCTAssertNil($0?.value(forHTTPHeaderField: "Authorization"))
            XCTAssertEqual($0?.httpShouldHandleCookies, false)
        }
        redirected.url = URL(string: "http://cdn.example.net/image")!
        BooruRedirectPolicy(publicMedia: true).urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: redirected) { XCTAssertNil($0) }
    }

    func testCookieScopeAndProfileIsolation() throws {
        let cookie = try XCTUnwrap(HTTPCookie(properties: [.name: "clearance", .value: "fixture", .domain: ".example.com", .path: "/api", .secure: "TRUE"]))
        XCTAssertTrue(BooruBrowserSession.matches(cookie, url: URL(string: "https://sub.example.com/api/posts")!))
        XCTAssertFalse(BooruBrowserSession.matches(cookie, url: URL(string: "https://example.com/apiculture")!))
        XCTAssertFalse(BooruBrowserSession.matches(cookie, url: URL(string: "https://notexample.com/api")!))
        XCTAssertFalse(BooruBrowserSession.matches(cookie, url: URL(string: "http://example.com/api")!))
        XCTAssertFalse(BooruBrowserSession.matches(cookie, url: URL(string: "https://example.com.evil.test/api")!))
        XCTAssertEqual(BooruBrowserSession.identifier("danbooru"), BooruBrowserSession.identifier("danbooru"))
        XCTAssertNotEqual(BooruBrowserSession.identifier("danbooru"), BooruBrowserSession.identifier("gelbooru"))
    }

    @MainActor func testValidationCookiesReachOnlyTheirServerAndReset() async throws {
        let a = BooruServer(id: UUID().uuidString, name: "A", baseURL: URL(string: "https://example.com")!, engine: .danbooru)
        let b = BooruServer(id: UUID().uuidString, name: "B", baseURL: a.baseURL, engine: .danbooru)
        let cookie = try XCTUnwrap(HTTPCookie(properties: [.name: "clearance", .value: "fixture", .domain: "example.com", .path: "/", .secure: "TRUE"]))
        await BooruBrowserSession.dataStore(for: a).httpCookieStore.setCookie(cookie)
        let request = URLRequest(url: a.baseURL.appendingPathComponent("posts.json"))
        let authorized = await BooruBrowserSession.prepare(request, server: a)
        let isolated = await BooruBrowserSession.prepare(request, server: b)
        XCTAssertEqual(authorized.value(forHTTPHeaderField: "Cookie"), "clearance=fixture")
        XCTAssertNil(isolated.value(forHTTPHeaderField: "Cookie"))
        let nativeAgent = await BooruBrowserSession.nativeUserAgent()
        XCTAssertEqual(authorized.value(forHTTPHeaderField: "User-Agent"), nativeAgent)
        await BooruBrowserSession.reset(a)
        let reset = await BooruBrowserSession.prepare(request, server: a)
        XCTAssertNil(reset.value(forHTTPHeaderField: "Cookie"))
    }

    private var dan: BooruServer { .init(id: "test-dan", name: "Test", baseURL: URL(string: "https://example.com/booru")!, engine: .danbooru) }
    private func sample(_ server: BooruServer? = nil, tags: [String] = ["scenery", "mountain"]) -> BooruPost {
        BooruFixtureSource.post(101, server: server ?? dan, tags: tags)
    }

    func testServerValidationNormalizesAndRejectsUnsafeURLs() throws {
        XCTAssertEqual(try BooruServer.validatedURL(" EXAMPLE.com/booru/ ").absoluteString, "https://example.com/booru")
        XCTAssertEqual(try BooruServer.validatedURL("https://example.com/index.php").absoluteString, "https://example.com")
        for value in ["http://example.com", "https://me:secret@example.com", "file:///private", "https://example.com?api_key=secret", "https://example.com/#x", ""] {
            XCTAssertThrowsError(try BooruServer.validatedURL(value), value)
        }
    }

    func testAuthenticationAndQueryEncodingStayScopedToServer() throws {
        let credentials = BooruCredentials(account: "user+name", apiKey: "key&?secret")
        var server = dan
        let request = try BooruClient.request(server: server, path: "posts.json", items: [.init(name: "tags", value: "a&b -rating:e")], credentials: credentials)
        XCTAssertEqual(request.url?.path, "/booru/posts.json")
        XCTAssertFalse(request.url!.absoluteString.contains("secret"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Basic " + Data("user+name:key&?secret".utf8).base64EncodedString())
        XCTAssertEqual(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, "a&b -rating:e")
        server.engine = .gelbooru
        let gel = try BooruClient.request(server: server, path: "index.php", items: [], credentials: credentials)
        let items = URLComponents(url: gel.url!, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(items.first(where: { $0.name == "user_id" })?.value, "user+name")
        XCTAssertEqual(items.first(where: { $0.name == "api_key" })?.value, "key&?secret")
        XCTAssertNil(gel.value(forHTTPHeaderField: "Authorization"))
        XCTAssertFalse(server.pageURL(postID: 101).absoluteString.contains("secret"))
    }

    func testDanbooruAndLegacyMediaDecode() throws {
        let row: [String: Any] = ["id": 101, "tag_string": "scenery sample_artist", "tag_string_artist": "sample_artist", "image_width": 12000,
            "image_height": 9000, "file_url": "//cdn.example.com/movie.webm", "preview_file_url": "/preview.jpg", "large_file_url": "https://cdn.example.com/sample.jpg",
            "file_ext": "webm", "pool_ids": [77, 78], "score": 42, "rating": "s"]
        let post = try BooruDecoder.post(row, server: dan)
        XCTAssertTrue(post.isVideo)
        XCTAssertEqual(post.width, 12000)
        XCTAssertEqual(post.artists, ["sample_artist"])
        XCTAssertEqual(post.poolIDs, [77, 78])
        XCTAssertEqual(post.rating, "s")
        XCTAssertEqual(post.fileURL?.absoluteString, "https://cdn.example.com/movie.webm")
        var gel = dan; gel.engine = .gelbooru
        let old = try BooruDecoder.post(["id": "102", "file_url": "https://cdn.example.com/a.gif", "tags": "animated scenery", "score": NSNull(), "rating": "s"], server: gel)
        XCTAssertTrue(old.isAnimated)
        XCTAssertEqual(old.score, 0)
        XCTAssertEqual(old.rating, "g")
        XCTAssertNil(BooruDecoder.safeURL("javascript:alert(1)", base: dan.baseURL))
        XCTAssertNil(BooruDecoder.safeURL("https://user:password@example.com/a", base: dan.baseURL))
        XCTAssertNil(try BooruDecoder.post(["id": 111], server: dan).displayURL)
    }

    /// A self-hosted Danbooru-compatible server can build media URLs
    /// from the request it sees, so behind an HTTPS reverse proxy they arrive as http://.
    func testSelfHostedMediaBehindHTTPSProxyDecodesAndLinksToItsPage() throws {
        let server = BooruServer(name: "Self-hosted", baseURL: URL(string: "https://booru.example.org")!, engine: .danbooru)
        let file = "http://booru.example.org/api/media/1/file", thumb = "http://booru.example.org/api/media/1/thumbnail"
        let row: [String: Any] = ["id": 1, "created_at": "2026-11-09T14:39:55.231+00:00", "uploader_id": 1, "score": 0,
            "source": "https://example.com/source", "md5": "da99b7fefc70455414c60e02ba543af8", "last_comment_bumped_at": NSNull(),
            "rating": "s", "image_width": 1200, "image_height": 701, "tag_string": "art fire_emblem", "fav_count": 0, "file_ext": "jpg",
            "last_noted_at": NSNull(), "parent_id": NSNull(), "has_children": false, "approver_id": NSNull(),
            "tag_string_artist": "", "tag_string_meta": "", "is_deleted": false, "is_banned": false, "has_large": true,
            "file_url": file, "large_file_url": file, "preview_file_url": thumb,
            "media_asset": ["id": 1, "md5": "da99b7fefc70455414c60e02ba543af8", "file_ext": "jpg", "variants": [
                ["type": "180x180", "url": thumb, "width": 180, "height": 180, "file_ext": "webp"],
                ["type": "sample", "url": file, "width": 1200, "height": 701, "file_ext": "jpg"],
                ["type": "original", "url": file, "width": 1200, "height": 701, "file_ext": "jpg"]]]]
        let post = try BooruDecoder.post(row, server: server)
        XCTAssertEqual(post.previewURL?.absoluteString, "https://booru.example.org/api/media/1/thumbnail")
        XCTAssertEqual(post.viewerURL(original: false)?.absoluteString, "https://booru.example.org/api/media/1/file")
        XCTAssertEqual(post.fileURL?.absoluteString, "https://booru.example.org/api/media/1/file")
        XCTAssertEqual(server.pageURL(post: post).absoluteString, "https://booru.example.org/media/1")
        XCTAssertEqual(dan.pageURL(post: try BooruDecoder.post(["id": 5, "file_url": "https://cdn.example/a.jpg"], server: dan)),
                       dan.pageURL(postID: 5))
        // Relative paths resolve against the server; plain HTTP elsewhere, or on another port, stays rejected.
        let relative = try BooruDecoder.post(["id": 2, "file_url": "/api/media/2/file", "preview_file_url": NSNull(),
            "large_file_url": "", "media_asset": ["variants": [["type": "180x180", "url": "/api/media/2/thumbnail"]]]], server: server)
        XCTAssertEqual(relative.previewURL?.absoluteString, "https://booru.example.org/api/media/2/thumbnail")
        XCTAssertEqual(relative.viewerURL(original: false)?.absoluteString, "https://booru.example.org/api/media/2/file")
        XCTAssertNil(BooruDecoder.safeURL("http://cdn.example.com/a.jpg", base: server.baseURL))
        XCTAssertNil(BooruDecoder.safeURL("http://booru.example.org:8000/api/media/1/file", base: server.baseURL))
    }

    func testLowQualityPreservesOriginalAndAnimationAndDecodesCategoryMetadata() throws {
        let post = try BooruDecoder.post(["id": 42, "file_url": "https://cdn.example/original.png", "file_ext": "png",
            "large_file_url": "https://cdn.example/sample.jpg",
            "tag_string": "sky author series hero", "tag_string_artist": "author", "tag_string_copyright": "series", "tag_string_character": "hero",
            "media_asset": ["variants": [["type": "720x720", "url": "https://cdn.example/small.webp"], ["type": "sample", "url": "https://cdn.example/viewing.jpg"]]]], server: dan)
        XCTAssertEqual(post.viewerURL(.low)?.lastPathComponent, "small.webp")
        XCTAssertEqual(post.viewerURL(.automatic)?.lastPathComponent, "viewing.jpg")
        XCTAssertEqual(post.viewerURL(.original)?.lastPathComponent, "original.png")
        XCTAssertEqual(post.tagCategories, ["author": 1, "series": 3, "hero": 4])
        var animated = post; animated.fileExtension = "gif"
        for quality in BooruImageQuality.allCases { XCTAssertEqual(animated.viewerURL(quality), post.fileURL, "\(quality)") }
        let staticWebP = try BooruDecoder.post(["id": 43, "file_ext": "webp", "file_url": "https://cdn.example/original.webp",
            "media_asset": ["variants": [["type": "full", "url": "https://cdn.example/full.jpg"]]]], server: dan)
        XCTAssertFalse(staticWebP.isAnimated)
        XCTAssertEqual(staticWebP.viewerURL(.automatic)?.lastPathComponent, "full.jpg", "with no sample, the full-size copy")
        XCTAssertEqual(staticWebP.viewerURL(.highest)?.lastPathComponent, "full.jpg")
        XCTAssertEqual(staticWebP.viewerURL(.original)?.lastPathComponent, "original.webp")
        var fallback = post; fallback.reducedDataURL = nil
        XCTAssertEqual(fallback.viewerURL(.low), post.sampleURL)
        fallback.sampleURL = nil
        XCTAssertEqual(fallback.viewerURL(.low), post.fileURL)
    }

    /// Each Image Quality level picks the size Boorusama's levels pick, per site kind, with fallbacks.
    func testImageQualityPicksEachSitesSizes() throws {
        let cdn = "https://cdn.example/"
        func dan(_ ext: String, full: Bool) throws -> BooruPost {
            var variants: [[String: Any]] = [["type": "180x180", "url": cdn + "180.jpg"], ["type": "360x360", "url": cdn + "360.webp"],
                                             ["type": "720x720", "url": cdn + "720.webp"], ["type": "sample", "url": cdn + "sample.jpg"],
                                             ["type": "original", "url": cdn + "original." + ext]]
            if full { variants.append(["type": "full", "url": cdn + "full.webp"]) }
            return try BooruDecoder.post(["id": 1, "file_ext": ext, "file_url": cdn + "original." + ext, "large_file_url": cdn + "sample.jpg",
                                          "preview_file_url": cdn + "180.jpg", "media_asset": ["variants": variants]], server: self.dan)
        }
        func names(_ post: BooruPost, _ pick: (BooruPost, BooruImageQuality) -> URL?) -> [String] {
            BooruImageQuality.allCases.map { pick(post, $0)?.lastPathComponent ?? "-" }
        }
        // Levels in order: automatic, low, high, highest, original.
        let jpeg = try dan("jpg", full: false), png = try dan("png", full: true)
        XCTAssertEqual(names(jpeg) { $0.viewerURL($1) }, ["sample.jpg", "720.webp", "sample.jpg", "original.jpg", "original.jpg"])
        XCTAssertEqual(names(png) { $0.viewerURL($1) }, ["sample.jpg", "720.webp", "full.webp", "full.webp", "original.png"])
        XCTAssertEqual(names(jpeg) { $0.thumbnailURL($1) }, ["720.webp", "360.webp", "720.webp", "sample.jpg", "original.jpg"])
        XCTAssertEqual(jpeg.previewURL?.lastPathComponent, "180.jpg")

        // Moebooru: jpeg_url is the full-size JPEG (the original itself for a JPEG post), never the default.
        let moe = BooruServer(id: "moe", name: "Moe", baseURL: URL(string: "https://moe.example")!, engine: .moebooru)
        let moePNG = try BooruDecoder.post(["id": 2, "file_ext": "png", "file_url": cdn + "file.png", "jpeg_url": cdn + "jpeg.jpg",
                                            "sample_url": cdn + "sample.jpg", "preview_url": cdn + "preview.jpg"], server: moe)
        XCTAssertEqual(names(moePNG) { $0.viewerURL($1) }, ["sample.jpg", "sample.jpg", "jpeg.jpg", "jpeg.jpg", "file.png"])
        XCTAssertEqual(names(moePNG) { $0.thumbnailURL($1) }, ["preview.jpg", "preview.jpg", "sample.jpg", "jpeg.jpg", "jpeg.jpg"])
        let moeJPEG = try BooruDecoder.post(["id": 3, "file_ext": "jpg", "file_url": cdn + "file.jpg", "jpeg_url": cdn + "file.jpg",
                                             "sample_url": cdn + "sample.jpg", "preview_url": cdn + "preview.jpg"], server: moe)
        XCTAssertEqual(moeJPEG.viewerURL(.automatic)?.lastPathComponent, "sample.jpg", "the default no longer loads the original")
        XCTAssertEqual(moeJPEG.viewerURL(.high)?.lastPathComponent, "file.jpg")

        // Gelbooru: a sample when the site made one; an empty sample_url falls back to the file.
        let gel = BooruServer(id: "gel", name: "Gel", baseURL: URL(string: "https://gel.example")!, engine: .gelbooru)
        let sampled = try BooruDecoder.post(["id": 4, "file_url": cdn + "file.png", "sample_url": cdn + "sample.jpg", "preview_url": cdn + "preview.jpg", "sample": 1], server: gel)
        XCTAssertNil(sampled.imageVariants)
        XCTAssertEqual(names(sampled) { $0.viewerURL($1) }, ["sample.jpg", "sample.jpg", "sample.jpg", "file.png", "file.png"])
        XCTAssertEqual(names(sampled) { $0.thumbnailURL($1) }, ["preview.jpg", "preview.jpg", "sample.jpg", "file.png", "file.png"])
        let unsampled = try BooruDecoder.post(["id": 5, "file_url": cdn + "file.jpg", "sample_url": "", "preview_url": cdn + "preview.jpg", "sample": 0], server: gel)
        XCTAssertEqual(names(unsampled) { $0.viewerURL($1) }, ["file.jpg", "file.jpg", "file.jpg", "file.jpg", "file.jpg"])
        XCTAssertEqual(names(unsampled) { $0.thumbnailURL($1) }, ["preview.jpg", "preview.jpg", "file.jpg", "file.jpg", "file.jpg"])

        // Videos keep their file in the viewer and a still preview in the grid at every level.
        var video = sampled; video.fileExtension = "mp4"
        XCTAssertEqual(Set(BooruImageQuality.allCases.map { video.viewerURL($0) }), [video.fileURL])
        XCTAssertEqual(Set(BooruImageQuality.allCases.map { video.thumbnailURL($0) }), [video.previewURL])

        // Images saved before the variants were kept carry on as they were, and survive a backup.
        var legacy = moePNG; legacy.imageVariants = nil
        XCTAssertEqual(legacy.viewerURL(.highest), legacy.fileURL)
        let restored = try JSONDecoder().decode(BooruPost.self, from: JSONEncoder().encode(png))
        XCTAssertEqual(restored.imageVariants, png.imageVariants)
        // A copy filed under another server (sync, backups) leaves the sizes out, as it leaves the reduced
        // and animation fields: it still shows the sample, and Highest the original.
        let moved = png.onServer("other")
        XCTAssertEqual(moved.viewerURL(.automatic), png.viewerURL(.automatic))
        XCTAssertEqual(moved.viewerURL(.highest), png.fileURL)
    }

    func testImageQualityMigratesTheTwoOldSwitches() throws {
        let suite = "work.nextline.tegnal.image-quality-tests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite)); defer { defaults.removePersistentDomain(forName: suite) }
        func migrated(original: Bool?, reduced: Bool?, existing: BooruImageQuality? = nil) -> BooruImageQuality {
            defaults.removePersistentDomain(forName: suite)
            if let original { defaults.set(original, forKey: "booru.original") }
            if let reduced { defaults.set(reduced, forKey: "booru.reducedData") }
            if let existing { defaults.set(existing.rawValue, forKey: BooruImageQuality.viewerKey) }
            BooruImageQuality.migrate(defaults)
            XCTAssertNil(defaults.object(forKey: "booru.original")); XCTAssertNil(defaults.object(forKey: "booru.reducedData"))
            return BooruImageQuality.stored(BooruImageQuality.viewerKey, in: defaults)
        }
        XCTAssertEqual(migrated(original: true, reduced: true), .original)
        XCTAssertEqual(migrated(original: true, reduced: nil), .original)
        XCTAssertEqual(migrated(original: false, reduced: true), .low)
        XCTAssertEqual(migrated(original: false, reduced: false), .automatic)
        XCTAssertNil(defaults.string(forKey: BooruImageQuality.viewerKey), "off and off keeps the default, unstored")
        XCTAssertEqual(migrated(original: nil, reduced: nil), .automatic)
        XCTAssertEqual(migrated(original: true, reduced: nil, existing: .high), .high, "a choice already made stays")
        XCTAssertEqual(BooruImageQuality.stored(BooruImageQuality.thumbnailKey, in: defaults), .automatic)
        defaults.set("bogus", forKey: BooruImageQuality.thumbnailKey)
        XCTAssertEqual(BooruImageQuality.stored(BooruImageQuality.thumbnailKey, in: defaults), .automatic)
    }

    func testUgoiraUsesConvertedVideoAndRefreshesOlderSavedZIPPosts() async throws {
        let row: [String: Any] = ["id": 101, "file_ext": "zip", "tag_string": "ugoira animated",
            "file_url": "https://cdn.example.com/original.zip", "jpeg_url": "https://cdn.example.com/still.jpg",
            "media_asset": ["variants": [
                ["type": "720x720", "url": "https://cdn.example.com/thumb.webp", "file_ext": "webp"],
                ["type": "sample", "url": "https://cdn.example.com/converted", "file_ext": "webm"]]]]
        let post = try BooruDecoder.post(row, server: dan)
        XCTAssertTrue(post.isVideo); XCTAssertTrue(post.isAnimated)
        for original in [false, true] {
            XCTAssertEqual(post.viewerURL(original ? .original : .low)?.lastPathComponent, "converted")
        }
        XCTAssertEqual(post.fileURL?.pathExtension, "zip", "Downloading the original must still retain the archive")
        let restored = try JSONDecoder().decode(BooruPost.self, from: JSONEncoder().encode(post))
        XCTAssertEqual(restored.animationVideoURL, post.animationVideoURL)
        var legacyRow = row; legacyRow["media_asset"] = nil; legacyRow["large_file_url"] = "https://cdn.example.com/legacy.webm"
        XCTAssertEqual(try BooruDecoder.post(legacyRow, server: dan).viewerURL(original: true)?.lastPathComponent, "legacy.webm")
        var older = post; older.animationVideoURL = nil
        XCTAssertNil(older.viewerURL(original: true), "Never hand a ZIP or a still preview to the animation renderer")
        var savedJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(older)) as? [String: Any])
        savedJSON.removeValue(forKey: "animationVideoURL")
        let saved = try JSONDecoder().decode(BooruPost.self, from: JSONSerialization.data(withJSONObject: savedJSON))
        let body = String(data: try JSONSerialization.data(withJSONObject: row), encoding: .utf8)!
        let client = mocked { request in
            XCTAssertEqual(request.url?.path, "/booru/posts/101.json")
            return (200, body)
        }
        let resolved = try await client.details(server: dan, post: saved)
        XCTAssertEqual(resolved.viewerURL(original: false), post.animationVideoURL)
    }

    func testAutocompleteUsesEachSitesTagServiceAndCanonicalValues() async throws {
        let sites: [(BooruServer, String)] = [
            (dan, "danbooru"),
            (.init(id: "gel", name: "Gelbooru", baseURL: URL(string: "https://gelbooru.com")!, engine: .gelbooru), "gelbooru"),
            (.init(id: "safe", name: "Safebooru", baseURL: URL(string: "https://safebooru.org")!, engine: .gelbooru), "safebooru"),
            (.init(id: "old", name: "Old", baseURL: URL(string: "https://old.example")!, engine: .oldGelbooru), "old"),
            (.init(id: "moe", name: "Moe", baseURL: URL(string: "https://moe.example")!, engine: .moebooru), "moebooru")]
        for (server, kind) in sites {
            let client = mocked { request in
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
                func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
                switch kind {
                case "danbooru":
                    XCTAssertEqual(request.url?.path, "/booru/autocomplete.json")
                    XCTAssertEqual(value("search[type]"), "tag_query"); XCTAssertEqual(value("search[query]"), "miku")
                    return (200, #"[{"type":"tag-word","value":"hatsune_miku","label":"Miku","category":4,"post_count":1234},{"type":"tag","value":"highres","category":5,"post_count":100}]"#)
                case "moebooru":
                    XCTAssertEqual(request.url?.path, "/tag/autocomplete_name.json"); XCTAssertEqual(value("term"), "miku")
                    return (200, #"["hatsune_miku","miku_day"]"#)
                case "gelbooru":
                    XCTAssertEqual(value("page"), "autocomplete2"); XCTAssertEqual(value("term"), "miku")
                    XCTAssertNil(value("api_key"))
                default:
                    XCTAssertEqual(request.url?.path, "/autocomplete.php"); XCTAssertEqual(value("q"), "miku")
                }
                return (200, #"[{"label":"hatsune miku (1,234)","value":"hatsune_miku"},{"label":"miku day (100)","value":"miku_day"}]"#)
            }
            let tags = try await client.suggestions(server: server, token: "miku")
            XCTAssertEqual(tags.count, 2)
            XCTAssertEqual(tags.first?.name, "hatsune_miku", "A canonical or alias match need not start with the typed prefix")
            if kind != "moebooru" { XCTAssertEqual(tags.first?.count, 1234) }
            if kind == "danbooru" { XCTAssertTrue(tags[1].isMetadata) }
        }
    }

    func testAutocompleteFallsBackToTagIndexesWithoutHidingServiceErrors() async throws {
        for engine in BooruEngine.allCases {
            let server = BooruServer(id: engine.rawValue, name: "Test", baseURL: URL(string: "https://tags.example")!, engine: engine)
            var primaryRequests = 0
            let client = mocked { request in
                let parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
                let query = Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
                if request.url!.path.contains("autocomplete") { primaryRequests += 1; return (404, "{}") }
                let pattern: String
                switch engine {
                case .danbooru: pattern = query["search[name_matches]"] ?? ""
                case .moebooru: pattern = query["name"] ?? ""
                case .gelbooru: pattern = query["name_pattern"] ?? ""
                case .oldGelbooru: pattern = query["tags"] ?? ""; XCTAssertEqual(query["page"], "tags")
                }
                XCTAssertTrue(pattern.hasPrefix(engine == .gelbooru ? "%" : "*"))
                XCTAssertTrue(pattern.hasSuffix(engine == .gelbooru ? "%" : "*"))
                let name = pattern.contains("sky") ? "blue_sky" : "hatsune_miku"
                if engine == .oldGelbooru { return (200, "<html><table><tr><td><a href='index.php?page=post&amp;s=list&amp;tags=\(name)'>\(name)</a></td><td>1234</td></tr></table></html>") }
                return (200, "[{\"name\":\"\(name)\",\"count\":1234}]")
            }
            let first = try await client.suggestions(server: server, token: "miku")
            let second = try await client.suggestions(server: server, token: "sky")
            XCTAssertEqual(first.first?.name, "hatsune_miku")
            XCTAssertEqual(second.first?.name, "blue_sky")
            XCTAssertEqual(primaryRequests, 1, "Do not re-probe a missing endpoint on every keystroke")
        }
        for status in [401, 403, 429, 500] {
            var requests = 0
            let client = mocked { _ in requests += 1; return (status, "{}") }
            do { _ = try await client.suggestions(server: dan, token: "miku"); XCTFail("Service failure must not become an empty tag list") }
            catch { XCTAssertTrue(error is BooruError) }
            XCTAssertEqual(requests, 1)
        }
    }

    func testAutocompleteMergePreservesRankingAndPartialFailures() async {
        let servers = ["slow", "fast", "blocked"].map { BooruServer(id: $0, name: $0, baseURL: URL(string: "https://\($0).example")!, engine: .danbooru) }
        let result = await BooruTagSuggestionSearch.load(servers: servers, source: AutocompleteBooruSource(), token: "miku")
        XCTAssertEqual(result.tags.map(\.name), ["hatsune_miku", "cloud", "very_popular"])
        XCTAssertEqual(result.responses.map(\.server.id), ["slow", "fast", "blocked"])
        XCTAssertTrue(result.error?.contains("blocked") == true)
        XCTAssertEqual(result.responses.filter { $0.error != nil }.count, 1)
    }

    func testJSONEnvelopesXMLAndEmptyResponses() throws {
        let json = Data(#"{"@attributes":{"count":1},"post":[{"id":"9"}]}"#.utf8)
        XCTAssertEqual(try BooruDecoder.rows(json, key: "post").count, 1)
        XCTAssertEqual(try BooruDecoder.rows(Data(#"{"@attributes":{"count":0}}"#.utf8), key: "post").count, 0)
        let xml = Data(#"<?xml version="1.0"?><tags><tag name="landscape" count="123" type="0" id="1"/></tags>"#.utf8)
        let tags = try BooruDecoder.rows(xml, key: "tag")
        XCTAssertEqual(tags.first?["name"] as? String, "landscape")
        XCTAssertEqual(try BooruDecoder.rows(Data("<notes type='array'/>".utf8), key: "note").count, 0)
        for body in ["<html><body>Sign in</body></html>", "{\"success\":false}", "{\"error\":\"unauthorized\"}", "garbage"] {
            XCTAssertThrowsError(try BooruDecoder.rows(Data(body.utf8), key: "post"))
        }
    }

    func testNotesStripMarkupAndInactiveNotes() throws {
        let notes = try BooruDecoder.rows(Data("<notes><note id='1' x='10' y='20' width='300' height='90' is_active='true'><body>Hello &amp; &lt;b&gt;world&lt;/b&gt;</body></note></notes>".utf8), key: "note").compactMap(BooruDecoder.note)
        XCTAssertEqual(notes.first?.body, "Hello & world")
        XCTAssertEqual(notes.first?.width, 300)
        XCTAssertNil(BooruDecoder.note(["id": 2, "body": "old", "is_active": false]))
        XCTAssertNil(BooruDecoder.note(["id": 2, "body": "old", "is_active": "0"]))
        let html = Data("<html><section id='notes'><article data-x='20' data-y='30' data-width='40' data-height='50' data-body='&lt;b&gt;Hello&lt;/b&gt; &amp; world'></article></section></html>".utf8)
        XCTAssertEqual(try BooruHTML.notes(html).first?.body, "Hello & world")
    }

    func testGelbooruPoolParsingPreservesSequence() throws {
        let list = Data("<html><a href='index.php?page=pool&amp;s=show&amp;id=77'>Mountain &amp; sky</a><a href='index.php?page=pool&amp;s=show&amp;id=77'>duplicate</a></html>".utf8)
        XCTAssertEqual(try BooruHTML.pools(list), [.init(id: 77, name: "Mountain & sky", count: 0)])
        let detail = Data("<html><span id='p103'></span><article id=\"p101\"></article><span id='p103'></span></html>".utf8)
        XCTAssertEqual(try BooruHTML.postIDs(detail), [103, 101])
        XCTAssertThrowsError(try BooruHTML.postIDs(Data("<html>Just a moment...</html>".utf8)))
        let pagination = Data("<html><a href='?page=pool&amp;s=show&amp;id=77&amp;pid=90'>3</a><a href='?page=pool&amp;s=show&amp;id=77&amp;pid=45'>2</a></html>".utf8)
        XCTAssertEqual(try BooruHTML.nextPoolOffset(pagination, after: 0), 45)
        XCTAssertNil(try BooruHTML.nextPoolOffset(detail, after: 0))
        XCTAssertEqual(BooruHTML.attributes("data-body=\"It's a note\" data-x='4'")["data-body"], "It's a note")
    }

    func testAutocompletePreservesTermsAndNegation() throws {
        let completion = try XCTUnwrap(BooruCompletion("rating:g  -sC"))
        XCTAssertEqual(completion.token, "sc")
        XCTAssertEqual(completion.inserting("scenery"), "rating:g  -scenery ")
        XCTAssertNil(BooruCompletion("scenery "))
        XCTAssertNil(BooruCompletion("rating:g"))
    }

    func testBlacklistAndExceptionsWildcardsRatings() {
        let post = sample(tags: ["mountain", "scenery", "sample_artist"])
        XCTAssertTrue(BooruBlacklist("mountain\ncity").contains(post))
        XCTAssertFalse(BooruBlacklist("mountain city").contains(post))
        XCTAssertTrue(BooruBlacklist("mountain -city").contains(post))
        XCTAssertFalse(BooruBlacklist("mountain -scenery").contains(post))
        XCTAssertTrue(BooruBlacklist("sample_*").contains(post))
        XCTAssertTrue(BooruBlacklist("rating:general").contains(post))
        XCTAssertFalse(BooruBlacklist("rating:explicit").contains(post))
        XCTAssertTrue(BooruBlacklist("id:101").contains(post))
        XCTAssertFalse(BooruBlacklist("\n# comment\n").contains(post))
    }

    func testPersistentLibrarySeparatesSitesAndManga() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("booru.sqlite").path
        let store = try BooruStore(path: path)
        let first = BooruServer.presets[0], second = BooruServer.presets[1]
        try store.saveServer(first); try store.saveServer(second)
        try store.toggleFavorite(sample(first))
        try store.toggleFavorite(sample(second))
        try store.recordSearch("scenery", serverID: first.id)
        try store.toggleTag("artist_a", serverID: first.id, kind: "artist")
        try store.toggleTag("mountain", serverID: first.id)
        try store.setBlacklist("city", serverID: first.id)
        try store.select(second)
        let manga = try AppDatabase.inMemory()
        _ = try manga.upsertWork(galleryId: 101, title: "Manga only")
        let restored = try BooruStore(path: path)
        XCTAssertEqual(restored.selectedServerID, second.id)
        XCTAssertEqual(restored.favorites(serverID: first.id).count, 1)
        XCTAssertEqual(restored.favorites(serverID: second.id).count, 1)
        XCTAssertEqual(restored.savedTags(serverID: first.id, kind: "artist"), ["artist_a"])
        XCTAssertEqual(restored.savedTags(serverID: second.id, kind: "artist"), [])
        XCTAssertEqual(restored.history(serverID: second.id), [])
        XCTAssertEqual(restored.blacklist(serverID: second.id), "")
        try restored.toggleFavorite(sample(first))
        XCTAssertEqual(restored.favorites(serverID: first.id).count, 0)
        XCTAssertEqual(restored.favorites(serverID: second.id).count, 1)
        XCTAssertEqual(try manga.listWorks().first?.title, "Manga only")
        XCTAssertEqual(try manga.listArtists().count, 0)
    }

    func testHistoryDeduplicatesCapsAndClearsPerServer() throws {
        let store = try BooruStore()
        for n in 0..<505 { try store.recordSearch("tag_\(n)", serverID: "a") }
        try store.recordSearch("tag_20", serverID: "a")
        try store.recordSearch("other", serverID: "b")
        XCTAssertEqual(store.history(serverID: "a").count, 500)
        XCTAssertEqual(store.history(serverID: "a").first, "tag_20")
        try store.clearHistory(serverID: "a")
        XCTAssertEqual(store.history(serverID: "a"), [])
        XCTAssertEqual(store.history(serverID: "b"), ["other"])
    }

    func testDuplicateServerRejectedAndModePersistsSeparately() throws {
        let store = try BooruStore()
        let existing = BooruServer.presets[0]
        try store.saveServer(existing)
        XCTAssertThrowsError(try store.saveServer(.init(name: "Duplicate", baseURL: existing.baseURL, engine: existing.engine)))
        let suite = "booru-mode-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let db = try AppDatabase.inMemory()
        let env = AppEnvironment(database: db, browserPreferences: defaults, booru: store)
        XCTAssertEqual(env.mode, .booru)
        env.mode = .manga
        XCTAssertEqual(AppEnvironment(database: db, browserPreferences: defaults, booru: store).mode, .manga)
        XCTAssertFalse(env.useEmbeddedBrowser)
    }

    func testEngineRequestsPaginationAndPoolOrder() async throws {
        for engine in BooruEngine.allCases where engine != .oldGelbooru {
            var server = dan; server.id = UUID().uuidString; server.engine = engine
            let client = mocked { request in
                let url = request.url!
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
                if engine == .gelbooru {
                    XCTAssertEqual(items.first { $0.name == "pid" }?.value, "1")
                    XCTAssertEqual(items.first { $0.name == "s" }?.value, "post")
                } else { XCTAssertEqual(items.first { $0.name == "page" }?.value, "2") }
                XCTAssertEqual(items.first { $0.name == "tags" }?.value, "scenery")
                return (200, "[]")
            }
            let batch = try await client.posts(server: server, query: "scenery", page: 1)
            XCTAssertFalse(batch.hasMore)
        }
        let client = mocked { request in
            XCTAssertEqual(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "tags" }?.value, "ordpool:77")
            return (200, "[]")
        }
        _ = try await client.poolPosts(server: dan, poolID: 77, page: 0)
    }

    func testServer500RetryPreservesExactSearchAndOmitsOnlyProjection() async throws {
        var calls = 0
        let client = mocked { request in
            calls += 1
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            XCTAssertEqual(items.first { $0.name == "tags" }?.value, "landscape order:score rating:general")
            XCTAssertEqual(items.first { $0.name == "page" }?.value, "1")
            if calls == 1 {
                XCTAssertNotNil(items.first { $0.name == "only" })
                return (500, "{}")
            }
            XCTAssertNil(items.first { $0.name == "only" })
            return (200, "[{\"id\":41,\"score\":999,\"file_url\":\"https://cdn.example.com/a.jpg\"}]")
        }
        let batch = try await client.posts(server: dan, query: "landscape order:score rating:general", page: 0)
        XCTAssertEqual(calls, 2); XCTAssertEqual(batch.posts.map(\.postID), [41])
    }
    func testPersistent500DoesNotAddHiddenScoreOrRatingTags() async throws {
        var calls = 0
        let client = mocked { request in
            calls += 1
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            XCTAssertEqual(items.first { $0.name == "tags" }?.value, "scenery order:score")
            return (500, "{}")
        }
        do {
            _ = try await client.posts(server: dan, query: "scenery order:score", page: 0)
            XCTFail("Expected the server failure to remain visible")
        } catch BooruError.unavailable(500) { } catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertEqual(calls, 2, "Bounded retry; never append hidden filters or repeat indefinitely")
    }

    func testOldGelbooruUsesHTMLAndTwentyPostOffsets() async throws {
        var server = dan; server.engine = .oldGelbooru
        let client = mocked { request in
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            XCTAssertEqual(items.first { $0.name == "pid" }?.value, "40")
            XCTAssertEqual(items.first { $0.name == "page" }?.value, "post")
            XCTAssertEqual(items.first { $0.name == "s" }?.value, "list")
            return (200, "<html><span class='thumb'><a id='p9'><img src='/thumb.jpg' title='scenery score:3 rating:safe'></a></span></html>")
        }
        let batch = try await client.posts(server: server, query: "scenery", page: 2)
        XCTAssertEqual(batch.posts.first?.postID, 9)
        XCTAssertFalse(batch.hasMore)
    }

    func testGelbooruPublicGalleryFallbackUsesActualNextOffset() async throws {
        var server = dan; server.engine = .gelbooru
        let client = mocked { request in
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            if items.first(where: { $0.name == "page" })?.value == "dapi" { return (401, "API key required") }
            let offset = items.first { $0.name == "pid" }?.value
            if offset == nil {
                return (200, "<html><article><a id='p11'><img src='/thumb.jpg' title='scenery score:3 rating:general'></a></article><a href='?page=post&amp;s=list&amp;pid=42'>Next</a></html>")
            }
            XCTAssertEqual(offset, "42")
            return (200, "<html><article><a id='p12'><img src='/thumb2.jpg' title='scenery score:2 rating:general'></a></article></html>")
        }
        let first = try await client.posts(server: server, query: "scenery", page: 0)
        XCTAssertEqual(first.posts.map(\.postID), [11]); XCTAssertTrue(first.hasMore)
        let second = try await client.posts(server: server, query: "scenery", page: 1)
        XCTAssertEqual(second.posts.map(\.postID), [12]); XCTAssertFalse(second.hasMore)
    }

    func testAuthRateLimitAndHTMLFailuresRemainActionable() async throws {
        for status in [401, 403, 429, 500] {
            let client = mocked { _ in (status, "{}") }
            do { _ = try await client.posts(server: dan, query: "", page: 0); XCTFail("Expected error") }
            catch let error as BooruError {
                switch (status, error) { case (401, .authentication), (403, .validationRequired), (429, .rateLimited), (500, .unavailable(500)): break
                default: XCTFail("Wrong error") }
            }
        }
        let client = mocked { _ in (200, "<html>Login required</html>") }
        do { _ = try await client.posts(server: dan, query: "", page: 0); XCTFail("Expected invalid response") }
        catch { XCTAssertTrue(error is BooruError) }
    }

    func testPoolListReadsKnownEmptyCountsAndPostLinksKeepOrder() throws {
        let html = Data("""
        <html><table><tr><td><a href='?page=pool&amp;s=show&amp;id=746'>Empty</a></td><td>Creator</td><td>0</td></tr>
        <tr><td><a href='?page=pool&amp;s=show&amp;id=685'>Pages</a></td><td>Creator</td><td>7</td></tr></table></html>
        """.utf8)
        let pools = try BooruHTML.pools(html)
        XCTAssertTrue(pools.allSatisfy(\.hasKnownCount))
        XCTAssertEqual(pools.filter { !$0.hasKnownCount || $0.count > 0 }.map(\.id), [685])
        let posts = Data("<html><span id='p30'><a href='?page=post&amp;s=view&amp;id=30'>one</a></span><a href='?page=post&amp;s=view&amp;id=10'>two</a><a href='?page=pool&amp;s=show&amp;id=9'>unrelated</a></html>".utf8)
        XCTAssertEqual(try BooruHTML.postIDs(posts), [30, 10])
    }

    func testDirectPoolLookupDoesNotExposeAnEmptyPool() async throws {
        var server = dan; server.engine = .gelbooru
        let client = mocked { _ in (200, "<html><div id='pool-show'>Empty pool</div></html>") }
        let pools = try await client.pools(server: server, query: "746", page: 0)
        XCTAssertTrue(pools.isEmpty)
    }

    func testPoolUsesPublicPostWhenAPIHasNoRow() async throws {
        var server = dan; server.engine = .gelbooru
        let client = mocked { request in
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            switch items.first(where: { $0.name == "page" })?.value {
            case "pool": return (200, "<html><a href='?page=post&amp;s=view&amp;id=17'>page</a></html>")
            case "dapi": return (200, "[]")
            default: return (200, "<html><img id='image' src='https://images.example/page.png'></html>")
            }
        }
        let batch = try await client.poolPosts(server: server, poolID: 5, page: 0)
        XCTAssertEqual(batch.posts.map(\.postID), [17])
        XCTAssertNotNil(batch.posts.first?.fileURL)
    }

    func testLiveSafebooruPoolLoadsAllSevenPagesInOrder() async throws {
        guard ProcessInfo.processInfo.environment["TEGNAL_BOORU_LIVE_TESTS"] == "1" else { throw XCTSkip("Opt-in network test") }
        let server = BooruServer.presets[2]
        let pools = try await BooruClient.shared.pools(server: server, query: "", page: 0)
        XCTAssertEqual(pools.first { $0.id == 685 }?.count, 7)
        let batch = try await BooruClient.shared.poolPosts(server: server, poolID: 685, page: 0)
        XCTAssertEqual(batch.posts.map(\.postID), [4455261, 4378770, 3776896, 416533, 4378768, 4583271, 3776895])
        XCTAssertTrue(batch.posts.allSatisfy { $0.fileURL != nil && $0.previewURL != nil })
        XCTAssertFalse(batch.hasMore)
    }

    func testLegacyWholePoolIsPagedLocallyWithoutDuplicates() async throws {
        var server = dan; server.engine = .gelbooru; server.id = UUID().uuidString
        let client = mocked { request in
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            if items.first(where: { $0.name == "page" })?.value == "pool" {
                XCTAssertNil(items.first(where: { $0.name == "api_key" }))
                return (200, "<html>" + (1...42).map { "<span id='p\($0)'></span>" }.joined() + "</html>")
            }
            let id = items.first(where: { $0.name == "id" })!.value!
            return (200, "[{\"id\":\(id)}]")
        }
        let first = try await client.poolPosts(server: server, poolID: 7, page: 0)
        XCTAssertEqual(first.posts.count, 40)
        XCTAssertTrue(first.hasMore)
        let second = try await client.poolPosts(server: server, poolID: 7, page: 1)
        XCTAssertEqual(second.posts.map(\.postID), [41, 42])
        XCTAssertFalse(second.hasMore)
    }

    @MainActor func testNewSearchRetainsPaginationWhenFirstPageMatchesPreviousFeed() async {
        let loader = BooruFeedLoader(), server = BooruServer.presets[0], source = BooruFixtureSource()
        await loader.load(server: server, source: source, query: "", reset: true)
        await loader.load(server: server, source: source, query: "scenery", reset: true)
        XCTAssertTrue(loader.hasMore)
        await loader.load(server: server, source: source, query: "scenery", reset: false)
        XCTAssertEqual(loader.posts.map(\.postID), [101, 102, 103])
        XCTAssertFalse(loader.hasMore)
    }

    @MainActor func testFeedProjectionTracksPaginationAndBlacklistEdits() async {
        let loader = BooruFeedLoader(), server = BooruServer.presets[0], source = BooruFixtureSource()
        loader.setBlacklists([server.id: "id:101"])
        await loader.load(server: server, source: source, query: "", reset: true)
        XCTAssertEqual(loader.visiblePosts, loader.posts.filter { $0.postID != 101 })
        await loader.load(server: server, source: source, query: "", reset: false)
        XCTAssertEqual(loader.visiblePosts.map(\.postID), [102, 103])
        loader.setBlacklists([server.id: "id:102\nid:103"])
        XCTAssertEqual(loader.visiblePosts.map(\.postID), [101])
        loader.setBlacklists([:])
        XCTAssertEqual(loader.visiblePosts, loader.posts)
    }
    @MainActor func testStaleSearchCannotReplaceNewerResults() async {
        let source = DelayedBooruSource()
        let loader = BooruFeedLoader()
        let server = dan
        let old = Task { await loader.load(server: server, source: source, query: "slow", reset: true) }
        try? await Task.sleep(for: .milliseconds(30))
        await loader.load(server: server, source: source, query: "fast", reset: true)
        await old.value
        XCTAssertEqual(loader.posts.map(\.postID), [2])
        XCTAssertFalse(loader.loading)
    }

    func testLiveSafebooruAPIAndAutocomplete() async throws {
        guard ProcessInfo.processInfo.environment["TEGNAL_BOORU_LIVE_TESTS"] == "1" else { throw XCTSkip("Opt-in network test") }
        let server = BooruServer.presets[2]
        let batch = try await BooruClient.shared.posts(server: server, query: "scenery", page: 0)
        XCTAssertFalse(batch.posts.isEmpty)
        XCTAssertNotNil(batch.posts.first?.previewURL)
        let tags = try await BooruClient.shared.suggestions(server: server, token: "landscape")
        XCTAssertFalse(tags.isEmpty)
    }

    func testLiveDanbooruEndpointWhenReachable() async throws {
        try await verifyPrimaryEndpoint(BooruServer.presets[0], query: "rating:g scenery")
    }

    func testLiveGelbooruEndpointWhenAuthorized() async throws {
        try await verifyPrimaryEndpoint(BooruServer.presets[1], query: "rating:general scenery")
    }

    private func verifyPrimaryEndpoint(_ server: BooruServer, query: String) async throws {
        guard ProcessInfo.processInfo.environment["TEGNAL_BOORU_LIVE_TESTS"] == "1" else { throw XCTSkip("Opt-in network test") }
        do {
            let batch = try await BooruClient.shared.posts(server: server, query: query, page: 0)
            XCTAssertFalse(batch.posts.isEmpty)
        } catch BooruError.authentication {
            throw XCTSkip("\(server.name) requires user-provided server credentials")
        } catch let error as URLError {
            throw XCTSkip("\(server.name) is unreachable from this device network (\(error.code.rawValue))")
        }
    }

    func testDanbooruProjectionIncludesMediaAndFilteringFields() async throws {
        let client = mocked { request in
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            let fields = Set((items.first { $0.name == "only" }?.value ?? "").split(separator: ",").map(String.init))
            XCTAssertEqual(fields, Set(["id", "file_url", "large_file_url", "preview_file_url", "image_width", "image_height", "tag_string", "tag_string_artist", "tag_string_meta", "rating", "score", "file_ext", "pool_ids", "fav_count", "up_score", "comment_count", "is_banned", "is_deleted", "media_asset[variants]", "tag_string_copyright", "tag_string_character"]))
            return (200, #"[{"id":101,"file_url":"https://cdn.example.com/a.jpg","preview_file_url":"https://cdn.example.com/p.jpg","tag_string":"scenery","tag_string_artist":"artist","rating":"g","file_ext":"jpg"}]"#)
        }
        let result = try await client.posts(server: dan, query: "scenery", page: 0)
        XCTAssertEqual(result.posts.first?.tags, ["scenery"])
        XCTAssertEqual(result.posts.first?.artists, ["artist"])
        XCTAssertNotNil(result.posts.first?.fileURL)
    }

    func testGoldAccessDetectionRequiresAnExplicitPostGate() {
        let gate = "<html><div id='content'><section class='image-container note-container'><p><a href='/user_upgrades/new'>You need a gold account to see this image</a>.</p></section></div></html>"
        XCTAssertEqual(BooruPostAccessError.detect(Data(gate.utf8), server: dan), .goldRequired)
        XCTAssertEqual(BooruPostAccessError.detect(Data(#"{"success":false,"message":"You need a Gold account to see this image."}"#.utf8), server: dan), .goldRequired)
        XCTAssertEqual(BooruPostAccessError.detect(Data("This post requires a Gold account.".utf8), server: dan), .goldRequired)
        for text in [
            "<html><div id='comments'>You need a gold account to see this image</div><section class='image-container'><img src='/image.jpg'></section></html>",
            "<section class='image-container'><img src='/image.jpg'><p>You need a gold account to see this image</p></section>",
            "<section class='image-container'><p>This page has been removed because of a takedown request or rule violation.</p></section>",
            "<section class='image-container'><p>This image is unavailable in safe mode.</p></section>",
            #"{"success":false,"message":"Gold members can search more tags."}"#,
            "Forbidden", "<html>Just a moment...</html>"
        ] { XCTAssertNil(BooruPostAccessError.detect(Data(text.utf8), server: dan), text) }
        XCTAssertEqual(BooruPostAccessError.detect(Data(#"{"id":12403879,"is_banned":true,"is_visible":false}"#.utf8), server: dan), .removed)
        var other = dan; other.engine = .gelbooru
        XCTAssertNil(BooruPostAccessError.detect(Data(gate.utf8), server: other))
    }

    func testDanbooruGoldRowsAreFilteredWithoutChangingNativePageSizeOrRepeatingChecks() async throws {
        let rows: [[String: Any]] = (1...39).map { ["id": $0, "file_url": "https://cdn.example.com/\($0).jpg"] }
            + [["id": 12_403_879, "is_banned": false]]
        let json = String(data: try JSONSerialization.data(withJSONObject: rows), encoding: .utf8)!
        var documentCalls = 0
        let client = mocked { request in
            if request.url!.path.hasSuffix("posts.json") { return (200, json) }
            if request.url!.path.hasSuffix("posts/12403879.json") { return (200, #"{"id":12403879,"is_banned":false}"#) }
            documentCalls += 1
            XCTAssertTrue(request.url!.path.hasSuffix("posts/12403879"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/html", "The access gate exists in HTML, not Danbooru's projected JSON")
            return (200, "<section class='image-container'><p>You need a gold account to see this image.</p></section>")
        }
        let first = try await client.posts(server: dan, query: "", page: 0)
        XCTAssertEqual(first.posts.count, 39)
        XCTAssertEqual(first.goldRestrictedIDs, [12_403_879])
        XCTAssertEqual(first.sourcePostCount, 40)
        XCTAssertTrue(first.hasMore)
        _ = try await client.posts(server: dan, query: "", page: 0)
        do {
            _ = try await client.details(server: dan, post: BooruDecoder.post(["id": 12_403_879], server: dan))
            XCTFail("A saved preview-only post must use the same confirmed restriction")
        } catch { XCTAssertEqual(error as? BooruPostAccessError, .goldRequired) }
        XCTAssertEqual(documentCalls, 1, "Feed refreshes and opening the same missing-media post share a short access result cache")
    }

    func testDanbooruAccessFailuresAndRemovedPostsRemainInFeed() async throws {
        var checks = 0
        let client = mocked { request in
            if request.url!.path.hasSuffix("posts.json") {
                return (200, #"[{"id":101,"is_banned":false},{"id":102,"is_banned":true}]"#)
            }
            checks += 1
            XCTAssertTrue(request.url!.path.hasSuffix("posts/101"))
            return (403, "<html>Forbidden</html>")
        }
        for _ in 0..<2 {
            let batch = try await client.posts(server: dan, query: "", page: 0)
            XCTAssertEqual(batch.posts.map(\.postID), [101, 102])
            XCTAssertTrue(batch.goldRestrictedIDs.isEmpty)
        }
        XCTAssertEqual(checks, 2, "An inconclusive access failure must not become a cached hidden post")
    }

    @MainActor func testGoldAccessCacheRetriesAfterBrowserValidationChanges() async throws {
        var server = dan; server.id = UUID().uuidString
        var restricted = true, calls = 0
        let client = mocked { request in
            if request.url!.path.hasSuffix("posts/101.json") { return (200, #"{"id":101}"#) }
            calls += 1
            return (200, restricted
                ? "<section class='image-container'>You need a gold account to see this image.</section>"
                : "<section class='image-container'><img src='https://cdn.example.com/a.jpg'></section>")
        }
        let post = try BooruDecoder.post(["id": 101], server: server)
        do { _ = try await client.details(server: server, post: post); XCTFail("Expected Gold restriction") }
        catch { XCTAssertEqual(error as? BooruPostAccessError, .goldRequired) }
        restricted = false
        BooruBrowserSession.clearChallenge(for: server)
        _ = try await client.details(server: server, post: post)
        XCTAssertEqual(calls, 2)
    }

    func testExplicitGoldHTTPErrorIsTypedButGenericForbiddenIsNot() async throws {
        let client = mocked { _ in (403, #"{"success":false,"message":"You need a gold account to see this image."}"#) }
        do { _ = try await client.posts(server: dan, query: "id:12403879", page: 0); XCTFail("Expected typed access error") }
        catch { XCTAssertEqual(error as? BooruPostAccessError, .goldRequired) }
        let generic = mocked { _ in (403, #"{"success":false,"message":"Forbidden"}"#) }
        do { _ = try await generic.posts(server: dan, query: "", page: 0); XCTFail("Expected verification error") }
        catch BooruError.validationRequired { }
        catch { XCTFail("Unexpected error: \(error)") }
    }

    @MainActor func testGoldOnlyFeedPageAdvancesAndReportsRestrictedIDs() async {
        let source = GoldPageSource(), loader = BooruFeedLoader(), server = dan
        var blocked: [(String, [Int64])] = []
        await loader.load(servers: [server], source: source, query: "", reset: true, onGoldRestricted: { blocked.append(($0, $1)) })
        XCTAssertTrue(loader.posts.isEmpty)
        XCTAssertTrue(loader.hasMore)
        XCTAssertEqual(blocked.first?.0, server.id)
        XCTAssertEqual(blocked.first?.1, [12_403_879])
        await loader.load(servers: [server], source: source, query: "", reset: false)
        XCTAssertEqual(loader.posts.map(\.postID), [101])
        XCTAssertFalse(loader.hasMore)
        let pages = await source.pages
        XCTAssertEqual(pages, [0, 1])
    }

    @MainActor func testRepeatingGoldOnlyPageStopsInsteadOfDrainingForever() async {
        let source = GoldPageSource(repeating: true), loader = BooruFeedLoader(), server = dan
        await loader.load(servers: [server], source: source, query: "", reset: true)
        XCTAssertTrue(loader.hasMore)
        await loader.load(servers: [server], source: source, query: "", reset: false)
        XCTAssertFalse(loader.hasMore)
        await loader.load(servers: [server], source: source, query: "", reset: false)
        let pages = await source.pages
        XCTAssertEqual(pages, [0, 1])
    }

    func testGoldOnlySortedPageDoesNotTriggerUnsupportedSortFallback() async throws {
        let source = GoldPageSource()
        let result = try await BooruSortValidation.posts(source: source, server: dan, query: "", page: 0, sort: .popular)
        XCTAssertEqual(result.goldRestrictedIDs, [12_403_879])
        let pages = await source.pages
        XCTAssertEqual(pages, [0], "A filtered result is still a valid nonempty native page")
    }

    func testGelbooruDetailsAndNotesShareOneDocumentButMediaRefreshStaysFresh() async throws {
        var calls = 0
        let client = mocked { _ in
            calls += 1
            return (200, "<html><img id='image' src='https://cdn.example.com/sample.jpg'><a href='https://cdn.example.com/original.jpg'>Original image</a><section id='notes'><article data-x='20' data-y='30' data-width='40' data-height='50' data-body='Hello'></article></section></html>")
        }
        let server = BooruServer(id: "document-reuse", name: "Gelbooru", baseURL: URL(string: "https://gelbooru.com")!, engine: .gelbooru)
        let post = try BooruDecoder.post(["id": 101], server: server)
        let resolved = try await client.details(server: server, post: post)
        XCTAssertNotNil(resolved.viewerURL(original: false))
        let notes = try await client.notes(server: server, postID: 101)
        XCTAssertEqual(notes.first?.body, "Hello")
        XCTAssertEqual(calls, 1, "Details and notes used to navigate to the same page twice")
        _ = try await client.details(server: server, post: resolved)
        XCTAssertEqual(calls, 2, "A failed-media refresh must not reuse an expired URL")
    }

    @MainActor func testCancelledPartialRefreshDoesNotErasePreviousImages() async throws {
        let source = GatedBooruSource(), loader = BooruFeedLoader()
        var fast = dan; fast.id = "fast"
        var slow = dan; slow.id = "slow"
        await loader.load(servers: [fast], source: source, query: "", reset: true, contentID: "previous")
        let previous = loader.posts
        let task = Task { await loader.load(servers: [fast, slow], source: source, query: "empty", reset: true, contentID: "cancelled") }
        for _ in 0..<200 {
            if await source.emptyDelivered { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        try await Task.sleep(for: .milliseconds(20))
        task.cancel()
        await task.value
        XCTAssertEqual(loader.posts, previous)
        XCTAssertEqual(loader.contentID, "previous")
        XCTAssertFalse(loader.loading)
    }

    @MainActor func testFastServerPublishesBeforeSlowServerAndKeepsPagination() async throws {
        let source = GatedBooruSource(), loader = BooruFeedLoader()
        var fast = dan; fast.id = "fast"
        var slow = dan; slow.id = "slow"
        let task = Task { await loader.load(servers: [fast, slow], source: source, query: "", reset: true, contentID: "current") }
        for _ in 0..<200 {
            if !loader.posts.isEmpty { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(loader.posts.map(\.serverID), ["fast"])
        XCTAssertTrue(loader.loading)
        XCTAssertEqual(loader.contentID, "current")
        await source.release()
        await task.value
        XCTAssertEqual(Set(loader.posts.map(\.serverID)), Set(["fast", "slow"]))
        XCTAssertFalse(loader.loading)
        await loader.load(servers: [fast, slow], source: source, query: "", reset: false, contentID: "current")
        XCTAssertEqual(loader.posts.count, 4)
        XCTAssertFalse(loader.hasMore)
    }

    @MainActor func testLaunchWarmupKeepsNativeServerPagesAndCapsAllBooruThumbnailsAtTwenty() async throws {
        let first = BooruServer(id: "warm-dan", name: "Dan", baseURL: URL(string: "https://dan.example")!, engine: .danbooru)
        let second = BooruServer(id: "warm-legacy", name: "Legacy", baseURL: URL(string: "https://legacy.example")!, engine: .oldGelbooru)
        let probe = LaunchBooruWorkProbe()
        let source = LaunchBooruSource(nativeCounts: [first.id: 40, second.id: 20], probe: probe)
        let warmup = LaunchFeedWarmup(manga: ContentUITestSupport.source, booru: source, thumbnail: { url, server in
            try await probe.perform(stage: "thumbnail", key: server.id + ":" + url.absoluteString)
        })
        let task = Task { await warmup.run(mangaQuery: nil, site: "comics.example", servers: [first, second]) }
        for _ in 0..<200 {
            if await probe.started("page").count == 2 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let firstRequests = await source.requests
        XCTAssertEqual(firstRequests.count, 2)
        XCTAssertEqual(Set(firstRequests.map(\.serverID)), Set([first.id, second.id]))
        XCTAssertTrue(firstRequests.allSatisfy { $0.page == 0 })
        await probe.release("page")
        for _ in 0..<200 {
            if await probe.started("thumbnail").count == 2 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let inFlightThumbnails = await probe.started("thumbnail")
        XCTAssertEqual(inFlightThumbnails.count, 2, "Only two thumbnail workers may start while their results are held")
        let peak = await probe.peak
        XCTAssertLessThanOrEqual(peak, 2, "List and thumbnail work share the same concurrency budget")
        await probe.release("thumbnail")
        await task.value
        let thumbnailKeys = await probe.started("thumbnail")
        XCTAssertEqual(thumbnailKeys.count, 20, "The cap applies across all servers, not once per server")
        XCTAssertEqual(Set(thumbnailKeys).count, 20)
        XCTAssertTrue(thumbnailKeys.allSatisfy { $0.contains("/preview/") })
        XCTAssertTrue(thumbnailKeys.contains { $0.hasPrefix(first.id + ":") })
        XCTAssertTrue(thumbnailKeys.contains { $0.hasPrefix(second.id + ":") })
        await warmup.run(mangaQuery: nil, site: "comics.example", servers: [first, second])
        let repeatedRequests = await source.requests
        let repeatedThumbnails = await probe.started("thumbnail")
        XCTAssertEqual(repeatedRequests, firstRequests)
        XCTAssertEqual(repeatedThumbnails, thumbnailKeys)
        let firstPage = try await warmup.booruPage(server: first, query: "", sort: .latest)
        let secondPage = try await warmup.booruPage(server: second, query: "", sort: .latest)
        XCTAssertEqual(firstPage.posts.count, 40, "Preview limits must not truncate the native page consumed by the feed")
        XCTAssertEqual(secondPage.posts.count, 20)
        let finalRequests = await source.requests
        XCTAssertEqual(finalRequests, firstRequests, "Warmup and cached consumers must never advance to page one")
    }

    @MainActor func testLaunchBooruPageFeedsInitialLoadButRefreshAndPaginationStayFresh() async {
        let server = BooruServer(id: "warm-refresh", name: "Refresh", baseURL: URL(string: "https://refresh.example")!, engine: .danbooru)
        let source = LaunchBooruSource(nativeCounts: [server.id: 40])
        let warmup = LaunchFeedWarmup(manga: ContentUITestSupport.source, booru: source, thumbnail: { _, _ in })
        await warmup.run(mangaQuery: nil, site: "comics.example", servers: [server])
        let loader = BooruFeedLoader()
        await loader.load(servers: [server], source: source, query: "", reset: true, startup: warmup, useLaunchPage: true)
        let initialRequests = await source.requests
        XCTAssertEqual(initialRequests.map(\.page), [0])
        XCTAssertEqual(loader.posts.count, 40)
        XCTAssertEqual(loader.posts.first?.postID, 10_040)
        XCTAssertTrue(loader.hasMore)
        await loader.load(servers: [server], source: source, query: "", reset: false, startup: warmup)
        let pagedRequests = await source.requests
        XCTAssertEqual(pagedRequests.map(\.page), [0, 1], "Consuming the warmed page must advance the loader cursor exactly once")
        XCTAssertEqual(loader.posts.count, 80)
        XCTAssertFalse(loader.hasMore)
        await source.setVersion(2)
        await loader.load(servers: [server], source: source, query: "", reset: true, startup: warmup)
        XCTAssertEqual(loader.posts.count, 40)
        XCTAssertEqual(loader.posts.first?.postID, 20_040, "Pull-to-refresh must not restore the old launch snapshot")
        XCTAssertTrue(loader.hasMore)
        await loader.load(servers: [server], source: source, query: "", reset: false, startup: warmup)
        let refreshedRequests = await source.requests
        XCTAssertEqual(refreshedRequests.map(\.page), [0, 1, 0, 1])
        XCTAssertEqual(loader.posts.count, 80)
        XCTAssertTrue(loader.posts.allSatisfy { $0.postID >= 20_000 })
        XCTAssertFalse(loader.hasMore)
        let reopened = BooruFeedLoader()
        await reopened.load(servers: [server], source: source, query: "", reset: true, startup: warmup, useLaunchPage: true)
        XCTAssertEqual(reopened.posts.first?.postID, 20_040)
        let reopenedRequests = await source.requests
        XCTAssertEqual(reopenedRequests.map(\.page), [0, 1, 0, 1, 0], "A later feed instance must not reuse an already-consumed launch snapshot")
    }

    private func mocked(_ handler: @escaping (URLRequest) -> (Int, String)) -> BooruClient {
        BooruURLProtocol.handler = handler
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BooruURLProtocol.self]
        return BooruClient(session: URLSession(configuration: config))
    }
}

private final class BooruURLProtocol: URLProtocol {
    static var handler: ((URLRequest) -> (Int, String))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (status, body) = Self.handler!(request)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private actor DelayedBooruSource: BooruProviding {
    func posts(server: BooruServer, query: String, page: Int) async throws -> BooruBatch {
        try await Task.sleep(for: .milliseconds(query == "slow" ? 180 : 10))
        return .init(posts: [BooruFixtureSource.post(query == "slow" ? 1 : 2, server: server)], hasMore: false)
    }
    func suggestions(server: BooruServer, token: String) async throws -> [BooruTag] { [] }
    func pools(server: BooruServer, query: String, page: Int) async throws -> [BooruPool] { [] }
    func poolPosts(server: BooruServer, poolID: Int64, page: Int) async throws -> BooruBatch { .init(posts: [], hasMore: false) }
    func notes(server: BooruServer, postID: Int64) async throws -> [BooruNote] { [] }
}

private actor GatedBooruSource: BooruProviding {
    private var released = false
    private(set) var emptyDelivered = false
    func release() { released = true }
    func posts(server: BooruServer, query: String, page: Int) async throws -> BooruBatch {
        if server.id == "slow" { while !released { try await Task.sleep(for: .milliseconds(5)) } }
        if query == "empty" { emptyDelivered = true; return .init(posts: [], hasMore: false) }
        return .init(posts: [BooruFixtureSource.post(Int64(page + 1), server: server)], hasMore: page == 0)
    }
    func suggestions(server: BooruServer, token: String) async throws -> [BooruTag] { [] }
    func pools(server: BooruServer, query: String, page: Int) async throws -> [BooruPool] { [] }
    func poolPosts(server: BooruServer, poolID: Int64, page: Int) async throws -> BooruBatch { .init(posts: [], hasMore: false) }
    func notes(server: BooruServer, postID: Int64) async throws -> [BooruNote] { [] }
}

private actor LaunchBooruWorkProbe {
    private var released = Set<String>()
    private var waiting: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var starts: [String: [String]] = [:]
    private var active = 0
    private(set) var peak = 0
    func perform(stage: String, key: String) async throws {
        active += 1; peak = max(peak, active)
        starts[stage, default: []].append(key)
        defer { active -= 1 }
        if !released.contains(stage) {
            await withCheckedContinuation { waiting[stage, default: []].append($0) }
        }
        try Task.checkCancellation()
    }
    func started(_ stage: String) -> [String] { starts[stage] ?? [] }
    func release(_ stage: String) {
        released.insert(stage)
        for continuation in waiting.removeValue(forKey: stage) ?? [] { continuation.resume() }
    }
}

private actor LaunchBooruSource: BooruProviding {
    struct Request: Equatable, Sendable { let serverID: String; let query: String; let page: Int }
    private let nativeCounts: [String: Int]
    private let probe: LaunchBooruWorkProbe?
    private var version: Int64 = 1
    private(set) var requests: [Request] = []
    init(nativeCounts: [String: Int], probe: LaunchBooruWorkProbe? = nil) {
        self.nativeCounts = nativeCounts; self.probe = probe
    }
    func setVersion(_ value: Int64) { version = value }
    func posts(server: BooruServer, query: String, page: Int) async throws -> BooruBatch {
        requests.append(Request(serverID: server.id, query: query, page: page))
        let version = version, count = nativeCounts[server.id] ?? 40
        if let probe { try await probe.perform(stage: "page", key: server.id + ":" + String(page)) }
        let posts = (0..<count).map { index -> BooruPost in
            let id = version * 10_000 + Int64(page * 1_000 + 40 - index)
            var post = BooruFixtureSource.post(id, server: server)
            post.previewURL = URL(string: "https://warm.example/preview/" + server.id + "/" + String(id) + ".jpg")!
            return post
        }
        return .init(posts: posts, hasMore: page == 0)
    }
    func suggestions(server: BooruServer, token: String) async throws -> [BooruTag] { [] }
    func pools(server: BooruServer, query: String, page: Int) async throws -> [BooruPool] { [] }
    func poolPosts(server: BooruServer, poolID: Int64, page: Int) async throws -> BooruBatch { .init(posts: [], hasMore: false) }
    func notes(server: BooruServer, postID: Int64) async throws -> [BooruNote] { [] }
}

private actor GoldPageSource: BooruProviding {
    let repeating: Bool
    private(set) var pages: [Int] = []
    init(repeating: Bool = false) { self.repeating = repeating }
    func posts(server: BooruServer, query: String, page: Int) async throws -> BooruBatch {
        pages.append(page)
        if page == 0 || repeating { return .init(posts: [], hasMore: true, goldRestrictedIDs: [12_403_879]) }
        return .init(posts: [BooruFixtureSource.post(101, server: server)], hasMore: false)
    }
    func suggestions(server: BooruServer, token: String) async throws -> [BooruTag] { [] }
    func pools(server: BooruServer, query: String, page: Int) async throws -> [BooruPool] { [] }
    func poolPosts(server: BooruServer, poolID: Int64, page: Int) async throws -> BooruBatch { try await posts(server: server, query: "", page: page) }
    func notes(server: BooruServer, postID: Int64) async throws -> [BooruNote] { [] }
}

private actor AutocompleteBooruSource: BooruProviding {
    func suggestions(server: BooruServer, token: String) async throws -> [BooruTag] {
        if server.id == "blocked" { throw BooruError.validationRequired }
        if server.id == "slow" {
            try await Task.sleep(for: .milliseconds(30))
            return [.init(name: "hatsune_miku", count: 1, category: 4), .init(name: "very_popular", count: 10000, category: 0)]
        }
        return [.init(name: "cloud", count: 50, category: 0), .init(name: "hatsune_miku", count: 10, category: 4)]
    }
    func posts(server: BooruServer, query: String, page: Int) async throws -> BooruBatch { .init(posts: [], hasMore: false) }
    func pools(server: BooruServer, query: String, page: Int) async throws -> [BooruPool] { [] }
    func poolPosts(server: BooruServer, poolID: Int64, page: Int) async throws -> BooruBatch { .init(posts: [], hasMore: false) }
    func notes(server: BooruServer, postID: Int64) async throws -> [BooruNote] { [] }
}

/// Explore's page jump in image mode.
extension BooruTests {
    /// Each server is asked for the page alone, with the page parameter its own pager sends.
    func testPageJumpUsesEachServersOwnPageParameter() {
        func value(_ engine: BooruEngine, _ name: String, page: Int) -> String? {
            BooruClient.postsParameters(engine: engine, query: "scenery", page: page).values.first { $0.0 == name }?.1
        }
        XCTAssertEqual(value(.danbooru, "page", page: 4), "5")
        XCTAssertEqual(value(.moebooru, "page", page: 4), "5")
        XCTAssertEqual(value(.gelbooru, "pid", page: 4), "4")
        XCTAssertEqual(BooruClient.publicOffset(engine: .oldGelbooru, page: 4), 80, "Public listing pages count works: 20 a page")
        XCTAssertEqual(BooruClient.publicOffset(engine: .gelbooru, page: 4), 168, "42 a page")
        XCTAssertEqual(PageJump.booru(engines: [.gelbooru, .danbooru], pool: false), .numbered(lastPage: 1000), "Danbooru lists no further than page 1,000")
        XCTAssertEqual(PageJump.booru(engines: [.moebooru], pool: false), .numbered(lastPage: nil))
        XCTAssertEqual(PageJump.booru(engines: [.danbooru], pool: true), .unavailable, "A pool's pages start where the page before says")
    }

    @MainActor func testPageJumpAsksEveryChosenServerForThatPageOnce() async {
        let source = PageRecordingBooruSource(), loader = BooruFeedLoader()
        let servers = Array(BooruServer.presets.prefix(2))
        await loader.load(servers: servers, source: source, query: "", reset: true, startPage: 7)
        var pages = await source.pages
        XCTAssertEqual(pages.sorted { $0.server < $1.server }.map(\.page), [6, 6], "One request a server, for page 7")
        XCTAssertEqual(loader.firstPage, 7)
        XCTAssertEqual(loader.lastLoadedPage, 7)
        await loader.load(servers: servers, source: source, query: "", reset: false)
        pages = await source.pages
        XCTAssertEqual(pages.suffix(2).map(\.page), [7, 7], "Scrolling on reads page 8")
        XCTAssertEqual(loader.lastLoadedPage, 8)
        await loader.load(servers: servers, source: source, query: "", reset: true)
        pages = await source.pages
        XCTAssertEqual(pages.suffix(2).map(\.page), [0, 0])
        XCTAssertEqual(loader.firstPage, 1)
    }
}

private actor PageRecordingBooruSource: BooruProviding {
    private(set) var pages: [(server: String, page: Int)] = []
    func posts(server: BooruServer, query: String, page: Int) async throws -> BooruBatch {
        pages.append((server.id, page))
        return .init(posts: (0..<40).map { BooruFixtureSource.post(Int64(page * 40 + $0 + 1), server: server) }, hasMore: true)
    }
    func suggestions(server: BooruServer, token: String) async throws -> [BooruTag] { [] }
    func pools(server: BooruServer, query: String, page: Int) async throws -> [BooruPool] { [] }
    func poolPosts(server: BooruServer, poolID: Int64, page: Int) async throws -> BooruBatch { .init(posts: [], hasMore: false) }
    func notes(server: BooruServer, postID: Int64) async throws -> [BooruNote] { [] }
}
