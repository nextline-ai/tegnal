import Foundation
import CoreML
import CryptoKit
import Observation
import os

// MARK: - The official list

/// The comic lettering models offered on TEGNAL's file server: one set of three Core ML packages
/// (detector, recognizer encoder, recognizer decoder) and the recognizer's vocabulary.
struct ComicTextModelListing: Codable, Hashable, Identifiable, Sendable {
    static let packages = ["detector", "ocr-encoder", "ocr-decoder"]
    /// Version 3 brought the text mask that sets translations in place; this app reads no older set.
    static let minimumVersion = 3

    let id: String
    let version: Int
    let title: String
    /// Who made the models, shown with them.
    let credit: String
    let source: String
    let license: String
    /// Each file's `name` lies inside one of `packages` (as `<package>.mlpackage/...`) or is `vocab.txt`.
    let files: [CensorModelFile]

    var size: Int { files.reduce(0) { $0 + $1.size } }
    var valid: Bool {
        !id.isEmpty && id.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } && version >= Self.minimumVersion
            && files.allSatisfy(\.valid) && Set(files.map(\.name)).count == files.count
            && files.contains { $0.name == "vocab.txt" }
            && Self.packages.allSatisfy { package in files.contains { $0.name.hasPrefix(package + ".mlpackage/") } }
            && files.allSatisfy { file in file.name == "vocab.txt" || Self.packages.contains { file.name.hasPrefix($0 + ".mlpackage/") } }
    }
}

struct ComicTextCatalog: Codable, Sendable {
    static let format = "tegnal-comic-text-models", schemaVersion = 1, maximumBytes = 64 * 1024
    let format: String
    let schemaVersion: Int
    var models: [ComicTextModelListing]

    /// Reads the published list: its bytes and their signature, made with the add-on signing key.
    static func open(_ file: Data, key: P256.Signing.PublicKey) throws -> ComicTextCatalog {
        struct Envelope: Decodable { let payload: String; let signature: String }
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: file),
              let payload = Data(base64Encoded: envelope.payload), payload.count <= maximumBytes,
              let der = Data(base64Encoded: envelope.signature),
              let signature = try? P256.Signing.ECDSASignature(derRepresentation: der),
              key.isValidSignature(signature, for: payload),
              var catalog = try? JSONDecoder().decode(ComicTextCatalog.self, from: payload),
              catalog.format == format, catalog.schemaVersion <= schemaVersion else { throw ComicTextError.unsigned }
        catalog.models = catalog.models.filter(\.valid)
        return catalog
    }
}

enum ComicTextError: LocalizedError, Equatable {
    case offline, unsigned, damaged, modelMissing, unreadableImage, modelFailed
    var errorDescription: String? {
        switch self {
        case .offline: L10n.text("The model server could not be reached. Check your connection and try again.")
        case .unsigned: L10n.text("The list of models could not be confirmed as TEGNAL’s, so it is not shown. Try again later.")
        case .damaged: L10n.text("The downloaded model did not match the official copy, so it was not installed.")
        case .modelMissing: L10n.text("AI translation of Japanese works needs the comic text models. Download them in Translation settings.")
        case .unreadableImage: L10n.text("This image could not be read for translation.")
        case .modelFailed: L10n.text("The comic text models could not read this image.")
        }
    }
}

// MARK: - Files on this device

/// The installed set: one folder with each compiled package, the vocabulary and the listing it came
/// from. Safe from any thread.
enum ComicTextModelFiles {
    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "ComicTextModels", directoryHint: .isDirectory)
    }
    private static var current: URL { directory.appending(path: "current", directoryHint: .isDirectory) }
    static func compiled(_ package: String, of listing: ComicTextModelListing) -> URL {
        current.appending(path: "\(package)-v\(listing.version).mlmodelc", directoryHint: .isDirectory)
    }

    private static let memo = OSAllocatedUnfairLock<ComicTextModelListing??>(initialState: nil)

    /// The installed set when all its files are still there. Read from disk once.
    static func installed() -> ComicTextModelListing? {
        if let known = memo.withLock({ $0 }) { return known }
        let found = readInstalled()
        memo.withLock { $0 = .some(found) }
        return found
    }

    private static func readInstalled() -> ComicTextModelListing? {
        guard let data = try? Data(contentsOf: current.appending(path: "installed.json")),
              let listing = try? JSONDecoder().decode(ComicTextModelListing.self, from: data),
              listing.version >= ComicTextModelListing.minimumVersion,
              ComicTextModelListing.packages.allSatisfy({ FileManager.default.fileExists(atPath: compiled($0, of: listing).path) }),
              FileManager.default.fileExists(atPath: current.appending(path: "vocab.txt").path) else { return nil }
        return listing
    }

    static func vocabulary(of listing: ComicTextModelListing) throws -> [String] {
        let text = try String(contentsOf: current.appending(path: "vocab.txt"), encoding: .utf8)
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    /// Compiles the checked packages and installs them in place of an older set.
    static func install(download: URL, listing: ComicTextModelListing) async throws {
        let manager = FileManager.default
        let staging = manager.temporaryDirectory.appending(path: "comic-text-" + UUID().uuidString, directoryHint: .isDirectory)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }
        for package in ComicTextModelListing.packages {
            let built = try await MLModel.compileModel(at: download.appending(path: package + ".mlpackage", directoryHint: .isDirectory))
            defer { try? manager.removeItem(at: built) }
            try manager.copyItem(at: built, to: staging.appending(path: "\(package)-v\(listing.version).mlmodelc"))
        }
        try manager.copyItem(at: download.appending(path: "vocab.txt"), to: staging.appending(path: "vocab.txt"))
        try JSONEncoder().encode(listing).write(to: staging.appending(path: "installed.json"))
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        try? manager.removeItem(at: current)
        try manager.moveItem(at: staging, to: current)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        var target = directory; try? target.setResourceValues(values)
        memo.withLock { $0 = nil }
    }

    static func remove() {
        try? FileManager.default.removeItem(at: directory)
        memo.withLock { $0 = nil }
    }
}

// MARK: - Download and install

/// The comic text models a person downloads in Translation settings.
@MainActor @Observable
final class ComicTextModelStore {
    static let shared = ComicTextModelStore()

    enum Phase: Equatable { case idle, loadingList, downloading(Double), installing, failed(String) }

    private(set) var installed: ComicTextModelListing? = ComicTextModelFiles.installed()
    private(set) var offered: ComicTextModelListing?
    private(set) var phase = Phase.idle
    private var work: Task<Void, Never>?

    static var catalogURL: URL { AddonMarket.liveBase.appending(path: "models/comic-text.json") }

    var updateAvailable: Bool {
        guard let installed, let offered else { return false }
        return offered.version > installed.version
    }

    var isBusy: Bool {
        switch phase {
        case .downloading, .installing, .loadingList: true
        default: false
        }
    }

    func loadList() {
        guard work == nil else { return }
        phase = .loadingList
        work = Task {
            defer { work = nil }
            do {
                offered = try await Self.fetchCatalog().models.first
                phase = .idle
            } catch is CancellationError { phase = .idle }
            catch { phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription) }
        }
    }

    func download() {
        guard work == nil else { return }
        phase = .loadingList
        work = Task {
            defer { work = nil }
            do {
                if offered == nil { offered = try await Self.fetchCatalog().models.first }
                guard let listing = offered else { throw ComicTextError.offline }
                phase = .downloading(0)
                let folder = FileManager.default.temporaryDirectory.appending(path: "comic-text-\(UUID().uuidString)", directoryHint: .isDirectory)
                defer { try? FileManager.default.removeItem(at: folder) }
                try await Self.fetch(listing, into: folder) { done in self.phase = .downloading(done) }
                phase = .installing
                try await ComicTextModelFiles.install(download: folder, listing: listing)
                await ComicTextReader.shared.reset()
                installed = ComicTextModelFiles.installed()
                phase = .idle
            } catch is CancellationError { phase = .idle }
            catch { phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription) }
        }
    }

    func cancel() { work?.cancel() }

    func remove() {
        work?.cancel()
        ComicTextModelFiles.remove()
        installed = nil
        Task { await ComicTextReader.shared.reset() }
    }

    private static func fetchCatalog() async throws -> ComicTextCatalog {
        #if DEBUG
        if let local = debugListing() { return ComicTextCatalog(format: ComicTextCatalog.format, schemaVersion: 1, models: [local]) }
        #endif
        let data = try await AddonMarket.get(catalogURL, limit: ComicTextCatalog.maximumBytes * 2)
        return try ComicTextCatalog.open(data, key: AddonMarket.live.publicKey)
    }

    /// Downloads each file into `folder` and checks its size and digest.
    private static func fetch(_ listing: ComicTextModelListing, into folder: URL, progress: @escaping @MainActor (Double) -> Void) async throws {
        let total = Double(max(listing.size, 1))
        var finished = 0
        for file in listing.files {
            try Task.checkCancellation()
            let target = folder.appending(path: file.name)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let source = try await download(file, progress: { part in progress((Double(finished) + part * Double(file.size)) / total) })
            try FileManager.default.moveItem(at: source, to: target)
            guard (try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize) == file.size,
                  try CensorModelFiles.digest(target) == file.sha256 else { throw ComicTextError.damaged }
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
        let watcher = ComicTextDownloadWatcher()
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
        catch { throw ComicTextError.offline }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { try? FileManager.default.removeItem(at: location); throw ComicTextError.offline }
        try FileManager.default.moveItem(at: location, to: copy)
        return copy
    }

    #if DEBUG
    /// A DEBUG build can install the set from this Mac before the server has it: launch with
    /// `-comicTextDebugModels /path/to/folder` (the simulator reads Mac paths). The folder holds
    /// `listing.json` (a listing without `files`), the three `.mlpackage` folders and `vocab.txt`
    /// (docs/ocr/model/publish/comic-text).
    private static func debugListing() -> ComicTextModelListing? {
        guard let path = UserDefaults.standard.string(forKey: "comicTextDebugModels"), !path.isEmpty else { return nil }
        struct Draft: Decodable { let id: String, version: Int, title: String, credit: String, source: String, license: String }
        let base = URL(filePath: path, directoryHint: .isDirectory)
        guard let data = try? Data(contentsOf: base.appending(path: "listing.json")),
              let draft = try? JSONDecoder().decode(Draft.self, from: data) else { return nil }
        var files: [CensorModelFile] = []
        for name in ComicTextModelListing.packages.map({ $0 + ".mlpackage" }) + ["vocab.txt"] {
            let root = base.appending(path: name)
            let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey])
            let urls: [URL] = name == "vocab.txt" ? [root] : (walker?.compactMap { $0 as? URL } ?? [])
            for url in urls {
                guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true,
                      let digest = try? CensorModelFiles.digest(url) else { continue }
                let inside = String(url.standardizedFileURL.path.dropFirst(base.standardizedFileURL.path.count + 1))
                files.append(.init(name: inside, path: url.path, size: values.fileSize ?? 0, sha256: digest))
            }
        }
        return ComicTextModelListing(id: draft.id, version: draft.version, title: draft.title, credit: draft.credit,
                                     source: draft.source, license: draft.license, files: files)
    }
    #endif
}

/// Reports how much of one download has arrived.
private final class ComicTextDownloadWatcher: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionTask?
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        lock.withLock { self.task = task }
    }
    var fraction: Double { lock.withLock { task?.progress.fractionCompleted ?? 0 } }
}
