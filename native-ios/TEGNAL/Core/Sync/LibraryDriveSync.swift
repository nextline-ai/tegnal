import CryptoKit
import Foundation
import SwiftUI

/// Library sync through Google Drive, for people who also use TEGNAL on Android, Windows or Linux.
/// The same pass as `LibraryCloudSync`, on another transport: this device writes its own
/// `library-<device>.json` into the `TEGNAL` Drive folder, reads every other device's, and merges
/// them by row clocks, so it can run beside iCloud sync. Off until a person connects an account in
/// Settings; iOS never asks on its own, because iCloud already keeps an iPhone's library safe.
@MainActor @Observable
final class LibraryDriveSync {
    static let enabledKey = "drive.librarySyncEnabled"
    static let accountKey = "drive.account"

    private(set) var status: String
    private(set) var syncing = false
    private(set) var connecting = false
    private(set) var lastSynced: Date?
    private(set) var documentBytes: Int?
    private(set) var cloudBytes: Int?
    private(set) var cloudDocumentCount = 0
    /// The connected account, kept across launches so Settings shows it before the first pass.
    private(set) var account: GoogleDriveAccount?

    var enabled: Bool {
        didSet {
            defaults.set(enabled, forKey: Self.enabledKey)
            if !enabled { invalidateAccess(); status = L10n.text("Sync Off") }
        }
    }

    var isConfigured: Bool { auth.isConfigured }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored let auth: GoogleDriveAuth
    @ObservationIgnored private let files: GoogleDriveFiles
    @ObservationIgnored private let ledgerDirectory: URL
    @ObservationIgnored private let snapshotCache = LibrarySyncSnapshotCache()
    @ObservationIgnored private var ledger = LibrarySyncLedger()
    @ObservationIgnored private var ledgerAccount: String?
    @ObservationIgnored private var ownFileID: String?
    @ObservationIgnored private var downloads: [String: (modified: String, document: LibrarySyncDocument)] = [:]
    @ObservationIgnored private var needsUpload = false
    @ObservationIgnored private var accessGeneration = 0
    @ObservationIgnored private let device: String

    init(defaults: UserDefaults = .standard, auth: GoogleDriveAuth? = nil, files: GoogleDriveFiles? = nil,
         ledgerDirectory: URL = AppStorage.sharedContainerURL) {
        let auth = auth ?? GoogleDriveAuth()
        self.defaults = defaults
        self.auth = auth
        self.files = files ?? GoogleDriveClient(auth: auth)
        self.ledgerDirectory = ledgerDirectory
        // The same installation `LibraryCloudSync` names this device by, so both transports agree.
        let installation = defaults.string(forKey: "icloud.installation") ?? UUID().uuidString
        defaults.set(installation, forKey: "icloud.installation")
        device = Self.digest(Data((installation + (UIDevice.current.identifierForVendor?.uuidString ?? "")).utf8))
        enabled = defaults.bool(forKey: Self.enabledKey)
        if let data = defaults.data(forKey: Self.accountKey) { account = try? JSONDecoder().decode(GoogleDriveAccount.self, from: data) }
        status = !auth.isConfigured ? L10n.text("Google Drive is not available in this version of TEGNAL.")
            : defaults.bool(forKey: Self.enabledKey) ? L10n.text("Waiting for Google Drive") : L10n.text("Sync Off")
    }

    /// Restores update both databases; force a fresh combined snapshot on the next sync.
    func libraryRestored() {
        snapshotCache.invalidate()
        needsUpload = true
    }

    /// Shows Google's sign-in, then turns sync on and runs a first pass. Returns an error to show, or nil; a
    /// cancelled sign-in changes nothing.
    func connect(env: AppEnvironment) async -> String? {
        guard isConfigured else { return L10n.text("Google Drive is not available in this version of TEGNAL.") }
        connecting = true
        defer { connecting = false }
        do {
            let signedIn = try await auth.signIn()
            remember(signedIn)
        } catch GoogleDriveAuthError.cancelled {
            return nil
        } catch GoogleDriveAuthError.failed(let reason) {
            return L10n.text("Unable to connect Google Account: %@", reason)
        } catch {
            return L10n.text("Unable to connect Google Account: %@", L10n.text("Unable to sync now. Your data is saved on this device."))
        }
        invalidateAccess()
        enabled = true
        await synchronize(env: env)
        return nil
    }

    /// Stops syncing and signs out. Data here and in Drive stays.
    func disconnect() async {
        enabled = false
        remember(nil)
        await auth.signOut()
    }

    func synchronize(env: AppEnvironment) async {
        guard enabled, isConfigured, !syncing, !Task.isCancelled else { return }
        #if DEBUG
        guard !ContentUITestSupport.enabled && !ContentUITestSupport.unitTestsEnabled else { status = L10n.text("Sync Off"); return }
        #endif
        // iCloud sync applies to the same databases; one pass at a time.
        while env.sync.syncing { try? await Task.sleep(for: .milliseconds(100)) }
        guard enabled, !syncing, !Task.isCancelled else { return }
        syncing = true
        defer { syncing = false }
        do {
            try await pass(adapter: LibrarySyncAdapter(manga: env.database, booru: env.booru, mangaDefaults: defaults,
                                                       booruDefaults: ReaderPreferences.booruDefaults)) {
                try env.booru.organizeLegacyImports()
                try env.database.adoptLegacyFolderRules()
            } applied: {
                try env.booru.refresh()
                env.reloadSyncedPreferences()
                env.database.syncFoldersToAppGroup()
                env.startCoverQueue()
            }
        } catch is CancellationError {
            return
        } catch GoogleDriveError.unauthorized {
            guard enabled else { return }
            invalidateAccess()
            status = L10n.text("Sign in to Google to sync.")
        } catch GoogleDriveAuthError.signedOut {
            guard enabled else { return }
            invalidateAccess()
            status = L10n.text("Sign in to Google to sync.")
        } catch {
            guard enabled else { return }
            status = L10n.text("Unable to sync now. Your data is saved on this device.")
        }
    }

    /// One pass: read every device's document, merge, apply what changed, publish this device's.
    /// Separate from `synchronize` so tests run it on their own databases.
    func pass(adapter: LibrarySyncAdapter, repair: () throws -> Void = {}, applied: () throws -> Void = {}) async throws {
        if account == nil || auth.restore() == nil {
            invalidateAccess()
            status = L10n.text("Sign in to Google to sync.")
            return
        }
        guard let account else { return }
        let accountID = Self.digest(Data(account.id.utf8))
        let ledgerURL = ledgerDirectory.appendingPathComponent("drive-sync-" + accountID + ".json")
        if ledgerAccount != accountID {
            if FileManager.default.fileExists(atPath: ledgerURL.path) {
                ledger = try JSONDecoder().decode(LibrarySyncLedger.self, from: Data(contentsOf: ledgerURL))
                guard ledger.version == 1 else { throw BooruError.invalidResponse }
            } else { ledger = .init() }
            ledgerAccount = accountID; ownFileID = nil; downloads = [:]; needsUpload = true
            (files as? GoogleDriveClient)?.reset()
        }
        let generation = accessGeneration
        func current() -> Bool { generation == accessGeneration && enabled && ledgerAccount == accountID }

        let folder = try await files.folder()
        var incoming: [LibrarySyncDocument] = []
        var unreadable = 0, storedBytes = 0, count = 0
        for file in try await files.documents(in: folder) {
            storedBytes += file.size; count += 1
            if file.name == "library-\(device).json" { ownFileID = ownFileID ?? file.id }
            do {
                if let cached = downloads[file.id], cached.modified == file.modified, !file.modified.isEmpty {
                    incoming.append(cached.document); continue
                }
                guard file.size <= 128 * 1024 * 1024 else { throw BooruError.invalidResponse }
                let data = try await files.download(file.id)
                let document = try JSONDecoder().decode(LibrarySyncDocument.self, from: data)
                guard document.version == 1 else { throw BooruError.invalidResponse }
                downloads[file.id] = (file.modified, document)
                incoming.append(document)
            } catch GoogleDriveError.unauthorized {
                throw GoogleDriveError.unauthorized
            } catch {
                // One interrupted peer file must not block every healthy device.
                unreadable += 1
            }
        }
        try Task.checkCancellation()
        guard current() else { return }
        cloudBytes = storedBytes
        cloudDocumentCount = count

        // A fresh snapshot after the downloads, so edits made meanwhile win.
        let before = ledger.changes
        var next = ledger
        next.capture(try snapshotCache.snapshot(adapter), device: device)
        let captured = next.changes
        for document in incoming { next.merge(document.changes) }
        if next.changes != captured { next.changes = try LibrarySyncAdapter.mediaFreeChanges(next.changes) }
        if next.changes != captured {
            try adapter.apply(next.changes)
            next.baseline = try snapshotCache.snapshot(adapter)
            try repair()
            next.capture(try snapshotCache.snapshot(adapter), device: device)
            try applied()
        }
        let saveLedger = needsUpload || before != next.changes || ledger.baseline != next.baseline
        ledger = next
        needsUpload = needsUpload || before != ledger.changes
        if saveLedger {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(next).write(to: ledgerURL, options: .atomic)
            AppStorage.excludeFromBackup(ledgerURL)
            guard current() else { return }
        }
        if needsUpload {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(LibrarySyncDocument(changes: ledger.changes))
            documentBytes = data.count
            ownFileID = try await files.upload(data, name: "library-\(device).json", in: folder, replacing: ownFileID)
            guard current() else { return }
            needsUpload = false
        }
        if unreadable > 0 {
            status = L10n.text("Some Google Drive files could not be read. Other changes were merged. Try syncing again.")
        } else {
            lastSynced = Date()
            status = L10n.text("Google Drive Sync On")
        }
    }

    private func remember(_ account: GoogleDriveAccount?) {
        self.account = account
        if let account, let data = try? JSONEncoder().encode(account) { defaults.set(data, forKey: Self.accountKey) }
        else { defaults.removeObject(forKey: Self.accountKey) }
    }

    private func invalidateAccess() {
        accessGeneration += 1
        ledgerAccount = nil
        ledger = .init()
        snapshotCache.invalidate()
        downloads = [:]
        ownFileID = nil
        needsUpload = false
        cloudBytes = nil; cloudDocumentCount = 0
    }

    private static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}
