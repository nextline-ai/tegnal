import XCTest
import SwiftUI
import GRDB
@testable import TEGNAL

@MainActor final class FolderRuleTests: XCTestCase {
    private var env: AppEnvironment!
    private var database: AppDatabase { env.database }

    override func setUp() {
        super.setUp()
        env = AppEnvironment.preview()
        clearPreferences()
    }

    private func clearPreferences() {
        for key in [LibrarySavePreferences.defaultFolderKey, LibrarySavePreferences.legacyDefaultFolderKey, LibrarySavePreferences.rulesEnabledKey] {
            ReaderPreferences.defaults.removeObject(forKey: key)
        }
    }

    private func setDefaultFolder(_ folder: Folder) throws {
        ReaderPreferences.defaults.set(try database.identity(ofFolder: folder.id!), forKey: LibrarySavePreferences.defaultFolderKey)
    }

    private func rule(_ query: String, excluded: String = "", everyFolder: Bool = false) -> FolderRule {
        FolderRule(folder: "", query: query, excluded: excluded, includesOtherFolders: everyFolder ? true : nil)
    }

    override func tearDown() {
        clearPreferences()
        super.tearDown()
    }

    private func gallery(_ id: Int64, language: String = "korean", tags: [String] = ["female:sole female", "tag:full color"]) -> NativeGallery {
        NativeGallery(id: id, title: "Work \(id)", artists: ["Some Artist"], language: language, type: "manga", tags: tags, pages: [])
    }

    private func save(_ id: Int64, language: String = "korean", tags: [String] = ["female:sole female", "tag:full color"]) throws {
        _ = try database.upsertWork(galleryId: id, folderId: try database.defaultSaveFolder().id, title: "Work \(id)", artists: "Some Artist",
                                    language: language, type: "manga", tags: tags.joined(separator: ", "))
    }

    private func ids(_ query: String) throws -> [Int64] {
        try database.listWorks(query: query).map(\.galleryId).sorted()
    }

    private func folderNames(_ id: Int64) throws -> Set<String> {
        let folders = try database.listFolders()
        return Set(try database.folderIDs(galleryId: id).compactMap { folder in folders.first { $0.id == folder }?.name })
    }

    func testSearchReadsFieldsExactlyAndHonorsExclusions() throws {
        try save(1)
        try save(2, language: "japanese", tags: ["female:sole female"])
        try save(3, language: "english", tags: ["female:sole dickgirl"])
        XCTAssertEqual(try ids("language:korean"), [1])
        XCTAssertEqual(try ids("female:sole_female"), [1, 2])
        XCTAssertEqual(try ids("female:sole"), [], "A field value matches one whole tag")
        XCTAssertEqual(try ids("female:sole_female -language:japanese"), [1])
        XCTAssertEqual(try ids("female:sole_female language:japanese"), [2])
        XCTAssertEqual(try ids("sole"), [1, 2, 3], "A plain word still searches every field")
        XCTAssertEqual(try ids("artist:some_artist"), [1, 2, 3])
        XCTAssertEqual(try ids("100%"), [])
    }

    func testExclusionsAloneDoNotCountAsAQuery() throws {
        try save(1)
        XCTAssertTrue(WorkQuery("", excluding: "language:korean").isEmpty)
        XCTAssertEqual(try database.matchingWorkCount(rule("", excluded: "language:japanese")), 0)
    }

    func testFolderFilledFromATagKeepsOtherFoldersAndLeavesUnfiled() throws {
        let favorites = try database.createFolder(name: "Favorites")
        try save(1)
        try database.addWork(galleryId: 1, folderID: favorites.id!)
        try save(2)
        try save(3, language: "japanese")
        let korean = try database.createFolder(name: "Korean")
        XCTAssertEqual(try database.matchingWorkCount(rule("language:korean")), 1)
        XCTAssertEqual(try database.matchingWorkCount(rule("language:korean", everyFolder: true)), 2)
        try database.addMatchingWorks(rule("language:korean", everyFolder: true), toFolder: korean.id!)
        XCTAssertEqual(try folderNames(1), ["Favorites", "Korean"])
        XCTAssertEqual(try folderNames(2), ["Korean"])
        XCTAssertEqual(try folderNames(3), ["미분류"])
    }

    func testUnfiledCanBeASmartFolderLikeAnyOther() throws {
        XCTAssertTrue(try database.folderChoices().allSatisfy(\.canBeSmart), "Unfiled can be a smart folder too")
        let unfiled = try XCTUnwrap(database.listFolders().first { $0.name == "미분류" })
        let other = try database.createFolder(name: "Other")
        try database.saveFolderRule(folderID: unfiled.id!, query: "language:japanese", excluded: "", keepsOriginal: false)
        try save(1, language: "japanese")
        try database.moveWorkToFolder(galleryId: 1, targetFolderId: other.id!)
        try database.addMatchingWorks(try XCTUnwrap(database.rule(forFolder: database.identity(ofFolder: unfiled.id!))), toFolder: unfiled.id!)
        XCTAssertEqual(try folderNames(1), ["Other"], "Its own rule never pulls works out of folders it does not look in")
    }

    func testDownloadedWorkIsKeptInDownloadsUntilDeletedThere() throws {
        defer { DownloadedWorks.shared.set([]) }
        DownloadedWorks.shared.set([7])
        let deleted = expectation(forNotification: .downloadedWorksDeleted, object: nil) { ($0.object as? Set<Int64>) == [7] }
        // A finished download saved nowhere lands in Downloads, and is not bookmarked.
        XCTAssertTrue(try database.saveToDownloads(gallery(7), site: nil))
        XCTAssertFalse(try database.saveToDownloads(gallery(7), site: nil), "Saved once")
        let downloads = try XCTUnwrap(database.downloadsFolderID())
        XCTAssertEqual(try database.galleryIDs(inFolder: downloads), [7])
        XCTAssertTrue(try database.isOnlyInDownloads(galleryId: 7))
        XCTAssertEqual(L10n.folderName(AppDatabase.downloadsName), L10n.text("Downloads"))
        // Put in another folder, it leaves Downloads.
        let other = try database.createFolder(name: "Other")
        try database.moveSelectedWorks([7], to: other.id!, from: downloads)
        XCTAssertEqual(try database.galleryIDs(inFolder: downloads), [])
        try database.moveWorkToFolder(galleryId: 7, targetFolderId: downloads)
        XCTAssertEqual(try database.galleryIDs(inFolder: downloads), [7])
        try database.addWork(galleryId: 7, folderID: other.id!)
        XCTAssertEqual(try database.galleryIDs(inFolder: downloads), [], "However it gets into another folder")
        // Deleted from there, it comes back to Downloads with its information.
        try database.setNote(galleryId: 7, note: "kept")
        try database.deleteSelectedWorks([7])
        XCTAssertEqual(try database.galleryIDs(inFolder: downloads), [7])
        XCTAssertEqual(try database.getWork(galleryId: 7)?.note, "kept")
        try database.addWork(galleryId: 7, folderID: other.id!)
        try database.deleteWork(galleryId: 7)
        XCTAssertEqual(try database.galleryIDs(inFolder: downloads), [7])
        // Like Unfiled, Downloads cannot be deleted while it holds works.
        XCTAssertThrowsError(try database.deleteFolder(id: downloads)) { XCTAssertEqual($0 as? FolderDeletionError, .downloadsContainsWorks) }
        // Deleted from Downloads, it leaves the library and its download is deleted.
        try database.deleteWork(galleryId: 7)
        XCTAssertNil(try database.getWork(galleryId: 7))
        wait(for: [deleted], timeout: 2)
        // A work that is not downloaded is deleted as before.
        try save(8)
        try database.deleteWork(galleryId: 8)
        XCTAssertNil(try database.getWork(galleryId: 8))
        // A download deleted elsewhere takes its work out of Downloads.
        try database.saveToDownloads(gallery(9), site: nil)
        try database.leaveDownloads(galleryId: 9)
        XCTAssertNil(try database.getWork(galleryId: 9))
        try database.deleteFolder(id: downloads)
        XCTAssertNil(try database.downloadsFolderID(), "An empty one can go")
    }

    func testRemovingAWorkFromItsOnlyFolderTakesItOutOfTheLibrary() throws {
        let one = try database.createFolder(name: "One"), two = try database.createFolder(name: "Two")
        try save(1)
        try database.addWork(galleryId: 1, folderID: one.id!)
        try database.addWork(galleryId: 1, folderID: two.id!)
        XCTAssertEqual(Set(try database.galleryIDs(inFolder: one.id!)), [1])
        try database.removeWork(galleryId: 1, fromFolder: one.id!)
        XCTAssertEqual(try folderNames(1), ["Two"])
        try database.removeWork(galleryId: 1, fromFolder: two.id!)
        XCTAssertNil(try database.getWork(galleryId: 1), "Like removing its bookmark")
        let identity = try database.identity(ofFolder: two.id!)
        XCTAssertEqual(try database.folderID(identity: identity), two.id)
    }

    func testRuleAppliesToNewSavesAndRespectsItsExclusions() throws {
        let korean = try database.createFolder(name: "Korean")
        try database.saveFolderRule(folderID: korean.id!, query: "language:korean", excluded: "tag:spoiler")
        try save(1)
        try save(2, tags: ["tag:spoiler"])
        try save(3, language: "japanese")
        XCTAssertEqual(try folderNames(1), ["Korean"])
        XCTAssertEqual(try folderNames(2), ["미분류"])
        XCTAssertEqual(try folderNames(3), ["미분류"])
    }

    func testFillingAFolderLeavesWorksInOtherFoldersByDefault() throws {
        let favorites = try database.createFolder(name: "Favorites")
        try save(1)
        try database.addWork(galleryId: 1, folderID: favorites.id!)
        try save(2)
        let korean = try database.createFolder(name: "Korean")
        try database.addMatchingWorks(rule("language:korean"), toFolder: korean.id!)
        XCTAssertEqual(try folderNames(1), ["Favorites"])
        XCTAssertEqual(try folderNames(2), ["Korean"])
    }

    func testRuleFilesWorksFromTheDefaultSaveFolderAndKeepsThemThere() throws {
        let inbox = try database.createFolder(name: "Inbox")
        try setDefaultFolder(inbox)
        let korean = try database.createFolder(name: "Korean")
        try database.saveFolderRule(folderID: korean.id!, query: "language:korean", excluded: "")
        try save(1)
        XCTAssertEqual(try folderNames(1), ["Inbox", "Korean"])
        _ = try database.upsertWork(galleryId: 2, folderId: try database.listFolders().first { $0.name == "미분류" }?.id, language: "korean", tags: "tag:full color")
        XCTAssertEqual(try folderNames(2), ["Korean"], "Unfiled stays a target when another folder is the default")
    }

    func testRuleLeavesOtherFoldersAloneUnlessItIncludesThem() throws {
        let favorites = try database.createFolder(name: "Favorites")
        let korean = try database.createFolder(name: "Korean")
        try database.saveFolderRule(folderID: korean.id!, query: "language:korean", excluded: "")
        _ = try database.upsertWork(galleryId: 1, folderId: favorites.id, language: "korean", tags: "tag:full color")
        XCTAssertEqual(try folderNames(1), ["Favorites"])

        try database.saveFolderRule(folderID: korean.id!, query: "language:korean", excluded: "", includesOtherFolders: true)
        _ = try database.upsertWork(galleryId: 2, folderId: favorites.id, language: "korean", tags: "tag:full color")
        XCTAssertEqual(try folderNames(2), ["Favorites", "Korean"])
    }

    func testFillingAFolderTakesWorksFromTheDefaultSaveFolderButNotAnother() throws {
        let inbox = try database.createFolder(name: "Inbox"), kept = try database.createFolder(name: "Kept")
        try setDefaultFolder(inbox)
        try save(1)
        try save(2)
        try database.addWork(galleryId: 2, folderID: kept.id!)
        let korean = try database.createFolder(name: "Korean")
        XCTAssertEqual(try database.matchingWorkCount(rule("language:korean")), 1)
        try database.addMatchingWorks(rule("language:korean"), toFolder: korean.id!)
        XCTAssertEqual(try folderNames(1), ["Inbox", "Korean"])
        XCTAssertEqual(try folderNames(2), ["Inbox", "Kept"], "A work also placed in another folder was already sorted")
    }

    func testMovingRuleTakesANewSaveOutOfTheDefaultSaveFolder() throws {
        let inbox = try database.createFolder(name: "Inbox")
        try setDefaultFolder(inbox)
        let korean = try database.createFolder(name: "Korean")
        try database.saveFolderRule(folderID: korean.id!, query: "language:korean", excluded: "", keepsOriginal: false)
        try save(1)
        XCTAssertEqual(try folderNames(1), ["Korean"], "A moving rule leaves no copy in the folder the work landed in")
        try save(2, language: "japanese")
        XCTAssertEqual(try folderNames(2), ["Inbox"])
    }

    func testCopyingRuleKeepsANewSaveWhereItLanded() throws {
        let inbox = try database.createFolder(name: "Inbox")
        try setDefaultFolder(inbox)
        let korean = try database.createFolder(name: "Korean")
        try database.saveFolderRule(folderID: korean.id!, query: "language:korean", excluded: "", keepsOriginal: true)
        try save(1)
        XCTAssertEqual(try folderNames(1), ["Inbox", "Korean"])
        XCTAssertTrue(FolderRule(folder: "", query: "x").copies, "Rules saved before the choice keep copying")
    }

    func testFirstMovingRuleInFolderOrderTakesTheWorkAndCopiesStillApply() throws {
        let korean = try database.createFolder(name: "Korean"), color = try database.createFolder(name: "Color"), all = try database.createFolder(name: "Everything")
        try database.saveFolderRule(folderID: color.id!, query: "tag:full_color", excluded: "", keepsOriginal: false)
        try database.saveFolderRule(folderID: korean.id!, query: "language:korean", excluded: "", keepsOriginal: false)
        try database.saveFolderRule(folderID: all.id!, query: "language:korean", excluded: "", keepsOriginal: true)
        try save(1)
        XCTAssertEqual(try folderNames(1), ["Korean", "Everything"], "Korean comes before Color in folder order; a copying rule adds too")
    }

    func testFillingWithAMovingRuleTakesWorksOutOfTheFoldersItLooksIn() throws {
        let favorites = try database.createFolder(name: "Favorites"), kept = try database.createFolder(name: "Kept")
        try save(1)
        try database.addWork(galleryId: 1, folderID: favorites.id!)
        try save(2)
        try database.addWork(galleryId: 2, folderID: kept.id!)
        try save(3)
        let korean = try database.createFolder(name: "Korean")
        let favoritesID = try database.identity(ofFolder: favorites.id!)
        var moving = FolderRule(folder: try database.identity(ofFolder: korean.id!), query: "language:korean", sources: [favoritesID], keepsOriginal: false)
        XCTAssertEqual(try database.matchingWorkCount(moving), 1)
        XCTAssertEqual(try database.matchingWorkCountElsewhere(moving), 2, "Kept and Unfiled match but are not looked in")
        try database.addMatchingWorks(moving, toFolder: korean.id!)
        XCTAssertEqual(try folderNames(1), ["Korean"])
        XCTAssertEqual(try folderNames(2), ["Kept"])
        XCTAssertEqual(try folderNames(3), ["미분류"])
        moving.includesOtherFolders = true
        XCTAssertEqual(try database.matchingWorkCountElsewhere(moving), 0)
        try database.addMatchingWorks(moving, toFolder: korean.id!)
        XCTAssertEqual(try folderNames(2), ["Korean"])
        XCTAssertEqual(try folderNames(3), ["Korean"])
    }

    func testEveryRuleSeesAWorkArrivingInUnfiled() throws {
        let korean = try database.createFolder(name: "Korean"), color = try database.createFolder(name: "Color")
        try database.saveFolderRule(folderID: korean.id!, query: "language:korean", excluded: "")
        try database.saveFolderRule(folderID: color.id!, query: "tag:full_color", excluded: "")
        try save(1)
        XCTAssertEqual(try folderNames(1), ["Korean", "Color"])
    }

    func testRulesSavedBeforeTheOptionStillLoadAsUnfiledOnly() throws {
        let saved = #"[{"id":"old","folder":"unsorted","query":"language:korean","excluded":""}]"#
        let rules = try JSONDecoder().decode([FolderRule].self, from: Data(saved.utf8))
        XCTAssertEqual(rules.map(\.query), ["language:korean"])
        XCTAssertNil(rules[0].includesOtherFolders)
    }

    func testViewerImportFilesOnlyWorksArrivingUnfiled() throws {
        let korean = try database.createFolder(name: "Korean")
        try database.saveFolderRule(folderID: korean.id!, query: "language:korean", excluded: "")
        try database.upsertCatalogBatch([1, 2].map { CatalogWork(id: $0, language: "korean", tags: "tag:full color") })
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("rules_\(UUID().uuidString).db").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        try DatabaseQueue(path: path).write { db in
            try db.execute(sql: """
            CREATE TABLE BookmarkGroup (Id INTEGER PRIMARY KEY, Name TEXT, Description TEXT, Color INTEGER, Gorder INTEGER);
            CREATE TABLE BookmarkArticle (Id INTEGER PRIMARY KEY, Article TEXT, DateTime TEXT, GroupId INTEGER);
            INSERT INTO BookmarkGroup (Id, Name, Gorder) VALUES (1, 'violet_default', 1), (2, 'Kept', 2);
            INSERT INTO BookmarkArticle (Id, Article, GroupId, DateTime) VALUES (1, '1', 1, '2024-01-01'), (2, '2', 2, '2024-01-02');
            """)
        }
        _ = try MangaViewerImportService(appDb: database).importUserDb(path: path)
        XCTAssertEqual(try folderNames(1), ["Korean"])
        XCTAssertEqual(try folderNames(2), ["Kept"])
    }

    func testCatalogTagsRunRulesOnlyWhereTheyWereMissing() throws {
        let kept = try database.createFolder(name: "Kept"), korean = try database.createFolder(name: "Korean")
        try database.saveFolderRule(folderID: korean.id!, query: "language:korean", excluded: "")
        let unfiled = try database.defaultSaveFolder().id
        _ = try database.upsertWork(galleryId: 1, folderId: unfiled)
        _ = try database.upsertWork(galleryId: 2, folderId: kept.id)
        _ = try database.upsertWork(galleryId: 3, folderId: unfiled)
        _ = try database.upsertWork(galleryId: 4, folderId: unfiled, language: "japanese", tags: "tag:old")
        let catalog = { (id: Int64) in CatalogWork(id: id, language: "korean", tags: "tag:full color") }

        XCTAssertEqual(try database.applyCatalogBatchToWorks([catalog(1), catalog(2), catalog(4)]), 3)
        XCTAssertEqual(try folderNames(1), ["Korean"])
        XCTAssertEqual(try folderNames(2), ["Kept"])
        XCTAssertEqual(try folderNames(4), ["미분류"], "A work that already had tags was classified when they arrived")

        try database.upsertCatalogBatch([catalog(3)])
        try database.applyCatalogToWorks()
        XCTAssertEqual(try folderNames(3), ["Korean"])
    }

    func testMergingDuplicatesLeavesUnfiledWhenARealFolderCameAlong() throws {
        let kept = try database.createFolder(name: "Kept")
        _ = try database.upsertWork(galleryId: 1, folderId: try database.defaultSaveFolder().id, title: "Same", artists: "Author", language: "korean", type: "manga")
        _ = try database.upsertWork(galleryId: 2, folderId: kept.id, title: "Same", artists: "Author", language: "korean", type: "manga")
        let group = try XCTUnwrap(LibraryMaintenance.duplicates(works: database.listWorks(), posts: []).first)
        try LibraryMaintenance.mergeComics(group, keeping: 1, database: database)
        XCTAssertEqual(try folderNames(1), ["Kept"])
    }

    func testAWorkInTwoFoldersIsNotADuplicate() throws {
        let first = try database.createFolder(name: "First"), second = try database.createFolder(name: "Second")
        _ = try database.upsertWork(galleryId: 1, folderId: first.id, title: "Same", artists: "Author", language: "korean", type: "manga")
        try database.addWork(galleryId: 1, folderID: second.id!)
        XCTAssertTrue(LibraryMaintenance.duplicates(works: try database.listWorks(), posts: []).isEmpty)
    }

    func testRuleRunsWhenTagsArriveButNeverRefilesAWorkTakenOut() throws {
        let korean = try database.createFolder(name: "Korean")
        try database.saveFolderRule(folderID: korean.id!, query: "language:korean", excluded: "")
        _ = try database.upsertWork(galleryId: 1, folderId: try database.defaultSaveFolder().id)
        XCTAssertEqual(try folderNames(1), ["미분류"])
        _ = try database.upsertWork(galleryId: 1, language: "korean", tags: "tag:full color")
        XCTAssertEqual(try folderNames(1), ["Korean"])

        let other = try database.createFolder(name: "Other")
        try database.moveWorkToFolder(galleryId: 1, targetFolderId: other.id!, currentFolderId: korean.id!)
        _ = try database.upsertWork(galleryId: 1, language: "korean", tags: "tag:full color, tag:more")
        XCTAssertEqual(try folderNames(1), ["Other"])
    }

    func testDisabledRulesAndDeletedFoldersDoNothing() throws {
        let korean = try database.createFolder(name: "Korean")
        try database.saveFolderRule(folderID: korean.id!, query: "language:korean", excluded: "")
        ReaderPreferences.defaults.set(false, forKey: LibrarySavePreferences.rulesEnabledKey)
        try save(1)
        XCTAssertEqual(try folderNames(1), ["미분류"])

        ReaderPreferences.defaults.set(true, forKey: LibrarySavePreferences.rulesEnabledKey)
        try database.deleteFolder(id: korean.id!)
        try save(2)
        XCTAssertEqual(try folderNames(2), ["미분류"])
        XCTAssertTrue(try database.folderRules().isEmpty)
    }

    func testDeletingAFolderMovesOnlyWorksNoOtherFolderHoldsToUnfiled() throws {
        let first = try database.createFolder(name: "First"), second = try database.createFolder(name: "Second")
        _ = try database.upsertWork(galleryId: 1, folderId: first.id!)
        _ = try database.upsertWork(galleryId: 2, folderId: first.id!)
        try database.addWork(galleryId: 2, folderID: second.id!)
        try database.deleteFolder(id: first.id!)
        XCTAssertEqual(try folderNames(1), ["미분류"])
        XCTAssertEqual(try folderNames(2), ["Second"], "A work another folder holds stays only there")
    }

    func testDefaultSaveFolderStaysUntilAnotherIsChosen() throws {
        let favorites = try database.createFolder(name: "Favorites")
        try setDefaultFolder(favorites)
        XCTAssertEqual(try database.defaultSaveFolder().name, "Favorites")
        XCTAssertThrowsError(try database.deleteFolder(id: favorites.id!)) {
            XCTAssertEqual($0 as? FolderDeletionError, .defaultSaveFolder)
        }
        ReaderPreferences.defaults.set("unsorted", forKey: LibrarySavePreferences.defaultFolderKey)
        try database.deleteFolder(id: favorites.id!)
        XCTAssertEqual(try database.defaultSaveFolder().name, "미분류")
    }

    func testUnfiledCanBeDeletedOnceAnotherFolderIsTheDefault() throws {
        let unfiled = try database.unfiledFolderID()
        try save(1)
        XCTAssertEqual(database.folderDeletionError(id: unfiled), .unfiledContainsWorks)
        XCTAssertThrowsError(try database.deleteFolder(id: unfiled)) {
            XCTAssertEqual($0 as? FolderDeletionError, .unfiledContainsWorks, "Unfiled with works stays while it is where saves land")
        }
        let inbox = try database.createFolder(name: "Inbox"), other = try database.createFolder(name: "Other")
        try setDefaultFolder(inbox)
        XCTAssertEqual(database.folderDeletionError(id: inbox.id!), .defaultSaveFolder, "Delete answers before any dialog")
        XCTAssertNil(database.folderDeletionError(id: unfiled))
        _ = try database.upsertWork(galleryId: 2, folderId: other.id!)
        try database.deleteFolder(id: unfiled)
        XCTAssertFalse(try database.listFolders().contains { $0.name == "미분류" })
        XCTAssertEqual(try folderNames(1), ["Inbox"], "Unfiled's works move to the default save folder")

        // With Unfiled gone, works without a folder land in the default save folder, which keeps them.
        try database.deleteFolder(id: other.id!)
        XCTAssertEqual(try folderNames(2), ["Inbox"])
        try database.removeWork(galleryId: 1, fromFolders: [inbox.id!])
        XCTAssertEqual(try folderNames(1), ["Inbox"])
        try database.ensureDefaultFolder()
        XCTAssertFalse(try database.listFolders().contains { $0.name == "미분류" }, "Unfiled is not made again")
        try save(3)
        XCTAssertEqual(try folderNames(3), ["Inbox"])
        XCTAssertThrowsError(try database.deleteFolder(id: inbox.id!))
    }

    func testAnyTagRuleTakesWorksWithOneOfItsTags() throws {
        let asian = try database.createFolder(name: "Asian")
        try database.saveFolderRule(folderID: asian.id!, query: "language:korean language:japanese", excluded: "tag:spoiler", matchesAnyTag: true)
        try save(1)
        try save(2, language: "japanese")
        try save(3, language: "english")
        try save(4, language: "japanese", tags: ["tag:spoiler"])
        XCTAssertEqual(try folderNames(1), ["Asian"])
        XCTAssertEqual(try folderNames(2), ["Asian"])
        XCTAssertEqual(try folderNames(3), ["미분류"])
        XCTAssertEqual(try folderNames(4), ["미분류"], "A left-out tag still keeps a work out")
        var every = rule("language:korean language:japanese")
        XCTAssertEqual(try database.matchingWorkCount(every), 0, "Every tag stays the default")
        every.matchesAnyTag = true
        XCTAssertEqual(try database.matchingWorkCount(every), 1, "Only the left-out work is still in Unfiled to match")
        XCTAssertTrue(WorkQuery("language:korean language:english", matchingAny: true).matches(.init(galleryID: 9, language: "english")))
        XCTAssertFalse(WorkQuery("language:korean language:english").matches(.init(galleryID: 9, language: "english")))
    }

    func testImageAnyTagRuleTakesImagesWithOneOfItsTags() {
        let server = BooruServer.presets[0]
        let either = FolderRule(folder: "x", query: "mountain river -night", matchesAnyTag: true).postMatcher
        XCTAssertTrue(either(BooruFixtureSource.post(1, server: server, tags: ["river"])))
        XCTAssertTrue(either(BooruFixtureSource.post(2, server: server, tags: ["mountain"])))
        XCTAssertFalse(either(BooruFixtureSource.post(3, server: server, tags: ["sea"])))
        XCTAssertFalse(either(BooruFixtureSource.post(4, server: server, tags: ["river", "night"])))
        let both = FolderRule(folder: "x", query: "mountain river").postMatcher
        XCTAssertFalse(both(BooruFixtureSource.post(5, server: server, tags: ["river"])))
        XCTAssertTrue(both(BooruFixtureSource.post(6, server: server, tags: ["river", "mountain"])))
    }

    func testRemovedBookmarkReturnsToItsFoldersAndNote() throws {
        let first = try database.createFolder(name: "First"), second = try database.createFolder(name: "Second")
        try setDefaultFolder(first)
        XCTAssertEqual(try ContentBookmarkAction.toggle(id: 1, gallery: gallery(1), env: env), .added(.comics))
        try database.addWork(galleryId: 1, folderID: second.id!)
        try database.setNote(galleryId: 1, note: "Keep")
        ReaderPreferences.defaults.removeObject(forKey: LibrarySavePreferences.defaultFolderKey)

        XCTAssertEqual(try ContentBookmarkAction.toggle(id: 1, gallery: gallery(1), env: env), .removed(.comics))
        XCTAssertEqual(try ContentBookmarkAction.toggle(id: 1, gallery: gallery(1), env: env), .added(.comics))
        XCTAssertEqual(try folderNames(1), ["First", "Second"])
        XCTAssertEqual(try database.getWork(galleryId: 1)?.note, "Keep")
    }

    func testRemovedBookmarkSkipsAFolderDeletedSince() throws {
        let first = try database.createFolder(name: "First")
        try setDefaultFolder(first)
        _ = try ContentBookmarkAction.toggle(id: 1, gallery: gallery(1), env: env)
        _ = try ContentBookmarkAction.toggle(id: 1, gallery: gallery(1), env: env)
        ReaderPreferences.defaults.set("unsorted", forKey: LibrarySavePreferences.defaultFolderKey)
        try database.deleteFolder(id: first.id!)
        _ = try ContentBookmarkAction.toggle(id: 1, gallery: gallery(1), env: env)
        XCTAssertEqual(try folderNames(1), ["미분류"])
    }

    func testBackupCarriesRules() throws {
        let korean = try database.createFolder(name: "Korean")
        let favorites = try database.createFolder(name: "Favorites"), off = try database.createFolder(name: "Off")
        try database.saveFolderRule(folderID: korean.id!, query: "language:korean", excluded: "tag:spoiler", includesOtherFolders: true)
        try database.saveFolderRule(folderID: off.id!, query: "tag:old", excluded: "", sources: [database.identity(ofFolder: favorites.id!)], isEnabled: false)
        let backup = try MangaBackup.capture(database)
        try backup.validate()
        let restored = AppEnvironment.preview()
        try restored.database.dbWriter.write { try backup.restore(in: $0) }
        let rules = try restored.database.folderRules()
        XCTAssertEqual(rules.map(\.rule.query), ["language:korean", "tag:old"])
        XCTAssertEqual(rules.map(\.rule.excluded), ["tag:spoiler", ""])
        XCTAssertEqual(rules.map(\.rule.includesOtherFolders), [true, nil])
        XCTAssertEqual(rules.map(\.folder.name), ["Korean", "Off"])
        XCTAssertEqual(rules.map(\.rule.isActive), [true, false])
        let source = try XCTUnwrap(restored.database.listFolders().first { $0.name == "Favorites" })
        XCTAssertEqual(rules[1].rule.sources, [try restored.database.identity(ofFolder: source.id!)])
    }

    func testArtistQueriesAreRecognized() {
        XCTAssertTrue(ArtistBrowsing.matches("artist:some_artist"))
        XCTAssertFalse(ArtistBrowsing.matches("artist:a female:b"))
        XCTAssertFalse(ArtistBrowsing.matches("language:korean"))
    }

    func testChangingFolderLeavesFoldersARuleAdded() throws {
        let korean = try database.createFolder(name: "Korean"), other = try database.createFolder(name: "Other")
        try database.saveFolderRule(folderID: korean.id!, query: "language:korean", excluded: "")
        let favorites = try database.createFolder(name: "Favorites")
        try setDefaultFolder(favorites)
        _ = try ContentBookmarkAction.toggle(id: 1, gallery: gallery(1), env: env)
        try database.moveWorkToFolder(galleryId: 1, targetFolderId: other.id!, currentFolderId: env.savedFolders[1])
        XCTAssertEqual(try folderNames(1), ["Other", "Korean"])
    }

    func testAFolderIsMarkedOnlyWhileItsRuleIsOn() throws {
        let korean = try database.createFolder(name: "Korean")
        XCTAssertEqual(try database.listFolders().first { $0.id == korean.id }?.displayName, "Korean")
        try database.saveFolderRule(folderID: korean.id!, query: "language:korean", excluded: "tag:spoiler")
        var listed = try XCTUnwrap(database.listFolders().first { $0.id == korean.id })
        XCTAssertEqual(listed.displayName, "Korean\u{00A0}✦")
        XCTAssertEqual(listed.plainName, "Korean")
        XCTAssertEqual(listed.name, "Korean", "The mark never enters the stored name")

        try database.saveFolderRule(folderID: korean.id!, query: "language:korean", excluded: "tag:spoiler", isEnabled: false)
        listed = try XCTUnwrap(database.listFolders().first { $0.id == korean.id })
        XCTAssertEqual(listed.displayName, "Korean")
        XCTAssertEqual(try database.rule(forFolder: database.identity(ofFolder: korean.id!))?.excluded, "tag:spoiler", "Turning a rule off keeps its tags")
        try save(1)
        XCTAssertEqual(try folderNames(1), ["미분류"])
    }

    func testARuleReadsExactlyTheFoldersItLists() throws {
        let inbox = try database.createFolder(name: "Inbox"), other = try database.createFolder(name: "Other"), korean = try database.createFolder(name: "Korean")
        try database.saveFolderRule(folderID: korean.id!, query: "language:korean", excluded: "", sources: [database.identity(ofFolder: inbox.id!)])
        _ = try database.upsertWork(galleryId: 1, folderId: inbox.id, language: "korean", tags: "tag:full color")
        _ = try database.upsertWork(galleryId: 2, folderId: other.id, language: "korean", tags: "tag:full color")
        try save(3)
        XCTAssertEqual(try folderNames(1), ["Inbox", "Korean"])
        XCTAssertEqual(try folderNames(2), ["Other"])
        XCTAssertEqual(try folderNames(3), ["미분류"], "Unfiled is only read when it is on the list")
        let listed = try XCTUnwrap(database.rule(forFolder: database.identity(ofFolder: korean.id!)))
        XCTAssertEqual(try database.matchingWorkCount(listed), 1)
        XCTAssertTrue(try database.defaultRuleSources().contains("unsorted"))
    }

    func testAMarkedChoiceShowsWhichFoldersAreSmart() throws {
        let korean = try database.createFolder(name: "Korean"), plain = try database.createFolder(name: "Plain")
        try database.saveFolderRule(folderID: korean.id!, query: "language:korean", excluded: "")
        let choices = try database.folderChoices()
        XCTAssertTrue(try XCTUnwrap(choices.first { $0.id == (try? database.identity(ofFolder: korean.id!)) }).name.hasSuffix("✦"))
        XCTAssertFalse(try XCTUnwrap(choices.first { $0.id == (try? database.identity(ofFolder: plain.id!)) }).name.hasSuffix("✦"))
        XCTAssertTrue(choices.allSatisfy(\.canBeSmart), "Every folder, Unfiled included, can be a smart folder")
    }

    func testAWorkMovedByHandStaysInAFolderItDoesNotFit() throws {
        let korean = try database.createFolder(name: "Korean")
        try database.saveFolderRule(folderID: korean.id!, query: "language:korean", excluded: "")
        try save(1, language: "japanese")
        try database.moveWorkToFolder(galleryId: 1, targetFolderId: korean.id!)
        XCTAssertEqual(try folderNames(1), ["Korean"])
        try database.fill(database.rule(forFolder: database.identity(ofFolder: korean.id!))!)
        _ = try database.upsertWork(galleryId: 1, language: "japanese", tags: "tag:more")
        XCTAssertEqual(try folderNames(1), ["Korean"], "Rules only ever add, so a person's choice stands")
    }

    func testRulesSharingOneRowSplitIntoARowPerFolder() throws {
        let korean = try database.createFolder(name: "Korean"), color = try database.createFolder(name: "Color")
        let first = try database.identity(ofFolder: korean.id!), second = try database.identity(ofFolder: color.id!)
        let saved = """
        [{"id":"a","folder":"\(first)","query":"language:korean","excluded":"tag:a","includesOtherFolders":true},
         {"id":"b","folder":"\(second)","query":"tag:color","excluded":""},
         {"id":"c","folder":"\(first)","query":"tag:later","excluded":""}]
        """
        try database.dbWriter.write { db in
            try db.execute(sql: "INSERT INTO library_order VALUES ('folder_rules', ?)", arguments: [Data(saved.utf8)])
            try AppDatabase.adoptLegacyFolderRules(db)
        }
        XCTAssertEqual(try database.smartRules().map(\.query), ["language:korean", "tag:color"])
        XCTAssertEqual(try database.rule(forFolder: first)?.includesOtherFolders, true)
        XCTAssertNil(try database.dbWriter.read { try Data.fetchOne($0, sql: "SELECT value FROM library_order WHERE key = 'folder_rules'") })
    }

    func testAnOlderDefaultFolderChoiceMovesToItsIdentity() throws {
        let inbox = try database.createFolder(name: "Inbox")
        ReaderPreferences.defaults.set(Int(inbox.id!), forKey: LibrarySavePreferences.legacyDefaultFolderKey)
        _ = try database.identity(ofFolder: inbox.id!)
        XCTAssertEqual(try database.defaultSaveFolder().name, "Inbox")
        XCTAssertEqual(ReaderPreferences.defaults.string(forKey: LibrarySavePreferences.defaultFolderKey), try database.identity(ofFolder: inbox.id!))
        XCTAssertNil(ReaderPreferences.defaults.object(forKey: LibrarySavePreferences.legacyDefaultFolderKey))
    }

    private func images() throws -> (store: BooruStore, server: BooruServer, site: String) {
        let store = try BooruStore(), server = BooruServer.presets[0]
        try store.saveServer(server)
        return (store, server, "site:" + server.canonicalAddress)
    }

    func testImageRulesFileNewFavoritesAndLeaveChoicesAlone() throws {
        let (store, server, site) = try images()
        let scenery = try store.saveFolder(name: "Scenery"), kept = try store.saveFolder(name: "Kept")
        try store.saveRule(FolderRule(folder: scenery, query: "mountain", excluded: "night"))
        XCTAssertEqual(store.folders().first { $0.id == scenery }?.displayName, "Scenery\u{00A0}✦")
        XCTAssertEqual(store.folders().first { $0.id == scenery }?.plainName, "Scenery")

        let matching = BooruFixtureSource.post(1, server: server, tags: ["Mountain", "river"])
        let refused = BooruFixtureSource.post(2, server: server, tags: ["mountain", "night"])
        let chosen = BooruFixtureSource.post(3, server: server, tags: ["mountain"])
        let toggled = BooruFixtureSource.post(4, server: server, tags: ["mountain"])
        try store.saveFavorite(matching)
        try store.saveFavorite(refused)
        try store.saveFavorite(chosen, folderID: kept)
        try store.toggleFavorite(toggled)
        XCTAssertEqual(store.folderID(for: matching), scenery)
        XCTAssertEqual(store.folderID(for: refused), site)
        XCTAssertEqual(store.folderID(for: chosen), kept, "A folder a person picks is never overruled")
        XCTAssertEqual(store.folderID(for: toggled), scenery)

        try store.moveFavorites([matching], folderID: kept)
        try store.saveFavorite(matching)
        XCTAssertEqual(store.folderID(for: matching), kept, "A moved image stays moved when its metadata refreshes")
    }

    func testImageRulesReadChosenFoldersAndFillSavedFavorites() throws {
        let (store, server, site) = try images()
        let inbox = try store.saveFolder(name: "Inbox"), kept = try store.saveFolder(name: "Kept"), scenery = try store.saveFolder(name: "Scenery")
        let inInbox = BooruFixtureSource.post(1, server: server, tags: ["mountain"])
        let inKept = BooruFixtureSource.post(2, server: server, tags: ["mountain"])
        let inSite = BooruFixtureSource.post(3, server: server, tags: ["mountain"])
        try store.saveFavorite(inInbox, folderID: inbox)
        try store.saveFavorite(inKept, folderID: kept)
        try store.saveFavorite(inSite)

        var rule = FolderRule(folder: scenery, query: "mountain", sources: [inbox])
        XCTAssertEqual(try store.matchingCount(rule), 1)
        rule.sources = nil
        XCTAssertEqual(try store.matchingCount(rule), 1, "By default only where favorites land")
        XCTAssertEqual(try store.defaultRuleSources(), [site])
        rule.includesOtherFolders = true
        XCTAssertEqual(try store.matchingCount(rule), 3)
        rule.includesOtherFolders = nil
        rule.sources = [inbox]
        try store.saveRule(rule)
        try store.fill(rule)
        XCTAssertEqual(store.folderID(for: inInbox), scenery)
        XCTAssertEqual(store.folderID(for: inKept), kept)
        XCTAssertEqual(store.folderID(for: inSite), site)

        try store.saveRule(FolderRule(folder: scenery, query: "mountain", isEnabled: false))
        XCTAssertEqual(store.folders().first { $0.id == scenery }?.displayName, "Scenery", "The mark goes with the rule")
        let next = BooruFixtureSource.post(4, server: server, tags: ["mountain"])
        try store.saveFavorite(next)
        XCTAssertEqual(store.folderID(for: next), site)

        try store.deleteFolder(scenery)
        XCTAssertTrue(try store.smartRules().isEmpty)
    }

    func testImageImportsAndBackupsCarrySmartFolders() throws {
        let (store, server, _) = try images()
        let scenery = try store.saveFolder(name: "Scenery")
        try store.saveRule(FolderRule(folder: scenery, query: "scenery", excluded: "night", isEnabled: false))
        try store.saveFavorite(BooruFixtureSource.post(1, server: server))
        let backup = try BooruBackup.decode(store.exportBackup().encoded())
        let restored = try BooruStore()
        try restored.restoreBackup(backup)
        XCTAssertEqual(try restored.rule(forFolder: scenery), FolderRule(folder: scenery, query: "scenery", excluded: "night", isEnabled: false))

        var older = try JSONSerialization.jsonObject(with: store.exportBackup().encoded()) as! [String: Any]
        older.removeValue(forKey: "folderRules")
        XCTAssertNil(try BooruBackup.decode(JSONSerialization.data(withJSONObject: older)).folderRules)
    }

    func testFlowLayoutBreaksLinesAsIfReservedWidthWereUsed() {
        func height(reserved: CGFloat) -> CGFloat {
            let view = FlowLayout(spacing: 0) {
                FlowProbe(width: 60, reserved: reserved)
                FlowProbe(width: 30, reserved: 0)
            }
            return UIHostingController(rootView: view).sizeThatFits(in: CGSize(width: 100, height: 500)).height
        }
        XCTAssertEqual(height(reserved: 0), 20)
        XCTAssertEqual(height(reserved: 20), 40)
    }

    func testAddingToAFolderDoesNotChangeNotifications() {
        XCTAssertNil(WorkSaveFeedback(.removed(.comics), galleryID: 1).galleryID)
        XCTAssertEqual(WorkSaveFeedback(.added(.comics), galleryID: 1).galleryID, 1)
        XCTAssertEqual(WorkSaveFeedback(.added(.comics), galleryID: 1, folder: "A").message, L10n.text("Saved to folder '%@'", "A"))
        XCTAssertNil(WorkSaveFeedback(.added(.booru), galleryID: 1).galleryID)
    }
}

private extension AppDatabase {
    func saveFolderRule(folderID: Int64, query: String, excluded: String, includesOtherFolders: Bool? = nil, sources: [String]? = nil, isEnabled: Bool? = nil, keepsOriginal: Bool? = nil, matchesAnyTag: Bool? = nil) throws {
        try saveRule(FolderRule(folder: identity(ofFolder: folderID), query: query, excluded: excluded, isEnabled: isEnabled, sources: sources, includesOtherFolders: includesOtherFolders, keepsOriginal: keepsOriginal, matchesAnyTag: matchesAnyTag))
    }
}

private struct FlowProbe: View {
    let width: CGFloat
    let reserved: CGFloat
    var body: some View {
        Color.clear.frame(width: width, height: 20).layoutValue(key: FlowReservedWidth.self, value: reserved)
    }
}

final class FolderPaletteTests: XCTestCase {
    /// Colors 1.5.1 and earlier gave folders on their own, in the order they gave them.
    private let earlierPalette: [Int64] = [
        0xFF2563EB, 0xFF059669, 0xFFEA580C, 0xFFE11D48, 0xFF7C3AED, 0xFF0891B2, 0xFFD97706, 0xFFDB2777,
        0xFF4F46E5, 0xFF0D9488, 0xFF65A30D, 0xFFC026D3, 0xFFDC2626, 0xFF9333EA, 0xFF0284C7, 0xFFB45309,
        0xFF16A34A, 0xFFF97316, 0xFF6366F1, 0xFF14B8A6, 0xFF84CC16, 0xFFEC4899, 0xFFA855F7, 0xFF3B82F6,
        0xFF10B981, 0xFFF59E0B, 0xFFEF4444, 0xFF64748B
    ]

    /// The vivid palette 1.6 gave folders.
    private let vividPalette: [Int64] = [
        0xFF1F6BFF, 0xFFFF3B30, 0xFF00C853, 0xFFFF9500, 0xFF8E4BFF, 0xFFFF2D87, 0xFF00C2E8, 0xFFFFCC00, 0xFF4A3DFF,
        0xFF00BFA0, 0xFFFF6A3D, 0xFF7CD200, 0xFFD63CFF, 0xFF2FA8FF, 0xFFFFB000, 0xFF00A86B, 0xFFB026FF, 0xFFFF4F7B,
        0xFF0047D6, 0xFF2EE0B0, 0xFFE3122C, 0xFF3DB500, 0xFFFF4FD8, 0xFF0090C8, 0xFFFF7A00, 0xFF6A1BE0, 0xFFE0006E,
        0xFF00897B, 0xFFC8A000, 0xFF2D3DB8, 0xFF0A84FF, 0xFF7B83FF, 0xFF00D0D0, 0xFFB5651D, 0xFF9C27B0, 0xFF5C6B80,
    ]

    func testThePaletteIsApplesThirteenSystemColors() {
        XCTAssertEqual(FolderPalette.colors, [0xFFFF383C, 0xFFFF8D28, 0xFFFFCC00, 0xFF34C759, 0xFF00C8B3, 0xFF00C3D0, 0xFF00C0E8,
                                              0xFF0088FF, 0xFF6155F5, 0xFFCB30E0, 0xFFFF2D55, 0xFFAC7F5E, 0xFF8E8E93])
        XCTAssertEqual(Set(FolderPalette.assignmentOrder), Set(FolderPalette.colors))
        XCTAssertEqual(FolderPalette.assignmentOrder.count, FolderPalette.colors.count)
    }

    func testEveryEarlierColorBecomesASystemColorAndSystemColorsStay() {
        for color in earlierPalette + vividPalette + FolderPalette.earlierUnfiled + FolderPalette.earlierUnsorted {
            XCTAssertTrue(FolderPalette.colors.contains(FolderPalette.vivid(color)), String(color, radix: 16))
        }
        XCTAssertEqual(Set(vividPalette), Set(FolderPalette.previous.keys), "every 1.6 color has a fixed replacement")
        XCTAssertEqual(FolderPalette.vivid(0xFF1F6BFF), FolderPalette.blue)
        XCTAssertEqual(FolderPalette.vivid(0xFFB5651D), FolderPalette.brown)
        XCTAssertEqual(FolderPalette.vivid(0xFF5C6B80), FolderPalette.gray)
        XCTAssertEqual(FolderPalette.vivid(0xFF2563EB), FolderPalette.blue, "a 1.5 color goes through its 1.6 color")
        for color in FolderPalette.earlierUnfiled { XCTAssertEqual(FolderPalette.vivid(color), FolderPalette.unfiled) }
        for color in FolderPalette.earlierUnsorted { XCTAssertEqual(FolderPalette.vivid(color), FolderPalette.unsorted) }
        for color in FolderPalette.colors { XCTAssertEqual(FolderPalette.vivid(color), color) }
    }

    func testOtherColorsKeepTheirHueAndGraysBecomeGray() {
        XCTAssertEqual(FolderPalette.vivid(0xFF9E9E9E), FolderPalette.gray)
        XCTAssertEqual(FolderPalette.vivid(0xFF000000), FolderPalette.gray)
        XCTAssertEqual(FolderPalette.vivid(0xFFFFFFFF), FolderPalette.gray)
        XCTAssertEqual(FolderPalette.vivid(0xFFFF0000), FolderPalette.red)
        XCTAssertEqual(FolderPalette.vivid(0xFFFFFF00), FolderPalette.yellow)
        XCTAssertEqual(FolderPalette.vivid(0xFF00FF00), FolderPalette.green)
        XCTAssertEqual(FolderPalette.vivid(0xFFFFC0CB), FolderPalette.pink)
        XCTAssertEqual(FolderPalette.vivid(0xFF8B4513), FolderPalette.brown)
        XCTAssertEqual(FolderPalette.vivid(0x00FF0000), FolderPalette.red, "a color without alpha counts as opaque")
    }

    func testNewFoldersTakeTheLeastUsedColorInOrder() {
        XCTAssertEqual(FolderPalette.next(existing: []), FolderPalette.blue)
        XCTAssertEqual(FolderPalette.next(existing: [FolderPalette.blue]), FolderPalette.red)
        XCTAssertEqual(FolderPalette.next(existing: [FolderPalette.blue], excluding: [FolderPalette.red]), FolderPalette.green)
        // Once every color is taken, the order starts again with the ones used least.
        XCTAssertEqual(FolderPalette.next(existing: FolderPalette.colors), FolderPalette.blue)
        XCTAssertEqual(FolderPalette.next(existing: FolderPalette.colors + [FolderPalette.blue]), FolderPalette.red)
        XCTAssertEqual(FolderPalette.next(existing: [0xFF1F6BFF]), FolderPalette.red, "an earlier color counts as its system color")
        XCTAssertEqual(FolderPalette.next(existing: [], excluding: Set(FolderPalette.colors)), FolderPalette.blue)
    }

    func testMigrationGivesEachColorItsOneReplacement() throws {
        let queue = try DatabaseQueue()
        try queue.write { db in
            try db.execute(sql: "CREATE TABLE folders (id TEXT PRIMARY KEY, color INTEGER NOT NULL)")
            for (id, color) in [("a", 0xFF2563EB), ("b", 0xFF1F6BFF), ("c", FolderPalette.red), ("d", 0xFF9E9E9E), ("e", 0xFF0A84FF), ("f", 0xFFB5651D)] as [(String, Int64)] {
                try db.execute(sql: "INSERT INTO folders VALUES (?, ?)", arguments: [id, color])
            }
            try AppDatabase.adoptFolderPalette(db)
        }
        let colors = try queue.read { db in
            Dictionary(uniqueKeysWithValues: try Row.fetchAll(db, sql: "SELECT id, color FROM folders").map { ($0["id"] as String, $0["color"] as Int64) })
        }
        XCTAssertEqual(colors, ["a": FolderPalette.blue, "b": FolderPalette.blue, "c": FolderPalette.red, "d": FolderPalette.gray, "e": FolderPalette.blue, "f": FolderPalette.brown])
    }

    func testNewLibrariesStartWithTheNewDefaultsAndBackupsBringOldColorsUpToDate() throws {
        let comics = try AppDatabase.inMemory()
        XCTAssertEqual(try comics.ensureDefaultFolder().color, FolderPalette.unfiled)
        XCTAssertEqual(try comics.createFolder(name: "First").color, FolderPalette.red, "Unfiled already has blue")
        let images = try BooruStore()
        try images.saveServer(BooruServer.presets[0])
        XCTAssertEqual(images.folders().first?.color, FolderPalette.blue, "a server's Uncategorized takes the first color")

        let backup = BooruBackup(servers: [], folders: [.init(id: "old", name: "Old", color: 0xFF0D9488)], favorites: [],
                                 history: [], savedTags: [], blacklist: [:], selectedServerIDs: [])
        try images.restoreBackup(backup)
        XCTAssertEqual(images.folders().first { $0.id == "old" }?.color, FolderPalette.mint)
    }
}

@MainActor final class FolderArrangementTests: XCTestCase {
    private func work(_ id: Int64, _ title: String, artists: String? = nil, groups: String? = nil, series: String? = nil, saved: String? = nil, read: String? = nil) -> Work {
        var work = Work(galleryId: id, title: title, artists: artists, series: series, groups: groups, bookmarkedAt: saved ?? String(format: "2026-11-%02dT00:00:00Z", Int(id % 28) + 1))
        work.id = id
        work.lastOpenedAt = read
        return work
    }

    func testStoryTitleDropsPartsAndNotes() {
        let story = FolderArrangement.storyTitle
        XCTAssertEqual(story("[Circle (Artist)] Summer Days 2 [Korean]"), "Summer Days")
        XCTAssertEqual(story("Summer Days Vol.3 | 여름날 3"), "Summer Days")
        XCTAssertEqual(story("Summer Days"), "Summer Days")
        XCTAssertEqual(story("夏の日 後編"), "夏の日")
        XCTAssertEqual(story("夏の日 第三話"), "夏の日")
        XCTAssertEqual(story("夏の日2"), "夏の日")
        XCTAssertEqual(story("Days II"), "Days")
        XCTAssertEqual(story("여름날 3권"), "여름날")
        // A word that ends like a numeral stays whole.
        XCTAssertEqual(story("Sex Ed"), "Sex Ed")
        XCTAssertEqual(story("Relax"), "Relax")
        XCTAssertEqual(story("天下"), "天下")
    }

    func testArtistGroupTakesItsNewestWorksPlace() {
        // Newest save first, as the library reads them: a new work by A brings A's older works up.
        let works = [work(5, "New", artists: "A"), work(4, "Loose", artists: "B"), work(3, "Old 1", artists: "A"),
                     work(2, "Other", artists: "C"), work(1, "Old 2", artists: "A, D")]
        let lines = FolderArrangement(grouping: .artist).lines(works)
        XCTAssertEqual(lines.count, 2)
        guard case .group(let group) = lines[0], case .loose(_, let loose) = lines[1] else { return XCTFail("\(lines)") }
        XCTAssertEqual(group.title, "A")
        XCTAssertEqual(group.works.map(\.galleryId), [5, 3, 1])
        XCTAssertEqual(loose.map(\.galleryId), [4, 2])
        XCTAssertEqual(lines.flatMap(\.works).count, works.count)
    }

    func testStoryGroupReadsFromTheFirstPart() {
        let works = [work(9, "Summer Days 3", artists: "A"), work(8, "Summer Days 3", artists: "B"), work(7, "Summer Days", artists: "A"),
                     work(6, "Summer Days 2", artists: "A"), work(5, "Winter", artists: "A")]
        let lines = FolderArrangement(grouping: .story).lines(works)
        guard case .group(let group) = lines.first else { return XCTFail("\(lines)") }
        XCTAssertEqual(group.works.map(\.galleryId), [7, 6, 9])
        // Another artist's work of the same name is not part of the story.
        XCTAssertEqual(lines.dropFirst().flatMap(\.works).map(\.galleryId), [8, 5])
    }

    func testSeriesGroupSkipsOriginal() {
        let works = [work(3, "X", series: "original"), work(2, "Y", series: "original"), work(1, "Z", series: "Some Show")]
        let lines = FolderArrangement(grouping: .series).lines(works)
        XCTAssertEqual(lines.count, 1)
        guard case .loose = lines[0] else { return XCTFail("\(lines)") }
    }

    func testSorts() {
        let works = [work(3, "Part 10", artists: "beta", read: "2026-11-20T00:00:00Z"), work(2, "Part 2", artists: "Alpha"),
                     work(1, "Part 1", read: "2026-11-25T00:00:00Z")]
        XCTAssertEqual(FolderArrangement.sorted(works, by: .title).map(\.galleryId), [1, 2, 3])
        XCTAssertEqual(FolderArrangement.sorted(works, by: .artist).map(\.galleryId), [2, 3, 1])
        XCTAssertEqual(FolderArrangement.sorted(works, by: .recentlyRead).map(\.galleryId), [1, 3, 2])
        XCTAssertEqual(FolderArrangement.sorted(works, by: .savedOldest).map(\.galleryId), [1, 2, 3])
    }

    func testRowsCutLooseWorksAndKeepGroupsWhole() {
        let works = (1...7).map { work(Int64(10 - $0), "W\($0)", artists: $0 <= 3 ? "A" : "B\($0)") }
        let rows = WorkRow.rows(FolderArrangement(grouping: .artist).lines(works), columns: 2)
        XCTAssertEqual(rows.map(\.id), [9, 6, 4])
        XCTAssertTrue(rows[0].contains(7))
        XCTAssertTrue(rows[2].contains(3))
    }

    func testChoiceIsKeptPerFolderAndGoesWithTheFolder() throws {
        let env = AppEnvironment.preview()
        let database = env.database
        let folder = try database.createFolder(name: "Arranged \(UUID().uuidString)")
        XCTAssertEqual(try database.arrangement(folderId: folder.id), FolderArrangement())
        let chosen = FolderArrangement(sort: .artist, grouping: .story)
        try database.setArrangement(chosen, folderId: folder.id)
        XCTAssertEqual(try database.arrangement(folderId: folder.id), chosen)
        XCTAssertEqual(try database.arrangement(folderId: nil), FolderArrangement())

        let count = { try database.dbWriter.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM library_order WHERE key GLOB 'folder_view.*'") ?? 0 } }
        let before = try count()
        try database.setArrangement(FolderArrangement(), folderId: folder.id)
        XCTAssertEqual(try count(), before - 1, "the default keeps no row")
        // By Artist, chosen, is kept: it is no longer the default.
        try database.setArrangement(FolderArrangement(grouping: .artist), folderId: folder.id)
        XCTAssertEqual(try count(), before)
        XCTAssertEqual(try database.arrangement(folderId: folder.id), FolderArrangement(grouping: .artist))
        try database.setArrangement(chosen, folderId: folder.id)
        try database.deleteFolder(id: folder.id!)
        XCTAssertEqual(try count(), before - 1)
    }

    func testGroupPageHoldsEveryWorkOfTheGroup() {
        let works = (1...30).map { work(Int64(100 - $0), "Story \($0)", artists: $0 % 2 == 0 ? "A" : "B\($0)") }
        let arrangement = FolderArrangement(grouping: .artist)
        let layout = WorksLayout.make(scope: works, category: "", arrangement: arrangement, page: nil)
        let groups = layout.lines.compactMap { line -> FolderArrangement.Group? in if case .group(let group) = line { group } else { nil } }
        guard groups.count == 1, let group = groups.first else { return XCTFail("one group of A") }
        XCTAssertEqual(group.works.count, 15)
        let page = WorksLayout.make(scope: works, category: "", arrangement: arrangement, page: group.page)
        XCTAssertEqual(page.works.map(\.galleryId), group.works.map(\.galleryId))
        XCTAssertTrue(page.lines.isEmpty, "a group's page is a plain grid")
        // Every work is shown once, in the order the viewer pages through them.
        XCTAssertEqual(Set(layout.works.map(\.galleryId)).count, works.count)
    }

    func testNaturalKeysOrderNumbersByValue() {
        let titles = ["Part 10", "part 2", "Part 1", "Ｐａｒｔ ３", "Part 02b"]
        let sorted = titles.sorted { FolderArrangement.naturalKey($0) < FolderArrangement.naturalKey($1) }
        XCTAssertEqual(sorted, ["Part 1", "part 2", "Part 02b", "Ｐａｒｔ ３", "Part 10"])
    }

    func testLargeFolderLaysOutQuickly() {
        let works = (0..<6000).map { index in
            work(Int64(1_000_000 + index), "이야기 \(index % 1200) \(index / 1200 + 1)", artists: index % 3 == 0 ? "작가 \(index % 7)" : "작가 \(100 + index % 900)")
        }
        // Twenty layouts of 6,000 works, each off the main thread in the app; well under a second each.
        let start = Date()
        for sort in FolderArrangement.Sort.allCases {
            for grouping in FolderArrangement.Grouping.allCases {
                _ = WorksLayout.make(scope: works, category: "", arrangement: FolderArrangement(sort: sort, grouping: grouping), page: nil)
            }
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
    }

    func testFoldersGroupAutomaticallyUnlessTheyChoseOtherwise() {
        XCTAssertEqual(FolderArrangement().grouping, .auto)
        XCTAssertEqual(FolderArrangement.Grouping.allCases.first, .auto, "Auto is listed first")
        XCTAssertEqual(MediaArrangement().grouping, .auto)
        XCTAssertEqual(MediaArrangement.Library.images.groupings.first, .auto)
        XCTAssertEqual(MediaArrangement.Library.videos.groupings.first, .auto)
        // A folder whose choice is the default reads, unsorted and ungrouped, only when it says so.
        XCTAssertFalse(FolderArrangement().isPlain)
        XCTAssertTrue(FolderArrangement(sort: .saved, grouping: .none).isPlain)
        // By Artist, chosen, is no longer the default, so it keeps a row of its own.
        XCTAssertFalse(FolderArrangement(grouping: .artist).isDefault)
        let works = [work(3, "X", artists: "A"), work(2, "Y", artists: "A"), work(1, "Z", artists: "B")]
        XCTAssertFalse(WorksLayout.make(scope: works, category: "", arrangement: FolderArrangement(), page: nil).lines.isEmpty)
        // An automatic group shows the artist icon over its strip.
        XCTAssertEqual(FolderArrangement.Grouping.auto.groupIcon, FolderArrangement.Grouping.artist.icon)
    }

    func testAutoLeavesWorksWithoutArtistOrCircleLoose() {
        let works = [work(4, "A1", artists: "A"), work(3, "Nobody 1"), work(2, "Nobody 2", artists: "anonymous"), work(1, "A2", artists: "A")]
        let lines = FolderArrangement(grouping: .auto).lines(works)
        XCTAssertEqual(lines.count, 2)
        guard case .group(let group) = lines[0], case .loose(_, let loose) = lines[1] else { return XCTFail("\(lines)") }
        XCTAssertEqual(group.works.map(\.galleryId), [4, 1])
        // No group of works by nobody named: they stay where they are, in the order saved.
        XCTAssertEqual(loose.map(\.galleryId), [3, 2])
        XCTAssertFalse(lines.contains { $0.id.contains(FolderArrangement.unknownArtistKey) })
    }

    func testByArtistGroupsWorksWithoutAnArtistTogether() {
        let works = [work(4, "A1", artists: "A"), work(3, "Nobody 1"), work(2, "Nobody 2", artists: "anonymous"), work(1, "A2", artists: "A")]
        let lines = FolderArrangement(grouping: .artist).lines(works)
        let groups = lines.compactMap { line -> FolderArrangement.Group? in if case .group(let group) = line { group } else { nil } }
        XCTAssertEqual(groups.map(\.works).map { $0.map(\.galleryId) }, [[4, 1], [3, 2]])
        XCTAssertEqual(groups[1].key, FolderArrangement.unknownArtistKey)
        XCTAssertEqual(groups[1].title, FolderArrangement.unknownArtistName)
        // Its page holds them too.
        XCTAssertEqual(FolderArrangement.members(of: groups[1].page, in: works, sort: .saved).map(\.galleryId), [3, 2])
    }

    func testAutoGroupsWorksWithoutAnArtistUnderTheirCircle() {
        let works = [work(5, "C1", groups: "Circle"), work(4, "Other", artists: "B"), work(3, "C2", artists: "unknown", groups: "circle"),
                     work(2, "Lone", groups: "Solo Circle"), work(1, "C3", groups: "Circle, Second")]
        let lines = FolderArrangement(grouping: .auto).lines(works)
        guard case .group(let group) = lines.first else { return XCTFail("\(lines)") }
        XCTAssertEqual(group.title, "Circle")
        XCTAssertEqual(group.works.map(\.galleryId), [5, 3, 1])
        // One work of a circle makes no group, as one work of an artist makes none.
        XCTAssertEqual(lines.dropFirst().flatMap(\.works).map(\.galleryId), [4, 2])
        XCTAssertEqual(FolderArrangement.members(of: group.page, in: works, sort: .saved).map(\.galleryId), [5, 3, 1])
        // A work that names an artist groups under the artist, not its circle.
        XCTAssertEqual(work(9, "X", artists: "A", groups: "Circle").folderArtistNames, ["A"])
    }

    func testByArtistIgnoresCircles() {
        let works = [work(5, "C1", groups: "Circle"), work(4, "Other", artists: "B"), work(3, "C2", artists: "unknown", groups: "circle"),
                     work(2, "Lone", groups: "Solo Circle"), work(1, "C3", groups: "Circle, Second")]
        let lines = FolderArrangement(grouping: .artist).lines(works)
        // No circle group: every work without a named artist is in Unknown Artist.
        guard case .group(let group) = lines.first else { return XCTFail("\(lines)") }
        XCTAssertEqual(group.key, FolderArrangement.unknownArtistKey)
        XCTAssertEqual(group.works.map(\.galleryId), [5, 3, 2, 1])
        XCTAssertEqual(lines.dropFirst().flatMap(\.works).map(\.galleryId), [4])
        XCTAssertEqual(work(9, "X", groups: "Circle").artistOnlyNames, [])
        // Explore's runs still read the circle when the artist field is empty.
        XCTAssertEqual(work(9, "X", groups: "Circle").artistNames, ["Circle"])
    }

    func testAutoGroupTakesItsNewestWorksPlaceForACircleToo() {
        // A new work of a circle brings the circle's older works up, as a new work by an artist does.
        let works = [work(5, "New", groups: "Circle"), work(4, "Loose", artists: "B"), work(3, "Old 1", groups: "Circle"),
                     work(2, "Other", artists: "C"), work(1, "Old 2", artists: "anonymous", groups: "Circle")]
        let lines = FolderArrangement(grouping: .auto).lines(works)
        XCTAssertEqual(lines.count, 2)
        guard case .group(let group) = lines[0], case .loose(_, let loose) = lines[1] else { return XCTFail("\(lines)") }
        XCTAssertEqual(group.title, "Circle")
        XCTAssertEqual(group.works.map(\.galleryId), [5, 3, 1])
        XCTAssertEqual(loose.map(\.galleryId), [4, 2])
    }

    func testCircleAndArtistOfTheSameNameShareAGroup() {
        let works = [work(4, "By name", artists: "Same Name"), work(3, "By circle", groups: "same  name"), work(2, "Else", groups: "Different"),
                     work(1, "Else 2", artists: "Another")]
        let lines = FolderArrangement(grouping: .auto).lines(works)
        guard case .group(let group) = lines.first else { return XCTFail("\(lines)") }
        XCTAssertEqual(group.works.map(\.galleryId), [4, 3])
        XCTAssertEqual(group.title, "Same Name")
        XCTAssertEqual(lines.count, 2, "a circle and an artist of different names stay apart")
    }

    func testArtistSortUsesTheCircleWhenNoArtistIsNamed() {
        let works = [work(4, "Nobody"), work(3, "Z work", artists: "Zed"), work(2, "Circle work", groups: "Beta"), work(1, "A work", artists: "Alpha")]
        // Alpha, Beta (a circle), Zed, then the work with neither, last as before.
        XCTAssertEqual(FolderArrangement.sorted(works, by: .artist).map(\.galleryId), [1, 2, 3, 4])
    }

    func testImagesGroupByArtistAndSeries() {
        func post(_ id: Int64, artists: [String], copyright: [String] = [], score: Int = 0) -> BooruPost {
            var categories: [String: Int] = [:]
            for tag in artists { categories[tag] = 1 }
            for tag in copyright { categories[tag] = 3 }
            return BooruPost(serverID: "s", postID: id, width: 1, height: 1, tags: artists + copyright, artists: artists, rating: "g", score: score,
                             fileExtension: "jpg", tagCategories: categories.isEmpty ? nil : categories)
        }
        let posts = [post(5, artists: ["some_artist"], score: 1), post(4, artists: [], copyright: ["show"], score: 9),
                     post(3, artists: ["some_artist"], copyright: ["show"]), post(2, artists: [], score: 5), post(1, artists: ["other"])]
        let auto = MediaArrangement().arrange(posts) { $0.arrangementFacts }
        XCTAssertEqual(auto.lines.map { $0.items.map(\.postID) }, [[5, 3], [4, 2, 1]])
        if case .group(let group) = auto.lines[0] { XCTAssertEqual(group.title, "some artist") } else { XCTFail() }
        // Automatically, images by nobody named stay loose, in the order saved, among the others.
        if case .loose = auto.lines[1] {} else { XCTFail("\(auto.lines)") }
        XCTAssertEqual(auto.items.map(\.postID), [5, 3, 4, 2, 1])
        // By Artist, they make one Unknown Artist group.
        let byArtist = MediaArrangement(grouping: .artist).arrange(posts) { $0.arrangementFacts }
        XCTAssertEqual(byArtist.lines.map { $0.items.map(\.postID) }, [[5, 3], [4, 2], [1]])
        if case .group(let group) = byArtist.lines[1] { XCTAssertEqual(group.key, FolderArrangement.unknownArtistKey) } else { XCTFail() }
        let bySeries = MediaArrangement(grouping: .series).arrange(posts) { $0.arrangementFacts }
        XCTAssertEqual(bySeries.lines.map { $0.items.map(\.postID) }, [[5], [4, 3], [2, 1]])
        let byScore = MediaArrangement(sort: .score, grouping: .none).arrange(posts) { $0.arrangementFacts }
        XCTAssertEqual(byScore.items.map(\.postID), [4, 2, 5, 3, 1])
        XCTAssertTrue(byScore.lines.isEmpty)
        // An image from a website that does not say who drew it never joins an Explore run.
        XCTAssertNil(post(9, artists: []).runArtists)
        XCTAssertEqual(post(8, artists: [], copyright: ["show"]).runArtists, [])
    }

    func testImageViewerStepsThroughExploreAsShown() {
        let server = BooruServer.presets[0]
        func post(_ id: Int64, _ artist: String) -> BooruPost { var post = BooruFixtureSource.post(id, server: server); post.artists = [artist]; return post }
        // A at 1, 3, 5 runs (three in two columns); the strip sits where its first image is.
        let posts = [post(1, "a"), post(2, "b"), post(3, "a"), post(4, "c"), post(5, "a"), post(6, "d")]
        XCTAssertEqual(BooruPostGrid.displayOrder(posts, columns: 2).map(\.postID), [1, 3, 5, 2, 4, 6])
    }

    func testVideosGroupByUploaderAndStory() {
        func video(_ key: String, _ title: String, uploader: String?, duration: Int = 0) -> VideoItem {
            VideoItem(key: key, title: title, duration: duration, uploader: uploader.map { VideoPerson(kind: .user, slug: $0, name: $0) })
        }
        let videos = [video("e", "Trip 2", uploader: "U", duration: 30), video("d", "Solo", uploader: nil, duration: 90),
                      video("c", "Trip 1", uploader: "U", duration: 10), video("b", "Other", uploader: "V"), video("a", "Lone", uploader: nil)]
        let auto = MediaArrangement().arrange(videos) { $0.arrangementFacts }
        // Automatically, videos without an uploader stay loose, where they are.
        XCTAssertEqual(auto.lines.map { $0.items.map(\.key) }, [["e", "c"], ["d", "b", "a"]])
        // By Uploader, they make one Unknown Artist group.
        let byUploader = MediaArrangement(grouping: .artist).arrange(videos) { $0.arrangementFacts }
        XCTAssertEqual(byUploader.lines.map { $0.items.map(\.key) }, [["e", "c"], ["d", "a"], ["b"]])
        let byStory = MediaArrangement(grouping: .story).arrange(videos) { $0.arrangementFacts }
        guard case .group(let story) = byStory.lines.first else { return XCTFail("\(byStory.lines)") }
        XCTAssertEqual(story.items.map(\.key), ["c", "e"], "a story plays from its first part")
        XCTAssertEqual(MediaArrangement(sort: .longest, grouping: .none).arrange(videos) { $0.arrangementFacts }.items.map(\.key), ["d", "e", "c", "b", "a"])
        XCTAssertEqual(MediaArrangement().members(of: story.page, in: videos) { $0.arrangementFacts }.map(\.key), ["c", "e"])
        // A choice a library does not offer reads as its default.
        XCTAssertEqual(MediaArrangement(sort: .score, grouping: .series).fitted(to: .videos), MediaArrangement())
    }

    func testUnknownChoiceFromANewerVersionReadsAsDefault() throws {
        let data = Data(#"{"sort":"someday","grouping":"artist"}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(FolderArrangement.self, from: data), FolderArrangement(sort: .saved, grouping: .artist))
        let later = Data(#"{"sort":"title","grouping":"someday"}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(FolderArrangement.self, from: later), FolderArrangement(sort: .title, grouping: .auto))
        XCTAssertEqual(try JSONDecoder().decode(MediaArrangement.self, from: later), MediaArrangement(sort: .title, grouping: .auto))
        // Auto is written as "auto"; a version before it reads that as its own default.
        let written = try JSONEncoder().encode(FolderArrangement(sort: .title, grouping: .auto))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: written) as? [String: String], ["sort": "title", "grouping": "auto"])
        XCTAssertEqual(try JSONDecoder().decode(FolderArrangement.self, from: written), FolderArrangement(sort: .title, grouping: .auto))
    }
}
