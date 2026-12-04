import Foundation
import CoreML
import CryptoKit
import Observation
import os

// MARK: - The official list

/// One file of a Core ML package, placed at `name` inside the package.
struct CensorModelFile: Codable, Hashable, Sendable {
    let name: String
    /// Under the add-on server's address. A DEBUG build also takes an absolute local path.
    let path: String
    let size: Int
    let sha256: String

    var valid: Bool {
        !name.isEmpty && !name.hasPrefix("/") && !name.split(separator: "/").contains("..") && size > 0 && size <= 256 * 1024 * 1024
            && sha256.count == 64 && sha256.allSatisfy(\.isHexDigit)
    }
}

/// A detection model offered on TEGNAL's file server.
struct CensorModelListing: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let version: Int
    let title: String
    /// Who made the model, shown with it.
    let credit: String
    let source: String
    let license: String
    /// The square input size the package expects.
    let inputSize: Int
    /// Class names, in the model's output order. Classes no part group names, such as faces, are never covered.
    let classes: [String]
    let files: [CensorModelFile]
    /// This model's own score threshold; the app's recall-first default when absent.
    var threshold: Float? = nil
    /// The model draws part outlines (segmentation), so Part Outline can follow them.
    var masks: Bool? = nil

    var size: Int { files.reduce(0) { $0 + $1.size } }
    var valid: Bool {
        !id.isEmpty && id.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } && version > 0
            && (320...2048).contains(inputSize) && (threshold.map { (0.01...0.99).contains($0) } ?? true) && !classes.isEmpty && !files.isEmpty && files.allSatisfy(\.valid)
            && Set(files.map(\.name)).count == files.count
    }
}

struct CensorCatalog: Codable, Sendable {
    static let format = "tegnal-censor-models", schemaVersion = 1, maximumBytes = 64 * 1024
    let format: String
    let schemaVersion: Int
    var models: [CensorModelListing]

    /// Reads the published list: its bytes and their signature, made with the add-on signing key.
    static func open(_ file: Data, key: P256.Signing.PublicKey) throws -> CensorCatalog {
        struct Envelope: Decodable { let payload: String; let signature: String }
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: file),
              let payload = Data(base64Encoded: envelope.payload), payload.count <= maximumBytes,
              let der = Data(base64Encoded: envelope.signature),
              let signature = try? P256.Signing.ECDSASignature(derRepresentation: der),
              key.isValidSignature(signature, for: payload),
              var catalog = try? JSONDecoder().decode(CensorCatalog.self, from: payload),
              catalog.format == format, catalog.schemaVersion <= schemaVersion else { throw CensorError.unsigned }
        var seen = Set<String>()
        catalog.models = catalog.models.filter { $0.valid && seen.insert($0.id).inserted }
        return catalog
    }
}

enum CensorError: LocalizedError, Equatable {
    case offline, unsigned, damaged, modelMissing, unreadableImage, modelFailed
    var errorDescription: String? {
        switch self {
        case .offline: L10n.text("The model server could not be reached. Check your connection and try again.")
        case .unsigned: L10n.text("The list of models could not be confirmed as TEGNAL’s, so it is not shown. Try again later.")
        case .damaged: L10n.text("The downloaded model did not match the official copy, so it was not installed.")
        case .modelMissing: L10n.text("Download a detection model in Settings to view images with Censor on.")
        case .unreadableImage: L10n.text("This image could not be read for censoring.")
        case .modelFailed: L10n.text("The detection model could not check this image.")
        }
    }
}

// MARK: - Files on this device

/// Installed models: each a folder with its compiled Core ML model and the listing it came from.
/// Safe from any thread.
enum CensorModelFiles {
    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "CensorModels", directoryHint: .isDirectory)
    }
    private static func folder(_ id: String) -> URL { directory.appending(path: id, directoryHint: .isDirectory) }
    static func compiled(_ listing: CensorModelListing) -> URL { folder(listing.id).appending(path: "v\(listing.version).mlmodelc", directoryHint: .isDirectory) }

    private static let memo = OSAllocatedUnfairLock<[CensorModelListing]?>(initialState: nil)

    /// Installed models whose compiled files are still there, by id. Read from disk once.
    static func installed() -> [CensorModelListing] {
        if let known = memo.withLock({ $0 }) { return known }
        let found = readInstalled()
        memo.withLock { $0 = found }
        return found
    }

    private static func readInstalled() -> [CensorModelListing] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appending(path: "installed.json")),
                  let listing = try? JSONDecoder().decode(CensorModelListing.self, from: data), listing.id == folder.lastPathComponent,
                  FileManager.default.fileExists(atPath: compiled(listing).path) else { return nil }
            return listing
        }.sorted { $0.id < $1.id }
    }

    /// Compiles a checked package and installs it beside the other models, replacing an older copy of the same one.
    static func install(package: URL, listing: CensorModelListing) async throws {
        let built = try await MLModel.compileModel(at: package)
        defer { try? FileManager.default.removeItem(at: built) }
        let manager = FileManager.default
        let staging = manager.temporaryDirectory.appending(path: "censor-" + UUID().uuidString, directoryHint: .isDirectory)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }
        try manager.copyItem(at: built, to: staging.appending(path: compiled(listing).lastPathComponent))
        try JSONEncoder().encode(listing).write(to: staging.appending(path: "installed.json"))
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        // Files from the single-model layout of early test builds.
        for stray in (try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        where stray.pathExtension == "mlmodelc" || stray.lastPathComponent == "installed.json" { try? manager.removeItem(at: stray) }
        try? manager.removeItem(at: folder(listing.id))
        try manager.moveItem(at: staging, to: folder(listing.id))
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        var target = directory; try? target.setResourceValues(values)
        memo.withLock { $0 = nil }
    }

    static func remove(_ id: String) {
        try? FileManager.default.removeItem(at: folder(id))
        memo.withLock { $0 = nil }
    }

    /// SHA-256 of a file, read in pieces so a large model is never held whole.
    static func digest(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Download and install

/// The detection models a person downloads in Settings. Image Mode's censor runs every installed one
/// and covers whatever any of them finds.
@MainActor @Observable
final class CensorModelStore {
    static let shared = CensorModelStore()

    enum Phase: Equatable { case idle, loadingList, downloading(String, Double), installing(String), failed(String) }

    private(set) var installed: [CensorModelListing] = CensorModelFiles.installed()
    private(set) var available: [CensorModelListing] = []
    private(set) var phase = Phase.idle
    private var work: Task<Void, Never>?

    static var catalogURL: URL { AddonMarket.liveBase.appending(path: "models/censor.json") }

    /// Every model to show: the list's order, then installed ones the list no longer offers.
    var models: [CensorModelListing] {
        let listed = available.map { offered in installed.first { $0.id == offered.id && $0.version >= offered.version } ?? offered }
        return listed + installed.filter { mine in !available.contains { $0.id == mine.id } }
    }
    func installedCopy(of listing: CensorModelListing) -> CensorModelListing? { installed.first { $0.id == listing.id } }
    func updateAvailable(_ listing: CensorModelListing) -> Bool {
        guard let mine = installedCopy(of: listing), let offered = available.first(where: { $0.id == listing.id }) else { return false }
        return offered.version > mine.version
    }

    func loadList() {
        guard work == nil else { return }
        phase = .loadingList
        work = Task {
            defer { work = nil }
            do {
                available = try await Self.fetchCatalog().models
                phase = .idle
            } catch is CancellationError { phase = .idle }
            catch { phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription) }
        }
    }

    func download(_ listing: CensorModelListing) { download([listing]) }

    /// Downloads these models one after another; a failure stops the rest.
    func download(_ listings: [CensorModelListing]) {
        guard work == nil, !listings.isEmpty else { return }
        let listings = listings.map { listing in available.first { $0.id == listing.id } ?? listing }
        phase = .downloading(listings[0].id, 0)
        work = Task {
            defer { work = nil }
            do {
                for listing in listings { try await install(listing) }
                phase = .idle
            } catch is CancellationError { phase = .idle }
            catch { phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription) }
        }
    }

    /// Every listed model not yet here, reading the list first when it has not been read; then, when asked and a model is
    /// here, Censor turns on (the chatbots' censor card).
    func downloadAll(thenEnable enable: Bool) {
        guard work == nil else { return }
        phase = .loadingList
        work = Task {
            defer { work = nil }
            do {
                if available.isEmpty { available = try await Self.fetchCatalog().models }
                for listing in missing { try await install(listing) }
                phase = .idle
                if enable, !installed.isEmpty {
                    var settings = CensorState.shared.settings
                    settings.enabled = true
                    CensorState.shared.replace(settings)
                }
            } catch is CancellationError { phase = .idle }
            catch { phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription) }
        }
    }

    /// Listed models not yet installed, and their total size.
    var missing: [CensorModelListing] { available.filter { installedCopy(of: $0) == nil } }

    var isBusy: Bool {
        switch phase {
        case .downloading, .installing, .loadingList: true
        default: false
        }
    }

    /// What is downloading right now, for rows that do not show the model itself.
    var progressText: String? {
        switch phase {
        case .downloading(let id, let done):
            let name = models.first { $0.id == id }?.title ?? id
            return L10n.text("Downloading %@… %@", name, done.formatted(.percent.precision(.fractionLength(0))))
        case .installing(let id):
            let name = models.first { $0.id == id }?.title ?? id
            return L10n.text("Preparing %@…", name)
        default: return nil
        }
    }

    private func install(_ listing: CensorModelListing) async throws {
        phase = .downloading(listing.id, 0)
        let package = FileManager.default.temporaryDirectory.appending(path: "censor-\(UUID().uuidString).mlpackage", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: package) }
        try await Self.fetch(listing, into: package) { done in self.phase = .downloading(listing.id, done) }
        phase = .installing(listing.id)
        try await CensorModelFiles.install(package: package, listing: listing)
        await CensorEngine.shared.reset()
        installed = CensorModelFiles.installed()
    }

    func cancel() { work?.cancel() }

    /// Deleting the last model also turns Censor off: nothing could cover images without one.
    /// A character holding the censor keeps the models; deleting one would drop the window.
    func remove(_ listing: CensorModelListing) {
        guard !CensorState.shared.locked else { return }
        if case .downloading(listing.id, _) = phase { work?.cancel() }
        CensorModelFiles.remove(listing.id)
        installed = CensorModelFiles.installed()
        if installed.isEmpty {
            var settings = CensorState.shared.settings
            settings.enabled = false
            CensorState.shared.edit(settings)
        }
        Task { await CensorEngine.shared.reset() }
    }

    private static func fetchCatalog() async throws -> CensorCatalog {
        #if DEBUG
        if let local = debugListings() { return CensorCatalog(format: CensorCatalog.format, schemaVersion: 1, models: local) }
        #endif
        let data = try await AddonMarket.get(catalogURL, limit: CensorCatalog.maximumBytes * 2)
        return try CensorCatalog.open(data, key: AddonMarket.live.publicKey)
    }

    /// Downloads each file into the package and checks its size and digest.
    private static func fetch(_ listing: CensorModelListing, into package: URL, progress: @escaping @MainActor (Double) -> Void) async throws {
        let total = Double(max(listing.size, 1))
        var finished = 0
        for file in listing.files {
            try Task.checkCancellation()
            let target = package.appending(path: file.name)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let source = try await download(file, progress: { part in progress((Double(finished) + part * Double(file.size)) / total) })
            try FileManager.default.moveItem(at: source, to: target)
            guard (try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize) == file.size,
                  try CensorModelFiles.digest(target) == file.sha256 else { throw CensorError.damaged }
            finished += file.size
            progress(Double(finished) / total)
        }
    }

    private static func download(_ file: CensorModelFile, progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
        let copy = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        #if DEBUG
        if file.path.hasPrefix("/") {
            try FileManager.default.copyItem(at: URL(filePath: file.path), to: copy)
            return copy
        }
        #endif
        let request = URLRequest(url: AddonMarket.liveBase.appending(path: file.path), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        let watcher = DownloadWatcher()
        let ticker = Task { @MainActor in
            while !Task.isCancelled {
                progress(watcher.fraction)
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        defer { ticker.cancel() }
        let (location, response): (URL, URLResponse)
        do { (location, response) = try await URLSession.shared.download(for: request, delegate: watcher) }
        catch let error as URLError where error.code == .cancelled { throw CancellationError() }
        catch { throw CensorError.offline }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { try? FileManager.default.removeItem(at: location); throw CensorError.offline }
        try FileManager.default.moveItem(at: location, to: copy)
        return copy
    }

    #if DEBUG
    /// A DEBUG build can install packages from this Mac before the server has them: launch with
    /// `-censorDebugModels /path/to/folder` (the simulator reads Mac paths). Each subfolder holds a
    /// `listing.json` (a listing without `files`) and `model.mlpackage`; the folder's order file
    /// `order.txt`, one id per line, sets the order shown.
    private static func debugListings() -> [CensorModelListing]? {
        guard let path = UserDefaults.standard.string(forKey: "censorDebugModels"), !path.isEmpty else { return nil }
        struct Draft: Decodable {
            let id: String, version: Int, title: String, credit: String, source: String, license: String
            let inputSize: Int, classes: [String], threshold: Float?, masks: Bool?
        }
        let base = URL(filePath: path, directoryHint: .isDirectory)
        let order = (try? String(contentsOf: base.appending(path: "order.txt"), encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
        return order.compactMap { id in
            let folder = base.appending(path: id, directoryHint: .isDirectory)
            guard let data = try? Data(contentsOf: folder.appending(path: "listing.json")),
                  let draft = try? JSONDecoder().decode(Draft.self, from: data) else { return nil }
            let root = folder.appending(path: "model.mlpackage", directoryHint: .isDirectory)
            guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else { return nil }
            var files: [CensorModelFile] = []
            for case let url as URL in walker {
                guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true,
                      let digest = try? CensorModelFiles.digest(url) else { continue }
                let name = String(url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1))
                files.append(.init(name: name, path: url.path, size: values.fileSize ?? 0, sha256: digest))
            }
            return CensorModelListing(id: draft.id, version: draft.version, title: draft.title, credit: draft.credit, source: draft.source,
                                      license: draft.license, inputSize: draft.inputSize, classes: draft.classes, files: files, threshold: draft.threshold, masks: draft.masks)
        }
    }
    #endif
}

/// Reports how much of one download has arrived.
private final class DownloadWatcher: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionTask?
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        lock.withLock { self.task = task }
    }
    var fraction: Double { lock.withLock { task?.progress.fractionCompleted ?? 0 } }
}
