import XCTest
import GRDB
import Observation
@testable import TEGNAL

final class BooruLibraryTests: XCTestCase {
    func testGoldRestrictionsHideCachedLibraryWithoutDeletingSavedEvidence() throws {
        let store = try BooruStore(), firstServer = BooruServer.presets[0], secondServer = BooruServer.presets[2]
        try store.saveServer(firstServer); try store.saveServer(secondServer)
        let folder = try store.saveFolder(name: "Saved")
        let first = BooruFixtureSource.post(12403879, server: firstServer, tags: ["scenery"])
        let second = BooruFixtureSource.post(12403879, server: secondServer, tags: ["scenery"])
        try store.saveFavorite(first, folderID: folder); try store.saveFavorite(second, folderID: folder)
        XCTAssertEqual(Set(store.visibleFavorites().map(\.id)), [first.id, second.id])
        XCTAssertEqual(store.visibleFavorites(folderID: folder, query: "scenery").count, 2)
        let savedIDs = store.favoriteIDs, revision = store.revision
        let evidenceCount = try store.database.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM taste_events") }
        let changed = expectation(description: "Cached library observes temporary visibility changes")
        withObservationTracking { _ = store.visibleFavorites(folderID: folder, query: "scenery") } onChange: { changed.fulfill() }
        store.recordGoldRestriction(first)
        store.recordGoldRestriction(first)
        wait(for: [changed], timeout: 1)
        XCTAssertFalse(store.isVisible(first)); XCTAssertTrue(store.isVisible(second))
        XCTAssertEqual(store.visibleFavorites().map(\.id), [second.id])
        XCTAssertEqual(store.visibleFavorites(folderID: folder, query: "scenery").map(\.id), [second.id])
        XCTAssertEqual(store.favoriteIDs, savedIDs)
        XCTAssertEqual(store.favorites(serverID: firstServer.id), [first])
        XCTAssertEqual(store.folderID(for: first), folder)
        XCTAssertEqual(store.revision, revision, "Skipping an inaccessible post must not invalidate every database snapshot")
        XCTAssertEqual(try store.database.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM taste_events") }, evidenceCount)
        store.clearGoldRestrictions(serverID: firstServer.id)
        XCTAssertEqual(Set(store.visibleFavorites().map(\.id)), savedIDs)
    }

    func testGoldRestrictionsAreSessionOnlyAndResetOnlyForChangedServer() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) } }
        let store = try BooruStore(path: url.path), first = BooruServer.presets[0], second = BooruServer.presets[2]
        try store.saveServer(first); try store.saveServer(second)
        store.recordGoldRestrictions(serverID: first.id, postIDs: [0, -1, 42, 42])
        store.recordGoldRestrictions(serverID: second.id, postIDs: [42])
        XCTAssertEqual(store.confirmedGoldRestrictedIDs, [first.id + ":42", second.id + ":42"])
        try store.refresh()
        XCTAssertEqual(store.confirmedGoldRestrictedIDs.count, 2, "Library refresh and app resumption must not retry already confirmed restrictions")
        XCTAssertTrue(try BooruStore(path: url.path).confirmedGoldRestrictedIDs.isEmpty)
        try store.saveServer(first)
        XCTAssertEqual(store.confirmedGoldRestrictedIDs, [second.id + ":42"], "A credentials save can change access even if the server payload is unchanged")
        store.recordGoldRestrictions(serverID: "nested:server", postIDs: [42])
        store.clearGoldRestrictions(serverID: "nested")
        XCTAssertTrue(store.confirmedGoldRestrictedIDs.contains("nested:server:42"))
        store.clearGoldRestrictions()
        XCTAssertTrue(store.confirmedGoldRestrictedIDs.isEmpty)
    }

    func testLibrarySnapshotsTrackFavoriteMovesFiltersAndDirectSyncWrites() throws {
        let store = try BooruStore(), server = BooruServer.presets[0]
        try store.saveServer(server)
        let folder = try store.saveFolder(name: "Saved"), other = try store.saveFolder(name: "Other")
        let post = BooruFixtureSource.post(91, server: server, tags: ["scenery"])
        XCTAssertTrue(store.favoriteIDs.isEmpty)
        XCTAssertTrue(store.visibleFavorites().isEmpty)
        try store.saveFavorite(post, folderID: folder)
        XCTAssertTrue(store.isFavorite(post))
        XCTAssertEqual(store.visibleFavorites(folderID: folder), [post])
        XCTAssertNotNil(store.favoriteSavedDates()[post.id])
        try store.setBlacklist("scenery", serverID: server.id)
        XCTAssertTrue(store.visibleFavorites().isEmpty)
        try store.setBlacklist("", serverID: server.id)
        try store.moveFavorites([post], folderID: other)
        XCTAssertTrue(store.visibleFavorites(folderID: folder).isEmpty)
        XCTAssertEqual(store.visibleFavorites(folderID: other), [post])
        let before = try XCTUnwrap(store.folders().first { $0.id == other })
        let updatedColor = before.color == 0xFF123456 ? Int64(0xFF654321) : Int64(0xFF123456)
        try store.database.write { db in
            try db.execute(sql: "UPDATE folders SET color = ? WHERE id = ?", arguments: [updatedColor, other])
            try db.execute(sql: "DELETE FROM favorites")
        }
        store.invalidateSnapshots()
        XCTAssertEqual(store.folders().first { $0.id == other }?.color, updatedColor)
        XCTAssertTrue(store.favoriteIDs.isEmpty)
        XCTAssertTrue(store.visibleFavorites(folderID: other).isEmpty)
    }

    func testLegacyImportFoldersAreRepairedOnUpgradeAndReimport() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) } }
        let backup = try AnimeBoxesBackup.parse(BooruUITestSupport.importFixture)
        let store = try BooruStore(path: url.path)
        var options = AnimeBoxesImportOptions(); options.folderID = "anime-boxes"
        _ = try store.importAnimeBoxes(backup, options: options)
        let custom = try store.saveFolder(name: "My picks")
        let preserved = BooruFixtureSource.post(999, server: backup.servers[0])
        try store.saveFavorite(preserved, folderID: custom)
        let dates = try store.database.read { try Double.fetchAll($0, sql: "SELECT saved_at FROM favorites ORDER BY server_id, post_id") }
        // Simulate a database written by the previous app version.
        try store.database.write { try $0.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'booru_v6_import_site_folders'") }
        let upgraded = try BooruStore(path: url.path)
        for server in backup.servers {
            XCTAssertEqual(upgraded.favorites(serverIDs: [server.id], folderID: "site:" + server.canonicalAddress).count, 1)
        }
        XCTAssertEqual(upgraded.folderID(for: preserved), custom)
        XCTAssertEqual(try upgraded.database.read { try Double.fetchAll($0, sql: "SELECT saved_at FROM favorites ORDER BY server_id, post_id") }, dates)
        // A backup imported later into the former shared folder is repaired on reimport too.
        try upgraded.database.write { db in
            try db.execute(sql: "INSERT INTO folders (id, name, color, position) VALUES ('anime-boxes', 'Anime Boxes', 1, 99)")
            try db.execute(sql: "UPDATE favorites SET folder_id = 'anime-boxes' WHERE post_id = 201")
        }
        let result = try upgraded.importAnimeBoxes(backup, options: .init())
        XCTAssertEqual(result.added, 0)
        XCTAssertEqual(upgraded.visibleFavorites().count, 3)
        XCTAssertEqual(upgraded.folderID(for: preserved), custom)
        XCTAssertFalse(upgraded.folders().contains { $0.id == "anime-boxes" })
    }

    func testAddressDisplayNamesDoNotChangeConnectionAddresses() throws {
        var server = BooruServer.presets[0]
        server.name = "  HTTPS://danbooru.donmai.us/  "
        let store = try BooruStore(); try store.saveServer(server)
        try store.saveFavorite(BooruFixtureSource.post(42, server: server))
        XCTAssertEqual(server.displayName, "danbooru.donmai.us")
        // The server's own folder is its Uncategorized, keeping the server's name for older versions.
        XCTAssertEqual(store.folders().first { $0.id.hasPrefix("site:") }?.name, "danbooru.donmai.us")
        XCTAssertEqual(store.folders().first { $0.id.hasPrefix("site:") }?.displayName, L10n.text("Uncategorized"))
        XCTAssertEqual(store.servers[0].baseURL.absoluteString, "https://danbooru.donmai.us")
        XCTAssertEqual(BooruServer.displayName("My collection"), "My collection")
        XCTAssertEqual(BooruServer.displayName("https://example.com/booru"), "example.com/booru")
    }

    func testContentControlsMatchPostAndArtistWithoutHidingUnrelatedPosts() {
        let server = BooruServer.presets[0]
        var post = BooruFixtureSource.post(123, server: server)
        post.artists = ["sample_artist"]
        post.tags = ["scenery"]
        XCTAssertTrue(BooruBlacklist("id:123").contains(post))
        XCTAssertFalse(BooruBlacklist("id:124").contains(post))
        XCTAssertTrue(BooruBlacklist("artist:SAMPLE_ARTIST").contains(post))
        XCTAssertFalse(BooruBlacklist("artist:someone_else").contains(post))
        XCTAssertTrue(BooruBlacklist("artist:sample_artist -spoilers").contains(post))
    }

    func testPrivacyPolicyAndRequiredReasonManifestAreBundled() throws {
        for language in ["en", "ko", "ja"] {
            let url = try XCTUnwrap(Bundle.main.url(forResource: "PrivacyPolicy", withExtension: "txt", subdirectory: nil, localization: language))
            let policy = try String(contentsOf: url, encoding: .utf8)
            XCTAssertTrue(policy.contains("contact@nextline.work"))
            XCTAssertTrue(policy.contains("iCloud"))
        }
        let url = try XCTUnwrap(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let manifest = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
        XCTAssertEqual(manifest["NSPrivacyTracking"] as? Bool, false)
        let apis = try XCTUnwrap(manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        XCTAssertEqual(apis.first?["NSPrivacyAccessedAPITypeReasons"] as? [String], ["CA92.1", "1C8F.1"])
    }

    func testMultipleSelectionAndFoldersPersistWithoutMixingServers() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        let store = try BooruStore(path: path)
        try store.saveServer(BooruServer.presets[0])
        try store.saveServer(BooruServer.presets[2])
        let a = store.servers[0], b = store.servers[1]
        try store.toggleServer(b)
        XCTAssertEqual(store.selectedServers.map(\.id), [a.id, b.id])
        let folder = try store.saveFolder(name: "Landscapes")
        let first = BooruFixtureSource.post(101, server: a), second = BooruFixtureSource.post(101, server: b)
        try store.saveFavorite(first, folderID: folder)
        try store.saveFavorite(second)
        let restored = try BooruStore(path: path)
        XCTAssertEqual(restored.selectedServerIDs, [a.id, b.id])
        XCTAssertEqual(restored.favorites(serverIDs: restored.selectedServerIDs).count, 2)
        XCTAssertEqual(restored.favorites(serverIDs: [a.id, b.id], folderID: folder).map(\.id), [first.id])
        try restored.setBlacklist("scenery", serverID: a.id)
        XCTAssertEqual(restored.visibleFavorites().map(\.id), [second.id])
        try restored.deleteFolder(folder)
        XCTAssertEqual(restored.folderID(for: first), "site:" + a.canonicalAddress)
        XCTAssertTrue(restored.isFavorite(first))
        try restored.toggleServer(a)
        try restored.toggleServer(b)
        XCTAssertTrue(restored.selectedServerIDs.isEmpty)
        try restored.reload()
        XCTAssertTrue(restored.selectedServerIDs.isEmpty)
    }

    func testLegacyFavoritesAndSingleSelectionMigrate() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        do {
            let db = try DatabaseQueue(path: path)
            var migrator = DatabaseMigrator()
            migrator.registerMigration("booru_v1") { db in
                try db.execute(sql: """
                CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
                CREATE TABLE servers (id TEXT PRIMARY KEY, payload BLOB NOT NULL, position INTEGER NOT NULL);
                CREATE TABLE favorites (server_id TEXT NOT NULL, post_id INTEGER NOT NULL, payload BLOB NOT NULL, saved_at DOUBLE NOT NULL, PRIMARY KEY(server_id, post_id));
                CREATE TABLE history (server_id TEXT NOT NULL, query TEXT NOT NULL, used_at DOUBLE NOT NULL, PRIMARY KEY(server_id, query));
                CREATE TABLE saved_tags (server_id TEXT NOT NULL, name TEXT NOT NULL, kind TEXT NOT NULL, PRIMARY KEY(server_id, name, kind));
                CREATE INDEX favorite_date ON favorites(server_id, saved_at DESC);
                """)
                let server = BooruServer.presets[1]
                try db.execute(sql: "INSERT INTO servers VALUES (?, ?, 0)", arguments: [server.id, try JSONEncoder().encode(server)])
                try db.execute(sql: "INSERT INTO favorites VALUES (?, 101, ?, 123)", arguments: [server.id, try JSONEncoder().encode(BooruFixtureSource.post(101, server: server))])
                try db.execute(sql: "INSERT INTO settings VALUES ('selected_server', ?)", arguments: [server.id])
            }
            try migrator.migrate(db)
        }
        let store = try BooruStore(path: path)
        XCTAssertEqual(store.selectedServerIDs, ["gelbooru"])
        XCTAssertEqual(store.favorites(serverIDs: ["gelbooru"], folderID: "site:" + BooruServer.presets[1].canonicalAddress).count, 1)
    }

    func testAnimeBoxesMergeIsIdempotentAndPreservesFoldersAndManga() throws {
        let defaults = ReaderPreferences.booruDefaults
        let previous = defaults.object(forKey: "search.retentionDays")
        defaults.removeObject(forKey: "search.retentionDays")
        defer { if let previous { defaults.set(previous, forKey: "search.retentionDays") } }
        let store = try BooruStore()
        for server in BooruServer.presets { try store.saveServer(server) }
        let backup = try AnimeBoxesBackup.parse(BooruUITestSupport.importFixture)
        let manga = try AppDatabase.inMemory()
        _ = try manga.upsertWork(galleryId: 201, title: "Separate")
        let first = try store.importAnimeBoxes(backup, options: .init())
        XCTAssertEqual(first.added, 2)
        XCTAssertEqual(store.selectedServerIDs, ["danbooru", "gelbooru"])
        XCTAssertEqual(store.favorites(serverIDs: store.selectedServerIDs).count, 2)
        for server in store.selectedServers {
            XCTAssertEqual(store.favorites(serverIDs: [server.id], folderID: "site:" + server.canonicalAddress).count, 1)
        }
        let post = try XCTUnwrap(store.favorites(serverID: "danbooru").first)
        let custom = try store.saveFolder(name: "Keep this folder")
        try store.saveFavorite(post, folderID: custom)
        let second = try store.importAnimeBoxes(backup, options: .init())
        XCTAssertEqual(second.added, 0)
        XCTAssertEqual(second.duplicates, 2)
        XCTAssertEqual(store.folderID(for: post), custom)
        XCTAssertEqual(store.servers.count, 3)
        XCTAssertEqual(store.blacklist(serverID: "danbooru"), "spoilers")
        XCTAssertEqual(store.history(serverID: "gelbooru"), ["scenery"], "Imported history is retained indefinitely by default")
        XCTAssertEqual(store.savedTags(serverID: "danbooru", kind: "search"), ["scenery"])
        XCTAssertEqual(try manga.listWorks().map(\.galleryId), [201])
    }

    func testImportedFavoriteIndexSurvivesReopeningAndTracksRemoval() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        let data = Data(String(decoding: BooruUITestSupport.importFixture, as: UTF8.self).replacingOccurrences(of: "201", with: "5194309").utf8)
        do {
            let store = try BooruStore(path: path)
            // Import before the matching servers have been manually configured.
            _ = try store.importAnimeBoxes(.parse(data), options: .init())
        }
        let restored = try BooruStore(path: path)
        for server in restored.selectedServers {
            let post = BooruFixtureSource.post(5194309, server: server)
            XCTAssertTrue(restored.favoriteIDs.contains(post.id))
            XCTAssertTrue(restored.isFavorite(post))
            try restored.saveFavorite(post)
            XCTAssertEqual(restored.favorites(serverID: server.id).count, 1)
            try restored.toggleFavorite(post)
            XCTAssertFalse(restored.favoriteIDs.contains(post.id))
            XCTAssertFalse(restored.isFavorite(post))
        }
    }

    func testAnimeBoxesInvalidFileAndUnsupportedEntriesDoNotDestroyData() throws {
        XCTAssertThrowsError(try AnimeBoxesBackup.parse(Data("{}".utf8)))
        XCTAssertThrowsError(try AnimeBoxesBackup.parse(Data(#"{"servers":[],"favorites":[],"backupVersion":"99"}"#.utf8)))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: BooruUITestSupport.importFixture) as? [String: Any])
        json["servers"] = [["serverName": "Unknown", "url": "https://unknown.invalid", "type": 999]]
        let invalid = try AnimeBoxesBackup.parse(JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(invalid.skippedServers, 1)
        XCTAssertEqual(invalid.skippedFavorites, 2)
        let store = try BooruStore()
        XCTAssertThrowsError(try store.importAnimeBoxes(invalid, options: .init()))
        XCTAssertTrue(store.servers.isEmpty)
        XCTAssertEqual(store.folders().count, 0)
        let valid = try AnimeBoxesBackup.parse(BooruUITestSupport.importFixture)
        var options = AnimeBoxesImportOptions(); options.folderID = "missing"
        XCTAssertThrowsError(try store.importAnimeBoxes(valid, options: options))
        XCTAssertEqual(store.favorites(serverIDs: store.servers.map(\.id)).count, 0)
    }

    func testModePreferencesRemainIndependentAndPreserveLegacyValues() throws {
        let name = "settings-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let db = try AppDatabase.inMemory()
        let env = AppEnvironment(database: db, browserPreferences: defaults)
        XCTAssertEqual(env.mode, .booru)
        XCTAssertEqual(env.gridColumns, 0)
        XCTAssertFalse(env.isSiteVerified)
        env.mode = .manga
        XCTAssertEqual(env.gridColumns, 0)
        env.gridColumns = 4; env.appTheme = .light
        env.defaultTags = "tag:scenery"; env.defaultExcludedTags = "tag:spoilers"
        env.mode = .booru
        XCTAssertEqual(env.gridColumns, 0)
        XCTAssertEqual(env.appTheme, .dark)
        env.gridColumns = 5; env.appTheme = .system
        env.mode = .manga
        XCTAssertEqual(env.gridColumns, 4)
        XCTAssertEqual(env.appTheme, .light)
        let restored = AppEnvironment(database: db, browserPreferences: defaults)
        XCTAssertEqual(restored.defaultTags, "tag:scenery")
        XCTAssertEqual(restored.defaultExcludedTags, "tag:spoilers")
        XCTAssertEqual(restored.gridColumns, 4)
        restored.mode = .booru
        XCTAssertEqual(restored.gridColumns, 5)
        XCTAssertEqual(restored.appTheme, .system)
    }

    func testMangaDefaultTagsComposeWithoutLosingLanguageArtistOrSort() {
        let original = GalleryQuery(language: "japanese", artist: "sample", text: "tag:scenery character:sample", sort: .week)
        let result = original.applyingDefaults(tags: "tag:scenery\ntag:landscape", excluded: "tag:spoilers -tag:gore")
        XCTAssertEqual(result.text, "tag:scenery character:sample tag:landscape -tag:spoilers -tag:gore")
        XCTAssertEqual(result.language, "japanese")
        XCTAssertEqual(result.artist, "sample")
        XCTAssertEqual(result.sort, .week)
        XCTAssertEqual(original.text, "tag:scenery character:sample")
    }

    @MainActor func testCancelledRefreshPreservesPostsAndEmptyQueryCanReload() async throws {
        let loader = BooruFeedLoader(), server = BooruServer.presets[0]
        await loader.load(server: server, source: PartialBooruSource(), query: "", reset: true)
        XCTAssertEqual(loader.posts.map(\.postID), [1])
        let task = Task { await loader.load(server: server, source: PartialBooruSource(), query: "slow", reset: true) }
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(loader.posts.map(\.postID), [1])
        task.cancel()
        await task.value
        XCTAssertEqual(loader.posts.map(\.postID), [1])
        XCTAssertTrue(loader.errors.isEmpty)
        XCTAssertFalse(loader.loading)
        await loader.load(server: server, source: PartialBooruSource(), query: "", reset: true)
        XCTAssertEqual(loader.posts.map(\.postID), [1])
        XCTAssertTrue(loader.didLoad)
    }

    func testSavedFollowsServerSelectionAndDefaultsToEachServersUncategorized() throws {
        let store = try BooruStore()
        let a = BooruServer.presets[0], b = BooruServer.presets[1]
        try store.saveServer(a); try store.saveServer(b)
        let first = BooruFixtureSource.post(1, server: a), second = BooruFixtureSource.post(2, server: b)
        try store.toggleFavorite(first); try store.saveFavorite(second)
        try store.setSelectedServers([a.id])
        XCTAssertEqual(Set(store.visibleFavorites().map(\.id)), Set([first.id]), "each server's images are in its own folders")
        try store.setSelectedServers([a.id, b.id])
        XCTAssertEqual(Set(store.visibleFavorites().map(\.id)), Set([first.id, second.id]))
        try store.setSelectedServers([])
        XCTAssertTrue(store.visibleFavorites().isEmpty)
        XCTAssertEqual(store.favorites(serverIDs: [a.id, b.id]).count, 2)
        XCTAssertEqual(store.folderID(for: first), "site:" + a.canonicalAddress)
        XCTAssertEqual(store.folderID(for: second), "site:" + b.canonicalAddress)
        try store.setBlacklist("id:1", serverID: a.id)
        try store.setSelectedServers([b.id])
        XCTAssertEqual(store.visibleFavorites().map(\.id), [second.id])
        let custom = try store.saveFolder(name: "Custom")
        try store.saveFavorite(first, folderID: custom)
        try store.saveFavorite(first)
        XCTAssertEqual(store.folderID(for: first), custom)
    }

    @MainActor func testMultiServerPaginationKeepsWorkingWhenOneServerFails() async {
        let loader = BooruFeedLoader()
        await loader.load(servers: Array(BooruServer.presets.prefix(2)), source: PartialBooruSource(), query: "", reset: true)
        XCTAssertEqual(loader.posts.map(\.serverID), ["danbooru"])
        XCTAssertNotNil(loader.errors["gelbooru"])
        XCTAssertTrue(loader.hasMore)
        await loader.load(servers: Array(BooruServer.presets.prefix(2)), source: PartialBooruSource(), query: "", reset: false)
        XCTAssertEqual(loader.posts.map(\.postID), [1, 2])
        XCTAssertFalse(loader.hasMore)
    }
}

private actor PartialBooruSource: BooruProviding {
    func posts(server: BooruServer, query: String, page: Int) async throws -> BooruBatch {
        if query == "slow" { try await Task.sleep(for: .seconds(1)) }
        if server.id == "gelbooru" { throw URLError(.secureConnectionFailed) }
        return .init(posts: [BooruFixtureSource.post(Int64(page + 1), server: server)], hasMore: page == 0)
    }
    func suggestions(server: BooruServer, token: String) async throws -> [BooruTag] { [] }
    func pools(server: BooruServer, query: String, page: Int) async throws -> [BooruPool] { [] }
    func poolPosts(server: BooruServer, poolID: Int64, page: Int) async throws -> BooruBatch { .init(posts: [], hasMore: false) }
    func notes(server: BooruServer, postID: Int64) async throws -> [BooruNote] { [] }
}

/// Folders belong to servers: each server has its own folders, starting with Uncategorized, and a
/// global folder is shown and takes images whichever servers are chosen.
final class BooruServerFolderTests: XCTestCase {
    private let danbooru = BooruServer(id: "d", name: "Danbooru", baseURL: URL(string: "https://danbooru.donmai.us")!, engine: .danbooru)
    private let gelbooru = BooruServer(id: "g", name: "Gelbooru", baseURL: URL(string: "https://gelbooru.com")!, engine: .gelbooru)
    private func post(_ id: Int64, _ server: BooruServer, tags: [String] = ["scenery"]) -> BooruPost { BooruFixtureSource.post(id, server: server, tags: tags) }

    /// A library from before folder ownership, as the version before this one left it.
    private func legacyLibrary() throws -> String {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite").path
        let store = try BooruStore(path: path)
        for server in [danbooru, gelbooru] { try store.saveServer(server) }
        try store.database.write { db in
            try db.execute(sql: "DELETE FROM folders")
            try db.execute(sql: "ALTER TABLE folders DROP COLUMN server_id")
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'booru_v13_server_folders'")
            try db.execute(sql: "DELETE FROM settings WHERE key = ?", arguments: [BooruFolderStyle.key])
            let folders: [(String, String, Int64)] = [("unsorted", "", FolderPalette.unsorted), ("site:" + danbooru.canonicalAddress, "danbooru.donmai.us", FolderPalette.colors[1]),
                                                      ("mixed", "Mixed", FolderPalette.colors[2]), ("empty", "Empty", FolderPalette.colors[3]), ("only-g", "Only Gelbooru", FolderPalette.colors[4])]
            for (position, folder) in folders.enumerated() {
                try db.execute(sql: "INSERT INTO folders VALUES (?, ?, ?, ?)", arguments: [folder.0, folder.1, folder.2, position])
            }
            let saved: [(BooruPost, String)] = [(post(1, danbooru), "unsorted"), (post(2, gelbooru), "unsorted"), (post(3, danbooru), "site:" + danbooru.canonicalAddress),
                                                (post(4, danbooru), "mixed"), (post(5, gelbooru), "mixed"), (post(6, gelbooru), "only-g")]
            for (index, (post, folder)) in saved.enumerated() {
                try db.execute(sql: "INSERT INTO favorites (server_id, post_id, payload, saved_at, folder_id) VALUES (?, ?, ?, ?, ?)",
                               arguments: [post.serverID, post.postID, try JSONEncoder().encode(post), Double(index), folder])
            }
            let rule = FolderRule(folder: "mixed", query: "scenery", sources: ["unsorted"])
            try db.execute(sql: "INSERT INTO settings VALUES (?, ?)", arguments: [FolderRule.keyPrefix + "mixed", String(decoding: try JSONEncoder().encode(rule), as: UTF8.self)])
        }
        return path
    }

    func testUpdateKeepsFoldersSharedUntilEachServerIsChosenToHaveItsOwn() throws {
        let path = try legacyLibrary()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let store = try BooruStore(path: path)
        let danbooruUncategorized = "site:" + danbooru.canonicalAddress, gelbooruUncategorized = "site:" + gelbooru.canonicalAddress
        let copy = "mixed@" + gelbooru.canonicalAddress
        XCTAssertNil(store.folder("unsorted"), "the shared Uncategorized splits into each server's own")
        XCTAssertEqual(store.folderID(for: post(1, danbooru)), danbooruUncategorized)
        XCTAssertEqual(store.folderID(for: post(2, gelbooru)), gelbooruUncategorized)
        XCTAssertEqual(store.folderID(for: post(3, danbooru)), danbooruUncategorized, "the server's own folder is its Uncategorized")
        XCTAssertEqual(store.folder(danbooruUncategorized)?.plainName, L10n.text("Uncategorized"))
        XCTAssertEqual(store.folder(danbooruUncategorized)?.color, FolderPalette.colors[1], "keeping its color")
        // Nothing else changes until the person chooses.
        XCTAssertTrue(store.folderStylePending)
        XCTAssertEqual(store.folderStyle, .shared)
        XCTAssertNil(store.folder("mixed")?.serverID, "a folder of several servers stays shared")
        XCTAssertEqual(store.folderID(for: post(4, danbooru)), "mixed")
        XCTAssertEqual(store.folderID(for: post(5, gelbooru)), "mixed")
        XCTAssertNil(store.folder("only-g")?.serverID)
        XCTAssertNil(store.folder(copy))
        XCTAssertEqual(Set(try XCTUnwrap(store.rule(forFolder: "mixed")?.sources)), [danbooruUncategorized, gelbooruUncategorized],
                       "the smart folder reads every server's Uncategorized where it read the shared one")
        XCTAssertEqual(store.folderStyleImpact().folders, 2)
        XCTAssertEqual(store.folderStyleImpact().mixed, 1)
        XCTAssertNil(store.newFolderServer(danbooru.id), "a new folder is shared too")
        XCTAssertTrue(try BooruStore(path: path).folderStylePending, "reopening still waits for the choice")

        // Each server's own folders: the folder goes to the server whose address comes first.
        try store.adoptFolderStyle(.byServer)
        XCTAssertFalse(store.folderStylePending)
        XCTAssertEqual(store.folderID(for: post(4, danbooru)), "mixed")
        XCTAssertEqual(store.folderID(for: post(5, gelbooru)), copy)
        XCTAssertEqual(store.folder("mixed")?.serverID, danbooru.id)
        XCTAssertEqual(store.folder(copy)?.serverID, gelbooru.id)
        XCTAssertEqual(store.folder(copy)?.plainName, "Mixed")
        XCTAssertEqual(store.folder(copy)?.color, FolderPalette.colors[2], "the same name and color in each server")
        XCTAssertEqual(store.folder("only-g")?.serverID, gelbooru.id)
        XCTAssertNil(store.folder("empty")?.serverID, "a folder holding nothing stays global, shown as before")
        XCTAssertEqual(try store.rule(forFolder: "mixed")?.sources, [danbooruUncategorized])
        XCTAssertEqual(try store.rule(forFolder: copy)?.sources, [gelbooruUncategorized])
        XCTAssertEqual(store.newFolderServer(danbooru.id), danbooru.id)

        // Back to shared folders: the copy joins the folder it came from.
        try store.adoptFolderStyle(.shared)
        XCTAssertNil(store.folder(copy))
        XCTAssertEqual(store.folderID(for: post(5, gelbooru)), "mixed")
        XCTAssertNil(store.folder("mixed")?.serverID)
        XCTAssertNil(store.folder("only-g")?.serverID)
        XCTAssertEqual(store.folder(danbooruUncategorized)?.serverID, danbooru.id, "each server keeps its Uncategorized")
        let reopened = try BooruStore(path: path)
        XCTAssertEqual(reopened.folderStyle, .shared)
        XCTAssertFalse(reopened.folderStylePending)
        XCTAssertEqual(reopened.folders().map(\.id), store.folders().map(\.id))
    }

    func testANewLibraryStartsWithEachServersOwnFoldersAndFavoritesListsStayWithTheirServer() throws {
        let store = try BooruStore()
        for server in [danbooru, gelbooru] { try store.saveServer(server) }
        XCTAssertFalse(store.folderStylePending, "a library with nothing to change isn't asked")
        XCTAssertEqual(store.folderStyle, .byServer)
        let list = try store.saveFolder(name: "Group", serverID: danbooru.id)
        let mine = try store.saveFolder(name: "Mine", serverID: danbooru.id)
        try store.adoptFolderStyle(.shared, kept: [list])
        XCTAssertEqual(store.folder(list)?.serverID, danbooru.id, "a folder kept with the server's favorites stays its own")
        XCTAssertNil(store.folder(mine)?.serverID)
    }

    func testSavedShowsTheChosenServersFoldersAndTheGlobalOnes() throws {
        let store = try BooruStore()
        for server in [danbooru, gelbooru] { try store.saveServer(server) }
        try store.setSelectedServers([danbooru.id])
        let mine = try store.saveFolder(name: "Cats", serverID: danbooru.id)
        let theirs = try store.saveFolder(name: "Cats", serverID: gelbooru.id)
        let global = try store.saveFolder(name: "Everything")
        XCTAssertEqual(Set(store.visibleFolders().map(\.id)), ["site:" + danbooru.canonicalAddress, mine, global])
        try store.setSelectedServers([danbooru.id, gelbooru.id])
        XCTAssertEqual(Set(store.visibleFolders().map(\.id)), ["site:" + danbooru.canonicalAddress, "site:" + gelbooru.canonicalAddress, mine, theirs, global],
                       "a name may repeat in another server")
        XCTAssertEqual(store.serverName(ofFolder: try XCTUnwrap(store.folder(theirs))), "Gelbooru")
        XCTAssertNil(store.serverName(ofFolder: try XCTUnwrap(store.folder(global))))
        // An image goes only to its own server's folders, or a global one.
        XCTAssertThrowsError(try store.saveFavorite(post(1, gelbooru), folderID: mine))
        try store.saveFavorite(post(1, gelbooru), folderID: global)
        try store.saveFavorite(post(2, danbooru), folderID: global)
        try store.moveFavorites([post(1, gelbooru), post(2, danbooru)], folderID: mine)
        XCTAssertEqual(store.folderID(for: post(2, danbooru)), mine)
        XCTAssertEqual(store.folderID(for: post(1, gelbooru)), global, "another server's image stays where it was")
        XCTAssertEqual(Set(store.folders(forServer: gelbooru.id).map(\.id)), ["site:" + gelbooru.canonicalAddress, theirs, global])
        // Saved's search reads every folder shown.
        try store.setSelectedServers([gelbooru.id])
        XCTAssertEqual(Set(store.visibleFavorites(query: "scenery").map(\.id)), [post(1, gelbooru).id])
    }

    func testGlobalFolderTurnedBackStaysInEachServerItHoldsImagesOf() throws {
        let store = try BooruStore()
        for server in [danbooru, gelbooru] { try store.saveServer(server) }
        let folder = try store.saveFolder(name: "Wallpapers", serverID: danbooru.id)
        try store.setGlobal(folder, true, emptyServer: nil)
        XCTAssertTrue(try XCTUnwrap(store.folder(folder)).isGlobal)
        try store.saveFavorite(post(1, danbooru), folderID: folder)
        try store.saveFavorite(post(2, gelbooru), folderID: folder)
        try store.setGlobal(folder, false, emptyServer: gelbooru.id)
        let copy = folder + "@" + gelbooru.canonicalAddress
        XCTAssertEqual(store.folder(folder)?.serverID, danbooru.id)
        XCTAssertEqual(store.folderID(for: post(2, gelbooru)), copy)
        XCTAssertEqual(store.folder(copy)?.plainName, "Wallpapers")
        // An empty one goes to the server named for it.
        let empty = try store.saveFolder(name: "Later")
        try store.setGlobal(empty, false, emptyServer: gelbooru.id)
        XCTAssertEqual(store.folder(empty)?.serverID, gelbooru.id)
        // Uncategorized is never global.
        try store.setGlobal("site:" + danbooru.canonicalAddress, true, emptyServer: nil)
        XCTAssertEqual(store.folder("site:" + danbooru.canonicalAddress)?.serverID, danbooru.id)
    }

    func testEachServerSavesWhereItIsToldAndFallsBackToUncategorized() throws {
        let store = try BooruStore()
        try store.saveServer(danbooru)
        let favorites = try store.saveFolder(name: "Favorites", serverID: danbooru.id)
        var chosen = danbooru; chosen.saveFolder = favorites
        try store.saveServer(chosen)
        try store.toggleFavorite(post(1, danbooru))
        XCTAssertEqual(store.folderID(for: post(1, danbooru)), favorites)
        try store.deleteFolder(favorites)
        XCTAssertEqual(store.folderID(for: post(1, danbooru)), "site:" + danbooru.canonicalAddress, "a deleted save folder's images go to Uncategorized")
        try store.toggleFavorite(post(2, danbooru))
        XCTAssertEqual(store.folderID(for: post(2, danbooru)), "site:" + danbooru.canonicalAddress)
    }

    func testDevicesThatSplitDifferentlyEndUpWithOneFolderPerServer() throws {
        let store = try BooruStore()
        for server in [danbooru, gelbooru] { try store.saveServer(server) }
        // One device kept the folder for Gelbooru and the other made Gelbooru a copy as well.
        let folder = try store.saveFolder(name: "Mixed", serverID: gelbooru.id)
        let copy = folder + "@" + gelbooru.canonicalAddress
        try store.database.write { db in
            try db.execute(sql: "INSERT INTO folders (id, name, color, position, server_id) VALUES (?, 'Mixed', 1, 5, ?)", arguments: [copy, gelbooru.id])
        }
        try store.saveFavorite(post(1, gelbooru), folderID: copy)
        try store.database.write { try BooruStore.settleFolders(db: $0) }
        try store.refresh()
        XCTAssertNil(store.folder(copy))
        XCTAssertEqual(store.folderID(for: post(1, gelbooru)), folder)
    }

    func testAnOlderBackupSplitsLikeTheUpdate() throws {
        let store = try BooruStore()
        for server in [danbooru, gelbooru] { try store.saveServer(server) }
        let backup = BooruBackup(servers: [danbooru, gelbooru], folders: [.init(id: "unsorted", name: "", color: FolderPalette.unsorted), .init(id: "mixed", name: "Mixed", color: FolderPalette.colors[2])],
                                 favorites: [.init(post: post(1, danbooru), folderID: "mixed", savedAt: 1), .init(post: post(2, gelbooru), folderID: "mixed", savedAt: 2),
                                             .init(post: post(3, gelbooru), folderID: "unsorted", savedAt: 3)],
                                 history: [], savedTags: [], blacklist: [:], selectedServerIDs: [])
        try store.restoreBackup(backup)
        XCTAssertNil(store.folder("unsorted"))
        XCTAssertEqual(store.folderID(for: post(1, danbooru)), "mixed")
        XCTAssertEqual(store.folderID(for: post(2, gelbooru)), "mixed@" + gelbooru.canonicalAddress)
        XCTAssertEqual(store.folderID(for: post(3, gelbooru)), "site:" + gelbooru.canonicalAddress)
        // A current backup brings each folder back to its server.
        let again = try BooruStore()
        try again.restoreBackup(BooruBackup.decode(store.exportBackup().encoded()))
        XCTAssertEqual(again.folder("mixed@" + gelbooru.canonicalAddress)?.serverID, again.servers.first { $0.canonicalAddress == gelbooru.canonicalAddress }?.id)
    }

    func testDownloadedImageIsKeptInDownloadsUntilDeletedThere() throws {
        defer { DownloadedPosts.shared.set([]) }
        let store = try BooruStore(), server = BooruServer.presets[0]
        try store.saveServer(server)
        let post = BooruFixtureSource.post(7, server: server), other = BooruFixtureSource.post(8, server: server)
        DownloadedPosts.shared.set([post.id])
        let deleted = expectation(forNotification: .downloadedPostsDeleted, object: nil) { ($0.object as? Set<String>) == [post.id] }
        // A finished download saved nowhere lands in Downloads, and is not a favorite.
        XCTAssertTrue(try store.saveToDownloads(post))
        XCTAssertFalse(try store.saveToDownloads(post), "Saved once")
        XCTAssertEqual(store.folderID(for: post), BooruFolder.downloadsID)
        XCTAssertTrue(store.isOnlyInDownloads(post))
        XCTAssertFalse(store.isFavorite(post))
        XCTAssertTrue(try store.favoriteFolders(serverID: server.id).isEmpty, "Never sent to the server's favorites")
        let downloads = try XCTUnwrap(store.folder(BooruFolder.downloadsID))
        XCTAssertTrue(downloads.isGlobal)
        XCTAssertEqual(downloads.plainName, L10n.text("Downloads"))
        XCTAssertEqual(store.visibleFavorites(folderID: BooruFolder.downloadsID).map(\.id), [post.id])
        // Put in another folder, it leaves Downloads and is a favorite.
        let folder = try store.saveFolder(name: "Other", serverID: server.id)
        try store.moveFavorites([post], folderID: folder)
        XCTAssertTrue(store.isFavorite(post))
        XCTAssertTrue(store.visibleFavorites(folderID: BooruFolder.downloadsID).isEmpty)
        // Unfavorited or deleted there, it comes back to Downloads; favorited again, it leaves.
        try store.toggleFavorite(post)
        XCTAssertEqual(store.folderID(for: post), BooruFolder.downloadsID)
        XCTAssertFalse(store.isFavorite(post))
        try store.toggleFavorite(post)
        XCTAssertTrue(store.isFavorite(post))
        try store.removeFavorites([post])
        XCTAssertEqual(store.folderID(for: post), BooruFolder.downloadsID)
        try store.saveFavorite(post)
        XCTAssertNotEqual(store.folderID(for: post), BooruFolder.downloadsID, "Saving without a folder files it where favorites go")
        try store.removeFavorites([post])
        // Like Uncategorized, Downloads cannot be deleted while it holds images, and it stays global.
        XCTAssertThrowsError(try store.deleteFolder(BooruFolder.downloadsID)) { XCTAssertEqual($0 as? FolderDeletionError, .downloadsContainsWorks) }
        try store.adoptFolderStyle(.byServer)
        XCTAssertEqual(store.folder(BooruFolder.downloadsID)?.isGlobal, true)
        // Deleted from Downloads, it leaves the library and its download is deleted.
        try store.removeFavorites([post])
        XCTAssertNil(store.folderID(for: post))
        wait(for: [deleted], timeout: 2)
        // An image that is not downloaded is deleted as before.
        try store.saveFavorite(other)
        try store.removeFavorites([other])
        XCTAssertNil(store.folderID(for: other))
        // A download deleted elsewhere takes its image out of Downloads; a favorite stays.
        try store.saveToDownloads(other)
        try store.leaveDownloads(other)
        XCTAssertNil(store.folderID(for: other))
        try store.saveFavorite(other)
        try store.leaveDownloads(other)
        XCTAssertNotNil(store.folderID(for: other))
        try store.deleteFolder(BooruFolder.downloadsID)
        XCTAssertNil(store.folder(BooruFolder.downloadsID), "An empty one can go")
    }
}
