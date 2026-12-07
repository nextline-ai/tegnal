#if DEBUG
import SwiftUI

enum ContentUITestSupport {
    static var unitTestsEnabled: Bool { ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || NSClassFromString("XCTestCase") != nil }
    static var enabled: Bool { ProcessInfo.processInfo.arguments.contains("--native-content-ui-test") || BooruUITestSupport.enabled || BooruUITestSupport.liveEnabled || VideoUITestSupport.enabled }
    static let source = FixtureContentSource()
    static var libraryJumpTest: Bool { enabled && ProcessInfo.processInfo.arguments.contains("--library-jump-test") }
    static var categoryLibraryTest: Bool { enabled && ProcessInfo.processInfo.arguments.contains("--category-library-test") }
    @MainActor private static var websiteRetryAttempts = 0
    @MainActor static func websiteHTML(for url: URL) async throws -> String {
        switch url.host {
        case "catalog.example": return #"<script src="/js/index.search.tail.js"></script>"#
        case "indexed.example": return #"<script src="https://ltn.storage.example/common.js"></script>"#
        case "retry.example":
            websiteRetryAttempts += 1
            if websiteRetryAttempts == 1 { throw URLError(.secureConnectionFailed) }
            return #"<script src="/js/index.search.tail.js"></script>"#
        case "delayed.example":
            try await Task.sleep(for: .seconds(2))
            return #"<script src="/js/index.search.tail.js"></script>"#
        case "unknown.example": return "<html><title>Website</title></html>"
        case "blocked.example": throw URLError(.cannotConnectToHost)
        case "video.example": return #"<ul id="videoCategory"></ul><li class="pcVideoListItem" data-video-vkey="abc"></li>"#
        // Every other made-up address is a comics website, as the tests that connect one expect.
        default: return #"<script src="/js/index.search.tail.js"></script>"#
        }
    }
    @MainActor static func environment() -> AppEnvironment {
        UserDefaults(suiteName: "work.nextline.tegnal.booru-ui-tests")!.removePersistentDomain(forName: "work.nextline.tegnal.booru-ui-tests")
        var env = AppEnvironment.preview()
        if ProcessInfo.processInfo.arguments.contains("--booru-restored-badge-test") {
            env = AppEnvironment(database: env.database, browserPreferences: UserDefaults(suiteName: "work.nextline.tegnal.booru-ui-tests")!, booru: try! BooruUITestSupport.restoredBadgeStore())
        }
        if !ProcessInfo.processInfo.arguments.contains("--mode-hint-test") { env.acknowledgeModeSwitch() }
        env.isOnboardingCompleted = !ProcessInfo.processInfo.arguments.contains("--onboarding-test")
        if !ProcessInfo.processInfo.arguments.contains("--onboarding-test") && !ProcessInfo.processInfo.arguments.contains("--comics-setup-test") {
            _ = env.verifySite(input: "comics.example")
        }
        if !BooruUITestSupport.enabled && !BooruUITestSupport.liveEnabled { env.mode = VideoUITestSupport.enabled ? .video : .manga }
        if BooruUITestSupport.enabled {
            ReaderPreferences.booruDefaults.set(!ProcessInfo.processInfo.arguments.contains("--reader-help-test"), forKey: "reader.helpHidden")
            env.mode = .booru
            if !ProcessInfo.processInfo.arguments.contains("--onboarding-test") && !ProcessInfo.processInfo.arguments.contains("--no-sites-test") {
                for server in BooruServer.presets { try! env.booru.saveServer(server) }
                if !ProcessInfo.processInfo.arguments.contains("--booru-restored-badge-test") { try! env.booru.select(BooruServer.presets[0]) }
            }
            if ProcessInfo.processInfo.arguments.contains("--taste-ui-rich") {
                let spellingTest = ProcessInfo.processInfo.arguments.contains("--taste-sole-exclusion-test")
                if spellingTest {
                    env.taste.change { control in
                        control.analysisExclusions = ["comics": ["female:solo_female", "male:solo_male", "tag:digital", "tag:group"]]
                    }
                }
                let comicTags = "female:sample,tag:example" + (spellingTest ? ",female:sole female,male:sole male" : "")
                for index in 1...8 {
                    _ = try! env.database.upsertWork(galleryId: Int64(900000100 + index), title: "Saved sample", tags: comicTags, discoveryContext: .init(origin: .search, query: "tag:example", session: "comic-\(index)"))
                }
                let server = BooruServer.presets[0]
                for index in 1...8 {
                    let post = BooruFixtureSource.post(Int64(100 + index), server: server, tags: ["scenery", "mountain", index.isMultiple(of: 2) ? "cloud" : "river"])
                    try! env.booru.toggleFavorite(post, context: DiscoveryContext(origin: .search, query: "scenery", session: "fixture-\(index)"))
                }
                for var event in try! env.booru.tasteStore.events() {
                    if ProcessInfo.processInfo.arguments.contains("--taste-recap-test") {
                        event.at = TastePeriod.month.interval(offset: -1, now: Date(), timeZone: env.taste.control.timeZone)!.start.addingTimeInterval(Double(event.item.id % 7 + 1) * 86400).timeIntervalSince1970
                    } else { event.at = Date().addingTimeInterval(-Double(event.item.id % 7) * 86400).timeIntervalSince1970 }
                    let changed = event
                    try! env.booru.database.write { db in
                        try db.execute(sql: "UPDATE taste_events SET at = ?, payload = ? WHERE id = ?", arguments: [changed.at, try JSONEncoder().encode(changed), changed.id])
                    }
                }
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--study-due-test") {
            // A tag answered three days ago is due again today.
            _ = try! env.booru.studyStore.answer("smile", right: true, now: Date().addingTimeInterval(-3 * 86_400))
        }
        if ProcessInfo.processInfo.arguments.contains("--taste-recap-demo") { RecapDemoLibrary.seed(env) }
        if ProcessInfo.processInfo.arguments.contains("--fill-heat-banner-test") {
            env.coverQueueState.total = 100
            env.coverQueueState.remaining = 100
            env.coverQueueState.isRunning = true
        }
        if ProcessInfo.processInfo.arguments.contains("--bulk-fill-warning-test") {
            // The only connected website reads as the keyed kind, which blocks bulk reading.
            for site in ComicSites.all where site != env.mangaSiteAddress { ComicSites.remove(site) }
            let home = MangaUrls.home(forSite: env.mangaSiteAddress)
            for (key, value) in [("manga.resolved_backend_site", home), ("manga.resolved_protocol", "keyed"),
                                 ("manga.resolved_data_host", env.mangaSiteAddress), ("manga.resolved_cdn_host", env.mangaSiteAddress)] {
                MangaUrls.preferences.set(value, forKey: key)
            }
            CoverFillGuard.forget()
            for index in 1...20 { _ = try! env.database.upsertWork(galleryId: Int64(900000200 + index), metadataSource: nil, catalogMatched: false) }
        }
        if ProcessInfo.processInfo.arguments.contains("--challenge-ui-test") {
            try! ChallengeUITestSupport.seed(env.booru)
        }
        if ProcessInfo.processInfo.arguments.contains("--taste-recap-test") || ProcessInfo.processInfo.arguments.contains("--taste-recap-demo") {
            Task { await env.taste.prepareCompletedReports() }
        }
        if BooruUITestSupport.liveEnabled {
            env.mode = .booru
            for server in BooruServer.presets { try! env.booru.saveServer(server) }
            try! env.booru.select(BooruServer.presets[2])
            let args = ProcessInfo.processInfo.arguments
            if let index = args.firstIndex(of: "--booru-legacy-address"), args.indices.contains(index + 1),
               let url = try? BooruServer.validatedURL(args[index + 1]) {
                let server = BooruServer(id: "legacy-live", name: "Legacy", baseURL: url, engine: .oldGelbooru)
                try! env.booru.saveServer(server); try! env.booru.select(server)
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--comics-local-library-test") {
            let folder = try! env.database.createFolder(name: "Offline library")
            _ = try! env.database.upsertWork(galleryId: 900000001, folderId: folder.id, title: "Imported work")
        }
        if categoryLibraryTest {
            for index in 0..<6 {
                let id = Int64(900000001 + index)
                _ = try! env.database.upsertWork(galleryId: id, title: "샘플 작품 \(index + 1)", artists: "TEGNAL", language: "korean",
                    type: FixtureContentSource.categories[Int(id % 5)], tags: "tag:example")
            }
        }
        env.mangaListsTags = ProcessInfo.processInfo.arguments.contains("--comics-tag-list")
        if ProcessInfo.processInfo.arguments.contains("--show-categories") { env.showsMangaCategories = true }
        if let index = ProcessInfo.processInfo.arguments.firstIndex(of: "--feed-keeps-works"), ProcessInfo.processInfo.arguments.indices.contains(index + 1),
           let kept = Int(ProcessInfo.processInfo.arguments[index + 1]) { GalleryFeedLoader.keptWorks = kept }
        if ProcessInfo.processInfo.arguments.contains("--safe-mode-test") { env.booruSafeMode = true }
        if ProcessInfo.processInfo.arguments.contains("--browser-fallback-test") { env.useEmbeddedBrowser = true }
        if libraryJumpTest {
            let folder = try! env.database.createFolder(name: "이동 테스트")
            for index in 0..<120 {
                let month = 10 - index / 30
                let day = 30 - index % 30
                _ = try! env.database.upsertWork(galleryId: Int64(910000001 + index), folderId: folder.id,
                    title: "샘플 작품 \(index + 1)", bookmarkedAt: String(format: "2026-%02d-%02dT12:00:00Z", month, day))
            }
            // Six works saved within seconds of each other, as favorites brought in at once are.
            for index in 0..<6 {
                _ = try! env.database.upsertWork(galleryId: Int64(920000001 + index), folderId: folder.id,
                    title: "함께 저장 \(index + 1)", bookmarkedAt: String(format: "2026-08-15T08:00:%02dZ", 5 - index))
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--folder-arrangement-test") {
            // A folder kept artist by artist, and a new part of an old story saved last.
            let folder = try! env.database.createFolder(name: "작가별 보관")
            let works: [(String, String, String)] = [
                ("여름날 3", "작가 A", "2026-11-30T09:00:00Z"), ("다른 이야기", "작가 B", "2026-11-20T09:00:00Z"),
                ("겨울밤 2", "작가 C", "2026-11-10T09:00:00Z"), ("겨울밤", "작가 C", "2026-11-09T09:00:00Z"),
                ("단편", "작가 D", "2026-10-30T09:00:00Z"), ("여름날 2", "작가 A", "2026-06-02T09:00:00Z"),
                ("여름날", "작가 A", "2026-06-01T09:00:00Z"), ("봄 소풍", "작가 A", "2026-05-01T09:00:00Z"),
            ]
            for (index, work) in works.enumerated() {
                _ = try! env.database.upsertWork(galleryId: Int64(940000001 + index), folderId: folder.id, title: work.0, artists: work.1,
                                                 language: "korean", type: "manga", bookmarkedAt: work.2)
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--large-folder-test") {
            // Thousands of works in one folder, as many libraries have: a few artists with long runs,
            // many with one or two works, stories in parts, and tags as long as real ones.
            let folder = try! env.database.createFolder(name: "대용량 폴더")
            let tags = (0..<40).map { "tag:sample tag \($0)" }.joined(separator: ", ")
            try! env.database.dbWriter.write { db in
                for index in 0..<6000 {
                    let id = Int64(950000001 + index)
                    let artist = index % 3 == 0 ? "작가 \(index % 7)" : "작가 \(100 + index % 900)"
                    let title = "이야기 \(index % 1200) \(index / 1200 + 1)"
                    let saved = Date(timeIntervalSince1970: 1_790_000_000 - Double(index) * 3600)
                    try db.execute(sql: "INSERT INTO works (gallery_id, title, artists, language, type, tags, bookmarked_at) VALUES (?, ?, ?, 'korean', 'manga', ?, ?)",
                                   arguments: [id, title, artist, tags, ISO8601DateFormatter().string(from: saved)])
                    try db.execute(sql: "INSERT INTO folder_works (folder_id, work_id, added_at) VALUES (?, ?, ?)", arguments: [folder.id, db.lastInsertedRowID, ISO8601DateFormatter().string(from: saved)])
                }
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--booru-folder-style-test") {
            // A library from before server folders: one folder holding two servers' images, no style chosen.
            let servers = env.booru.servers
            if servers.count >= 2 {
                let folder = try! env.booru.saveFolder(name: "Shared")
                try! env.booru.saveFavorite(BooruFixtureSource.post(1, server: servers[0]), folderID: folder)
                try! env.booru.saveFavorite(BooruFixtureSource.post(2, server: servers[1]), folderID: folder)
            }
            try! env.booru.removeSetting(BooruFolderStyle.key)
            try! env.booru.refresh()
        }
        if ProcessInfo.processInfo.arguments.contains("--duplicate-cleanup-test") {
            // Options a previous run chose are kept in the app's own preferences; start from the defaults.
            for key in ["library.duplicateCleanup", "booru.duplicateCleanup"] { UserDefaults.standard.removeObject(forKey: key) }
            let mine = try! env.database.createFolder(name: "내 폴더")
            let copies: [(Int64, Int64?, String, String, String, Int)] = [
                (930000010, mine.id, "[서클] 여름의 끝 [Korean]", "korean", "2026-01-05T09:00:00Z", 20),
                (930000030, nil, "[서클] 여름의 끝 [Korean] [팀 B]", "korean", "2026-03-05T09:00:00Z", 24),
                (930000020, nil, "[서클] 여름의 끝", "japanese", "2026-02-05T09:00:00Z", 22),
                (930000040, mine.id, "[모임] 겨울 이야기 (단편집)", "korean", "2026-01-10T09:00:00Z", 30),
                (930000050, nil, "[모임] 겨울 이야기 [Korean]", "korean", "2026-04-10T09:00:00Z", 30),
            ]
            for (id, folder, title, language, saved, pages) in copies {
                _ = try! env.database.upsertWork(galleryId: id, folderId: folder, title: title, artists: title.contains("서클") ? "작가" : "다른 작가",
                                                 language: language, type: "manga", bookmarkedAt: saved, pageCount: pages)
            }
            // The same work saved in a second folder.
            let second = try! env.database.createFolder(name: "두 번째 폴더")
            try! env.database.addWork(galleryId: 930000040, folderID: second.id!)
        }
        if ProcessInfo.processInfo.arguments.contains("--automatic-backups-test") {
            // Two backups from before: one made before an update and one by hand, in a vault emptied for the run.
            let setup = env.backups.setup
            try? FileManager.default.removeItem(at: setup.root)
            setup.markerDefaults.removeObject(forKey: UpdateBackup.failureKey)
            let databases = UpdateBackup.OpenDatabases(memo: env.database.dbWriter, booru: env.booru.database)
            for (kind, version) in [(BackupKind.minor, "1.5.1"), (.manual, "1.6.0")] {
                let folder = try! UpdateBackup.takeSnapshot(setup, kind: kind, dataVersion: version, dataBuild: nil, databases: databases)
                _ = try! UpdateBackup.pack(folder, setup: setup)
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--favorites-setup-test") {
            let favorites = AccountFavorites(categories: [FavoriteCategory(id: 0, name: "Favorites 0", count: 80), FavoriteCategory(id: 3, name: "Favorites 3", count: 40)],
                                             members: [:], exclusive: true)
            env.favoriteSetupOffer = SiteFavoritesSetupOffer(site: "keyed.example", host: "keyed.example", favorites: favorites, favoriteCount: 120,
                                                             newWorks: 35, filedWorks: 40, newFolders: ["Favorites 0", "Favorites 3"])
        }
        if ProcessInfo.processInfo.arguments.contains("--icloud-off-reminder-test") { env.sync.simulateSyncLeftOffBeforeReminder() }
        Showcase.apply(env)
        return env
    }
    static let defaults: UserDefaults = {
        let name = "work.nextline.tegnal.reader-ui-tests"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        defaults.set(!ProcessInfo.processInfo.arguments.contains("--reader-help-test"), forKey: "reader.helpHidden")
        if ProcessInfo.processInfo.arguments.contains("--reader-auto-test") { defaults.set(2.0, forKey: "reader.autoSeconds") }
        return defaults
    }()
}

/// Synthetic pages keep device UI automation independent of private library data and the network.
actor FixtureContentSource: ContentProviding {
    static let categories = ["doujinshi", "manga", "artistcg", "gamecg", "imageset"]
    private var shouldFail: Bool
    private(set) var imageRequests = 0
    init() { shouldFail = ProcessInfo.processInfo.arguments.contains("--native-content-initial-error") }

    func gallery(_ id: Int64) async throws -> NativeGallery {
        if let catalog = Showcase.catalog, let work = catalog.work(id) { return catalog.gallery(work) }
        let scrolling = ProcessInfo.processInfo.arguments.contains("--native-content-long-feed")
        let linked = ProcessInfo.processInfo.arguments.contains("--work-links-test")
        let versions = [GalleryVersion(id: 900000001, language: "english", localName: "English"), GalleryVersion(id: 900000002, language: "korean", localName: "한국어"), GalleryVersion(id: 900000003, language: "japanese", localName: "日本語")]
        let version = linked ? versions.first { $0.id == id } : nil
        return NativeGallery(id: id, title: linked ? "Work \(id)" : "네이티브 읽기 테스트", artists: Self.artists(id, scrolling: scrolling), language: version?.language ?? (ProcessInfo.processInfo.arguments.contains("--reader-japanese-test") ? "japanese" : "english"), type: Self.categories[Int(id % 5)],
                      tags: ProcessInfo.processInfo.arguments.contains("--comics-tag-list")
                          ? ["series:sample series", "character:sample hero", "group:sample circle", "female:sample", "female:long hair", "female:school uniform", "male:glasses", "tag:example", "tag:full color", "tag:story arc", "tag:slice of life", "tag:comedy", "tag:a rather long sample tag name", "tag:romance", "tag:fantasy"]
                          : ["group:sample circle", "female:sample", "tag:example"], pages: (1...3).map { index in
                          GalleryPage(hash: scrolling || linked ? String(format: "%064llx", id * 10 + Int64(index)) : String(repeating: "a", count: 63) + String(index), name: "\(index).png", width: 800, height: 1200, hasAVIF: false)
                      }, versions: version == nil ? nil : versions, relatedIDs: version == nil ? nil : [900000002, 900000011, 900000012])
    }

    /// A long feed names eight artists in turn, too far apart to group. With `--author-run-test`
    /// one artist's works come close together near the top, as a feed does when many are posted at once.
    private static func artists(_ id: Int64, scrolling: Bool) -> [String] {
        guard scrolling else { return ["TEGNAL"] }
        if ProcessInfo.processInfo.arguments.contains("--author-run-test"), [900000003, 900000005, 900000008, 900000010].contains(id) { return ["Serial Artist"] }
        return ["Artist \(id % 8)"]
    }

    func list(_ query: GalleryQuery, offset: Int, count: Int) async throws -> GalleryBatch {
        if shouldFail { shouldFail = false; throw URLError(.notConnectedToInternet) }
        if let catalog = Showcase.catalog, !catalog.comics.isEmpty {
            return GalleryBatch(ids: offset == 0 ? catalog.comics.map(\.id) : [], hasMore: false, total: catalog.comics.count)
        }
        if ProcessInfo.processInfo.arguments.contains("--taste-ui-rich") {
            return GalleryBatch(ids: offset < 48 ? (0..<24).map { Int64(900000001 + offset + $0) } : [], hasMore: offset < 24)
        }
        if ProcessInfo.processInfo.arguments.contains("--native-content-long-feed") {
            let type = query.text.split(separator: " ").first { $0.hasPrefix("type:") }.map { String($0.dropFirst(5)) }
            // A later page that arrives after the scroll has come to rest, so a test sees the list change under a still screen.
            if offset > 0, ProcessInfo.processInfo.arguments.contains("--slow-feed-pages") { try await Task.sleep(for: .seconds(2)) }
            // An endless list stands for a catalog of tens of thousands of works.
            let length = ProcessInfo.processInfo.arguments.contains("--endless-feed") ? 100_000 : 120
            let ids = (0..<length).map { Int64(900000001 + $0) }.filter { type == nil || Self.categories[Int($0 % 5)] == type }
            let end = min(ids.count, offset + count)
            return GalleryBatch(ids: Array(ids[min(offset, end)..<end]), hasMore: end < ids.count, total: ids.count)
        }
        return GalleryBatch(ids: offset == 0 ? [900000001] : [], hasMore: false)
    }

    /// The long feed pages as an indexed catalog does: any page in one request.
    func pageJump(for query: GalleryQuery, pageSize: Int) async -> PageJump {
        ProcessInfo.processInfo.arguments.contains("--native-content-long-feed") ? .numbered(lastPage: nil) : .unavailable
    }

    func suggestions(for token: String) async throws -> [TagSuggestion] {
        try await Task.sleep(for: .milliseconds(100))
        return token == "female:sa" ? [TagSuggestion(namespace: "female", name: "sample tag", count: 42)] : []
    }

    func image(_ page: GalleryPage, galleryID: Int64, thumbnail: Bool) async throws -> Data {
        imageRequests += 1
        if let data = Showcase.catalog?.image(page, galleryID: galleryID) { return data }
        if thumbnail && ProcessInfo.processInfo.arguments.contains("--native-content-long-feed") { try await Task.sleep(for: .milliseconds(180)) }
        if thumbnail && ProcessInfo.processInfo.arguments.contains("--slow-detail-cover-test") { try await Task.sleep(for: .seconds(20)) }
        if ProcessInfo.processInfo.arguments.contains("--native-content-image-error") { throw URLError(.timedOut) }
        // Real comic pages from a folder on the Mac (`-readerSamplePages <folder>`), to watch AI translation run on them.
        if !thumbnail, let folder = UserDefaults.standard.string(forKey: "readerSamplePages"),
           let names = try? FileManager.default.contentsOfDirectory(atPath: folder).filter({ $0.hasSuffix(".png") || $0.hasSuffix(".webp") || $0.hasSuffix(".jpg") }).sorted(),
           !names.isEmpty, let index = Int(page.name.prefix { $0.isNumber }),
           let data = FileManager.default.contents(atPath: folder + "/" + names[index % names.count]) {
            return data
        }
        return await MainActor.run {
            let short = ProcessInfo.processInfo.arguments.contains("--reader-short-page-test")
            // A webtoon-like strip, far taller than the screen.
            let long = ProcessInfo.processInfo.arguments.contains("--reader-long-page-test")
            // The short page is a landscape page, not yet a panorama (ReaderLongPage scrolls those from 2:1).
            let size = long ? CGSize(width: 600, height: 4000) : short ? CGSize(width: 1200, height: 700) : CGSize(width: 800, height: 1200)
            return UIGraphicsImageRenderer(size: size).image { context in
                UIColor(red: 0.9, green: 0.94, blue: 1, alpha: 1).setFill()
                context.fill(CGRect(origin: .zero, size: size))
                let text = ProcessInfo.processInfo.arguments.contains("--reader-japanese-test")
                    ? "今日はとてもいい天気です。\n\n一緒に公園に行きましょう。\n\n明日も楽しい一日になりますように。"
                    : "TEGNAL\n\nPage \(page.name.prefix(1))\n\nNative Reader\n\nDouble tap to zoom"
                (text as NSString).draw(in: CGRect(x: 60, y: 120, width: 680, height: 920), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 48, weight: .semibold), .foregroundColor: UIColor.black
                ])
            }.pngData()!
        }
    }
}
#endif
