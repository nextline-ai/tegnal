import CryptoKit
import Foundation
import SwiftUI

/// Google Drive as a carrier of this device's sync record (`LibrarySyncEngine`), for people who also use
/// TEGNAL on Android, Windows or Linux: this device writes its `library-<device>.json` into the `TEGNAL`
/// Drive folder and reads every other device's. With iCloud on as well, both carry the same record, so
/// the iPhone passes changes between them unchanged. Off until a person connects an account in Settings;
/// iOS never asks on its own, because iCloud already keeps an iPhone's library safe.
@MainActor @Observable
final class LibraryDriveSync: LibrarySyncCarrier {
    static let enabledKey = "drive.librarySyncEnabled"
    static let accountKey = "drive.account"
    let carrierID = "drive"

    private(set) var status: String
    var syncing = false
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
            changed?()
        }
    }

    var isConfigured: Bool { auth.isConfigured }
    /// Tells the engine a switch or account changed, so the next account gets the document again.
    @ObservationIgnored var changed: (() -> Void)?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored let auth: GoogleDriveAuth
    @ObservationIgnored private let files: GoogleDriveFiles
    @ObservationIgnored private let ledgerDirectory: URL
    @ObservationIgnored private var folderID: String?
    @ObservationIgnored private var ownFileID: String?
    @ObservationIgnored private var downloads: [String: (modified: String, document: LibrarySyncDocument)] = [:]
    @ObservationIgnored private var accessGeneration = 0
    @ObservationIgnored private var opened: (account: String, generation: Int)?

    init(defaults: UserDefaults = .standard, auth: GoogleDriveAuth? = nil, files: GoogleDriveFiles? = nil,
         ledgerDirectory: URL = AppStorage.sharedContainerURL) {
        let auth = auth ?? GoogleDriveAuth()
        self.defaults = defaults
        self.auth = auth
        self.files = files ?? GoogleDriveClient(auth: auth)
        self.ledgerDirectory = ledgerDirectory
        enabled = defaults.bool(forKey: Self.enabledKey)
        if let data = defaults.data(forKey: Self.accountKey) { account = try? JSONDecoder().decode(GoogleDriveAccount.self, from: data) }
        status = !auth.isConfigured ? L10n.text("Google Drive is not available in this version of TEGNAL.")
            : defaults.bool(forKey: Self.enabledKey) ? L10n.text("Waiting for Google Drive") : L10n.text("Sync Off")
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
        await env.library.synchronize(env: env)
        return nil
    }

    /// Stops syncing and signs out. Data here and in Drive stays.
    func disconnect() async {
        enabled = false
        remember(nil)
        await auth.signOut()
    }

    func synchronize(env: AppEnvironment) async { await env.library.synchronize(env: env) }

    // MARK: Carrier

    var takesPart: Bool { enabled && isConfigured }
    var accountKey: String? { account.map { Self.digest(Data($0.id.utf8)) } }
    /// The record this carrier kept for its account before the carriers shared one.
    var legacyLedgerURL: URL? { accountKey.map { ledgerDirectory.appendingPathComponent("drive-sync-" + $0 + ".json") } }

    func open() async -> Bool {
        opened = nil
        guard takesPart, !Task.isCancelled else { return false }
        // The account remembered here must be the one signed in to Google on this device (rule 6): a restored
        // setting naming another account never sends this library into that account's Drive.
        guard let account, let signedIn = auth.restore(), signedIn.id == account.id else {
            invalidateAccess()
            status = L10n.text("Sign in to Google to sync.")
            return false
        }
        opened = (account.id, accessGeneration)
        return true
    }

    func collect() async throws -> LibrarySyncInbox {
        guard let opened else { throw CancellationError() }
        let folder = try await files.folder()
        if folderID != folder { folderID = folder; ownFileID = nil; downloads = [:] }
        var inbox = LibrarySyncInbox()
        var storedBytes = 0, count = 0
        var present = Set<String>()
        for file in try await files.documents(in: folder) {
            storedBytes += file.size; count += 1
            present.insert(file.id)
            do {
                if let cached = downloads[file.id], cached.modified == file.modified, !file.modified.isEmpty {
                    inbox.documents.append(cached.document); continue
                }
                guard file.size <= 128 * 1024 * 1024 else { throw BooruError.invalidResponse }
                let data = try await files.download(file.id)
                let document = try JSONDecoder().decode(LibrarySyncDocument.self, from: data)
                guard document.version == 1 else { throw BooruError.invalidResponse }
                downloads[file.id] = (file.modified, document)
                inbox.documents.append(document)
            } catch GoogleDriveError.unauthorized {
                throw GoogleDriveError.unauthorized
            } catch {
                // One interrupted peer file must not block every healthy device.
                inbox.unreadable += 1
            }
        }
        downloads = downloads.filter { present.contains($0.key) }
        try Task.checkCancellation()
        guard opened.generation == accessGeneration, enabled else { throw CancellationError() }
        cloudBytes = storedBytes
        cloudDocumentCount = count
        return inbox
    }

    func post(_ data: Data, name: String) async throws {
        guard let opened, let folderID, opened.generation == accessGeneration, enabled else { throw CancellationError() }
        if ownFileID == nil {
            ownFileID = try await files.documents(in: folderID).first { $0.name == name }?.id
        }
        do {
            ownFileID = try await files.upload(data, name: name, in: folderID, replacing: ownFileID)
        } catch GoogleDriveError.request(404) where ownFileID != nil {
            // This device's document was deleted (Erase on another device, or by hand): write it anew (rule 6).
            ownFileID = try await files.upload(data, name: name, in: folderID, replacing: nil)
        }
        guard opened.generation == accessGeneration, enabled else { throw CancellationError() }
        documentBytes = data.count
    }

    func finish(_ outcome: LibrarySyncOutcome) async {
        guard enabled else { return }
        switch outcome {
        case .waiting:
            status = L10n.text("Waiting for your answer. Nothing is synced until then.")
        case .failed(let error):
            switch error {
            case is CancellationError: return
            case GoogleDriveError.unauthorized, GoogleDriveAuthError.signedOut:
                invalidateAccess()
                status = L10n.text("Sign in to Google to sync.")
            default:
                status = L10n.text("Unable to sync now. Your data is saved on this device.")
            }
        case .synced(let inbox):
            if inbox.unreadable > 0 {
                status = L10n.text("Some Google Drive files could not be read. Other changes were merged. Try syncing again.")
            } else {
                lastSynced = Date()
                status = L10n.text("Google Drive Sync On")
            }
        }
    }

    private func remember(_ account: GoogleDriveAccount?) {
        self.account = account
        if let account, let data = try? JSONEncoder().encode(account) { defaults.set(data, forKey: Self.accountKey) }
        else { defaults.removeObject(forKey: Self.accountKey) }
        changed?()
    }

    private func invalidateAccess() {
        accessGeneration += 1
        opened = nil
        folderID = nil
        downloads = [:]
        ownFileID = nil
        cloudBytes = nil; cloudDocumentCount = 0
        (files as? GoogleDriveClient)?.reset()
    }

    private static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}
