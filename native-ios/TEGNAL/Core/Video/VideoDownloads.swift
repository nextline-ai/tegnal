import Foundation
import GRDB
import Observation

/// A video kept on the device to watch without a connection.
struct VideoDownload: Identifiable, Hashable, Sendable {
    enum State: String, Sendable { case waiting, loading, done, failed }
    var item: VideoItem
    var state: State
    /// The picture height of the file kept, once known.
    var height: Int
    var bytes: Int64
    var addedAt: Date
    var id: String { item.id }
}

/// Offline videos. One file is fetched at a time over one connection, with a pause before the next,
/// the way the downloaders this was modelled on (yt-dlp's default) treat the website: a download is
/// one read of the video's page, one read of its file list, and the file itself.
///
/// The files are plain mp4s from the website's own list (`get_media`); a video that offers none
/// cannot be kept. They live outside the library database and outside backups: a backup carries
/// what is saved, not gigabytes of video.
@MainActor @Observable
final class VideoDownloads {
    static let shared = VideoDownloads()

    typealias Fetch = @Sendable (URLRequest, URL, @escaping @Sendable (Double) -> Void) async throws -> Int64

    private(set) var entries: [VideoDownload] = []
    /// How far the file being fetched has come, 0 to 1.
    private(set) var progress: Double = 0
    @ObservationIgnored private var database: DatabaseQueue?
    @ObservationIgnored private var byID: [String: Int] = [:]
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored var source: any VideoProviding = TubeClient.shared
    @ObservationIgnored let directory: URL
    @ObservationIgnored private let fetch: Fetch
    /// The wait between two files; tests wait no time.
    @ObservationIgnored var pause: Duration = .seconds(2)
    /// A download finished (with the page's tags): Saved keeps it in Downloads when it is saved nowhere else.
    @ObservationIgnored var finishedDownload: ((VideoItem) -> Void)?
    /// A download was deleted or cancelled: its video leaves Downloads.
    @ObservationIgnored var deletedDownload: ((VideoItem) -> Void)?

    nonisolated static func migrate(_ db: Database) throws {
        try db.execute(sql: "CREATE TABLE video_downloads(id TEXT PRIMARY KEY, payload BLOB NOT NULL, state TEXT NOT NULL, height INTEGER NOT NULL, bytes INTEGER NOT NULL, added_at REAL NOT NULL)")
    }

    init(database: DatabaseQueue? = nil, directory: URL? = nil, fetch: Fetch? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("VideoDownloads", isDirectory: true)
        self.fetch = fetch ?? Self.fetchFile
        if let database { attach(database) }
    }

    func attach(_ database: DatabaseQueue) {
        self.database = database
        reload()
    }

    func reload() {
        guard let database else { return }
        let decoder = JSONDecoder()
        entries = (try? database.read { db in
            try Row.fetchAll(db, sql: "SELECT payload, state, height, bytes, added_at FROM video_downloads ORDER BY added_at DESC").compactMap { row -> VideoDownload? in
                guard let item = try? decoder.decode(VideoItem.self, from: row["payload"] as Data) else { return nil }
                var state = VideoDownload.State(rawValue: row["state"]) ?? .failed
                // A fetch cut short by the app closing starts over; a file that has gone missing is no download.
                if state == .loading { state = .waiting }
                return VideoDownload(item: item, state: state, height: row["height"], bytes: row["bytes"], addedAt: Date(timeIntervalSince1970: row["added_at"]))
            }
        }) ?? []
        for index in entries.indices where entries[index].state == .done && !FileManager.default.fileExists(atPath: file(for: entries[index].item).path) {
            entries[index].state = .failed
        }
        index()
        if entries.contains(where: { $0.state == .waiting }) { run() }
    }

    private func index() { byID = Dictionary(entries.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first }) }

    // MARK: Reading

    func download(for item: VideoItem) -> VideoDownload? { byID[item.id].map { entries[$0] } }
    /// The chosen website's downloads, as Saved lists them.
    var shown: [VideoDownload] { entries.filter { VideoStore.shared.inScope($0.item) } }
    var finished: [VideoDownload] { entries.filter { $0.state == .done } }
    var totalBytes: Int64 { finished.reduce(0) { $0 + $1.bytes } }

    func file(for item: VideoItem) -> URL {
        let name = item.id.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : "_" }.joined()
        return directory.appendingPathComponent(name + ".mp4")
    }
    /// The kept file, when the video is fully on the device.
    func localFile(for item: VideoItem) -> URL? {
        guard download(for: item)?.state == .done else { return nil }
        let url = file(for: item)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
    /// Whether the video is whole on the device: Saved marks it, and it plays from the device.
    func isDownloaded(_ item: VideoItem) -> Bool { download(for: item)?.state == .done }
    /// How much of an unfinished download has come, 0...1; nil when none is under way.
    func unfinishedProgress(_ item: VideoItem) -> Double? {
        switch download(for: item)?.state {
        case .loading?: progress
        case .waiting?, .failed?: 0
        case .done?, nil: nil
        }
    }
    /// Whether an unfinished download stopped (failed) rather than running or waiting its turn.
    func isStalled(_ item: VideoItem) -> Bool { download(for: item)?.state == .failed }

    /// Ties the downloads to the library's Downloads folder: a finished download saved nowhere goes
    /// in, a deleted download comes out, and a video deleted from Downloads takes its download along.
    /// Downloads finished before the folder existed are brought in once.
    func connect(to store: VideoStore, defaults: UserDefaults = ContentPreferences.defaults) {
        store.isDownloaded = { [weak self] in self?.isDownloaded($0) ?? false }
        store.deleteDownload = { [weak self] in self?.remove($0) }
        finishedDownload = { [weak store] in store?.keepDownloaded($0) }
        deletedDownload = { [weak store] in store?.leaveDownloads($0) }
        store.adoptDownloads(finished.map(\.item), defaults: defaults)
    }

    // MARK: Changing

    /// Queues a video. One already kept or waiting is left as it is; a failed one is tried again.
    func add(_ item: VideoItem, at date: Date = Date()) {
        if let existing = download(for: item), existing.state != .failed { return }
        let item = VideoStore.shared.stamped(item)
        entries.removeAll { $0.id == item.id }
        entries.insert(VideoDownload(item: item, state: .waiting, height: 0, bytes: 0, addedAt: date), at: 0)
        index()
        persist(entries[0])
        VideoThumbnailCache.shared.keep(item)
        run()
    }

    func remove(_ item: VideoItem) {
        guard let existing = download(for: item) else { return }
        let wasLoading = existing.state == .loading
        entries.removeAll { $0.id == item.id }
        index()
        try? database?.write { try $0.execute(sql: "DELETE FROM video_downloads WHERE id = ?", arguments: [item.id]) }
        try? FileManager.default.removeItem(at: file(for: item))
        if wasLoading { worker?.cancel(); worker = nil; progress = 0; run() }
        deletedDownload?(existing.item)
    }

    func removeAll() {
        worker?.cancel(); worker = nil; progress = 0
        let removed = entries.map(\.item)
        defer { for item in removed { deletedDownload?(item) } }
        entries = []
        index()
        try? database?.write { try $0.execute(sql: "DELETE FROM video_downloads") }
        try? FileManager.default.removeItem(at: directory)
    }

    private func set(_ id: String, _ change: (inout VideoDownload) -> Void) {
        guard let index = byID[id] else { return }
        change(&entries[index])
        persist(entries[index])
    }

    private func persist(_ entry: VideoDownload) {
        let payload = (try? JSONEncoder().encode(entry.item)) ?? Data()
        try? database?.write {
            try $0.execute(sql: "INSERT OR REPLACE INTO video_downloads VALUES (?, ?, ?, ?, ?, ?)",
                           arguments: [entry.id, payload, entry.state.rawValue, entry.height, entry.bytes, entry.addedAt.timeIntervalSince1970])
        }
    }

    // MARK: Fetching

    /// The picture height to keep: the tallest file no taller than the limit, or the smallest there is.
    nonisolated static func pick(_ streams: [VideoStream], limit: Int) -> VideoStream? {
        let files = streams.filter { $0.kind == .mp4 }.sorted { $0.height > $1.height }
        return files.first { limit <= 0 || $0.height <= limit } ?? files.last
    }

    /// Fetches the waiting videos, oldest first, one after another.
    func run() {
        guard worker == nil else { return }
        worker = Task { [weak self] in
            while !Task.isCancelled, let self, let next = self.entries.last(where: { $0.state == .waiting }) {
                // On mobile data the list waits for Wi-Fi, unless Settings says otherwise.
                if VideoPreferences.downloadsOnWiFiOnly, VideoNetwork.shared.isExpensive { break }
                await self.fetchOne(next.item)
                try? await Task.sleep(for: self.pause)
            }
            self?.worker = nil
        }
    }

    private func fetchOne(_ item: VideoItem) async {
        set(item.id) { $0.state = .loading }
        progress = 0
        do {
            let detail = try await source.detail(key: item.key)
            guard let stream = Self.pick(try await source.files(detail), limit: VideoPreferences.downloadQuality) else { throw VideoError.unreadable }
            var request = URLRequest(url: stream.url)
            for (name, value) in source.playbackHeaders { request.setValue(value, forHTTPHeaderField: name) }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            var folder = directory; try? folder.setResourceValues(values)
            let bytes = try await fetch(request, file(for: item)) { [weak self] value in
                Task { @MainActor in self?.progress = value }
            }
            guard byID[item.id] != nil else { try? FileManager.default.removeItem(at: file(for: item)); return }
            set(item.id) { $0.state = .done; $0.height = stream.height; $0.bytes = bytes }
            // Kept with the page's tags, so a search of Saved finds it in Downloads.
            var kept = download(for: item)?.item ?? item
            if kept.tags == nil { kept.tags = detail.tags; kept.categories = detail.categories.map(\.name) }
            finishedDownload?(kept)
        } catch {
            if Task.isCancelled { return }
            set(item.id) { $0.state = .failed }
        }
        progress = 0
    }

    /// One plain download over one connection, moved into place when whole.
    private nonisolated static let fetchFile: Fetch = { request, destination, report in
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let observer = ProgressObserver(report)
        let (temporary, response) = try await session.download(for: request, delegate: observer)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            try? FileManager.default.removeItem(at: temporary)
            throw VideoError.http((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temporary, to: destination)
        return (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? Int64) ?? 0
    }

    private final class ProgressObserver: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let report: @Sendable (Double) -> Void
        private var observation: NSKeyValueObservation?
        init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }
        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            observation = task.progress.observe(\.fractionCompleted) { [report] progress, _ in report(progress.fractionCompleted) }
        }
    }
}

extension VideoPreferences {
    /// The tallest picture to keep offline.
    static var downloadQuality: Int {
        get { ContentPreferences.defaults.object(forKey: "video.download.quality") as? Int ?? 720 }
        set { ContentPreferences.defaults.set(newValue, forKey: "video.download.quality") }
    }
    static var downloadsOnWiFiOnly: Bool {
        get { ContentPreferences.defaults.object(forKey: "video.download.wifi") as? Bool ?? true }
        set { ContentPreferences.defaults.set(newValue, forKey: "video.download.wifi") }
    }
}
