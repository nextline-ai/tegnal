import XCTest
import GRDB
@testable import TEGNAL

/// Every supported website numbers its works the same way: a number is one saved work.
final class OneWorkPerNumberTests: XCTestCase {
    /// Test builds briefly saved a number once per website. Their libraries fold back into one
    /// work per number, keeping the latest saved, and a folder holds each work once.
    func testTestBuildCopiesFoldIntoTheLatestSavedWork() throws {
        var configuration = Configuration()
        configuration.foreignKeysEnabled = true
        let queue = try DatabaseQueue(configuration: configuration)
        try AppDatabase.migrator.migrate(queue, upTo: "v13_work_site")
        // The tables as those test builds left them.
        try queue.write { db in
            try db.execute(sql: """
            CREATE TABLE works_identity (
                id INTEGER PRIMARY KEY AUTOINCREMENT, gallery_id INTEGER NOT NULL,
                title TEXT, artists TEXT, language TEXT, type TEXT, series TEXT, groups TEXT, tags TEXT, note TEXT,
                bookmarked_at TEXT NOT NULL, published_at TEXT, last_opened_at TEXT, updated_at TEXT, metadata_source TEXT,
                catalog_matched BOOLEAN NOT NULL DEFAULT 0, thumb_status TEXT NOT NULL DEFAULT 'missing', thumb_path TEXT,
                thumb_failed_at TEXT, thumb_page INTEGER DEFAULT 1, site TEXT);
            DROP TABLE works;
            ALTER TABLE works_identity RENAME TO works;
            CREATE UNIQUE INDEX idx_works_identity ON works(gallery_id, COALESCE(site, ''));
            DROP TABLE refresh_queue;
            CREATE TABLE refresh_queue (work_id INTEGER PRIMARY KEY NOT NULL);
            INSERT INTO folders (id, name, created_at) VALUES (10, 'A', '2024-01-01'), (11, 'B', '2024-01-01');
            INSERT INTO works (id, gallery_id, title, note, bookmarked_at, last_opened_at, site, thumb_status, thumb_path)
                VALUES (5, 100, 'Older', 'mine', '2024-01-01', '2024-03-01', 'one.example', 'ready', '/older.jpg'),
                       (6, 100, 'Newer', NULL, '2024-02-01', NULL, 'two.example', 'missing', NULL),
                       (7, 200, 'Alone', NULL, '2024-01-05', NULL, NULL, 'missing', NULL);
            INSERT INTO folder_works VALUES (10, 5, '2024-01-01'), (10, 6, '2024-02-01'), (11, 5, '2024-01-03'), (10, 7, '2024-01-05');
            INSERT INTO refresh_queue VALUES (5), (7);
            """)
        }
        try AppDatabase.migrator.migrate(queue)
        try queue.read { db in
            let works = try Row.fetchAll(db, sql: "SELECT * FROM works ORDER BY gallery_id")
            XCTAssertEqual(works.count, 2)
            let kept = works[0]
            XCTAssertEqual(kept["id"] as Int64, 6, "The latest saved copy stays")
            XCTAssertEqual(kept["title"] as String, "Newer")
            XCTAssertEqual(kept["note"] as String?, "mine", "What it lacked comes from the older copy")
            XCTAssertEqual(kept["last_opened_at"] as String?, "2024-03-01")
            XCTAssertEqual(kept["thumb_path"] as String?, "/older.jpg")
            XCTAssertEqual(kept["site"] as String?, "two.example")
            let links = try Row.fetchAll(db, sql: "SELECT folder_id, work_id, added_at FROM folder_works WHERE work_id = 6 ORDER BY folder_id")
            XCTAssertEqual(links.map { $0["folder_id"] as Int64 }, [10, 11], "The work stays in every folder it was in, once each")
            XCTAssertEqual(links.map { $0["added_at"] as String }, ["2024-02-01", "2024-01-03"], "A folder keeps the latest save")
            XCTAssertEqual(Set(try Int64.fetchAll(db, sql: "SELECT gallery_id FROM refresh_queue")), [100, 200], "The refresh queue names numbers again")
            XCTAssertFalse(try db.indexes(on: "works").contains { $0.name == "idx_works_identity" })
        }
        try queue.write { db in
            XCTAssertThrowsError(try db.execute(sql: "INSERT INTO works (gallery_id, bookmarked_at, site) VALUES (100, '2024-04-01', 'three.example')"),
                                 "A number is one work again")
        }
    }

    func testALibraryWithoutTestBuildCopiesIsLeftAsItWas() throws {
        let database = try AppDatabase.inMemory()
        _ = try database.upsertWork(galleryId: 1, title: "One", site: "one.example")
        _ = try database.upsertWork(galleryId: 1, title: "Again", site: "two.example")
        XCTAssertEqual(try database.dbWriter.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM works") }, 1, "Saving from another website is the same work")
        XCTAssertEqual(try database.getWork(galleryId: 1)?.site, "one.example", "It keeps the website it was first saved from")
    }

    /// A work may be in several folders, once in each; saving it again to a folder keeps the latest save.
    func testSavingAgainToAFolderKeepsTheLatestSave() throws {
        let database = try AppDatabase.inMemory()
        let first = try database.createFolder(name: "First"), second = try database.createFolder(name: "Second")
        _ = try database.upsertWork(galleryId: 3, folderId: first.id)
        try database.addWork(galleryId: 3, folderID: second.id!)
        let addedAt = { (folder: Int64) in try database.dbWriter.read { try String.fetchOne($0, sql: "SELECT added_at FROM folder_works WHERE folder_id = ?", arguments: [folder]) } }
        try database.dbWriter.write { try $0.execute(sql: "UPDATE folder_works SET added_at = '2000-01-01T00:00:00Z' WHERE folder_id = ?", arguments: [second.id]) }
        try database.addWork(galleryId: 3, folderID: second.id!)
        XCTAssertNotEqual(try addedAt(second.id!), "2000-01-01T00:00:00Z", "Saved again, it takes the newer date")
        XCTAssertEqual(try database.dbWriter.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM folder_works WHERE work_id = (SELECT id FROM works WHERE gallery_id = 3)") }, 2,
                       "One link per folder")
    }
}

final class CombinedCatalogTests: XCTestCase {
    func testExploreListsTheWebsitesPickedInTheMenuAsImageModePicksServers() {
        let sites = ["one.example", "two.example", "three.example"]
        func listed(_ chosen: [String]?, active: String = "one.example") -> [String] { AppEnvironment.listedSites(sites, active: active, chosen: chosen) }
        XCTAssertEqual(listed(nil), ["one.example"], "Until someone picks, the checked website alone")
        XCTAssertEqual(listed(["two.example"], active: "three.example"), ["three.example"], "One picked website follows the checked one")
        XCTAssertEqual(listed(["one.example", "three.example"]), ["one.example", "three.example"])
        XCTAssertEqual(listed(["two.example", "three.example"]), sites, "The checked website is always among several")
        XCTAssertEqual(listed([]), [], "Every website can be unpicked")
        XCTAssertEqual(AppEnvironment.listedSites(["one.example"], active: "one.example", chosen: []), ["one.example"], "A single website has no menu")

        let added = AppEnvironment.toggling("three.example", listed: ["one.example"], sites: sites, active: "one.example")
        XCTAssertEqual(added.chosen, ["one.example", "three.example"]); XCTAssertNil(added.check)
        let removed = AppEnvironment.toggling("one.example", listed: ["one.example", "three.example"], sites: sites, active: "one.example")
        XCTAssertEqual(removed.chosen, ["three.example"])
        XCTAssertEqual(removed.check, "three.example", "Unpicking the checked website checks a listed one")
        let none = AppEnvironment.toggling("one.example", listed: ["one.example"], sites: sites, active: "one.example")
        XCTAssertEqual(none.chosen, []); XCTAssertNil(none.check)
    }

    private actor Source: ContentProviding {
        let works: [Int64: NativeGallery]
        let order: [Int64]
        var failure: Error?
        private(set) var listed = 0
        init(_ works: [NativeGallery], failure: Error? = nil) {
            self.works = Dictionary(uniqueKeysWithValues: works.map { ($0.id, $0) })
            order = works.map(\.id); self.failure = failure
        }
        func suggestions(for token: String) async throws -> [TagSuggestion] { [] }
        func gallery(_ id: Int64) async throws -> NativeGallery {
            guard let work = works[id] else { throw ContentError.galleryNotFound }
            return work
        }
        func list(_ query: GalleryQuery, offset: Int, count: Int) async throws -> GalleryBatch {
            if let failure { throw failure }
            listed += 1
            return GalleryBatch(ids: Array(order.dropFirst(offset).prefix(count)), hasMore: order.count > offset + count)
        }
        func image(_ page: GalleryPage, galleryID: Int64, thumbnail: Bool) async throws -> Data { Data() }
    }

    private static func work(_ id: Int64, _ title: String, artist: String = "artist", pages: Int = 20) -> NativeGallery {
        NativeGallery(id: id, title: title, artists: [artist], language: "korean", type: "manga", tags: [], pages: [])
    }

    func testWorksFromEveryWebsiteAreTakenInTurnAndANumberIsShownOnce() async throws {
        let first = Source([Self.work(1, "One"), Self.work(2, "Two"), Self.work(3, "Three")])
        let second = Source([Self.work(9001, "Elsewhere"), Self.work(2, "Two, listed again"), Self.work(9002, "Also elsewhere")])
        let sources: [String: Source] = ["a.example.org": first, "b.example.org": second]
        let catalog = CombinedCatalog(pageSize: 2, sourceFor: { sources[$0]! })
        let sites = ["a.example.org", "b.example.org"]

        let page = try await catalog.list(GalleryQuery(), sites: sites, offset: 0, count: 3)
        XCTAssertEqual(page.items, [FeedItem(id: 1, site: "a.example.org"), FeedItem(id: 9001, site: "b.example.org"), FeedItem(id: 2, site: "a.example.org")])
        XCTAssertTrue(page.hasMore)
        let rest = try await catalog.list(GalleryQuery(), sites: sites, offset: 3, count: 10)
        XCTAssertEqual(rest.items, [FeedItem(id: 3, site: "a.example.org"), FeedItem(id: 9002, site: "b.example.org")],
                       "The second website's copy of a number already shown is left out")
        XCTAssertFalse(rest.hasMore)
        let leftOut = await catalog.leftOut
        XCTAssertEqual(leftOut, 1)

        // A page asked for again is answered again the same way.
        let again = try await catalog.list(GalleryQuery(), sites: sites, offset: 3, count: 10)
        XCTAssertEqual(again.items, rest.items)
    }

    func testAWorkSharedByTwoWebsitesShowsFromTheHigherOne() async throws {
        // The lower website reaches the shared work first in its own list.
        let higher = Source([Self.work(1, "One"), Self.work(7, "Shared")])
        let lower = Source([Self.work(7, "Shared, listed first"), Self.work(9001, "Elsewhere")])
        let sources: [String: Source] = ["a.example.org": higher, "b.example.org": lower]
        let catalog = CombinedCatalog(pageSize: 2, sourceFor: { sources[$0]! })
        let page = try await catalog.list(GalleryQuery(), sites: ["a.example.org", "b.example.org"], offset: 0, count: 10)
        XCTAssertEqual(page.items, [FeedItem(id: 1, site: "a.example.org"), FeedItem(id: 9001, site: "b.example.org"), FeedItem(id: 7, site: "a.example.org")],
                       "The higher website in Website Priority keeps the shared work")
        let swapped = CombinedCatalog(pageSize: 2, sourceFor: { sources[$0]! })
        let reversed = try await swapped.list(GalleryQuery(), sites: ["b.example.org", "a.example.org"], offset: 0, count: 10)
        XCTAssertEqual(reversed.items.first { $0.id == 7 }?.site, "b.example.org", "Changing the order changes which copy shows")
    }

    func testWebsitePriorityReordersTheConnectedWebsites() {
        let defaults = ContentPreferences.defaults
        defaults.set(["a.example.org", "b.example.org", "c.example.org"], forKey: "manga.sites")
        defer { defaults.removeObject(forKey: "manga.sites") }
        ComicSites.reorder(["c.example.org", "a.example.org"])
        XCTAssertEqual(Array(ComicSites.all.prefix(3)), ["c.example.org", "a.example.org", "b.example.org"], "A site the order leaves out keeps its place at the end")
    }

    private typealias Change = FavoriteSyncPlan.SiteChange

    func testFavoritesSyncFollowsTheSideThatChangedACategory() {
        // Category 0 and 1 have folders; 5 is kept for works in other folders.
        let first = FavoriteSyncPlan.make(local: [1: [.category(0)], 9: [.unassigned]], remote: [1: [0], 2: [1], 3: [4]], base: nil,
                                          folders: [0, 1], unassigned: 5, localOnly: [])
        XCTAssertEqual(first.local, [.place(2, [.category(1)]), .place(3, [.unassigned])],
                       "The first sync brings each category into its folder, and one without a folder into Unfiled")
        XCTAssertEqual(first.keepLocal, [9], "The library saved before the sync is not sent all at once")
        XCTAssertTrue(first.site.isEmpty)
        XCTAssertEqual(first.settled, [1: [0], 2: [1], 3: [4]])

        let base: [Int64: Set<Int>] = [1: [0], 2: [1], 3: [0], 4: [1]]
        let plan = FavoriteSyncPlan.make(local: [1: [.category(1)], 2: [.category(1)], 3: [.category(0)], 6: [.unassigned]],
                                         remote: [1: [0], 2: [0], 3: [0], 5: [1]], base: base, folders: [0, 1], unassigned: 5, localOnly: [])
        XCTAssertEqual(plan.local, [.place(2, [.category(0)]), .place(5, [.category(1)])], "Moved and added on the website")
        XCTAssertEqual(plan.site, [Change(id: 1, category: 1, adds: true), Change(id: 6, category: 5, adds: true)],
                       "Moved to another category's folder, and saved in another folder")
        XCTAssertFalse(plan.local.contains(.remove(4)), "A work already gone from both sides needs nothing")

        let both = FavoriteSyncPlan.make(local: [1: [.category(1)]], remote: [1: [2]], base: [1: [0]], folders: [0, 1, 2], unassigned: nil, localOnly: [])
        XCTAssertEqual(both.local, [.place(1, [.category(1), .category(2)])], "Moved on both sides: the folder follows the website too")
        XCTAssertTrue(both.site.isEmpty, "and the website keeps its own")

        let removed = FavoriteSyncPlan.make(local: [1: [.category(0)]], remote: [2: [0]], base: [1: [0], 2: [0]], folders: [0], unassigned: nil, localOnly: [])
        XCTAssertEqual(removed.local, [.remove(1)], "Removed on the website")
        XCTAssertEqual(removed.site, [Change(id: 2, category: 0, adds: false)], "Removed from the library")

        let out = FavoriteSyncPlan.make(local: [1: [.unassigned]], remote: [1: [0]], base: [1: [0]], folders: [0], unassigned: nil, localOnly: [])
        XCTAssertEqual(out.site, [Change(id: 1, category: 0, adds: false)], "Taken out of the category's folder with nowhere else to go")
        XCTAssertTrue(out.local.isEmpty, "It stays in the app")
        let later = FavoriteSyncPlan.make(local: [1: [.unassigned]], remote: [:], base: [:], folders: [0], unassigned: nil, localOnly: [])
        XCTAssertTrue(later.isEmpty, "Without a spare category, works in other folders are never sent")
        let chosen = FavoriteSyncPlan.make(local: [1: [.unassigned]], remote: [:], base: [:], folders: [0], unassigned: 3, localOnly: [])
        XCTAssertEqual(chosen.site, [Change(id: 1, category: 3, adds: true)], "and go once a category is chosen for them")
        XCTAssertTrue(FavoriteSyncPlan.make(local: [1: [.category(0)]], remote: [1: [0]], base: [1: [0]], folders: [0], unassigned: 5, localOnly: []).isEmpty)
    }

    func testListsKeepAWorkInSeveralFoldersAndLeaveListsWithoutFoldersAlone() {
        let plan = FavoriteSyncPlan.make(local: [1: [.category(10), .category(11)], 2: [.category(10)], 3: [.unassigned]],
                                         remote: [1: [10], 2: [10, 11, 30], 3: [30]], base: [1: [10], 2: [10, 11, 30], 3: [30]],
                                         folders: [10, 11], unassigned: 20, localOnly: [], exclusive: false)
        XCTAssertEqual(plan.site, [Change(id: 1, category: 11, adds: true), Change(id: 2, category: 11, adds: false)],
                       "Each folder a work joins or leaves is one list change; a list without a folder keeps it")
        XCTAssertTrue(plan.local.isEmpty)
        XCTAssertEqual(plan.settled[2], [10, 30])

        let gone = FavoriteSyncPlan.make(local: [:], remote: [4: [10, 30]], base: [4: [10, 30]], folders: [10], unassigned: nil, localOnly: [], exclusive: false)
        XCTAssertEqual(gone.site, [Change(id: 4, category: 10, adds: false), Change(id: 4, category: 30, adds: false)],
                       "A work removed from the library leaves every list, or it would come back")
    }

    func testAWorkTheWebsiteCannotKeepIsSentOnlyOncePutInACategoryFolder() {
        let skipped = FavoriteSyncPlan.make(local: [7: [.unassigned]], remote: [:], base: [:], folders: [0], unassigned: 5, localOnly: [7])
        XCTAssertTrue(skipped.isEmpty)
        let moved = FavoriteSyncPlan.make(local: [7: [.category(0)]], remote: [:], base: [:], folders: [0], unassigned: 5, localOnly: [7])
        XCTAssertEqual(moved.stopKeepingLocal, [7])
        XCTAssertEqual(moved.site, [Change(id: 7, category: 0, adds: true)])
    }

    func testFavoritesLeftAloneStayAsTheyAreUntilPutInACategoryFolder() {
        // The person kept the library: 1 and 2 were on the website then, 2 also saved in an app folder.
        let kept = FavoriteSyncPlan.make(local: [2: [.unassigned], 9: [.unassigned]], remote: [1: [0], 2: [0]], base: nil,
                                         folders: [], unassigned: 5, localOnly: [], ignored: [1, 2])
        XCTAssertTrue(kept.local.isEmpty, "Nothing comes into the library")
        XCTAssertTrue(kept.site.isEmpty, "Nothing changes on the website")
        XCTAssertEqual(kept.keepLocal, [9], "The library saved before is not sent either")
        XCTAssertTrue(kept.settled.isEmpty)

        let later = FavoriteSyncPlan.make(local: [2: [.unassigned]], remote: [1: [0], 2: [0], 3: [0]], base: [:],
                                          folders: [0], unassigned: 5, localOnly: [], ignored: [1, 2])
        XCTAssertEqual(later.local, [.place(3, [.category(0)])], "A favorite added afterwards comes in")
        XCTAssertTrue(later.site.isEmpty)

        let filed = FavoriteSyncPlan.make(local: [2: [.category(1)]], remote: [2: [0]], base: [:],
                                          folders: [1], unassigned: nil, localOnly: [], ignored: [2])
        XCTAssertEqual(filed.stopIgnoring, [2], "Put in a category's folder by hand, it is synced after all")
        XCTAssertEqual(filed.site, [Change(id: 2, category: 1, adds: true)])

        let deleted = FavoriteSyncPlan.make(local: [:], remote: [4: [0]], base: [4: [0]], folders: [0], unassigned: nil, localOnly: [], ignored: [4])
        XCTAssertTrue(deleted.isEmpty, "Deleted in the app only, it stays on the website")

        let gone = FavoriteSyncPlan.make(local: [2: [.unassigned]], remote: [:], base: [:], folders: [0], unassigned: 5, localOnly: [], ignored: [2])
        XCTAssertEqual(gone.stopIgnoring, [2])
        XCTAssertEqual(gone.keepLocal, [2], "Gone from the website, it stays in the app and isn't sent back")
        XCTAssertTrue(gone.site.isEmpty)
    }

    func testOnlyCategoriesWithFavoritesTheSyncLooksAfterGetFolders() {
        let favorites = AccountFavorites(categories: [FavoriteCategory(id: 0, name: "A", count: 2), FavoriteCategory(id: 1, name: "B", count: 1),
                                                      FavoriteCategory(id: 2, name: "C", count: 0)],
                                         members: [1: [0], 2: [0], 3: [1]], exclusive: true)
        XCTAssertEqual(favorites.heldCategories(ignoring: []), [0, 1])
        XCTAssertEqual(favorites.heldCategories(ignoring: [1, 3]), [0], "A category holding only favorites left alone gets no folder")
    }

    func testSyncStatesSavedBeforeIgnoredFavoritesStillRead() throws {
        let old = Data(#"{"folders":{"0":"folder-1"},"unassigned":1,"localOnly":[7],"exclusive":true}"#.utf8)
        let state = try JSONDecoder().decode(SiteFavoriteFolders.State.self, from: old)
        XCTAssertEqual(state.folders, [0: "folder-1"])
        XCTAssertNil(state.ignored)
        XCTAssertNil(state.setUpAt)
    }

    func testWorksSavedTogetherAreFoundByTheirSavedTimes() {
        func work(_ id: Int64, _ time: String) -> Work {
            Work(galleryId: id, bookmarkedAt: time)
        }
        // Newest first, as the library lists them.
        let works = [work(1, "2026-11-15T14:00:30Z"), work(2, "2026-11-15T14:00:10Z"), work(3, "2026-11-15T14:00:05Z"),
                     work(4, "2026-11-15T13:59:50Z"), work(5, "2026-11-15T13:59:20Z"), work(6, "2026-11-15T12:00:00Z"),
                     work(7, "2026-11-01T09:00:02Z"), work(8, "2026-11-01T09:00:01Z"), work(9, "not a date")]
        let batches = WorkSaveBatch.make(works, minimum: 2)
        XCTAssertEqual(batches.map(\.ids), [[1, 2, 3, 4, 5], [7, 8]], "Each saved within a minute of the one before, newest run first")
        XCTAssertEqual(batches[0].firstGalleryID, 1)
        XCTAssertTrue(batches[0].broughtIn(at: [ISO8601DateFormatter().date(from: "2026-11-15T13:59:00Z")!]))
        XCTAssertFalse(batches[1].broughtIn(at: [ISO8601DateFormatter().date(from: "2026-11-15T13:59:00Z")!]))
        XCTAssertTrue(WorkSaveBatch.make(works).allSatisfy { $0.ids.count >= WorkSaveBatch.minimum }, "A couple of saves are not a run")
        XCTAssertEqual(WorkMonthDestination.make(works).first?.ids, [1, 2, 3, 4, 5, 6, 7, 8])
    }

    func testFavoriteFoldersRememberStatesAndATurnedOffSync() {
        let defaults = UserDefaults(suiteName: "site-favorites-\(UUID().uuidString)")!
        let store = SiteFavoriteFolders(defaults: defaults)
        XCTAssertNil(store.state(for: "a.example.org"))
        var state = SiteFavoriteFolders.State(folders: [0: "folder-1"], unassigned: 1, exclusive: false)
        state.baseline = [3: [0, 4]]
        store.setState(state, for: "a.example.org")
        XCTAssertEqual(SiteFavoriteFolders(defaults: defaults).state(for: "a.example.org"), state)
        XCTAssertEqual(store.syncedSites, ["a.example.org"])
        store.remove("a.example.org", declined: true)
        XCTAssertNil(store.state(for: "a.example.org"))
        XCTAssertTrue(store.isDeclined("a.example.org"), "Turned off by hand, it is not set up again on its own")
        store.setState(SiteFavoriteFolders.State(), for: "a.example.org")
        XCTAssertFalse(store.isDeclined("a.example.org"), "Turning it back on clears that")
    }

    func testWorksFromOtherFoldersGetOnlyACategoryTheAccountLeftEmpty() {
        func favorites(_ counts: [Int]) -> AccountFavorites {
            AccountFavorites(categories: counts.enumerated().map { FavoriteCategory(id: $0.offset, name: "Favorites \($0.offset)", count: $0.element) },
                             members: [:], exclusive: true)
        }
        XCTAssertEqual(favorites([3, 0, 2, 0]).spareCategory(besides: [0, 2]), 1)
        XCTAssertNil(favorites([3, 4, 2, 1]).spareCategory(besides: [0, 1, 2]), "A category holding favorites without a folder is the account's own")
        XCTAssertNil(favorites(Array(repeating: 1, count: 10)).spareCategory(besides: Set(0..<10)), "All ten categories in use leave none")
    }

    func testFavoriteListsAreReadFromTheFavoritesPage() throws {
        let page = Data(#"<script>const favorites = [{"id":12,"name":"Later [a]","private":1,"galleries":[{"id":101,"time":1},{"id":102,"time":2}]},{"id":3,"name":"","private":0,"galleries":[{"id":101,"time":3}]}]; const favoriteThumbnails = [];</script>"#.utf8)
        let lists = try DocumentCatalogSource.favoriteLists(in: page)
        XCTAssertEqual(lists.categories, [FavoriteCategory(id: 3, name: "fav:3", count: 1), FavoriteCategory(id: 12, name: "Later [a]", count: 2)])
        XCTAssertEqual(lists.members, [101: [3, 12], 102: [12]])
        XCTAssertFalse(lists.exclusive)
    }

    func testOneWebsiteFailingLeavesTheOthersShowing() async throws {
        let working = Source([Self.work(1, "One")])
        let failing = Source([], failure: ContentError.signInRequired)
        let sources: [String: Source] = ["a.example.org": working, "b.example.org": failing]
        let catalog = CombinedCatalog(sourceFor: { sources[$0]! })
        let batch = try await catalog.list(GalleryQuery(), sites: ["a.example.org", "b.example.org"], offset: 0, count: 10)
        XCTAssertEqual(batch.items, [FeedItem(id: 1, site: "a.example.org")])

        let none = CombinedCatalog(sourceFor: { _ in failing })
        do { _ = try await none.list(GalleryQuery(), sites: ["a.example.org", "b.example.org"], offset: 0, count: 10); XCTFail("Every website failing reports it") }
        catch ContentError.signInRequired {}
    }

    func testRequestsReadAnotherWebsitesSavedConnectionInsideItsScope() {
        let defaults = ContentPreferences.defaults
        let saved = defaults.dictionary(forKey: ScopedPreferences.snapshotsKey), address = defaults.string(forKey: "manga.site_address")
        defer {
            defaults.set(saved, forKey: ScopedPreferences.snapshotsKey); defaults.set(address, forKey: "manga.site_address")
        }
        defaults.set("indexed.example.org", forKey: "manga.site_address")
        defaults.set("https://indexed.example.org/", forKey: "manga.resolved_backend_site")
        defaults.set(["keyed.example.org": ["manga.resolved_backend_site": "https://keyed.example.org/", "manga.resolved_protocol": "keyed"]], forKey: ScopedPreferences.snapshotsKey)
        XCTAssertEqual(MangaUrls.home, "https://indexed.example.org/")
        SiteScope.$site.withValue("keyed.example.org") {
            XCTAssertEqual(MangaUrls.home, "https://keyed.example.org/")
            XCTAssertEqual(MangaUrls.preferences.string(forKey: "manga.resolved_protocol"), "keyed")
            MangaUrls.preferences.set("api.keyed.example.org", forKey: "manga.resolved_data_host")
        }
        XCTAssertNotEqual(defaults.string(forKey: "manga.resolved_data_host"), "api.keyed.example.org", "The checked website's connection is untouched")
        XCTAssertEqual((defaults.dictionary(forKey: ScopedPreferences.snapshotsKey)?["keyed.example.org"] as? [String: Any])?["manga.resolved_data_host"] as? String, "api.keyed.example.org")
    }
}

/// Site-account favorites never lose works to a short read, a large removal, another device's
/// choice or a sync cut short.
extension CombinedCatalogTests {
    func testAShortReadNeverStandsForRemovals() {
        let base: [Int64: Set<Int>] = Dictionary(uniqueKeysWithValues: (1...6).map { (Int64($0), Set([0])) })
        var cut = AccountFavorites(categories: [], members: [1: [0]], exclusive: true)
        cut.complete = false
        XCTAssertTrue(FavoriteSyncSafety.isShort(cut, baseline: base), "A read stopped at a limit")
        let empty = AccountFavorites(categories: [], members: [:], exclusive: true)
        XCTAssertTrue(FavoriteSyncSafety.isShort(empty, baseline: base), "Nothing read where the last sync knew six")
        XCTAssertFalse(FavoriteSyncSafety.isShort(empty, baseline: [1: [0], 2: [0]]), "A few may really be gone")
        XCTAssertFalse(FavoriteSyncSafety.isShort(AccountFavorites(categories: [], members: [1: [0]], exclusive: true), baseline: base))

        XCTAssertEqual(FavoriteSyncSafety.filled([1: [2]], baseline: [1: [0], 2: [0]], exclusive: true), [1: [2], 2: [0]],
                       "A favorite in one category is where the read found it; one not read stays as it was")
        XCTAssertEqual(FavoriteSyncSafety.filled([1: [2]], baseline: [1: [0], 2: [0]], exclusive: false), [1: [0, 2], 2: [0]],
                       "Lists keep what the read missed")

        // Work 1 is gone from the read, work 2 from the library, work 3 was saved in the app.
        let remote: [Int64: Set<Int>] = [2: [0], 4: [0, 1]]
        let plan = FavoriteSyncPlan.make(local: [1: [.category(0)], 3: [.category(0)], 4: [.category(0)]], remote: remote, base: [1: [0], 2: [0], 4: [0, 1]],
                                         folders: [0, 1], unassigned: nil, localOnly: [], exclusive: false)
        XCTAssertTrue(plan.local.contains(.remove(1)))
        XCTAssertTrue(plan.site.contains { !$0.adds })
        let safe = FavoriteSyncSafety.withoutRemovals(plan, remote: remote, base: [1: [0], 2: [0], 4: [0, 1]])
        XCTAssertFalse(safe.local.contains(.remove(1)), "Nothing leaves the library")
        XCTAssertFalse(safe.site.contains { !$0.adds }, "Nothing leaves the website")
        XCTAssertFalse(safe.site.contains { $0.id == 4 }, "A move that takes a work out of a list waits too")
        XCTAssertTrue(safe.site.contains(FavoriteSyncPlan.SiteChange(id: 3, category: 0, adds: true)), "Additions still go")
        XCTAssertEqual(safe.settled[1], [0])
        XCTAssertEqual(safe.settled[2], [0])
        XCTAssertEqual(safe.settled[4], [0, 1])
    }

    func testManyRemovalsWaitForAnAnswerGivenOnce() {
        func plan(removing count: Int, of total: Int) -> FavoriteSyncPlan {
            let ids = (1...total).map(Int64.init)
            let base = Dictionary(uniqueKeysWithValues: ids.map { ($0, Set([0])) })
            let remote = base.filter { $0.key > Int64(count) }
            return FavoriteSyncPlan.make(local: base.mapValues { _ in [.category(0)] }, remote: remote, base: base,
                                         folders: [0], unassigned: nil, localOnly: [])
        }
        XCTAssertNil(FavoriteSyncSafety.question(plan(removing: 9, of: 20), synced: 20, approved: nil), "Fewer than ten go ahead")
        XCTAssertNil(FavoriteSyncSafety.question(plan(removing: 10, of: 41), synced: 41, approved: nil), "Under a quarter go ahead")
        let question = FavoriteSyncSafety.question(plan(removing: 10, of: 40), synced: 40, approved: nil)
        XCTAssertEqual(question?.local, Set((1...10).map(Int64.init)))
        XCTAssertEqual(question?.site, [])
        XCTAssertNil(FavoriteSyncSafety.question(plan(removing: 10, of: 40), synced: 40, approved: question), "Agreed to, they aren't asked again")

        // Taken out of the library: the website side is weighed on its own.
        let base = Dictionary(uniqueKeysWithValues: (1...12).map { (Int64($0), Set([0])) })
        let gone = FavoriteSyncPlan.make(local: [:], remote: base, base: base, folders: [0], unassigned: nil, localOnly: [])
        XCTAssertEqual(FavoriteSyncSafety.question(gone, synced: 12, approved: nil)?.site.count, 12)

        // Only so many requests go in one sync: the rest of an approval waits for the next.
        var settled: [Int64: Set<Int>] = [:]
        for id in 11...12 { settled[Int64(id)] = [0] }
        let approved = FavoriteRemovals(local: [99], site: Set(base.keys))
        let rest = FavoriteSyncSafety.remaining(approved, plan: gone, settled: settled, readInFull: true)
        XCTAssertEqual(rest?.site, [11, 12])
        XCTAssertEqual(rest?.local, [], "A full read made every removal from the library")
        XCTAssertEqual(FavoriteSyncSafety.remaining(approved, plan: gone, settled: settled, readInFull: false)?.local, [99])
        XCTAssertNil(FavoriteSyncSafety.remaining(approved, plan: gone, settled: [:], readInFull: true))
    }

    func testKeepingEverythingPutsBackWhatEachSideLost() {
        // 1 is gone from the website, 2 from the library.
        let base: [Int64: Set<Int>] = [1: [0], 2: [0], 3: [0]]
        let kept = FavoriteSyncSafety.keepingEverything(FavoriteRemovals(local: [1], site: [2]), baseline: base)
        XCTAssertEqual(kept, [3: [0]])
        let plan = FavoriteSyncPlan.make(local: [1: [.category(0)], 3: [.category(0)]], remote: [2: [0], 3: [0]], base: kept,
                                         folders: [0], unassigned: nil, localOnly: [])
        XCTAssertEqual(plan.site, [FavoriteSyncPlan.SiteChange(id: 1, category: 0, adds: true)], "Sent back to the website")
        XCTAssertEqual(plan.local, [.place(2, [.category(0)])], "Saved again in the library")
    }

    func testTheRecordKeptWhileSendingSendsAgainAfterAnInterruption() {
        let remote: [Int64: Set<Int>] = [1: [0], 2: [0]]
        let plan = FavoriteSyncPlan.make(local: [1: [.category(1)], 2: [.category(0)], 3: [.category(0)]], remote: remote, base: remote,
                                         folders: [0, 1], unassigned: nil, localOnly: [])
        XCTAssertEqual(Set(plan.site.map(\.id)), [1, 3])
        let before = FavoriteSyncSafety.beforeSending(plan.settled, plan: plan, remote: remote)
        XCTAssertEqual(before, [1: [0], 2: [0]], "Works still to send are recorded as the website held them")
        // Cut short there: the next sync finds the library ahead and sends again rather than undoing it.
        let again = FavoriteSyncPlan.make(local: [1: [.category(1)], 2: [.category(0)], 3: [.category(0)]], remote: remote, base: before,
                                          folders: [0, 1], unassigned: nil, localOnly: [])
        XCTAssertEqual(again.site, plan.site)
        XCTAssertTrue(again.local.isEmpty)
    }

    func testWorksLeftAloneTravelToOtherDevicesAndStayTakenOut() throws {
        let suites = ["kept-a-\(UUID().uuidString)", "kept-b-\(UUID().uuidString)"]
        defer { for suite in suites { UserDefaults().removePersistentDomain(forName: suite) } }
        let a = try XCTUnwrap(UserDefaults(suiteName: suites[0])), b = try XCTUnwrap(UserDefaults(suiteName: suites[1]))
        let first = SiteFavoriteFolders(defaults: a), second = SiteFavoriteFolders(defaults: b)
        let key = SiteFavoriteFolders.mangaKeys.kept
        XCTAssertTrue(LibrarySyncAdapter.commonPreferences.contains(key))
        XCTAssertTrue(LibrarySyncAdapter.booruPreferences.contains(SiteFavoriteFolders.booruKeys.kept))
        let site = "a.example.org"
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        func carry(_ from: UserDefaults, _ to: UserDefaults) { to.set(from.object(forKey: key), forKey: key) }

        var state = SiteFavoriteFolders.State()
        state.ignored = [1, 2]
        first.setState(state, for: site, now: day)
        carry(a, b)
        var other = SiteFavoriteFolders.State()
        other.ignored = [3]
        second.mergeKept(into: &other, site: site, now: day.addingTimeInterval(10))
        XCTAssertEqual(other.ignored, [1, 2, 3], "What one device left alone, the other leaves alone too")
        second.setState(other, for: site, now: day.addingTimeInterval(20))
        let record = b.dictionary(forKey: key) as? [String: [String: Double]]
        XCTAssertEqual(record?[site]?["1"], day.timeIntervalSince1970, "A choice merged in keeps its time")
        XCTAssertEqual(record?[site]?["3"], day.addingTimeInterval(10).timeIntervalSince1970, "This device's own is added to the record")

        // Put in a category's folder on the second device: no longer left alone, and the first follows.
        other.ignored = [1, 3]
        second.setState(other, for: site, now: day.addingTimeInterval(30))
        carry(b, a)
        var back = try XCTUnwrap(first.state(for: site))
        first.mergeKept(into: &back, site: site, now: day.addingTimeInterval(40))
        XCTAssertEqual(back.ignored, [1, 3], "Taken out on one device, it doesn't come back from another's copy")
        first.setState(back, for: site, now: day.addingTimeInterval(50))
        XCTAssertEqual((a.dictionary(forKey: key) as? [String: [String: Double]])?[site]?["2"], -day.addingTimeInterval(30).timeIntervalSince1970)
    }

    /// The comics website sync end to end, with the website's reads handed in and nothing sent.
    @MainActor func testComicsFavoritesSyncKeepsWorksThroughShortReadsLargeRemovalsAndDeletedCategories() async throws {
        let site = "safety-\(UUID().uuidString.prefix(8).lowercased()).example.org"
        let cookie = try XCTUnwrap(HTTPCookie(properties: [.domain: site, .path: "/", .name: "token", .value: "sample",
                                                           .expires: Date().addingTimeInterval(86_400)]))
        XCTAssertTrue(SiteAccount.signIn(session: [cookie], host: site))
        let store = SiteFavoriteFolders.shared
        defer {
            SiteAccount.signOut(host: site)
            store.remove(site, declined: false)
            let key = SiteFavoriteFolders.mangaKeys.kept
            var record = ContentPreferences.defaults.dictionary(forKey: key) ?? [:]
            record[site] = nil
            ContentPreferences.defaults.set(record, forKey: key)
        }
        let suite = "comics-safety-\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let env = AppEnvironment(database: try .inMemory(), browserPreferences: try XCTUnwrap(UserDefaults(suiteName: suite)))
        env.setCoverQueueActive(false)
        let db = env.database
        let category = try XCTUnwrap(db.createFolder(name: "Favorites 0").id), mine = try XCTUnwrap(db.createFolder(name: "Mine").id)
        // 1 is in the category's folder and the person's own; 2 is only in their own (the category
        // kept for other folders, 5); 3–40 only in the category's folder.
        _ = try db.upsertWork(galleryId: 2, folderId: mine, site: site)
        for id in [1] + Array(3...40) { _ = try db.upsertWork(galleryId: Int64(id), folderId: category, site: site) }
        try db.addWork(galleryId: 1, folderID: mine)
        var state = SiteFavoriteFolders.State(unassigned: 5, exclusive: true)
        state.folders = [0: try db.identity(ofFolder: category)]
        state.baseline = Dictionary(uniqueKeysWithValues: (1...40).map { (Int64($0), Set([$0 == 2 ? 5 : 0])) })
        state.lastPull = Date()
        store.setState(state, for: site)
        func read(_ ids: ClosedRange<Int>?, complete: Bool = true, categories: [Int] = [0]) -> AccountFavorites {
            var favorites = AccountFavorites(categories: (categories + [5]).map { FavoriteCategory(id: $0, name: "Favorites \($0)", count: $0 == 5 ? 0 : 1) },
                                             members: Dictionary(uniqueKeysWithValues: (ids.map(Array.init) ?? []).map { (Int64($0), Set([$0 == 2 ? 5 : categories[0]])) }),
                                             exclusive: true)
            favorites.complete = complete
            return favorites
        }
        func saved() throws -> Set<Int64> { Set(try db.galleryIDs(inFolder: category)) }

        // A: an empty read where forty were, and a read stopped at its limit, remove nothing.
        _ = try await env.syncSiteFavorites(site: site, remote: read(nil))
        XCTAssertEqual(try saved().count, 39, "An empty read is not forty removals")
        XCTAssertNotNil(try db.getWork(galleryId: 2))
        _ = try await env.syncSiteFavorites(site: site, remote: read(1...5, complete: false))
        XCTAssertEqual(try saved().count, 39, "A read cut short is not thirty-five removals")
        XCTAssertEqual(store.state(for: site)?.baseline?.count, 40)

        // D: gone from the website, a work in a category's folder and the person's own leaves only the
        // category's; one only in their own folders, and one only in the category's, leave the library.
        _ = try await env.syncSiteFavorites(site: site, remote: read(6...40))
        XCTAssertEqual(try saved(), Set((6...40).map(Int64.init)))
        XCTAssertNotNil(try db.getWork(galleryId: 1), "Kept in a folder of the person's own")
        XCTAssertEqual(try db.folderIDs(galleryId: 1), [mine])
        XCTAssertTrue(store.state(for: site)?.localOnly.contains(1) == true, "and in the app only from then on")
        XCTAssertNil(try db.getWork(galleryId: 2), "Only in the person's own folders, it follows the website's category for other folders")
        XCTAssertNil(try db.getWork(galleryId: 3), "Only in the category's folder, it follows the website")
        let next = try await env.syncSiteFavorites(site: site, remote: read(6...40))
        XCTAssertEqual(next?.site, [], "It isn't sent back to the website")

        // B: twenty of thirty-five gone at once waits for an answer, alerted once.
        let held = try await env.syncSiteFavorites(site: site, remote: read(6...20))
        XCTAssertNil(held)
        XCTAssertEqual(try saved().count, 35, "Nothing is removed while the sync waits")
        XCTAssertEqual(env.favoriteRemovalAlert?.removals.local, Set((21...40).map(Int64.init)))
        XCTAssertEqual(env.siteFavoriteRemovalQuestion(site: site)?.removals.local.count, 20)
        env.favoriteRemovalAlert = nil
        _ = try await env.syncSiteFavorites(site: site, pull: false)
        _ = try await env.syncSiteFavorites(site: site, remote: read(6...20))
        XCTAssertNil(env.favoriteRemovalAlert, "The same question isn't alerted twice")
        XCTAssertEqual(try saved().count, 35)
        try await env.answerSiteFavoriteRemovals(site: site, remove: true, remote: read(6...20))
        XCTAssertEqual(try saved(), Set((6...20).map(Int64.init)), "Agreed to, the removals are made")
        XCTAssertNil(env.siteFavoriteRemovalQuestion(site: site))
        _ = try await env.syncSiteFavorites(site: site, remote: read(6...20))
        XCTAssertNil(store.state(for: site)?.pendingRemovals, "and not asked about again")

        // Twelve taken out of the library at once: kept, they come back from the website.
        for id in 6...17 { try db.deleteWork(galleryId: Int64(id)) }
        let waiting = try await env.syncSiteFavorites(site: site, pull: false)
        XCTAssertNil(waiting)
        XCTAssertEqual(env.siteFavoriteRemovalQuestion(site: site)?.removals.site.count, 12)
        try await env.answerSiteFavoriteRemovals(site: site, remove: false, remote: read(6...20))
        XCTAssertEqual(try saved(), Set((6...20).map(Int64.init)), "Keeping everything saves them again")
        XCTAssertNil(store.state(for: site)?.pendingRemovals)

        // D: a category deleted on the website unlinks its folder, which keeps its works.
        _ = try await env.syncSiteFavorites(site: site, remote: read(18...20, categories: [1]))
        XCTAssertNil(store.state(for: site)?.folders[0])
        XCTAssertEqual(Set(try db.galleryIDs(inFolder: category)).intersection(Set((6...17).map(Int64.init))), Set((6...17).map(Int64.init)))
        XCTAssertNotNil(try db.getWork(galleryId: 6))
    }
}
