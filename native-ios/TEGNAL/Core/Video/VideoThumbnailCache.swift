import UIKit
import CryptoKit

/// Pictures for video mode: list thumbnails, seek-bar sheets and people's pictures.
///
/// The website signs every picture address for about a day, so an address is only a way to fetch a
/// picture once. Pictures are kept by what they show (the video's id, or the address without its
/// signature), and a video in the library keeps its picture in a folder of its own that is never
/// cleared for space, so a saved video still has its picture next month.
actor VideoThumbnailCache {
    static let shared = VideoThumbnailCache()

    private nonisolated let memory: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 96 * 1024 * 1024
        cache.countLimit = 400
        return cache
    }()
    private var disk: BooruThumbnailDiskCache
    private nonisolated let keptDirectory: URL
    /// A load and the cells waiting for it; when every one has gone, it is cancelled.
    private struct Flight { let task: Task<UIImage?, Never>; var waiters: Set<UUID> }
    private var flights: [String: Flight] = [:]
    private let load: @Sendable (URL) async throws -> Data
    /// Six pictures at once, the newest first, so a long library scrolled far down shows what is on screen.
    private let gate = LoadGate(limit: 6)

    init(directory: URL? = nil, keptDirectory: URL? = nil, load: (@Sendable (URL) async throws -> Data)? = nil) {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        disk = BooruThumbnailDiskCache(directory: directory ?? caches.appendingPathComponent("VideoThumbnails", isDirectory: true),
                                       capacity: 192 * 1024 * 1024, fileExtension: "jpg")
        self.keptDirectory = keptDirectory ?? AppStorage.sharedContainerURL.appendingPathComponent("VideoPictures", isDirectory: true)
        if let load { self.load = load }
        else {
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil
            config.timeoutIntervalForRequest = 20
            config.httpMaximumConnectionsPerHost = 6
            let sessions = RoutedSessions(configuration: config, delegate: nil, mode: .video, guarded: true)
            self.load = { url in
                var request = URLRequest(url: url)
                request.setValue(VideoSources.current.playbackHeaders["Referer"], forHTTPHeaderField: "Referer")
                let (data, response) = try await sessions.data(for: request)
                guard (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true else { throw URLError(.badServerResponse) }
                return data
            }
        }
    }

    /// The website sends list pictures 320 wide; the same address answers for a sharper one.
    nonisolated static func sharp(_ url: URL) -> URL {
        let text = url.absoluteString
        guard let range = text.range(of: #"rs:fit:\d+:\d+"#, options: .regularExpression) else { return url }
        return URL(string: text.replacingCharacters(in: range, with: "rs:fit:640:360")) ?? url
    }

    /// What a picture address shows, whatever it is signed with today.
    nonisolated static func key(for url: URL) -> String {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.query = nil
        return components?.string ?? url.absoluteString
    }

    private nonisolated func keptFile(_ key: String) -> URL {
        keptDirectory.appendingPathComponent(SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined() + ".jpg")
    }

    /// A picture already in memory, for drawing a cell without a flash.
    nonisolated func cached(_ item: VideoItem) -> UIImage? { memory.object(forKey: item.id as NSString) }
    nonisolated func cached(_ url: URL) -> UIImage? { memory.object(forKey: Self.key(for: url) as NSString) }

    func image(for item: VideoItem) async -> UIImage? {
        let image = await picture(for: item)
        // A library video whose picture had only reached the cache (one synced from another device,
        // or saved before pictures were kept) keeps it now.
        if image != nil, let holds, await holds(item) { keepFromDisk(item) }
        return image
    }

    private func picture(for item: VideoItem) async -> UIImage? {
        guard let url = item.thumbnailURL else { return await image(key: item.id, url: nil) }
        let sharp = Self.sharp(url)
        if let image = await image(key: item.id, url: sharp) { return image }
        // Some picture hosts sign the size too and refuse another; the size the list gave still loads.
        if sharp != url, let image = await image(key: item.id, url: url) { return image }
        guard !Task.isCancelled else { return nil }
        return await refreshed(item)
    }

    /// Whether a video is in the library, watched or waiting, so its picture is kept.
    private var holds: (@Sendable (VideoItem) async -> Bool)?
    func setHolds(_ holds: (@Sendable (VideoItem) async -> Bool)?) { self.holds = holds }

    private func keepFromDisk(_ item: VideoItem) {
        let file = keptFile(item.id)
        guard !FileManager.default.fileExists(atPath: file.path), let data = disk.read(item.id) else { return }
        try? FileManager.default.createDirectory(at: keptDirectory, withIntermediateDirectories: true)
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Asks for a video's picture address again. A library that came from iCloud or a backup holds
    /// addresses signed on another day, which no longer answer; the video's own page has today's.
    private var refresh: (@Sendable (VideoItem) async -> URL?)?
    private var refreshTried: Set<String> = []
    private var refreshQueue: Task<Void, Never>?
    /// Pages read for pictures in one run of the app, so a large library never reads the website in
    /// bulk; the limit follows other apps for this website. Pages are read one at a time, only for
    /// cells still on screen when their turn comes, and a picture found this way is kept for good.
    static let refreshLimit = 40
    /// Cells that left the screen before their page was read; their turn is skipped.
    private var abandoned: Set<String> = []

    func setRefresh(_ refresh: (@Sendable (VideoItem) async -> URL?)?) { self.refresh = refresh }

    private func refreshed(_ item: VideoItem) async -> UIImage? {
        guard let refresh, item.thumbnailURL?.scheme != "fixture", refreshTried.count < Self.refreshLimit, refreshTried.insert(item.id).inserted else { return nil }
        // One page at a time, each after the last.
        let previous = refreshQueue
        abandoned.remove(item.id)
        let work = Task<UIImage?, Never> {
            await previous?.value
            guard await !self.takeAbandoned(item.id) else { return nil }
            guard let url = await refresh(item) else { return nil }
            if let image = await self.image(key: item.id, url: Self.sharp(url)) { return image }
            return await self.image(key: item.id, url: url)
        }
        refreshQueue = Task { _ = await work.value }
        let id = item.id
        let image = await withTaskCancellationHandler { await work.value } onCancel: { Task { await self.abandon(id) } }
        if image != nil, let data = disk.read(item.id) {
            // Kept for good, as a library video's picture is.
            try? FileManager.default.createDirectory(at: keptDirectory, withIntermediateDirectories: true)
            try? data.write(to: keptFile(item.id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        return image
    }

    private func abandon(_ id: String) { abandoned.insert(id) }
    /// A cell gone before its page was read gives its turn up, and may ask again when it returns.
    private func takeAbandoned(_ id: String) -> Bool {
        guard abandoned.remove(id) != nil else { return false }
        refreshTried.remove(id)
        return true
    }

    func image(url: URL) async -> UIImage? {
        await image(key: Self.key(for: url), url: url)
    }

    private func image(key: String, url: URL?) async -> UIImage? {
        if let image = memory.object(forKey: key as NSString) { return image }
        if flights[key] == nil {
            let stored = (try? Data(contentsOf: keptFile(key))) ?? disk.read(key)
            let load = load, gate = gate
            let task = Task<UIImage?, Never>.detached(priority: .userInitiated) {
                if let stored, let image = Self.decode(stored) { return image }
                guard let url else { return nil }
                #if DEBUG
                if url.scheme == "fixture" { return VideoUITestSupport.picture(url) }
                if let data = Showcase.data(url) { return Self.decode(data) }
                #endif
                guard let data = try? await gate.run({ try await load(url) }), let image = Self.decode(data) else { return nil }
                await self.store(data, key: key)
                return image
            }
            flights[key] = Flight(task: task, waiters: [])
        }
        let waiter = UUID()
        flights[key]?.waiters.insert(waiter)
        guard let task = flights[key]?.task else { return nil }
        let image = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { await self.leave(key, waiter) }
        }
        leave(key, waiter)
        if let image { memory.setObject(image, forKey: key as NSString, cost: Int(image.size.width * image.size.height * image.scale * image.scale * 4)) }
        return image
    }

    /// A cell stops waiting. The last one to go cancels a load no one still wants.
    private func leave(_ key: String, _ waiter: UUID) {
        guard var flight = flights[key], flight.waiters.remove(waiter) != nil else { return }
        if flight.waiters.isEmpty { flights[key] = nil; flight.task.cancel() } else { flights[key] = flight }
    }

    private func store(_ data: Data, key: String) { disk.write(data, key: key) }

    private nonisolated static func decode(_ data: Data) -> UIImage? {
        // Decoded here, off the main thread, so a scrolling list never waits for it.
        UIImage(data: data)?.preparingForDisplay()
    }

    /// Keeps a library video's picture for good. Called whenever a video enters the library.
    nonisolated func keep(_ item: VideoItem) {
        Task.detached(priority: .utility) { await self.keepNow(item) }
    }

    private func keepNow(_ item: VideoItem) async {
        let file = keptFile(item.id)
        guard !FileManager.default.fileExists(atPath: file.path) else { return }
        var data = disk.read(item.id)
        if data == nil, let url = item.thumbnailURL, url.scheme != "fixture" {
            data = try? await load(Self.sharp(url))
            if data.flatMap(Self.decode) == nil { data = try? await load(url) }
        }
        guard let data, Self.decode(data) != nil else { return }
        try? FileManager.default.createDirectory(at: keptDirectory, withIntermediateDirectories: true)
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    nonisolated func release(_ item: VideoItem) {
        let file = keptFile(item.id)
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: file) }
    }

    func clear() {
        memory.removeAllObjects()
        try? FileManager.default.removeItem(at: disk.directory)
        disk = BooruThumbnailDiskCache(directory: disk.directory, capacity: disk.capacity, fileExtension: "jpg")
    }
}
