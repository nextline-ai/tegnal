import AppIntents
import GRDB
import XCTest
@testable import TEGNAL

/// What Siri and Shortcuts read and change: the entity queries over the library and learning mode, the intents' work, and
/// the plan that keeps the Spotlight index in step.
@MainActor
final class SiriIntentsTests: XCTestCase {
    private var previous: AppEnvironment?
    private var env: AppEnvironment!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        previous = SiriBridge.environment
        let suite = "work.nextline.tegnal.siri-tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        env = AppEnvironment(database: try AppDatabase.inMemory(), browserPreferences: defaults)
        SiriBridge.attach(env)
        let navigator = SiriNavigator.shared
        navigator.tab = nil; navigator.folder = nil; navigator.search = nil; navigator.settings = nil; navigator.work = nil; navigator.episode = nil
    }

    override func tearDown() async throws {
        if let previous { SiriBridge.attach(previous) }
        let navigator = SiriNavigator.shared
        navigator.tab = nil; navigator.folder = nil; navigator.search = nil; navigator.settings = nil; navigator.work = nil; navigator.episode = nil
    }

    private var library: SiriLibrary { SiriLibrary(database: env.database, safeMode: false) }

    private func seed() throws -> Folder {
        let folder = try env.database.createFolder(name: "Favorites")
        _ = try env.database.upsertWork(galleryId: 1001, title: "Morning Walk", artists: "Kim")
        _ = try env.database.upsertWork(galleryId: 1002, title: "Night Train", artists: "Lee", groups: "Studio North")
        _ = try env.database.upsertWork(galleryId: 1003, folderId: folder.id, title: nil, artists: nil)
        try env.database.markOpened(galleryId: 1002)
        return folder
    }

    // MARK: - Library queries

    func testWorkSearchMatchesTitleArtistGroupAndNumberWithTheLastReadFirst() throws {
        _ = try seed()
        XCTAssertEqual(try library.works(matching: "walk").map(\.id), ["1001"])
        XCTAssertEqual(try library.works(matching: "lee").map(\.id), ["1002"])
        XCTAssertEqual(try library.works(matching: "north").map(\.id), ["1002"])
        XCTAssertEqual(try library.works(matching: "1003").map(\.id), ["1003"])
        XCTAssertEqual(try library.works(matching: "  ").count, 0)
        // A wildcard typed by the person matches only itself, not everything.
        XCTAssertEqual(try library.works(matching: "%").count, 0)
        XCTAssertEqual(try library.recentWorks().first?.id, "1002", "The work read last comes first")
        XCTAssertEqual(try library.lastOpened()?.id, "1002")
    }

    func testWorksByNumberKeepTheTitleAndStandInForWorksNotSaved() throws {
        _ = try seed()
        let found = try library.works(numbers: ["1001", "1003", "77", "abc"])
        XCTAssertEqual(found.map(\.id), ["1001", "1003", "77"])
        XCTAssertEqual(found[0].title, "Morning Walk")
        XCTAssertEqual(found[0].artists, "Kim")
        XCTAssertTrue(found[0].saved)
        XCTAssertEqual(found[1].title, "#1003", "A work without a title yet is named by its number")
        XCTAssertFalse(found[2].saved, "A number not in the library still names a work, as the reader on screen does")
    }

    func testSafeModeClosesTheLibraryToEveryQueryAndAction() throws {
        let folder = try seed()
        let closed = SiriLibrary(database: env.database, safeMode: true)
        XCTAssertTrue(try closed.works(matching: "walk").isEmpty)
        XCTAssertTrue(try closed.works(numbers: ["1001"]).isEmpty)
        XCTAssertTrue(try closed.recentWorks().isEmpty)
        XCTAssertTrue(try closed.folders().isEmpty)
        XCTAssertTrue(try closed.indexRows().isEmpty)
        XCTAssertThrowsError(try closed.add(number: 1001, to: LibraryFolderEntity(folder: folder), env: env))
        XCTAssertThrowsError(try closed.save(text: "1004", env: env))
    }

    func testFolderQueryFindsFoldersByName() async throws {
        _ = try seed()
        let folders = try library.folders()
        XCTAssertTrue(folders.contains { $0.name == "Favorites" && $0.workCount == 1 })
        XCTAssertEqual(try library.folders(matching: "favo").map(\.name), ["Favorites"])
        let id = try XCTUnwrap(folders.first { $0.name == "Favorites" }?.id)
        let resolved = try await LibraryFolderQuery().entities(for: [id])
        XCTAssertEqual(resolved.map(\.name), ["Favorites"])
        let matched = try await SavedWorkQuery().entities(matching: "night")
        XCTAssertEqual(matched.map(\.id), ["1002"], "The queries read the environment the app handed over")
    }

    // MARK: - Library actions

    func testAddingToAFolderSavesFirstLeavesUnfiledAndSaysWhenItIsAlreadyThere() throws {
        let folder = try seed()
        let target = LibraryFolderEntity(folder: try XCTUnwrap(try env.database.listFolders().first { $0.id == folder.id }))
        XCTAssertEqual(try library.add(number: 1001, to: target, env: env), .added)
        let unfiled = try env.database.unfiledFolderID()
        XCTAssertEqual(try env.database.folderIDs(galleryId: 1001), [folder.id!], "Adding to a real folder takes the work out of Unfiled")
        XCTAssertFalse(try env.database.folderIDs(galleryId: 1001).contains(unfiled))
        XCTAssertEqual(try library.add(number: 1001, to: target, env: env), .already)
        XCTAssertEqual(try library.add(number: 2002, to: target, env: env), .saved, "A work on screen but not saved is saved, then added")
        XCTAssertNotNil(try env.database.getWork(galleryId: 2002))
        XCTAssertEqual(try env.database.folderIDs(galleryId: 2002), [folder.id!])
        XCTAssertThrowsError(try library.add(number: 1001, to: LibraryFolderEntity(id: "999999", name: "Gone", workCount: 0, isSmart: false), env: env))
    }

    func testSavingFromALinkOrNumbersSavesEachOnce() throws {
        let first = try library.save(text: "3001 3002", env: env)
        XCTAssertEqual(Set(first.saved), [3001, 3002])
        let again = try library.save(text: "3001", env: env)
        XCTAssertEqual(again.saved, [])
        XCTAssertEqual(again.already, [3001])
        XCTAssertThrowsError(try library.save(text: "no numbers here", env: env))
    }

    func testAddToFolderIntentChangesTheLibraryWithoutOpeningIt() async throws {
        let folder = try seed()
        let target = LibraryFolderEntity(folder: try XCTUnwrap(try env.database.listFolders().first { $0.id == folder.id }))
        _ = try await AddToFolderIntent(work: SavedWorkEntity(unsaved: 1002), folder: target).perform()
        XCTAssertTrue(try env.database.folderIDs(galleryId: 1002).contains(folder.id!))
        XCTAssertFalse(AddToFolderIntent.openAppWhenRun)
        XCTAssertEqual(AddToFolderIntent.authenticationPolicy, .requiresLocalDeviceAuthentication)
    }

    func testContinueReadingPrefersTheRecentlyReadListThenTheLastOpenedWork() throws {
        _ = try seed()
        XCTAssertEqual(try ContinueReadingIntent.lastRead(env: env), 1002)
        env.recentWorks.opened(RecentWork(item: ReadingQueueItem(id: 5005, title: "Elsewhere", artists: "", details: "", site: nil), openedAt: Date()))
        XCTAssertEqual(try ContinueReadingIntent.lastRead(env: env), 5005)
        env.booruSafeMode = true
        XCTAssertThrowsError(try ContinueReadingIntent.lastRead(env: env))
        env.booruSafeMode = false
    }

    func testNavigationIntentsLeaveTheirPlaceForTheScreenThatShowsIt() async throws {
        _ = try await OpenSettingsPageIntent(page: .privacy).perform()
        XCTAssertEqual(SiriNavigator.shared.settings, .privacy)
        XCTAssertEqual(SiriNavigator.shared.tab, .settings)
        let folder = try seed()
        let target = LibraryFolderEntity(folder: folder)
        _ = try await OpenFolderIntent(target: target).perform()
        XCTAssertEqual(SiriNavigator.shared.folder, folder.id)
        XCTAssertEqual(env.mode, .manga)
        XCTAssertEqual(SiriNavigator.shared.tab, .folders)
    }

    func testEveryLibraryIntentAsksForUnlockingAndLearningOnesDoNot() {
        XCTAssertEqual(OpenViewingModeIntent.authenticationPolicy, .requiresLocalDeviceAuthentication)
        XCTAssertEqual(OpenLibraryTabIntent.authenticationPolicy, .requiresLocalDeviceAuthentication)
        XCTAssertEqual(OpenFolderIntent.authenticationPolicy, .requiresLocalDeviceAuthentication)
        XCTAssertEqual(OpenSavedWorkIntent.authenticationPolicy, .requiresLocalDeviceAuthentication)
        XCTAssertEqual(ContinueReadingIntent.authenticationPolicy, .requiresLocalDeviceAuthentication)
        XCTAssertEqual(FindSavedWorksIntent.authenticationPolicy, .requiresLocalDeviceAuthentication)
        XCTAssertEqual(SaveWorkIntent.authenticationPolicy, .requiresLocalDeviceAuthentication)
        XCTAssertEqual(DownloadWorkIntent.authenticationPolicy, .requiresLocalDeviceAuthentication)
        XCTAssertEqual(OpenSettingsPageIntent.authenticationPolicy, .requiresLocalDeviceAuthentication)
        XCTAssertEqual(GemBalanceIntent.authenticationPolicy, .alwaysAllowed)
        XCTAssertEqual(NextLessonIntent.authenticationPolicy, .alwaysAllowed)
        XCTAssertEqual(LookUpCheatSheetIntent.authenticationPolicy, .alwaysAllowed)
    }

    // MARK: - Learning mode

    private func learning(_ records: LabMemoryRecords = LabMemoryRecords(), study: StudyStore? = nil) -> SiriLearning {
        SiriLearning(store: LabStore(course: .bundled, shop: nil, diagnosis: nil, records: records, edition: LabEdition.bundled), study: study)
    }

    func testGemsAndTheNextCardFollowTheLabsRecords() {
        let records = LabMemoryRecords()
        let fresh = learning(records)
        XCTAssertEqual(fresh.gems, 0)
        XCTAssertEqual(fresh.next?.id, "ep01")
        fresh.store.engrave(LabCourse.bundled.episodes[0], failsHung: 0)
        // A second reader of the same records sees what the first wrote, as an intent reads what the screens wrote.
        let later = learning(records)
        XCTAssertEqual(later.gems, fresh.store.balance)
        XCTAssertGreaterThan(later.gems, 0)
        XCTAssertEqual(later.next?.id, "ep02")
        let episodes = later.episodes()
        XCTAssertEqual(episodes.first?.done, true)
        XCTAssertEqual(episodes.first(where: { $0.id == "ep02" })?.playable, true)
        XCTAssertEqual(episodes.last?.playable, false, "Cards not reached yet stay locked")
    }

    func testTheCheatSheetShowsOnlySectionsACardHasOpened() throws {
        let records = LabMemoryRecords()
        let sheet = learning(records)
        let edition = try XCTUnwrap(sheet.store.edition)
        let open = edition.sections.filter { $0.opens == nil }.flatMap(\.rows).count
        XCTAssertEqual(sheet.sheetEntries().count, open)
        guard let locked = edition.sections.first(where: { $0.opens != nil }), let card = LabCourse.bundled.episodes.first(where: { $0.id == locked.opens }) else { return }
        sheet.store.engrave(card, failsHung: 0)
        XCTAssertTrue(learning(records).sheetEntries().contains { $0.id.hasPrefix(locked.id + "/") })
    }

    func testTheStreakCountsDaysInARowOfTagStudy() throws {
        let study = try BooruStore().studyStore
        XCTAssertEqual(learning(study: study).streak, 0)
        let calendar = Calendar.current
        try study.answer("1girl", right: true, now: calendar.date(byAdding: .day, value: -1, to: .now)!)
        try study.answer("1girl", right: true, now: .now)
        XCTAssertEqual(learning(study: study).streak, 2)
    }

    func testLearningEntitiesNameCoursesAndPlaces() async throws {
        let courses = try await LearningCourseQuery().suggestedEntities()
        XCTAssertTrue(courses.contains { $0.id == LearningCourse.labID })
        XCTAssertEqual(LabPlaceAppEnum.sheet.tab, .sheet)
        XCTAssertEqual(LibraryTabAppEnum.saved.tab, .folders)
        XCTAssertEqual(ViewingModeAppEnum.images.mode, .booru)
        XCTAssertEqual(Set(SettingsPageAppEnum.allCases.map(\.category)), Set(SettingsCategory.allCases), "Every Settings page can be named")
    }

    // MARK: - Spotlight

    func testTheIndexPlanSendsOnlyWhatChangedAndStartsOverWithoutARecord() {
        let first = SiriIndexPlan.make(current: ["1": 10, "2": 20], previous: nil)
        XCTAssertTrue(first.resetAll)
        XCTAssertEqual(first.index, ["1", "2"])
        let next = SiriIndexPlan.make(current: ["1": 10, "2": 21, "3": 30], previous: ["1": 10, "2": 20, "4": 40])
        XCTAssertFalse(next.resetAll)
        XCTAssertEqual(next.index, ["2", "3"])
        XCTAssertEqual(next.remove, ["4"])
        let work = SavedWorkEntity(number: 1, title: "A", artists: "B", saved: true)
        XCTAssertEqual(SiriIndexPlan.fingerprint(work), SiriIndexPlan.fingerprint(SavedWorkEntity(number: 2, title: "A", artists: "B", saved: true)))
        XCTAssertNotEqual(SiriIndexPlan.fingerprint(work), SiriIndexPlan.fingerprint(SavedWorkEntity(number: 1, title: "A2", artists: "B", saved: true)))
    }
}
