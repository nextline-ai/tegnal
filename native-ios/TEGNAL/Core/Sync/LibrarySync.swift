import CryptoKit
import Foundation
import SwiftUI

/// What one carrier holds for a pass: every device's document it could read.
struct LibrarySyncInbox: Sendable {
    var documents: [LibrarySyncDocument] = []
    /// Documents it could not read; the others still merge.
    var unreadable = 0
    /// The carrier is still moving files (iCloud downloads).
    var pending = false
}

/// How a pass ended, for each carrier's status.
enum LibrarySyncOutcome {
    case synced(LibrarySyncInbox)
    /// Stopped before applying or sending anything, until the person answers (`LibrarySyncEngine.hold`).
    case waiting
    case failed(Error)
}

/// iCloud or Google Drive: a place this device's sync record is posted to and collected from. A carrier
/// never merges or captures on its own; `LibrarySyncEngine` does that once for all of them.
@MainActor protocol LibrarySyncCarrier: AnyObject {
    var carrierID: String { get }
    /// Switched on and set up: a pass includes it.
    var takesPart: Bool { get }
    /// The account the carrier reaches, so a new account receives this device's document.
    var accountKey: String? { get }
    /// Shown while a pass runs.
    var syncing: Bool { get set }
    /// Reaches the account, setting the carrier's own status when it cannot. False leaves it out of this pass.
    func open() async -> Bool
    func collect() async throws -> LibrarySyncInbox
    func post(_ data: Data, name: String) async throws
    func finish(_ outcome: LibrarySyncOutcome) async
    /// The record this carrier kept for its account before the carriers shared one; adopted once.
    var legacyLedgerURL: URL? { get }
}

/// A large removal waiting for the person (docs/features/library-data-safety.md, rule 4).
enum LibrarySyncHold: Equatable {
    /// Another device removed this many saved items that this device still has.
    case incoming(Int)
    /// This device's own library lost this many saved items since the last pass.
    case outgoing(Int)
}

/// The person's answer to a hold.
enum LibrarySyncAnswer: Equatable {
    /// Incoming: remove them here too (a backup is made first).
    case removeThem
    /// Incoming: this device's copies are recorded as new, so they come back everywhere.
    case keepMine
    /// Outgoing: send the removals to the other devices.
    case removeOnOtherDevices
    /// Outgoing: put the removed rows back from the record.
    case bringThemBack
}

/// One sync record for this device, whatever carries it. Every pass reads every connected carrier,
/// captures this device's edits once, merges by row clocks, applies what changed and posts the same
/// document to every carrier. A change that came by iCloud leaves by Google Drive with its own time and
/// device, so relaying never makes an older edit win (rule 1). See docs/features/library-data-safety.md.
@MainActor @Observable
final class LibrarySyncEngine {
    static let ledgerName = "library-ledger.json"
    /// Fewer removals than this never wait for the person.
    static let largeRemoval = 10

    private(set) var syncing = false
    /// Set while a large removal waits for the person; nothing is applied or sent until it is answered.
    private(set) var hold: LibrarySyncHold?

    @ObservationIgnored let carriers: [LibrarySyncCarrier]
    @ObservationIgnored let device: String
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private var ledger: LibrarySyncLedger?
    @ObservationIgnored private let snapshotCache = LibrarySyncSnapshotCache()
    /// Bumped whenever the record's changes change; each carrier account is posted every revision once.
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var posted: [String: Int] = [:]
    @ObservationIgnored private var answer: LibrarySyncAnswer?
    #if DEBUG
    /// Tests: runs after the record was saved ahead of an apply, before the apply.
    @ObservationIgnored var beforeApply: (() throws -> Void)?
    #endif

    init(defaults: UserDefaults, directory: URL = AppStorage.sharedContainerURL, device: String? = nil, carriers: [LibrarySyncCarrier]) {
        self.defaults = defaults
        self.directory = directory
        self.carriers = carriers
        if let device { self.device = device } else {
            // The same name iCloud sync has always used for this device, so its earlier records stay its own.
            let installation = defaults.string(forKey: "icloud.installation") ?? UUID().uuidString
            defaults.set(installation, forKey: "icloud.installation")
            self.device = Self.digest(Data((installation + (UIDevice.current.identifierForVendor?.uuidString ?? "")).utf8))
        }
    }

    var ledgerURL: URL { directory.appendingPathComponent(Self.ledgerName) }

    /// A restore or import changed both databases: read them afresh and post again.
    func libraryRestored() {
        snapshotCache.invalidate()
        posted.removeAll()
    }

    /// A carrier was switched off or signed out: its next account gets the document again.
    func carrierChanged() { posted.removeAll() }

    func synchronize(env: AppEnvironment) async {
        #if DEBUG
        guard !ContentUITestSupport.enabled && !ContentUITestSupport.unitTestsEnabled else { return }
        #endif
        await synchronize(adapter: LibrarySyncAdapter(manga: env.database, booru: env.booru, mangaDefaults: defaults,
                                                      booruDefaults: ReaderPreferences.booruDefaults)) {
            try env.booru.organizeLegacyImports()
            try env.database.adoptLegacyFolderRules()
        } applied: {
            try env.booru.refresh()
            env.reloadSyncedPreferences()
            env.database.syncFoldersToAppGroup()
            env.startCoverQueue()
        }
    }

    /// The person's answer to `hold`; a pass runs at once with it.
    func answer(_ answer: LibrarySyncAnswer, env: AppEnvironment) async {
        guard hold != nil else { return }
        if answer == .removeThem {
            // What is about to go is kept in a backup first.
            try? await env.backups.backUpNow()
        }
        accept(answer)
        await synchronize(env: env)
    }

    /// Records the answer for the next pass.
    func accept(_ answer: LibrarySyncAnswer) {
        self.answer = answer
        hold = nil
    }

    /// The whole pass over the carriers, separate from `synchronize(env:)` so tests run it on their own databases.
    func synchronize(adapter: LibrarySyncAdapter, repair: () throws -> Void = {}, applied: () throws -> Void = {}) async {
        guard !syncing, !Task.isCancelled else { return }
        let taking = carriers.filter(\.takesPart)
        guard !taking.isEmpty else { return }
        syncing = true
        for carrier in taking { carrier.syncing = true }
        defer {
            syncing = false
            for carrier in carriers { carrier.syncing = false }
        }
        var open: [LibrarySyncCarrier] = []
        for carrier in taking where await carrier.open() { open.append(carrier) }
        var inboxes: [(carrier: LibrarySyncCarrier, inbox: LibrarySyncInbox)] = []
        for carrier in open {
            do { inboxes.append((carrier, try await carrier.collect())) }
            catch is CancellationError { return }
            catch { await carrier.finish(.failed(error)) }
        }
        guard !inboxes.isEmpty, !Task.isCancelled else { return }
        let ready: Bool
        do {
            ready = try await pass(adapter: adapter, documents: inboxes.flatMap(\.inbox.documents), repair: repair, applied: applied)
        } catch is CancellationError {
            return
        } catch {
            for entry in inboxes { await entry.carrier.finish(.failed(error)) }
            return
        }
        guard ready else {
            for entry in inboxes { await entry.carrier.finish(.waiting) }
            return
        }
        var document: Data?
        for entry in inboxes where entry.carrier.takesPart {
            let target = entry.carrier.carrierID + ":" + (entry.carrier.accountKey ?? "")
            do {
                if posted[target] != revision {
                    let data = try await encodedDocument(document)
                    document = data
                    let sent = revision
                    try await entry.carrier.post(data, name: "library-" + device + ".json")
                    posted[target] = sent
                }
                await entry.carrier.finish(.synced(entry.inbox))
            } catch is CancellationError {
                return
            } catch {
                await entry.carrier.finish(.failed(error))
            }
        }
    }

    /// One merge of the documents the carriers hold. Returns false when it stopped for the person (`hold`);
    /// nothing was applied or recorded then.
    func pass(adapter: LibrarySyncAdapter, documents: [LibrarySyncDocument], repair: () throws -> Void = {},
              applied: () throws -> Void = {}) async throws -> Bool {
        var ledger = try loadLedger()
        // A pass that stopped while putting rows in place finishes that first, before anything is captured.
        if let keys = ledger.applying {
            let pending = Set(keys)
            try adapter.apply(ledger.changes.filter { pending.contains($0.key) })
            snapshotCache.invalidate()
            ledger.baseline = try snapshotCache.snapshot(adapter)
            ledger.applying = nil
            try await save(ledger)
            self.ledger = ledger
        }
        var snapshot = try snapshotCache.snapshot(adapter)
        if answer == .bringThemBack {
            let missing = ledger.baseline.filter { snapshot[$0.key] == nil }
            try adapter.apply(missing.mapValues { .init(row: $0, timestamp: 0, device: device, deleted: false) })
            snapshotCache.invalidate()
            snapshot = try snapshotCache.snapshot(adapter)
            answer = nil
        }

        let before = ledger.changes
        var next = ledger
        let replacedAt = defaults.object(forKey: UpdateBackup.libraryReplacedKey) as? Double
        if let replacedAt {
            // A restore or Start Fresh here: the restored library goes out as the newest state (rule 3).
            next.captureReplacement(snapshot, device: device, at: replacedAt)
        } else {
            // With nothing recorded yet, what this device holds is of unknown age: it fills in what the
            // others lack and loses to every edit and removal recorded elsewhere (rule 2).
            next.capture(snapshot, device: device, now: ledger.isEmpty ? 0 : Date().timeIntervalSince1970)
        }
        if replacedAt == nil, answer != .removeOnOtherDevices {
            let removed = Self.savedRemovals(in: next.changes, since: before).count
            if Self.isLarge(removed, of: Self.savedCount(ledger.baseline), share: 2) {
                hold = .outgoing(removed)
                return false
            }
        }

        let captured = next.changes
        for document in documents { next.merge(document.changes) }
        var winners = Set(next.changes.keys.filter { next.changes[$0] != captured[$0] })
        for key in winners { next.changes[key] = LibrarySyncAdapter.mediaFreeOrUnchanged(next.changes[key]!) }
        winners = winners.filter { next.changes[$0] != captured[$0] }

        let removals = winners.filter { key in
            next.changes[key]?.deleted == true && snapshot[key] != nil && Self.savedTables.contains(next.changes[key]!.row.table)
        }
        if answer == .keepMine {
            // Every removal from elsewhere that this device can answer with its own copy is recorded anew.
            let now = Date().timeIntervalSince1970
            for key in winners where next.changes[key]?.deleted == true {
                guard let row = snapshot[key], let removal = next.changes[key] else { continue }
                next.changes[key] = .init(row: row, timestamp: max(now, removal.timestamp + 0.000001), device: device, deleted: false)
                winners.remove(key)
            }
        } else if answer != .removeThem, Self.isLarge(removals.count, of: Self.savedCount(snapshot), share: 4) {
            hold = .incoming(removals.count)
            return false
        }

        if !winners.isEmpty {
            // Rows received before but never put in place (a server added since, say) are tried again too.
            var applying = winners
            for (key, change) in next.changes where !change.deleted && snapshot[key] == nil && ledger.baseline[key] == nil { applying.insert(key) }
            next.applying = applying.sorted()
            try await save(next)
            do {
                #if DEBUG
                try beforeApply?()
                #endif
                try adapter.apply(next.changes.filter { applying.contains($0.key) })
            } catch {
                // The saved record still marks these rows; the next pass reads it and finishes them.
                self.ledger = nil
                snapshotCache.invalidate()
                throw error
            }
            next.baseline = try snapshotCache.snapshot(adapter)
            try repair()
            // Repairs (older documents' shared folders, say) go out as new edits.
            next.capture(try snapshotCache.snapshot(adapter), device: device)
            next.applying = nil
            try applied()
        }
        if before != next.changes { revision += 1 }
        let changed = before != next.changes || ledger.baseline != next.baseline || ledger.applying != nil || !FileManager.default.fileExists(atPath: ledgerURL.path)
        self.ledger = next
        if changed { try await save(next) }
        if replacedAt != nil { defaults.removeObject(forKey: UpdateBackup.libraryReplacedKey) }
        if answer == .removeThem || answer == .removeOnOtherDevices || answer == .keepMine { answer = nil }
        hold = nil
        return true
    }

    // MARK: Record

    /// This device's record; the first time, the record iCloud or Drive kept for its account before the
    /// carriers shared one, else an empty record that joins (rule 2).
    private func loadLedger() throws -> LibrarySyncLedger {
        if let ledger { return ledger }
        let files = FileManager.default
        var loaded = LibrarySyncLedger()
        if files.fileExists(atPath: ledgerURL.path) {
            loaded = try JSONDecoder().decode(LibrarySyncLedger.self, from: Data(contentsOf: ledgerURL))
            guard loaded.version == 1 else { throw BooruError.invalidResponse }
        } else if let legacy = carriers.compactMap(\.legacyLedgerURL).first(where: { files.fileExists(atPath: $0.path) }) {
            loaded = try JSONDecoder().decode(LibrarySyncLedger.self, from: Data(contentsOf: legacy))
            guard loaded.version == 1 else { throw BooruError.invalidResponse }
            Self.removeLegacyLedgers(in: directory, except: [])
        }
        ledger = loaded
        return loaded
    }

    private func save(_ ledger: LibrarySyncLedger) async throws {
        let url = ledgerURL
        try await Task.detached(priority: .utility) {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(ledger).write(to: url, options: .atomic)
            AppStorage.excludeFromBackup(url)
        }.value
    }

    private func encodedDocument(_ cached: Data?) async throws -> Data {
        if let cached { return cached }
        let document = LibrarySyncDocument(changes: ledger?.changes ?? [:])
        return try await Task.detached(priority: .utility) {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return try encoder.encode(document)
        }.value
    }

    /// The records iCloud and Drive kept per account before they shared one.
    nonisolated static func removeLegacyLedgers(in directory: URL, except kept: Set<String>) {
        for file in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        where (file.hasPrefix("sync-") || file.hasPrefix("drive-sync-")) && file.hasSuffix(".json") && !kept.contains(file) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(file))
        }
    }

    /// Restore or Start Fresh with sync off: the next time sync is on, this device joins (rule 3).
    nonisolated static func resetRecord(in directory: URL) {
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(ledgerName))
        removeLegacyLedgers(in: directory, except: [])
    }

    // MARK: Large removals

    /// What a person counts as saved: comics works, saved images and saved videos.
    static let savedTables: Set<String> = ["manga.works", "booru.favorites", "booru.video_saved"]

    static func savedCount(_ rows: [String: LibrarySyncRow]) -> Int { rows.values.filter { savedTables.contains($0.table) }.count }

    /// Saved items this capture removed that the record held as present.
    static func savedRemovals(in changes: [String: LibrarySyncChange], since before: [String: LibrarySyncChange]) -> [String] {
        changes.compactMap { key, change in
            change.deleted && savedTables.contains(change.row.table) && before[key]?.deleted != true ? key : nil
        }
    }

    /// At least `largeRemoval` items and at least 1/`share` of `total`.
    static func isLarge(_ removed: Int, of total: Int, share: Int) -> Bool {
        removed >= largeRemoval && removed * share >= total
    }

    private static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}
