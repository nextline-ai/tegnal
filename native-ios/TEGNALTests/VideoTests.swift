import XCTest
import GRDB
@testable import TEGNAL

/// Video mode's own logic: the library, what to play, the seek bar's pictures and the website client's transport.
@MainActor
final class VideoTests: XCTestCase {
    private func store() throws -> VideoStore {
        let database = try DatabaseQueue()
        try database.write { try VideoStore.migrate($0); try VideoStore.migrateLibrary($0); try VideoStore.migrateSites($0); try VideoStore.migrateFolderSites($0) }
        return VideoStore(database: database)
    }
    private func item(_ key: String, duration: Int = 600) -> VideoItem { VideoItem(key: key, title: "Sample \(key)", duration: duration) }

    override func setUp() {
        super.setUp()
        TubeParser.base = URL(string: "https://www.tube.example")!
        ContentPreferences.defaults.removeObject(forKey: PrivacySettings.incognitoKey)
    }

    /// The seek bar holds on to a Most Replayed mark near the finger, lets go with some slack, and ignores a fast finger.
    func testTheSeekBarSnapsToPeaksWithSlackAndNotWhenFast() {
        let peaks: [CGFloat] = [100, 200]
        XCTAssertEqual(VideoSnap.resolve(x: 106, peaks: peaks, current: nil, speed: 50), 0, "Within 8 points: caught")
        XCTAssertNil(VideoSnap.resolve(x: 110, peaks: peaks, current: nil, speed: 50), "10 points away, coming from outside: free")
        XCTAssertEqual(VideoSnap.resolve(x: 112, peaks: peaks, current: 0, speed: 50), 0, "Held until 14 points away")
        XCTAssertNil(VideoSnap.resolve(x: 115, peaks: peaks, current: 0, speed: 50), "Let go past 14 points")
        XCTAssertNil(VideoSnap.resolve(x: 102, peaks: peaks, current: nil, speed: 2000), "A fast finger is not caught")
        XCTAssertEqual(VideoSnap.resolve(x: 102, peaks: peaks, current: 0, speed: 2000), 0, "A held peak stays while the finger is near")
        XCTAssertEqual(VideoSnap.resolve(x: 196, peaks: peaks, current: nil, speed: -50), 1, "The nearest, in either direction")
        XCTAssertNil(VideoSnap.resolve(x: 150, peaks: [], current: nil, speed: 0), "No peaks, no snapping")
        XCTAssertNil(VideoSnap.resolve(x: 150, peaks: [], current: 3, speed: 0), "A stale index is ignored")
    }

    func testSavedVideosFoldersAndReload() throws {
        let database = try DatabaseQueue()
        try database.write { try VideoStore.migrate($0); try VideoStore.migrateLibrary($0); try VideoStore.migrateSites($0); try VideoStore.migrateFolderSites($0) }
        let store = VideoStore(database: database)
        let folder = try XCTUnwrap(store.addFolder(" Favorites "))
        XCTAssertEqual(folder.name, "Favorites")
        XCTAssertEqual(store.addFolder("favorites")?.id, folder.id, "A folder of the same name is not made twice")
        XCTAssertNil(store.addFolder("  "))
        store.save(item("a"))
        store.save(item("b"), folderID: folder.id)
        XCTAssertTrue(store.isSaved(item("a")))
        XCTAssertEqual(store.saved(in: folder.id).map(\.item.key), ["b"])
        store.move(item("a"), to: folder.id)
        XCTAssertEqual(Set(store.saved(in: folder.id).map(\.item.key)), ["a", "b"])
        XCTAssertFalse(store.toggleSaved(item("a")))
        XCTAssertFalse(store.isSaved(item("a")))

        let reopened = VideoStore(database: database)
        XCTAssertEqual(reopened.saved.map(\.item.key), ["b"])
        XCTAssertEqual(reopened.folders.map(\.name), ["Favorites"])
        reopened.remove(folder)
        XCTAssertEqual(reopened.saved.first?.folderID, "", "A removed folder's videos stay saved")
        XCTAssertEqual(VideoStore(database: database).folders.count, 0)
    }

    func testSavedVideosKeepTheirTagsForSearch() throws {
        let database = try DatabaseQueue()
        try database.write { try VideoStore.migrate($0); try VideoStore.migrateLibrary($0); try VideoStore.migrateSites($0); try VideoStore.migrateFolderSites($0) }
        let store = VideoStore(database: database)
        var read: [String] = []
        store.readPage = { item in
            await MainActor.run { read.append(item.key) }
            var detail = VideoDetail(item: item)
            detail.tags = ["mountain hike"]
            detail.categories = [VideoCategory(id: "7", name: "Travel")]
            return detail
        }
        store.save(item("a"))
        store.save(item("b"), readsPage: false)
        let done = expectation(description: "page read")
        Task { @MainActor in
            for _ in 0..<100 where store.saved.first(where: { $0.item.key == "a" })?.item.tags == nil { try? await Task.sleep(for: .milliseconds(10)) }
            done.fulfill()
        }
        wait(for: [done], timeout: 3)
        XCTAssertEqual(read, ["a"], "A video saved by hand has its page read once; one brought in from an account does not")
        XCTAssertEqual(store.saved(in: nil, matching: "hike").map(\.item.key), ["a"], "Search finds a saved video by its tags")
        XCTAssertEqual(store.saved(in: nil, matching: "travel").map(\.item.key), ["a"], "and by its categories")

        // Opening a saved video keeps what its page says, and it survives a relaunch.
        var opened = VideoDetail(item: item("b"))
        opened.tags = ["city night"]
        store.remember(opened)
        let reopened = VideoStore(database: database)
        XCTAssertEqual(reopened.saved(in: nil, matching: "city").map(\.item.key), ["b"])
        XCTAssertEqual(reopened.saved.first { $0.item.key == "a" }?.item.categories, ["Travel"])
        // Saved again from a list without tags, it keeps them.
        reopened.save(item("a"), readsPage: false)
        XCTAssertEqual(reopened.saved.first { $0.item.key == "a" }?.item.tags, ["mountain hike"])
    }

    func testFoldersKeepColorsOrderAndTheUnfiledFolder() throws {
        let database = try DatabaseQueue()
        try database.write { try VideoStore.migrate($0); try VideoStore.migrateLibrary($0); try VideoStore.migrateSites($0); try VideoStore.migrateFolderSites($0) }
        let store = VideoStore(database: database)
        let first = try XCTUnwrap(store.addFolder("One")), second = try XCTUnwrap(store.addFolder("Two"))
        XCTAssertNotEqual(first.color, second.color, "New folders take colors far apart")
        XCTAssertNotEqual(first.color, FolderPalette.blue, "The unfiled folder holds the first color")
        store.save(item("a")); store.save(item("b"), folderID: second.id)
        let shown = store.shownFolders(unfiledName: "Unfiled")
        XCTAssertEqual(shown.map(\.name), ["Unfiled", "One", "Two"])
        XCTAssertTrue(shown[0].isUnfiled)
        XCTAssertEqual(store.saved(in: shown[0].id).map(\.item.key), ["a"], "The unfiled folder lists videos filed nowhere")

        store.recolor(second, to: FolderPalette.pink)
        store.recolor(shown[0], to: FolderPalette.gray)
        store.reorderFolders([second.id, first.id])
        store.move([item("a")], to: first.id)
        let reopened = VideoStore(database: database)
        XCTAssertEqual(reopened.folders.map(\.name), ["Two", "One"])
        XCTAssertEqual(reopened.folders.first?.color, FolderPalette.pink)
        XCTAssertEqual(reopened.unfiledColor, FolderPalette.gray)
        XCTAssertEqual(reopened.saved(in: first.id).map(\.item.key), ["a"])
        XCTAssertEqual(reopened.saved(in: nil, matching: "sample B").map(\.item.key), ["b"], "Every word must be in the title or the uploader's name")
        XCTAssertTrue(reopened.saved(in: first.id, matching: "b").isEmpty)
        reopened.unsave([item("a"), item("b")])
        XCTAssertTrue(reopened.saved.isEmpty)
    }

    func testSavedTagsCategoriesAndSearches() throws {
        let database = try DatabaseQueue()
        try database.write { try VideoStore.migrate($0); try VideoStore.migrateLibrary($0); try VideoStore.migrateSites($0); try VideoStore.migrateFolderSites($0) }
        let store = VideoStore(database: database)
        let tag = VideoTopic(kind: .tag, name: "Harbor"), category = VideoTopic(kind: .category, name: "Scenery", ref: "7")
        XCTAssertTrue(store.toggle(tag)); XCTAssertTrue(store.toggle(category))
        XCTAssertTrue(store.toggle(VideoTopic(kind: .tag, name: "rooftop")))
        XCTAssertTrue(store.isSaved(VideoTopic(kind: .tag, name: "harbor")), "A tag is the same whatever its case")
        XCTAssertFalse(store.isSaved(VideoTopic(kind: .search, name: "harbor")), "A search of the same words is kept apart")
        store.moveTopics(.tag, from: IndexSet(integer: 1), to: 0)
        let reopened = VideoStore(database: database)
        XCTAssertEqual(reopened.topics(.tag).map(\.name), ["rooftop", "Harbor"])
        XCTAssertEqual(reopened.topics(.category).first?.ref, "7")
        XCTAssertFalse(reopened.toggle(tag))
        XCTAssertEqual(reopened.topics(.tag).map(\.name), ["rooftop"])
    }

    func testSmartLearnsFromWhatIsWatched() throws {
        let database = try DatabaseQueue()
        try database.write { try VideoStore.migrate($0); try VideoStore.migrateLibrary($0); try VideoStore.migrateSites($0); try VideoStore.migrateFolderSites($0) }
        let store = VideoStore(database: database)
        let performer = VideoPerson(kind: .pornstar, slug: "mira", name: "Mira")
        var detail = VideoDetail(item: item("a"))
        detail.performers = [performer]; detail.categories = [VideoCategory(id: "3", name: "Travel")]; detail.tags = ["harbor"]
        store.learn(from: detail)
        store.learn(from: detail)
        XCTAssertEqual(store.interests.first?.name, "Mira", "Who is in a video counts for most")
        XCTAssertEqual(Set(store.interests.map(\.kind)), [.person, .category, .tag])
        let person = try XCTUnwrap(store.interests.first)
        guard case .person(let found)? = VideoSmartView.request(person)?.scope else { return XCTFail("A person's list is asked for by the person") }
        XCTAssertEqual(found.id, performer.id)
        let tag = try XCTUnwrap(store.interests.first { $0.kind == .tag })
        XCTAssertEqual(VideoSmartView.request(tag)?.scope, .search("harbor"))

        XCTAssertEqual(VideoStore(database: database).interests.count, 3)
        store.remove(tag)
        XCTAssertEqual(VideoStore(database: database).interests.count, 2)
        ContentPreferences.defaults.set(true, forKey: PrivacySettings.incognitoKey)
        defer { ContentPreferences.defaults.removeObject(forKey: PrivacySettings.incognitoKey) }
        var other = VideoDetail(item: item("b")); other.tags = ["secret"]
        store.learn(from: other)
        XCTAssertFalse(store.interests.contains { $0.name == "secret" }, "Nothing is learned in Incognito Mode")
        store.clearHistory()
        XCTAssertTrue(store.interests.isEmpty, "Clearing the history forgets what was learned from it")
    }

    func testVideoGridShowsOneWideCardAcrossAPhone() {
        // A phone upright: one wide card, where the other libraries show two tall ones.
        XCTAssertEqual(ArtworkGridGeometry(width: 402, columns: 0, minimum: ArtworkGridGeometry.videoMinimum, removesPadding: false).count, 1)
        XCTAssertEqual(ArtworkGridGeometry(width: 440, columns: 0, minimum: ArtworkGridGeometry.videoMinimum, removesPadding: false).count, 1)
        XCTAssertEqual(ArtworkGridGeometry(width: 1032, columns: 0, minimum: ArtworkGridGeometry.videoMinimum, removesPadding: false).count, 3)
        // A chosen count is a phone's; a wide window keeps it in proportion to its own automatic count.
        XCTAssertEqual(ArtworkGridGeometry.columns(chosen: 2, width: 402, minimum: ArtworkGridGeometry.videoMinimum, phoneAutomatic: 1), 2)
        XCTAssertEqual(ArtworkGridGeometry.columns(chosen: 2, width: 1032, minimum: ArtworkGridGeometry.videoMinimum, phoneAutomatic: 1), 6)
        XCTAssertEqual(ArtworkGridGeometry.columns(chosen: 2, width: 1032), 3, "The other libraries' counts are unchanged")
    }

    func testCarriedVideoJoinsUpNextOnlyOverThePanel() throws {
        let store = try store(), carry = VideoCarry()
        carry.dropZone = CGRect(x: 0, y: 600, width: 400, height: 130)
        let hold = carry.carry(item("a"))
        XCTAssertFalse(hold.isCarrying())
        hold.move(CGPoint(x: 100, y: 300)) { true }
        XCTAssertTrue(hold.isCarrying())
        XCTAssertFalse(carry.isOverDropZone)
        XCTAssertFalse(carry.end(store: store), "Let go away from the panel, nothing is added")
        XCTAssertTrue(store.queue.isEmpty)
        XCTAssertNil(carry.carried)

        carry.begin(item("a"), at: CGPoint(x: 100, y: 300))
        carry.move(to: CGPoint(x: 200, y: 650))
        XCTAssertTrue(carry.isOverDropZone)
        XCTAssertTrue(carry.end(store: store))
        XCTAssertEqual(store.queue.map(\.key), ["a"])
        XCTAssertFalse(carry.isOverDropZone)

        store.enqueue(item("b"))
        carry.begin(item("a"), at: CGPoint(x: 200, y: 650))
        XCTAssertFalse(carry.end(store: store), "A video already waiting keeps its place")
        XCTAssertEqual(store.queue.map(\.key), ["a", "b"])
        carry.move(to: CGPoint(x: 200, y: 650))
        XCTAssertFalse(carry.isOverDropZone, "Nothing is carried, so nothing is over the panel")
    }

    // MARK: iCloud and backups

    private func syncAdapter() throws -> LibrarySyncAdapter {
        func defaults() -> UserDefaults { UserDefaults(suiteName: "video-sync-tests-" + UUID().uuidString)! }
        return LibrarySyncAdapter(manga: try .inMemory(), booru: try BooruStore(), mangaDefaults: defaults(), booruDefaults: defaults())
    }
    private func exchange(_ a: LibrarySyncAdapter, _ b: LibrarySyncAdapter, _ la: inout LibrarySyncLedger, _ lb: inout LibrarySyncLedger) throws {
        la.capture(try a.snapshot(), device: "A"); lb.capture(try b.snapshot(), device: "B")
        la.merge(lb.changes); lb.merge(la.changes)
        try a.apply(la.changes); try b.apply(lb.changes)
        la.baseline = try a.snapshot(); lb.baseline = try b.snapshot()
    }

    func testVideoLibraryTravelsThroughICloudRows() throws {
        let a = try syncAdapter(), b = try syncAdapter()
        let first = VideoStore(database: a.booru.database)
        let folder = try XCTUnwrap(first.addFolder("Trips"))
        first.recolor(folder, to: FolderPalette.pink)
        first.save(item("a"), folderID: folder.id); first.save(item("b"))
        first.record(item("a"), position: 120, duration: 600)
        first.enqueue(item("c"))
        first.toggleFollow(VideoPerson(kind: .channel, slug: "harbor", name: "Harbor"))
        first.toggle(VideoTopic(kind: .tag, name: "harbor"))
        first.recordSearch("rooftop")
        var detail = VideoDetail(item: item("a")); detail.tags = ["only-here"]
        first.learn(from: detail)
        var la = LibrarySyncLedger(), lb = LibrarySyncLedger()
        try exchange(a, b, &la, &lb)

        let second = VideoStore(database: b.booru.database)
        XCTAssertEqual(second.folders.map(\.name), ["Trips"])
        XCTAssertEqual(second.folders.first?.color, FolderPalette.pink)
        XCTAssertEqual(second.saved(in: folder.id).map(\.item.key), ["a"])
        XCTAssertEqual(Set(second.saved.map(\.item.key)), ["a", "b"])
        XCTAssertEqual(second.resumePosition(for: item("a")), 117, "Where a video was left follows to the other device")
        XCTAssertEqual(second.queue.map(\.key), ["c"])
        XCTAssertEqual(second.follows.map(\.name), ["Harbor"])
        XCTAssertEqual(second.topics(.tag).map(\.name), ["harbor"])
        XCTAssertEqual(second.searches, ["rooftop"])
        XCTAssertTrue(second.interests.isEmpty, "What Smart learned stays on the device that learned it")

        // Removing a folder and a saved video on one device removes them on the other; the folder's video stays saved.
        second.remove(folder); second.unsave(item("b"))
        try exchange(a, b, &la, &lb)
        let again = VideoStore(database: a.booru.database)
        XCTAssertTrue(again.folders.isEmpty)
        XCTAssertEqual(again.saved.map(\.item.key), ["a"])
        XCTAssertEqual(again.saved.first?.folderID, "")
        // Nothing left to say: a settled library makes no new changes.
        let before = la.changes
        la.capture(try a.snapshot(), device: "A")
        XCTAssertEqual(la.changes, before)
    }

    func testSyncTurnsAwayRowsTheLibraryCannotHold() {
        let payload = SyncValue.blob((try? JSONEncoder().encode(item("a"))) ?? Data())
        XCTAssertTrue(VideoStore.accepts(table: "video_saved", values: ["id": .text("tube:a"), "payload": payload, "saved_at": .real(1), "folder_id": .text("")]))
        XCTAssertFalse(VideoStore.accepts(table: "video_saved", values: ["id": .text("tube:a"), "payload": .blob(Data("not a video".utf8)), "saved_at": .real(1), "folder_id": .text("")]))
        XCTAssertFalse(VideoStore.accepts(table: "video_saved", values: ["id": .text(""), "payload": payload, "saved_at": .real(1)]))
        XCTAssertFalse(VideoStore.accepts(table: "video_history", values: ["id": .text("x"), "payload": payload, "watched_at": .real(1), "position": .real(5), "duration": .real(0)]))
        XCTAssertFalse(VideoStore.accepts(table: "video_folders", values: ["id": .text("f"), "name": .text(""), "position": .integer(0), "color": .integer(1)]))
        XCTAssertFalse(VideoStore.accepts(table: "video_settings", values: ["key": .text("anything"), "value": .text("1")]))
        XCTAssertFalse(VideoStore.accepts(table: "video_interests", values: ["id": .text("x")]))
    }

    func testVideoLibraryIsInTheImageLibraryBackup() throws {
        let source = try BooruStore()
        let library = VideoStore(database: source.database)
        let folder = try XCTUnwrap(library.addFolder("Trips"))
        library.save(item("a"), folderID: folder.id)
        library.record(item("b"), position: 90, duration: 300)
        library.toggle(VideoTopic(kind: .category, name: "Scenery", ref: "7"))
        let data = try source.exportBackup().encoded()
        let backup = try BooruBackup.decode(data)
        XCTAssertNotNil(backup.video)

        let destination = try BooruStore()
        let existing = VideoStore(database: destination.database)
        existing.save(item("z"))
        try destination.restoreBackup(backup)
        try destination.restoreBackup(backup)
        let restored = VideoStore(database: destination.database)
        XCTAssertEqual(Set(restored.saved.map(\.item.key)), ["a", "z"], "What was here stays, and a second restore adds nothing twice")
        XCTAssertEqual(restored.saved(in: folder.id).map(\.item.key), ["a"])
        XCTAssertEqual(restored.resumePosition(for: item("b")), 87)
        XCTAssertEqual(restored.topics(.category).first?.ref, "7")
        XCTAssertNil(try BooruStore().exportBackup().video, "A library with no videos writes nothing for them")
    }

    // MARK: Downloads

    func testDownloadsFetchOneFileAtATimeAndKeepWhatTheyFetched() async throws {
        let database = try DatabaseQueue()
        try await database.write { try VideoDownloads.migrate($0) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("video-downloads-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let running = Counter()
        ContentPreferences.defaults.set(false, forKey: "video.download.wifi")
        defer { ContentPreferences.defaults.removeObject(forKey: "video.download.wifi") }
        let downloads = VideoDownloads(database: database, directory: directory) { request, destination, report in
            let now = await running.enter()
            XCTAssertEqual(now, 1, "Never two files at once")
            XCTAssertNotNil(request.url)
            report(0.5)
            try await Task.sleep(for: .milliseconds(20))
            try Data(repeating: 7, count: 1234).write(to: destination)
            await running.leave()
            return 1234
        }
        downloads.pause = .zero
        downloads.source = VideoFixtureSource()
        let first = VideoFixtureSource.item(1), second = VideoFixtureSource.item(2)
        downloads.add(first); downloads.add(second); downloads.add(first)
        XCTAssertEqual(downloads.entries.count, 2, "A video already waiting is not queued twice")
        for _ in 0..<200 where downloads.finished.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(downloads.finished.count, 2)
        XCTAssertEqual(downloads.totalBytes, 2468)
        XCTAssertNotNil(downloads.localFile(for: first))
        XCTAssertEqual(downloads.download(for: first)?.height, 240, "The file kept is the one the website listed")

        let reopened = VideoDownloads(database: database, directory: directory) { _, _, _ in 0 }
        XCTAssertEqual(reopened.finished.count, 2, "Kept across launches")
        try FileManager.default.removeItem(at: reopened.file(for: second))
        reopened.reload()
        XCTAssertEqual(reopened.download(for: second)?.state, .failed, "A file gone missing is no download")
        reopened.remove(first)
        XCTAssertNil(reopened.localFile(for: first))
        XCTAssertFalse(FileManager.default.fileExists(atPath: reopened.file(for: first).path))
    }

    func testDownloadPicksTheTallestFileWithinTheLimit() {
        let url = URL(string: "https://example.com/v.mp4")!
        let files = [1080, 720, 480, 240].map { VideoStream(kind: .mp4, height: $0, width: 0, url: url) } + [VideoStream(kind: .hls, height: 2160, width: 0, url: url)]
        XCTAssertEqual(VideoDownloads.pick(files, limit: 720)?.height, 720)
        XCTAssertEqual(VideoDownloads.pick(files, limit: 600)?.height, 480)
        XCTAssertEqual(VideoDownloads.pick(files, limit: 100)?.height, 240, "Nothing small enough: the smallest there is")
        XCTAssertEqual(VideoDownloads.pick(files, limit: 0)?.height, 1080)
        XCTAssertNil(VideoDownloads.pick([files[4]], limit: 720), "A stream alone cannot be kept as a file")
    }

    /// As comics keeps its Downloads folder: a finished download saved nowhere lands in Downloads (not
    /// counted as saved), another folder takes it out, deleting it elsewhere brings it back with what is
    /// known of it, and deleting it from Downloads deletes the file too.
    func testDownloadedVideoIsKeptInDownloadsUntilDeletedThere() async throws {
        let database = try DatabaseQueue()
        try await database.write { db in
            try VideoStore.migrate(db); try VideoStore.migrateLibrary(db); try VideoStore.migrateSites(db); try VideoStore.migrateFolderSites(db)
            try VideoDownloads.migrate(db)
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("video-downloads-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "video-downloads-folder-" + UUID().uuidString))
        ContentPreferences.defaults.set(false, forKey: "video.download.wifi")
        defer { ContentPreferences.defaults.removeObject(forKey: "video.download.wifi") }
        let store = VideoStore(database: database)
        let downloads = VideoDownloads(database: database, directory: directory) { _, destination, _ in
            try Data(repeating: 7, count: 10).write(to: destination); return 10
        }
        downloads.pause = .zero
        downloads.source = VideoFixtureSource()
        func finish(_ count: Int) async throws {
            for _ in 0..<300 where downloads.finished.count < count { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(downloads.finished.count, count)
        }
        let one = VideoFixtureSource.item(1), two = VideoFixtureSource.item(2), three = VideoFixtureSource.item(3), four = VideoFixtureSource.item(4)
        // A download finished before the folder existed is brought in once.
        downloads.add(one)
        try await finish(1)
        XCTAssertFalse(store.isKept(one))
        downloads.connect(to: store, defaults: defaults)
        XCTAssertTrue(store.isOnlyInDownloads(one))
        XCTAssertFalse(store.isSaved(one), "Kept only for its download, it is not saved")
        XCTAssertEqual(store.shownFolders(unfiledName: "Unfiled", downloadsName: "Downloads").map(\.id), [VideoFolder.unfiledID, VideoFolder.downloadsID])
        XCTAssertEqual(store.shownFolders(unfiledName: "Unfiled").map(\.id), [VideoFolder.unfiledID], "Only where Downloads is asked for")
        // A finished download saved nowhere lands in Downloads with its page's tags; a saved one stays where it is.
        store.save(three)
        downloads.add(two); downloads.add(three)
        try await finish(3)
        XCTAssertTrue(store.isOnlyInDownloads(two))
        XCTAssertEqual(store.saved(in: VideoFolder.downloadsID).first { $0.id == two.id }?.item.tags?.contains("harbor"), true)
        XCTAssertEqual(store.folderID(of: three), VideoFolder.unfiledID)
        // Put in another folder, it leaves Downloads and counts as saved.
        let other = try XCTUnwrap(store.addFolder("Other"))
        store.move(two, to: other.id)
        XCTAssertTrue(store.isSaved(two))
        XCTAssertFalse(store.isOnlyInDownloads(two))
        // Deleted from there, it comes back to Downloads with what is known of it.
        store.unsave(two)
        XCTAssertTrue(store.isOnlyInDownloads(two))
        XCTAssertNotNil(store.saved(in: VideoFolder.downloadsID).first { $0.id == two.id }?.item.tags)
        XCTAssertTrue(downloads.isDownloaded(two))
        // Saving it again files it out of Downloads.
        XCTAssertTrue(store.toggleSaved(two))
        XCTAssertEqual(store.folderID(of: two), VideoFolder.unfiledID)
        store.unsave(two)
        // Deleted from Downloads, it leaves the library and its file goes too.
        store.unsave(two)
        XCTAssertFalse(store.isKept(two))
        XCTAssertNil(downloads.download(for: two))
        XCTAssertFalse(FileManager.default.fileExists(atPath: downloads.file(for: two).path))
        // A download deleted elsewhere takes its video out of Downloads; a saved one stays saved.
        downloads.remove(one)
        XCTAssertFalse(store.isKept(one))
        downloads.remove(three)
        XCTAssertTrue(store.isSaved(three))
        // A video that is not downloaded is deleted as before.
        store.save(four)
        store.unsave(four)
        XCTAssertFalse(store.isKept(four))
        XCTAssertFalse(store.shownFolders(unfiledName: "Unfiled", downloadsName: "Downloads").contains(where: \.isDownloads), "Empty, it goes away")
        XCTAssertTrue(store.shownFolders(unfiledName: "Unfiled", downloadsName: "Downloads", downloads: 1).contains(where: \.isDownloads),
                      "Shown while a download of a video saved nowhere is still coming")
        // Downloads finished before are brought in once only.
        downloads.finishedDownload = nil
        downloads.add(one)
        try await finish(1)
        downloads.connect(to: store, defaults: defaults)
        XCTAssertFalse(store.isKept(one), "Not brought in a second time")
        // Kept across a restart, and a restored backup keeps Downloads as it is.
        store.keepDownloaded(one)
        XCTAssertTrue(VideoStore(database: database).isOnlyInDownloads(one))
        try await database.write { try VideoStore.restoreBackup([:], db: $0) }
        XCTAssertTrue(VideoStore(database: database).isOnlyInDownloads(one))
    }

    /// Downloads finished, and one from an account import: a favorite kept only in Downloads becomes a saved one.
    func testAccountFavoriteKeptOnlyInDownloadsIsSaved() async throws {
        let store = try store()
        store.isDownloaded = { _ in true }
        store.keepDownloaded(item("a"))
        XCTAssertFalse(store.isSaved(item("a")))
        let result = try await VideoAccountImport.run(store: store, folderName: "From the Website", pause: .zero, favorites: { _ in
            VideoPage(items: [self.item("a")], hasMore: false, total: nil)
        }, subscriptions: { [] })
        XCTAssertEqual(result.videos, 1)
        XCTAssertTrue(store.isSaved(item("a")))
        XCTAssertEqual(store.folderID(of: item("a")), store.folders.first { $0.name == "From the Website" }?.id)
    }

    // MARK: Website account

    /// An import asked for while one runs is not dropped: it waits, then runs, and the two never read at once.
    func testAccountImportAskedForDuringOneRunsAfterIt() async throws {
        let store = try store()
        let log = ImportLog()
        let a = item("a"), b = item("b")
        let first = Task { @MainActor in
            try await VideoAccountImport.run(site: "s", store: store, folderName: "F", pause: .zero, favorites: { _ in
                log.events.append("first"); try await Task.sleep(for: .milliseconds(150)); log.events.append("first done")
                return VideoPage(items: [a], hasMore: false, total: nil)
            }, subscriptions: { [] })
        }
        try await Task.sleep(for: .milliseconds(30))
        let second = try await VideoAccountImport.run(site: "s", store: store, folderName: "F", pause: .zero, favorites: { _ in
            log.events.append("second")
            return VideoPage(items: [b], hasMore: false, total: nil)
        }, subscriptions: { [] })
        let firstResult = try await first.value
        XCTAssertEqual(log.events, ["first", "first done", "second"])
        XCTAssertEqual(firstResult.videos, 1)
        XCTAssertEqual(second.videos, 1, "The second request ran, rather than being dropped")
        XCTAssertTrue(store.isSaved(item("b")))
    }

    /// Pull to refresh reads only what is new, and a website at most once in half a minute.
    func testRefreshReadsNewFavoritesAtMostEveryHalfMinute() async throws {
        let refresh = VideoLibraryRefresh()
        let now = Date()
        XCTAssertTrue(refresh.mayRead("s", now: now))
        XCTAssertFalse(refresh.mayRead("s", now: now.addingTimeInterval(10)), "Pulled again soon: not read")
        XCTAssertTrue(refresh.mayRead("t", now: now.addingTimeInterval(10)), "Each website on its own")
        XCTAssertTrue(refresh.mayRead("s", now: now.addingTimeInterval(31)))

        let store = try store()
        store.save(item("old"))
        var asked: [Int] = []
        var subscriptions = 0
        let result = try await VideoAccountImport.run(newOnly: true, store: store, folderName: "F", pause: .zero, favorites: { page in
            asked.append(page)
            return page == 1 ? VideoPage(items: [self.item("new"), self.item("old")], hasMore: true, total: nil)
                : VideoPage(items: [self.item("old")], hasMore: true, total: nil)
        }, subscriptions: { subscriptions += 1; return [] })
        XCTAssertEqual(asked, [1, 2], "Reading stops at the first page that brings nothing new")
        XCTAssertEqual(result.videos, 1)
        XCTAssertEqual(subscriptions, 0, "A refresh leaves subscriptions alone")
    }

    func testAccountKeepsOnlyTheWebsitesOwnLiveCookies() {
        VideoAccount.usesKeychain = false
        defer { VideoAccount.signOut(); VideoAccount.usesKeychain = true }
        func cookie(_ name: String, _ value: String, domain: String, expires: Date? = nil) -> HTTPCookie {
            var fields: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: domain, .path: "/"]
            if let expires { fields[.expires] = expires }
            return HTTPCookie(properties: fields)!
        }
        let now = Date()
        let kept = VideoAccount.usable([cookie("session", "abc", domain: ".tube.example"), cookie("other", "x", domain: "www.tube.example"),
                                        cookie("ad", "1", domain: ".example.com"), cookie("lookalike", "1", domain: "nottube.example"),
                                        cookie("old", "1", domain: ".tube.example", expires: now.addingTimeInterval(-60)), cookie("gone", "deleted", domain: ".tube.example")], now: now)
        XCTAssertEqual(kept, ["session": "abc", "other": "x"])
        XCTAssertFalse(VideoAccount.signIn([cookie("ad", "1", domain: ".example.com")]), "A browser with nothing of the website's is not a sign-in")
        XCTAssertFalse(VideoAccount.isSignedIn)
        XCTAssertTrue(VideoAccount.signIn([cookie("session", "abc", domain: ".tube.example")]))
        XCTAssertTrue(VideoAccount.isSignedIn)
        VideoAccount.signOut()
        XCTAssertFalse(VideoAccount.isSignedIn)
    }

    func testClientSendsTheAccountWithEveryRequestAndTheVisitsOwnCookiesWin() async throws {
        let requests = Requests()
        let client = TubeClient(transport: { request in
            await requests.add(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Set-Cookie": "session=fresh; Path=/"])!
            return (Data("<html><body><ul id=\"videoCategory\"></ul></body></html>".utf8), response)
        }, challengeDelay: .zero, account: { ["session": "account", "member": "1"] })
        _ = try await client.feed(VideoFeedRequest(sort: .hot), page: 1)
        _ = try await client.feed(VideoFeedRequest(sort: .hot), page: 2)
        let sent = await requests.all
        XCTAssertTrue(sent[0].value(forHTTPHeaderField: "Cookie")?.contains("session=account") == true)
        XCTAssertTrue(sent[0].value(forHTTPHeaderField: "Cookie")?.contains("member=1") == true)
        XCTAssertTrue(sent[1].value(forHTTPHeaderField: "Cookie")?.contains("session=fresh") == true, "What the website last set for a name is what goes back")
        await client.accountChanged()
        _ = try await client.feed(VideoFeedRequest(), page: 3)
        let after = await requests.all
        XCTAssertTrue(after[2].value(forHTTPHeaderField: "Cookie")?.contains("session=account") == true, "A change of account starts the visit over")
    }

    func testAccountPagesGiveTheNameAndWhoIsSubscribedTo() {
        XCTAssertEqual(TubeParser.accountName(link: "/users/night_owl"), "night_owl")
        XCTAssertEqual(TubeParser.accountName(link: "https://www.tube.example/users/night%20owl/videos"), "night owl")
        XCTAssertNil(TubeParser.accountName(link: "/model/someone"))
        XCTAssertEqual(TubeParser.accountName(#"<div id="menu"><a href="/users/night_owl" class="profile">Me</a></div>"#), "night_owl")
        XCTAssertEqual(TubeParser.favoritesURL(account: "night owl", page: 2).absoluteString, "https://www.tube.example/users/night%20owl/videos/favorites?page=2")
        let page = #"""
        <a href="/model/harbor-films"><img src="x.jpg"> Harbor Films </a><a href="/model/harbor-films">again</a>
        <a class="c" href="https://www.tube.example/channels/sample-studio"></a>
        <a href="/pornstar/mira-sato">Mira Sato</a><a href="/users/night_owl">me</a><a href="/video/search?search=x">not a person</a>
        """#
        let people = TubeParser.subscriptions(page, account: "night_owl")
        XCTAssertEqual(people.map(\.id), ["model/harbor-films", "channel/sample-studio", "pornstar/mira-sato"])
        XCTAssertEqual(people.map(\.name), ["Harbor Films", "Sample Studio", "Mira Sato"], "A link with no words is named from its address")
    }

    func testAccountImportSavesFavoritesAndFollowsSubscriptionsOnce() async throws {
        let store = try store()
        let performer = VideoPerson(kind: .pornstar, slug: "mira", name: "Mira")
        store.save(item("a"))
        var asked: [Int] = []
        let result = try await VideoAccountImport.run(store: store, folderName: "From the Website", pause: .zero, favorites: { page in
            asked.append(page)
            return page == 1 ? VideoPage(items: [self.item("a"), self.item("b")], hasMore: true, total: nil) : VideoPage(items: [self.item("c")], hasMore: false, total: nil)
        }, subscriptions: { [performer] })
        XCTAssertEqual(asked, [1, 2], "Pages are read in order, and reading stops at the last")
        XCTAssertEqual(result, .init(videos: 2, people: 1), "A video already saved is not saved again")
        let folder = try XCTUnwrap(store.folders.first { $0.name == "From the Website" })
        XCTAssertEqual(Set(store.saved(in: folder.id).map(\.item.key)), ["b", "c"])
        XCTAssertEqual(store.folderID(of: item("a")), "", "What was saved before stays where it was")
        XCTAssertTrue(store.isFollowing(performer))
        let again = try await VideoAccountImport.run(store: store, folderName: "From the Website", pause: .zero, favorites: { _ in
            VideoPage(items: [self.item("a"), self.item("b")], hasMore: false, total: nil)
        }, subscriptions: { [performer] })
        XCTAssertEqual(again, .init(), "A second import adds nothing")
    }

    func testConnectedSitesAreChosenByAddressAndOldVideosKeepTheirPlace() throws {
        let database = try DatabaseQueue()
        try database.write { db in
            try VideoStore.migrate(db); try VideoStore.migrateLibrary(db); try VideoDownloads.migrate(db)
            // A video kept before websites were connected by address: its id named its website.
            let payload = try JSONEncoder().encode(VideoItem(site: "oldname", key: "k1", title: "Old"))
            try db.execute(sql: "INSERT INTO video_saved VALUES ('oldname:k1', ?, 1, '')", arguments: [payload])
            try VideoStore.migrateSites(db); try VideoStore.migrateFolderSites(db)
        }
        let store = VideoStore(database: database)
        XCTAssertEqual(store.saved.map(\.id), ["tube:k1"], "It is filed under its kind of website")
        XCTAssertTrue(store.isSaved(VideoItem(key: "k1", title: "Old")))
        XCTAssertNil(store.selectedSite)
        XCTAssertNil(store.connect(URL(string: "http://plain.example")!, engine: .tube), "Only secure addresses connect")
        let first = try XCTUnwrap(store.connect(URL(string: "https://www.first.example/some/page?x=1")!, engine: .tube))
        XCTAssertEqual(first.baseURL.absoluteString, "https://www.first.example")
        XCTAssertEqual(first.domain, "first.example")
        XCTAssertEqual(TubeParser.base, first.baseURL)
        XCTAssertEqual(TubeParser.playbackHeaders["Origin"], "https://www.first.example")
        let second = try XCTUnwrap(store.connect(URL(string: "https://second.example")!, engine: .tube))
        XCTAssertEqual(store.selectedSite?.id, second.id)
        XCTAssertEqual(store.connect(URL(string: "https://www.first.example")!, engine: .tube)?.id, first.id, "The same address is not connected twice")
        XCTAssertEqual(VideoStore(database: database).sites.map(\.domain), ["first.example", "second.example"])
        store.disconnect(first)
        XCTAssertEqual(store.selectedSite?.id, second.id)
        XCTAssertTrue(TubeParser.isOwn(host: "www.second.example"))
        XCTAssertFalse(TubeParser.isOwn(host: "notsecond.example"))
        store.disconnect(second)
        TubeParser.base = URL(string: "https://www.tube.example")!
    }

    func testEachWebsiteKeepsItsOwnLibraryAndGlobalFoldersShowUnderAll() throws {
        let database = try DatabaseQueue()
        try database.write { try VideoStore.migrate($0); try VideoStore.migrateLibrary($0); try VideoStore.migrateSites($0); try VideoStore.migrateFolderSites($0) }
        let store = VideoStore(database: database)
        defer { TubeParser.base = URL(string: "https://www.tube.example")! }
        // Kept before any website was connected: the first one connected takes it.
        store.save(item("early"))
        let first = try XCTUnwrap(store.connect(URL(string: "https://first.example")!, engine: .tube))
        let trips = try XCTUnwrap(store.addFolder("Trips"))
        XCTAssertEqual(trips.site, first.id)
        store.save(item("a"), folderID: trips.id)
        store.record(item("a"), position: 100, duration: 600)
        store.enqueue(item("q"))
        XCTAssertEqual(Set(store.saved.map(\.item.key)), ["early", "a"])

        let second = try XCTUnwrap(store.connect(URL(string: "https://second.example")!, engine: .tube))
        XCTAssertEqual(store.selectedSite?.id, second.id)
        XCTAssertTrue(store.saved.isEmpty, "Another website, another library")
        XCTAssertTrue(store.folders.isEmpty)
        XCTAssertTrue(store.history.isEmpty)
        XCTAssertTrue(store.queue.isEmpty)
        XCTAssertNil(store.popQueue())
        let other = try XCTUnwrap(store.addFolder("Trips"))
        XCTAssertNotEqual(other.id, trips.id, "The same name may be used again under another website")
        store.save(item("b"), folderID: other.id)
        store.setGlobal(other, true)

        store.select(first)
        XCTAssertEqual(Set(store.saved.map(\.item.key)), ["early", "a"])
        XCTAssertEqual(Set(store.folders.map(\.id)), [trips.id, other.id], "A global folder shows under every website")
        XCTAssertEqual(store.saved(in: other.id).count, 0, "but holds only the chosen website's videos there")
        XCTAssertEqual(store.queue.map(\.key), ["q"])
        XCTAssertEqual(store.resumePosition(for: item("a")), 97)
        store.clearHistory()
        store.select(second)
        let reopened = VideoStore(database: database)
        reopened.select(second)
        XCTAssertEqual(reopened.saved.map(\.item.key), ["b"])
        XCTAssertEqual(reopened.folders.map(\.id), [other.id])
        store.disconnect(first); store.disconnect(second)
    }

    func testCardGesturesDefaultToComicsModes() {
        ContentPreferences.defaults.removeObject(forKey: VideoCardAction.doubleTapKey)
        ContentPreferences.defaults.removeObject(forKey: VideoCardAction.holdKey)
        XCTAssertEqual(VideoCardAction.doubleTap, .upNext)
        XCTAssertEqual(VideoCardAction.hold, .save)
        ContentPreferences.defaults.set(VideoCardAction.menu.rawValue, forKey: VideoCardAction.doubleTapKey)
        XCTAssertEqual(VideoCardAction.doubleTap, .upNext, "A choice a gesture does not offer falls back to its default")
        ContentPreferences.defaults.set(VideoCardAction.menu.rawValue, forKey: VideoCardAction.holdKey)
        XCTAssertEqual(VideoCardAction.hold, .menu)
        ContentPreferences.defaults.removeObject(forKey: VideoCardAction.doubleTapKey)
        ContentPreferences.defaults.removeObject(forKey: VideoCardAction.holdKey)
    }

    func testHistoryRemembersWhereAVideoWasLeft() throws {
        let store = try store()
        store.record(item("a"), position: 4, duration: 600)
        XCTAssertEqual(store.resumePosition(for: item("a")), 0, "The first seconds are not worth resuming")
        store.record(item("a"), position: 200, duration: 600)
        XCTAssertEqual(store.resumePosition(for: item("a")), 197, "Resumes a little before where it stopped")
        XCTAssertEqual(store.continuing.map(\.item.key), ["a"])
        store.record(item("a"), position: 592, duration: 600)
        XCTAssertEqual(store.resumePosition(for: item("a")), 0, "A finished video starts over")
        XCTAssertTrue(store.continuing.isEmpty)
        XCTAssertEqual(store.history.count, 1, "One entry for each video")
        store.record(item("b"), position: 50, duration: 100)
        XCTAssertEqual(store.history.map(\.item.key), ["b", "a"])
        store.forget(item("b"))
        XCTAssertNil(store.watch(for: item("b")))
        store.clearHistory()
        XCTAssertTrue(store.history.isEmpty)
    }

    func testIncognitoRecordsNothing() throws {
        let store = try store()
        ContentPreferences.defaults.set(true, forKey: PrivacySettings.incognitoKey)
        defer { ContentPreferences.defaults.removeObject(forKey: PrivacySettings.incognitoKey) }
        store.record(item("a"), position: 200, duration: 600)
        store.recordSearch("sample")
        XCTAssertTrue(store.history.isEmpty)
        XCTAssertTrue(store.searches.isEmpty)
        store.save(item("a"))
        XCTAssertTrue(store.isSaved(item("a")), "Saving is a deliberate choice and still works")
    }

    func testQueueOrderAndSearches() throws {
        let store = try store()
        store.enqueue(item("a")); store.enqueue(item("b")); store.enqueue(item("c"), next: true)
        XCTAssertEqual(store.queue.map(\.key), ["c", "a", "b"])
        store.enqueue(item("b"), next: true)
        XCTAssertEqual(store.queue.map(\.key), ["b", "c", "a"], "Queued again, a video moves rather than doubling")
        XCTAssertEqual(store.popQueue()?.key, "b")
        store.dequeue(item("a"))
        XCTAssertEqual(store.queue.map(\.key), ["c"])

        store.recordSearch("one"); store.recordSearch("two"); store.recordSearch("ONE")
        XCTAssertEqual(store.searches, ["ONE", "two"])
        store.removeSearch("two")
        XCTAssertEqual(store.searches, ["ONE"])

        let person = VideoPerson(kind: .channel, slug: "sample", name: "Sample")
        XCTAssertTrue(store.toggleFollow(person))
        XCTAssertTrue(store.isFollowing(person))
        var fresh = person; fresh.subscribers = "12K"
        store.refresh(fresh)
        XCTAssertEqual(store.follows.first?.subscribers, "12K")
        XCTAssertFalse(store.toggleFollow(person))
    }

    func testPicksAPictureSizeForTheConnection() {
        let streams = [240, 480, 720, 1080].map { VideoStream(kind: .hls, height: $0, width: $0 * 16 / 9, url: URL(string: "https://media.example/\($0).m3u8")!) }
        func pick(_ limit: Int, expensive: Bool = false, constrained: Bool = false, lowPower: Bool = false) -> Int? {
            VideoPlayback.pick(streams, limit: limit, expensive: expensive, constrained: constrained, lowPower: lowPower)?.height
        }
        XCTAssertEqual(pick(0), 1080)
        XCTAssertEqual(pick(0, expensive: true), 480)
        XCTAssertEqual(pick(0, constrained: true), 240)
        XCTAssertEqual(pick(0, lowPower: true), 720)
        XCTAssertEqual(pick(720, expensive: true), 720, "The person's own limit wins over the connection")
        XCTAssertEqual(pick(360), 240)
        XCTAssertEqual(pick(144), 240, "With nothing small enough, the smallest plays")
        XCTAssertNil(VideoPlayback.pick([], limit: 0, expensive: false, constrained: false, lowPower: false))
    }

    func testMostReplayedPeaks() {
        var heat = Array(repeating: 0.2, count: 60)
        for index in 20...22 { heat[index] = 0.9 }
        heat[21] = 1
        for index in 40...42 { heat[index] = 0.7 }
        heat[41] = 0.8
        heat[23] = 0.85 // Part of the first rise, not a second peak.
        let peaks = VideoHeat.peaks(heat, interval: 5)
        XCTAssertEqual(peaks.count, 2)
        XCTAssertEqual(peaks[0], 105, accuracy: 10)
        XCTAssertEqual(peaks[1], 205, accuracy: 10)
        XCTAssertTrue(VideoHeat.peaks(Array(repeating: 0.5, count: 60), interval: 5).isEmpty, "A flat video has no peaks")
        XCTAssertTrue(VideoHeat.peaks([0.1, 0.9], interval: 5).isEmpty)
    }

    func testStoryboardTilePlacement() throws {
        let sheets = (0..<3).map { URL(string: "https://pictures.example/S\($0).jpg")! }
        let board = VideoStoryboard(sheets: sheets, interval: 4, tileWidth: 160, tileHeight: 90)
        let first = try XCTUnwrap(board.tile(at: 0))
        XCTAssertEqual(first.sheet, sheets[0]); XCTAssertEqual(first.rect, CGRect(x: 0, y: 0, width: 160, height: 90))
        let seventh = try XCTUnwrap(board.tile(at: 27)) // index 6: second row, second column
        XCTAssertEqual(seventh.rect, CGRect(x: 160, y: 90, width: 160, height: 90))
        let nextSheet = try XCTUnwrap(board.tile(at: 100)) // index 25
        XCTAssertEqual(nextSheet.sheet, sheets[1]); XCTAssertEqual(nextSheet.rect.origin, .zero)
        XCTAssertEqual(board.tile(at: 99_999)?.sheet, sheets[2], "Past the end, the last picture")
        XCTAssertNil(VideoStoryboard(sheets: [], interval: 4, tileWidth: 160, tileHeight: 90).tile(at: 3))
    }

    func testFormatsAndPictureAddresses() {
        XCTAssertEqual(VideoFormat.duration(754), "12:34")
        XCTAssertEqual(VideoFormat.duration(3723), "1:02:03")
        XCTAssertEqual(VideoFormat.seconds("1:02:03"), 3723)
        XCTAssertEqual(VideoFormat.count("2.8M"), 2_800_000)
        XCTAssertEqual(VideoFormat.count("305,699"), 305_699)
        let signed = URL(string: "https://pictures.example/v/1/original.jpg/plain/rs:fit:320:180?hdnea=st=1~exp=2~hmac=abc")!
        XCTAssertEqual(VideoThumbnailCache.sharp(signed).absoluteString, "https://pictures.example/v/1/original.jpg/plain/rs:fit:640:360?hdnea=st=1~exp=2~hmac=abc")
        let again = URL(string: "https://pictures.example/v/1/original.jpg/plain/rs:fit:320:180?hdnea=st=9~exp=10~hmac=xyz")!
        XCTAssertEqual(VideoThumbnailCache.key(for: signed), VideoThumbnailCache.key(for: again), "The same picture under a new signature")
    }

    func testClientSendsBrowserHeadersKeepsCookiesAndMapsFailures() async throws {
        let requests = Requests()
        let client = TubeClient(transport: { request in
            await requests.add(request)
            let path = request.url?.path ?? ""
            let status = path.contains("categories") ? 429 : 200
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Set-Cookie": "ss=visit1; Path=/"])!
            return (Data("<html><body><ul id=\"videoCategory\"></ul></body></html>".utf8), response)
        }, challengeDelay: .zero)
        _ = try await client.feed(VideoFeedRequest(sort: .hot), page: 1)
        _ = try await client.feed(VideoFeedRequest(sort: .hot), page: 2)
        let sent = await requests.all
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(sent[0].value(forHTTPHeaderField: "Referer"), "https://www.tube.example/")
        XCTAssertTrue(sent[0].value(forHTTPHeaderField: "Cookie")?.contains("age_verified=1") == true)
        XCTAssertFalse(sent[0].value(forHTTPHeaderField: "Cookie")?.contains("ss=") == true)
        XCTAssertTrue(sent[1].value(forHTTPHeaderField: "Cookie")?.contains("ss=visit1") == true, "The visit's cookie goes back with the next request")
        do { _ = try await client.categories(); XCTFail("A refusal is an error") }
        catch { XCTAssertEqual(error as? VideoError, .blocked) }
        XCTAssertEqual(client.playbackHeaders["Origin"], "https://www.tube.example")
    }
}

private actor Requests {
    private(set) var all: [URLRequest] = []
    func add(_ request: URLRequest) { all.append(request) }
}

/// Explore's page jump in video mode.
extension VideoTests {
    func testPageJumpReadsThatPageAloneWithTheWebsitesOwnPageNumber() async {
        XCTAssertTrue(TubeParser.feedURL(VideoFeedRequest(scope: .search("sample")), page: 6).absoluteString.contains("page=6"))
        XCTAssertFalse(TubeParser.feedURL(VideoFeedRequest(scope: .browse), page: 1).absoluteString.contains("page="))
        XCTAssertEqual(PageJump.video(.home), .unavailable, "The front page is one page only")
        XCTAssertEqual(PageJump.video(.browse), .numbered(lastPage: nil))
        let source = PageRecordingVideoSource(), loader = VideoFeedLoader()
        let request = VideoFeedRequest(scope: .browse)
        await loader.load(request, source: source, startPage: 6)
        var pages = await source.pages
        XCTAssertEqual(pages, [6], "One request, never the pages before it")
        XCTAssertEqual(loader.firstPage, 6)
        XCTAssertEqual(loader.page, 6)
        await loader.load(request, source: source)
        pages = await source.pages
        XCTAssertEqual(pages.last, 1)
        XCTAssertEqual(loader.firstPage, 1)
        await loader.load(VideoFeedRequest(scope: .home), source: source, startPage: 4)
        pages = await source.pages
        XCTAssertEqual(pages.last, 1, "A list with no pages opens on its one page")
    }
}

private actor PageRecordingVideoSource: VideoProviding {
    private(set) var pages: [Int] = []
    nonisolated var playbackHeaders: [String: String] { [:] }
    func feed(_ request: VideoFeedRequest, page: Int) async throws -> VideoPage {
        pages.append(page)
        return VideoPage(items: (0..<4).map { VideoItem(key: "p\(page)v\($0)", title: "Video \($0)", duration: 60) }, hasMore: true, total: 400)
    }
    func detail(key: String) async throws -> VideoDetail { throw VideoError.unreadable }
    func related(_ detail: VideoDetail) async throws -> [VideoItem] { [] }
    func files(_ detail: VideoDetail) async throws -> [VideoStream] { [] }
    func categories() async throws -> [VideoCategory] { [] }
    func suggestions(_ text: String) async throws -> VideoSuggestions { VideoSuggestions() }
    func trending() async throws -> [String] { [] }
    func profile(_ person: VideoPerson) async throws -> VideoPerson { person }
}

@MainActor private final class ImportLog {
    var events: [String] = []
}

private actor Counter {
    private var count = 0
    func enter() -> Int { count += 1; return count }
    func leave() { count -= 1 }
}
