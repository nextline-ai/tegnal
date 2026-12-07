import Foundation
import SwiftUI
import CryptoKit

/// iCloud as a carrier of this device's sync record (`LibrarySyncEngine`): each device writes its own
/// coordinated document and reads everyone else's. Independent additions merge; timestamped removals
/// persist, so an offline device cannot resurrect deleted items.
@MainActor @Observable
final class LibraryCloudSync: LibrarySyncCarrier {
    static let enabledKey = "icloud.librarySyncEnabled"
    static let offReminderKey = "icloud.offReminderShown"
    let carrierID = "icloud"
    private(set) var status = L10n.text("Waiting for iCloud")
    var syncing = false
    private(set) var lastSynced: Date?
    private(set) var documentBytes: Int?
    private(set) var cloudBytes: Int?
    private(set) var cloudDocumentCount = 0
    var enabled: Bool {
        didSet {
            defaults.set(enabled, forKey: Self.enabledKey)
            // Turning it off now goes through the full warning, so it never needs the reminder.
            if !enabled { invalidateAccess(); status = L10n.text("Sync Off"); offReminderAnswered() }
            changed?()
        }
    }
    /// Onboarding used to offer an off switch. People who left sync off there see the
    /// turn-off warning once, where the main button turns it back on.
    private(set) var offReminderShown: Bool
    var needsOffReminder: Bool { !enabled && !offReminderShown }
    func offReminderAnswered() {
        guard !offReminderShown else { return }
        offReminderShown = true
        defaults.set(true, forKey: Self.offReminderKey)
    }
    #if DEBUG
    /// UI tests start from a library whose sync was turned off before this reminder existed.
    func simulateSyncLeftOffBeforeReminder() {
        enabled = false
        offReminderShown = false
        defaults.removeObject(forKey: Self.offReminderKey)
    }
    #endif
    /// Tells the engine a switch or account changed, so the next account gets the document again.
    @ObservationIgnored var changed: (() -> Void)?
    private let defaults: UserDefaults
    private let query = NSMetadataQuery()
    @ObservationIgnored nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
    private var queryStarted = false
    private var cloudRoot: URL?
    private var account: String?
    private var accessGeneration = 0
    /// What `open` reached, checked again before each read and write.
    @ObservationIgnored private var opened: (container: URL, root: URL, account: String, generation: Int)?
    @ObservationIgnored private let resolveContainer: @Sendable () async -> URL?
    /// This device's document, once posted.
    @ObservationIgnored private var ownName: String?

    init(defaults: UserDefaults = .standard, resolveContainer: @escaping @Sendable () async -> URL? = {
        await Task.detached(priority: .utility) {
            FileManager.default.url(forUbiquityContainerIdentifier: AppStorage.iCloudContainerId)
        }.value
    }) {
        self.resolveContainer = resolveContainer
        self.defaults = defaults
        enabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        offReminderShown = defaults.bool(forKey: Self.offReminderKey)
        query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
        query.predicate = NSPredicate(format: "%K LIKE %@", NSMetadataItemFSNameKey, "library-*.json")
        for name in [NSNotification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: query, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let container = await self.availableContainer(),
                          self.cloudRoot == container.appendingPathComponent("Documents/LibrarySync/v1", isDirectory: true) else { return }
                    self.requestDownloads()
                }
            })
        }
        observers.append(NotificationCenter.default.addObserver(forName: .NSUbiquityIdentityDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.invalidateAccess(); self?.changed?() }
        })
    }
    deinit { for observer in observers { NotificationCenter.default.removeObserver(observer) } }

    func synchronize(env: AppEnvironment) async { await env.library.synchronize(env: env) }

    // MARK: Carrier

    var takesPart: Bool { enabled }
    var accountKey: String? { account }
    var legacyLedgerURL: URL? { account.map { AppStorage.sharedContainerURL.appendingPathComponent("sync-" + $0 + ".json") } }

    func open() async -> Bool {
        opened = nil
        guard enabled, !Task.isCancelled else { return false }
        guard let accountID = currentAccount() else {
            status = L10n.text("Sign in to iCloud and enable iCloud Drive to sync.")
            invalidateAccess()
            return false
        }
        // Identity alone is not permission to access this app's documents. The
        // system can disable the container without changing the signed-in account.
        guard let container = await availableContainer() else { return false }
        let root = container.appendingPathComponent("Documents/LibrarySync/v1", isDirectory: true)
        if account != accountID || cloudRoot != root { cloudRoot = root; account = accountID }
        if !queryStarted { queryStarted = query.start() }
        requestDownloads()
        opened = (container, root, accountID, accessGeneration)
        return true
    }

    func collect() async throws -> LibrarySyncInbox {
        guard let opened else { throw CancellationError() }
        let state = try await Task.detached(priority: .utility) { try CloudLibraryFiles.readState(in: opened.root) }.value
        try Task.checkCancellation()
        guard await stillOpen(opened) else { throw CancellationError() }
        cloudBytes = state.storedBytes
        cloudDocumentCount = state.documentCount
        return .init(documents: state.documents, unreadable: state.unreadableFiles, pending: state.pendingDownloads)
    }

    func post(_ data: Data, name: String) async throws {
        guard let opened, await stillOpen(opened) else { throw CancellationError() }
        let destination = opened.root.appendingPathComponent(name)
        try await Task.detached(priority: .utility) { try CloudLibraryFiles.write(data, to: destination, ubiquitous: true) }.value
        try Task.checkCancellation()
        guard opened.generation == accessGeneration, enabled, currentAccount() == opened.account else { throw CancellationError() }
        documentBytes = data.count
        ownName = name
    }

    func finish(_ outcome: LibrarySyncOutcome) async {
        guard enabled else { return }
        switch outcome {
        case .waiting:
            status = L10n.text("Waiting for your answer. Nothing is synced until then.")
        case .failed(let error):
            if error is CancellationError { return }
            status = L10n.text("Unable to sync now. Your data is saved on this device.")
        case .synced(let inbox):
            guard let opened, opened.generation == accessGeneration, currentAccount() == opened.account else { return }
            guard let ownName else { return }
            let destination = opened.root.appendingPathComponent(ownName)
            let uploaded = (try? await Task.detached(priority: .utility) { () -> Bool in
                let values = try destination.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemIsUploadedKey])
                return values.isUbiquitousItem == true && values.ubiquitousItemIsUploaded == true
            }.value) ?? false
            guard enabled, opened.generation == accessGeneration else { return }
            if inbox.unreadable > 0 {
                status = L10n.text("Some iCloud files could not be read. Other changes were merged. Try syncing again.")
            } else if inbox.pending || query.isGathering || !uploaded {
                status = L10n.text("Waiting for iCloud to transfer changes. Your data is saved on this device.")
            } else {
                lastSynced = Date()
                status = L10n.text("iCloud Sync On")
            }
        }
    }

    private func stillOpen(_ opened: (container: URL, root: URL, account: String, generation: Int)) async -> Bool {
        guard await availableContainer() == opened.container else { return false }
        return opened.generation == accessGeneration && enabled && currentAccount() == opened.account
    }

    /// Never treat a previously resolved local iCloud directory as current access.
    func availableContainer() async -> URL? {
        guard enabled, !Task.isCancelled else { return nil }
        let generation = accessGeneration
        let container = await resolveContainer()
        guard enabled, generation == accessGeneration, !Task.isCancelled else { return nil }
        guard let container else {
            invalidateAccess()
            status = L10n.text("iCloud Drive is unavailable. Your data is saved on this device.")
            return nil
        }
        return container
    }

    private func currentAccount() -> String? {
        guard let token = FileManager.default.ubiquityIdentityToken,
              let data = try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: false) else { return nil }
        return Self.digest(data)
    }

    private func invalidateAccess() {
        accessGeneration += 1
        query.stop(); queryStarted = false
        cloudRoot = nil; account = nil; opened = nil
        cloudBytes = nil; cloudDocumentCount = 0
    }

    private func requestDownloads() {
        guard enabled, let root = cloudRoot else { return }
        query.disableUpdates()
        defer { query.enableUpdates() }
        for item in query.results.compactMap({ $0 as? NSMetadataItem }) {
            guard let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL,
                  url.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL else { continue }
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        }
    }
    private static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}

/// Blocking coordination lives off the main thread. Never open SQLite in iCloud.
enum CloudLibraryFiles {
    struct ReadState: Sendable {
        var documents: [LibrarySyncDocument] = []
        var pendingDownloads = false
        var unreadableFiles = 0
        var storedBytes = 0
        var documentCount = 0
    }
    static func read(in root: URL) throws -> [LibrarySyncDocument] {
        let result = try readState(in: root)
        guard result.unreadableFiles == 0 else { throw CocoaError(.fileReadCorruptFile) }
        return result.documents
    }
    static func readState(in root: URL) throws -> ReadState {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let urls = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.ubiquitousItemDownloadingStatusKey, .fileSizeKey])
        var state = ReadState()
        for url in urls where url.lastPathComponent.hasPrefix("library-") && url.pathExtension == "json" {
            do {
                let resource = try url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey, .fileSizeKey])
                state.storedBytes += resource.fileSize ?? 0
                state.documentCount += 1
                if let downloadStatus = resource.ubiquitousItemDownloadingStatus, downloadStatus != .current {
                    try FileManager.default.startDownloadingUbiquitousItem(at: url)
                    state.pendingDownloads = true
                    if downloadStatus == .notDownloaded { continue }
                }
                guard (resource.fileSize ?? 0) <= 128 * 1024 * 1024 else { throw BooruError.invalidResponse }
                var coordinationError: NSError?
                var result: Result<LibrarySyncDocument, Error>?
                NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { coordinatedURL in
                    result = Result {
                        let data = try Data(contentsOf: coordinatedURL)
                        guard data.count <= 128 * 1024 * 1024 else { throw BooruError.invalidResponse }
                        let document = try JSONDecoder().decode(LibrarySyncDocument.self, from: data)
                        guard document.version == 1 else { throw BooruError.invalidResponse }
                        return document
                    }
                }
                if let coordinationError { throw coordinationError }
                guard let result else { throw CocoaError(.fileReadUnknown) }
                state.documents.append(try result.get())
                // Read unresolved versions too; row clocks resolve concurrent file versions.
                for version in NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? [] {
                    let size = try version.url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    guard size <= 128 * 1024 * 1024 else { throw BooruError.invalidResponse }
                    let data = try Data(contentsOf: version.url)
                    guard data.count <= 128 * 1024 * 1024 else { throw BooruError.invalidResponse }
                    let document = try JSONDecoder().decode(LibrarySyncDocument.self, from: data)
                    guard document.version == 1 else { throw BooruError.invalidResponse }
                    state.documents.append(document)
                }
            } catch {
                // One interrupted/unsupported peer file must not block every healthy device.
                // Keep the original file intact and surface partial failure in settings.
                state.unreadableFiles += 1
            }
        }
        return state
    }
    static func write(_ data: Data, to url: URL, ubiquitous: Bool = false) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if ubiquitous && !FileManager.default.fileExists(atPath: url.path) {
            // Register new documents with iCloud explicitly; a successful local write
            // alone does not prove that the document is managed by the cloud daemon.
            let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
            defer { try? FileManager.default.removeItem(at: staging) }
            try data.write(to: staging, options: .atomic)
            try FileManager.default.setUbiquitous(true, itemAt: staging, destinationURL: url)
            return
        }
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { coordinatedURL in
            result = Result { try data.write(to: coordinatedURL, options: .atomic) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        try result.get()
    }
}
