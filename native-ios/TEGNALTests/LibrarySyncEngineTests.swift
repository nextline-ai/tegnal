import XCTest
@testable import TEGNAL

/// One sync record per device, carried by iCloud and Google Drive alike
/// (docs/features/library-data-safety.md). The two scenarios the library must handle:
/// an iPhone on iCloud + Drive between an iPad on iCloud and a Windows PC on Drive, and an
/// iPhone and an iPad both on iCloud + Drive. Each device has its own databases; the carriers
/// are folders in memory that hold every device's document, as iCloud and Drive do.
@MainActor
final class LibrarySyncEngineTests: XCTestCase {
    private var suites: [String] = []
    private var folders: [URL] = []

    override func tearDown() {
        for suite in suites { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        for folder in folders { try? FileManager.default.removeItem(at: folder) }
        suites = []; folders = []
        super.tearDown()
    }

    // MARK: Scenario 1: iPhone (iCloud + Drive), iPad (iCloud), Windows (Drive)

    func testIPhoneRelaysBetweenAnICloudIPadAndADriveWindowsPC() async throws {
        let icloud = Cloud(), drive = Cloud()
        let phone = try device("phone", [.init("icloud", icloud), .init("drive", drive)])
        let pad = try device("pad", [.init("icloud", icloud)])
        let windows = try device("windows", [.init("drive", drive)])

        _ = try phone.library.upsertWork(galleryId: 1, title: "From the phone")
        _ = try pad.library.upsertWork(galleryId: 2, title: "From the pad")
        _ = try windows.library.upsertWork(galleryId: 3, title: "From Windows")
        for device in [pad, windows, phone, pad, windows] { await device.sync() }
        for device in [phone, pad, windows] {
            XCTAssertEqual(try device.works(), [1, 2, 3], "\(device.name) has every device's work")
        }

        // Windows edits work 1, then the iPad, not having seen that edit, deletes it. The iPhone
        // passes the edit on before the deletion reaches it; the later deletion still wins everywhere.
        try windows.retitle(1, "Edited on Windows")
        await windows.sync()
        await phone.sync()
        XCTAssertEqual(try pad.library.getWork(galleryId: 1)?.title, "From the phone", "The iPad has not synced yet")
        try pad.library.deleteWork(galleryId: 1)
        for device in [pad, phone, windows, pad] { await device.sync() }
        for device in [phone, pad, windows] {
            XCTAssertNil(try device.library.getWork(galleryId: 1), "\(device.name): the later deletion wins")
        }
        // Relayed as it was made: the iPad's deletion reaches Drive with the iPad's own clock.
        let relayed = try XCTUnwrap(drive.document("phone").changes.values.first { $0.row.table == "manga.works" && $0.row.values["gallery_id"] == .integer(1) })
        XCTAssertTrue(relayed.deleted)
        XCTAssertEqual(relayed.device, "pad", "The iPhone never re-stamps what it passes on")

        // And the other way: the iPad edits, Windows deletes later; the deletion wins on the iPad.
        try pad.retitle(2, "Edited on the pad")
        await pad.sync()
        try windows.library.deleteWork(galleryId: 2)
        for device in [windows, phone, pad, windows] { await device.sync() }
        for device in [phone, pad, windows] { XCTAssertEqual(try device.works(), [3], device.name) }

        // Two conflicting edits: the later one wins wherever it was made.
        try pad.retitle(3, "Earlier, on the pad")
        await pad.sync()
        try windows.retitle(3, "Later, on Windows")
        for device in [windows, phone, pad, windows] { await device.sync() }
        for device in [phone, pad, windows] { XCTAssertEqual(try device.library.getWork(galleryId: 3)?.title, "Later, on Windows", device.name) }
    }

    // MARK: Scenario 2: iPhone and iPad, both on iCloud + Drive

    func testTwoDevicesOnBothCarriersAgreeWhicheverCarrierArrivesFirst() async throws {
        let icloud = Cloud(), drive = Cloud()
        let phoneCloud = Carrier("icloud", icloud), phoneDrive = Carrier("drive", drive)
        let padCloud = Carrier("icloud", icloud), padDrive = Carrier("drive", drive)
        let phone = try device("phone", [phoneCloud, phoneDrive])
        let pad = try device("pad", [padCloud, padDrive])

        _ = try phone.library.upsertWork(galleryId: 10, title: "Phone")
        _ = try pad.library.upsertWork(galleryId: 20, title: "Pad")
        await phone.sync(); await pad.sync(); await phone.sync()
        XCTAssertEqual(try phone.works(), [10, 20]); XCTAssertEqual(try pad.works(), [10, 20])
        // Each carrier holds the same document for a device.
        XCTAssertEqual(icloud.files["library-phone.json"], drive.files["library-phone.json"])

        // Only one carrier reaches the iPad this time (Drive is off for a while); then both again.
        try phone.retitle(10, "Phone, edited")
        try phone.library.deleteWork(galleryId: 20)
        await phone.sync()
        padDrive.on = false
        await pad.sync()
        padDrive.on = true
        XCTAssertNil(try pad.library.getWork(galleryId: 20))
        XCTAssertEqual(try pad.library.getWork(galleryId: 10)?.title, "Phone, edited")
        let drivePosts = padDrive.posts
        await pad.sync()
        XCTAssertEqual(padDrive.posts, drivePosts + 1, "Drive, back, gets what it missed")
        XCTAssertEqual(drive.files["library-pad.json"], icloud.files["library-pad.json"], "Drive catches up with the same record")

        // The same changes arriving by both carriers are one change: nothing applies or posts again.
        let before = (padCloud.posts, padDrive.posts, phoneCloud.posts, phoneDrive.posts)
        await pad.sync(); await phone.sync()
        XCTAssertEqual(before.0, padCloud.posts); XCTAssertEqual(before.1, padDrive.posts)
        XCTAssertEqual(before.2, phoneCloud.posts); XCTAssertEqual(before.3, phoneDrive.posts)

        // Conflicting edits: the later one wins on both. A clock is when a pass notices the edit (within a
        // minute while the app is open), so each device syncs after its edit here.
        try phone.retitle(10, "Earlier")
        await phone.sync()
        try pad.retitle(10, "Later")
        await pad.sync(); await phone.sync(); await pad.sync()
        XCTAssertEqual(try phone.library.getWork(galleryId: 10)?.title, "Later")
        XCTAssertEqual(try pad.library.getWork(galleryId: 10)?.title, "Later")
    }

    // MARK: Rule 2: joining never overrides

    func testADeviceWithALibraryButNoRecordJoinsWithoutUndoingOthers() async throws {
        let drive = Cloud()
        let phone = try device("phone", [.init("drive", drive)])
        let windows = try device("windows", [.init("drive", drive)])
        for id: Int64 in [1, 2, 3] { _ = try phone.library.upsertWork(galleryId: id, title: "Original \(id)") }
        await phone.sync(); await windows.sync()
        try windows.library.deleteWork(galleryId: 2)
        try windows.retitle(3, "Renamed on Windows")
        await windows.sync()

        // A new iPad restored from an old device backup: the old library, no sync record.
        let pad = try device("pad", [.init("drive", drive)])
        for id: Int64 in [1, 2, 3] { _ = try pad.library.upsertWork(galleryId: id, title: "Original \(id)") }
        _ = try pad.library.upsertWork(galleryId: 4, title: "Only on the pad")
        await pad.sync(); await windows.sync(); await phone.sync()
        for device in [phone, pad, windows] {
            XCTAssertEqual(try device.works(), [1, 3, 4], "\(device.name): the deletion stays, the new work spreads")
            XCTAssertEqual(try device.library.getWork(galleryId: 3)?.title, "Renamed on Windows", device.name)
        }
    }

    // MARK: Rule 4: large removals wait

    func testALargeRemovalFromAnotherDeviceWaitsAndKeepMineBringsThemBack() async throws {
        let icloud = Cloud()
        let phone = try device("phone", [.init("icloud", icloud)])
        let pad = try device("pad", [.init("icloud", icloud)])
        for id: Int64 in 1...20 { _ = try phone.library.upsertWork(galleryId: id, title: "\(id)") }
        await phone.sync(); await pad.sync(); await phone.sync()

        for id: Int64 in 1...12 { try pad.library.deleteWork(galleryId: id) }
        await pad.sync()
        XCTAssertEqual(pad.engine.hold, .outgoing(12), "Twelve of twenty gone here waits before going out")
        XCTAssertNil(try icloud.document("pad").changes.values.first(where: \.deleted), "Nothing was sent")
        pad.engine.accept(.removeOnOtherDevices)
        await pad.sync()
        XCTAssertNil(pad.engine.hold)

        await phone.sync()
        XCTAssertEqual(phone.engine.hold, .incoming(12))
        XCTAssertEqual(try phone.works().count, 20, "Nothing is removed while it waits")
        phone.engine.accept(.keepMine)
        await phone.sync(); await pad.sync()
        XCTAssertEqual(try phone.works().count, 20)
        XCTAssertEqual(try pad.works().count, 20, "Keep Mine brings them back on the other device too")
        XCTAssertNil(phone.engine.hold); XCTAssertNil(pad.engine.hold)
    }

    func testRemoveThemAppliesAndSmallRemovalsNeverAsk() async throws {
        let icloud = Cloud()
        let phone = try device("phone", [.init("icloud", icloud)])
        let pad = try device("pad", [.init("icloud", icloud)])
        for id: Int64 in 1...20 { _ = try phone.library.upsertWork(galleryId: id, title: "\(id)") }
        await phone.sync(); await pad.sync()

        for id: Int64 in 1...3 { try pad.library.deleteWork(galleryId: id) }
        await pad.sync(); await phone.sync()
        XCTAssertNil(pad.engine.hold); XCTAssertNil(phone.engine.hold)
        XCTAssertEqual(try phone.works().count, 17, "A few removals go through without asking")

        for id: Int64 in 4...15 { try pad.library.deleteWork(galleryId: id) }
        await pad.sync()
        pad.engine.accept(.removeOnOtherDevices)
        await pad.sync(); await phone.sync()
        XCTAssertEqual(phone.engine.hold, .incoming(12))
        phone.engine.accept(.removeThem)
        await phone.sync()
        XCTAssertEqual(try phone.works(), Array(16...20))
    }

    func testAnEmptiedLibraryWaitsAndBringThemBackRestoresIt() async throws {
        let icloud = Cloud()
        let phone = try device("phone", [.init("icloud", icloud)])
        let pad = try device("pad", [.init("icloud", icloud)])
        for id: Int64 in 1...15 { _ = try phone.library.upsertWork(galleryId: id, title: "\(id)") }
        await phone.sync(); await pad.sync()

        for id: Int64 in 1...15 { try phone.library.deleteWork(galleryId: id) }
        await phone.sync()
        XCTAssertEqual(phone.engine.hold, .outgoing(15))
        await pad.sync()
        XCTAssertEqual(try pad.works().count, 15, "The other device never heard of it")
        phone.engine.accept(.bringThemBack)
        await phone.sync()
        XCTAssertNil(phone.engine.hold)
        XCTAssertEqual(try phone.works().count, 15, "Put back from the record")
        await pad.sync()
        XCTAssertEqual(try pad.works().count, 15)
    }

    func testARestoreOnThisDeviceIsItsOwnAnswer() async throws {
        let icloud = Cloud()
        let phone = try device("phone", [.init("icloud", icloud)])
        let pad = try device("pad", [.init("icloud", icloud)])
        for id: Int64 in 1...15 { _ = try phone.library.upsertWork(galleryId: id, title: "\(id)") }
        await phone.sync(); await pad.sync()

        // What a restore of an older backup leaves: fewer works, and the marker.
        for id: Int64 in 1...14 { try phone.library.deleteWork(galleryId: id) }
        phone.defaults.set(Date().timeIntervalSince1970, forKey: UpdateBackup.libraryReplacedKey)
        await phone.sync()
        XCTAssertNil(phone.engine.hold, "The person chose the restore")
        XCTAssertNil(phone.defaults.object(forKey: UpdateBackup.libraryReplacedKey), "Recorded once")
        await pad.sync()
        XCTAssertEqual(pad.engine.hold, .incoming(14), "The other device still asks")
    }

    // MARK: Rule 5: a pass never half-applies

    func testAnInterruptedApplyIsFinishedNotTakenForThisDevicesEdits() async throws {
        let icloud = Cloud()
        let phone = try device("phone", [.init("icloud", icloud)])
        let pad = try device("pad", [.init("icloud", icloud)])
        await phone.sync()
        for id: Int64 in 1...5 { _ = try pad.library.upsertWork(galleryId: id, title: "\(id)") }
        await pad.sync()

        struct Crash: Error {}
        phone.engine.beforeApply = { throw Crash() }
        await phone.sync()
        XCTAssertEqual(try phone.works(), [], "Stopped before the apply")
        // The app starts again: a new engine reads the saved record.
        let again = LibrarySyncEngine(defaults: phone.defaults, directory: phone.directory, device: "phone", carriers: [Carrier("icloud", icloud)])
        await again.synchronize(adapter: phone.adapter)
        XCTAssertEqual(try phone.works(), [1, 2, 3, 4, 5])
        let ledger = try JSONDecoder().decode(LibrarySyncLedger.self, from: Data(contentsOf: again.ledgerURL))
        XCTAssertNil(ledger.applying)
        for change in ledger.changes.values where change.row.table == "manga.works" {
            XCTAssertEqual(change.device, "pad", "Still the pad's edits, with the pad's clocks")
        }
    }

    func testARowThisVersionCannotReadIsSkippedAndTheRestApplies() async throws {
        let icloud = Cloud()
        let phone = try device("phone", [.init("icloud", icloud)])
        let source = try device("source", [])
        _ = try source.library.upsertWork(galleryId: 77, title: "Fine")
        let work = try XCTUnwrap(source.adapter.snapshot().values.first { $0.table == "manga.works" })
        let server = LibrarySyncRow(table: "booru.servers", values: ["id": .text("https://images.invalid"), "payload": .blob(Data("not a server".utf8)), "position": .integer(0)])
        let document = LibrarySyncDocument(changes: [
            work.key: .init(row: work, timestamp: 100, device: "newer", deleted: false),
            server.key: .init(row: server, timestamp: 100, device: "newer", deleted: false),
        ])
        icloud.files["library-newer.json"] = try JSONEncoder().encode(document)
        let carrier = phone.carriers[0]
        await phone.sync()
        XCTAssertNotNil(try phone.library.getWork(galleryId: 77))
        guard case .synced = carrier.last else { return XCTFail("The pass finished: \(String(describing: carrier.last))") }
        // The unreadable row is passed on unchanged.
        XCTAssertNotNil(try icloud.document("phone").changes[server.key])
    }

    // MARK: Migration

    func testTheRecordICloudKeptIsAdoptedOnce() async throws {
        let icloud = Cloud()
        let phone = try device("phone", [.init("icloud", icloud)])
        _ = try phone.library.upsertWork(galleryId: 5, title: "Five")
        await phone.sync()
        let earlier = try JSONDecoder().decode(LibrarySyncLedger.self, from: Data(contentsOf: phone.engine.ledgerURL))
        // As an earlier version left it: iCloud's own record for its account, no shared one.
        let legacy = phone.directory.appendingPathComponent("sync-account.json")
        try FileManager.default.moveItem(at: phone.engine.ledgerURL, to: legacy)
        let carrier = Carrier("icloud", icloud); carrier.legacyLedgerURL = legacy
        let upgraded = LibrarySyncEngine(defaults: phone.defaults, directory: phone.directory, device: "phone", carriers: [carrier])
        await upgraded.synchronize(adapter: phone.adapter)
        let adopted = try JSONDecoder().decode(LibrarySyncLedger.self, from: Data(contentsOf: upgraded.ledgerURL))
        XCTAssertEqual(adopted.changes, earlier.changes, "Nothing is re-stamped")
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
    }

    // MARK: Fixtures

    /// iCloud's or Drive's folder of documents, one per device.
    final class Cloud {
        var files: [String: Data] = [:]
        func document(_ device: String) throws -> LibrarySyncDocument {
            try JSONDecoder().decode(LibrarySyncDocument.self, from: XCTUnwrap(files["library-\(device).json"]))
        }
    }

    final class Carrier: LibrarySyncCarrier {
        let carrierID: String
        let cloud: Cloud
        var on = true
        var syncing = false
        var posts = 0
        var last: LibrarySyncOutcome?
        var legacyLedgerURL: URL?
        init(_ id: String, _ cloud: Cloud) { carrierID = id; self.cloud = cloud }
        var takesPart: Bool { on }
        var accountKey: String? { "account" }
        func open() async -> Bool { on }
        func collect() async throws -> LibrarySyncInbox {
            .init(documents: try cloud.files.values.map { try JSONDecoder().decode(LibrarySyncDocument.self, from: $0) })
        }
        func post(_ data: Data, name: String) async throws { cloud.files[name] = data; posts += 1 }
        func finish(_ outcome: LibrarySyncOutcome) async { last = outcome }
    }

    final class Device {
        let name: String
        let engine: LibrarySyncEngine
        let adapter: LibrarySyncAdapter
        let defaults: UserDefaults
        let directory: URL
        let carriers: [Carrier]
        var library: AppDatabase { adapter.manga }
        init(name: String, engine: LibrarySyncEngine, adapter: LibrarySyncAdapter, defaults: UserDefaults, directory: URL, carriers: [Carrier]) {
            self.name = name; self.engine = engine; self.adapter = adapter; self.defaults = defaults; self.directory = directory; self.carriers = carriers
        }
        func sync() async { await engine.synchronize(adapter: adapter) }
        func works() throws -> [Int64] { try library.listWorks().map(\.galleryId).sorted() }
        func retitle(_ id: Int64, _ title: String) throws { _ = try library.upsertWork(galleryId: id, title: title) }
    }

    private func device(_ name: String, _ carriers: [Carrier]) throws -> Device {
        let suite = "library-sync-engine-\(name)-" + UUID().uuidString; suites.append(suite)
        let defaults = UserDefaults(suiteName: suite)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true); folders.append(directory)
        let adapter = LibrarySyncAdapter(manga: try .inMemory(), booru: try BooruStore(), mangaDefaults: defaults, booruDefaults: defaults)
        let engine = LibrarySyncEngine(defaults: defaults, directory: directory, device: name, carriers: carriers)
        return Device(name: name, engine: engine, adapter: adapter, defaults: defaults, directory: directory, carriers: carriers)
    }
}
