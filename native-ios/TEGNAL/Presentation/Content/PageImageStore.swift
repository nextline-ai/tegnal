import UIKit
import ImageIO

/// Limit CPU-heavy ImageIO work across every reader/feed store. Cancelling a
/// waiter removes queued work; an already running decode keeps its slot until
/// ImageIO returns, so rapid scrolling cannot bypass the limit.
actor PageImageDecodeQueue {
    static let shared = PageImageDecodeQueue()
    private let limit: Int
    private var active = Set<UUID>()
    private var waitingOrder: [UUID] = []
    private var waiting: [UUID: CheckedContinuation<Void, Error>] = [:]

    init(limit: Int = 2) { self.limit = max(1, limit) }

    func perform<Value: Sendable>(_ operation: @escaping @Sendable () throws -> Value) async throws -> Value {
        let id = UUID()
        try await acquire(id)
        defer { release(id) }
        try Task.checkCancellation()
        let task = Task.detached(priority: Task.currentPriority) {
            try Task.checkCancellation()
            return try operation()
        }
        return try await withTaskCancellationHandler {
            let value = try await task.value
            try Task.checkCancellation()
            return value
        } onCancel: { task.cancel() }
    }

    private func acquire(_ id: UUID) async throws {
        try Task.checkCancellation()
        if active.count < limit { active.insert(id); return }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()); return }
                waitingOrder.append(id)
                waiting[id] = continuation
            }
        } onCancel: { Task { await self.cancelWaiting(id) } }
    }

    private func cancelWaiting(_ id: UUID) {
        guard let continuation = waiting.removeValue(forKey: id) else { return }
        waitingOrder.removeAll { $0 == id }
        continuation.resume(throwing: CancellationError())
    }

    private func release(_ id: UUID) {
        guard active.remove(id) != nil else { return }
        while !waitingOrder.isEmpty {
            let next = waitingOrder.removeFirst()
            guard let continuation = waiting.removeValue(forKey: next) else { continue }
            active.insert(next)
            continuation.resume()
            break
        }
    }
}

actor PageImageStore {
    private let source: any ContentProviding
    private let allowsPrefetch: @Sendable () -> Bool
    // NSCache supports concurrent access; synchronous reads never touch actor state.
    private nonisolated(unsafe) let cache = NSCache<NSString, UIImage>()
    private var disk: BooruThumbnailDiskCache
    /// The app-wide page cache, used by every store that keeps pages in the default place.
    private let sharedDisk: ComicsPageDiskCache?
    private struct Flight {
        let id: UUID
        let task: Task<UIImage, Error>
        var waiters: Set<UUID>
    }
    private var flights: [String: Flight] = [:]

    private static var isTesting: Bool {
        #if DEBUG
        // UI-test app processes do not load XCTest. Their synthetic hashes are
        // reused by different page fixtures and must never share persistent bytes.
        if ContentUITestSupport.enabled { return true }
        #endif
        return ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || NSClassFromString("XCTestCase") != nil
    }

    init(source: any ContentProviding, diskDirectory: URL? = nil, diskCapacity: Int = 512 * 1024 * 1024,
         allowsPrefetch: @escaping @Sendable () -> Bool = {
             let process = ProcessInfo.processInfo
             return !process.isLowPowerModeEnabled && process.thermalState != .serious && process.thermalState != .critical
         }) {
        self.source = source
        self.allowsPrefetch = allowsPrefetch
        let shared = diskDirectory == nil && diskCapacity > 0 && !Self.isTesting
        sharedDisk = shared ? ComicsPageDiskCache.shared : nil
        let capacity = !shared && diskCapacity > 0 && (diskDirectory != nil || !Self.isTesting) ? diskCapacity : 0
        let dir = diskDirectory ?? ComicsPageDiskCache.directory
        self.disk = BooruThumbnailDiskCache(directory: dir, capacity: capacity, fileExtension: "page")
        cache.totalCostLimit = 192 * 1024 * 1024
        cache.countLimit = 128
    }

    nonisolated func cachedImage(hash: String, thumbnail: Bool = false) -> UIImage? {
        let key = "\(hash):\(thumbnail)" as NSString
        return cache.object(forKey: key)
    }

    func load(_ page: GalleryPage, galleryID: Int64, thumbnail: Bool = false) async throws -> UIImage {
        try Task.checkCancellation()
        let key = "\(page.hash):\(thumbnail)"
        if let image = cache.object(forKey: key as NSString) { return image }
        let waiter = UUID()
        let task: Task<UIImage, Error>
        if var flight = flights[key] {
            flight.waiters.insert(waiter)
            flights[key] = flight
            task = flight.task
        } else {
            let source = source
            let flightID = UUID()
            task = Task.detached(priority: Task.currentPriority) {
                try Task.checkCancellation()
                let cachedData = await self.diskData(key)
                try Task.checkCancellation()
                if let data = cachedData, let image = try await PageImageDecodeQueue.shared.perform({ Self.decode(data, thumbnail: thumbnail) }) {
                    try Task.checkCancellation()
                    await self.store(image, data: nil, key: key, flightID: flightID)
                    return image
                }
                try Task.checkCancellation()
                let data = try await source.image(page, galleryID: galleryID, thumbnail: thumbnail)
                try Task.checkCancellation()
                guard let image = try await PageImageDecodeQueue.shared.perform({ Self.decode(data, thumbnail: thumbnail) }) else { throw ContentError.unsupportedFormat }
                try Task.checkCancellation()
                await self.store(image, data: data, key: key, flightID: flightID)
                return image
            }
            flights[key] = Flight(id: flightID, task: task, waiters: [waiter])
        }
        return try await withTaskCancellationHandler {
            defer { release(key, waiter: waiter) }
            let image = try await task.value
            try Task.checkCancellation()
            return image
        } onCancel: { Task { await self.release(key, waiter: waiter) } }
    }

    private func diskData(_ key: String) async -> Data? {
        guard !Task.isCancelled else { return nil }
        if let sharedDisk { return await sharedDisk.read(key) }
        return disk.capacity > 0 ? disk.read(key) : nil
    }

    private func diskWrite(_ data: Data, key: String) async {
        // Pages of a folder on this device are read from it again, never copied into the cache.
        if key.hasPrefix("local:") { return }
        if let sharedDisk { await sharedDisk.write(data, key: key) }
        else if disk.capacity > 0 { disk.write(data, key: key) }
    }

    private nonisolated static func decode(_ data: Data, thumbnail: Bool) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: thumbnail ? 480 : 3000,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    /// Persist once per shared request, regardless of how many visible/prefetch callers await it.
    private func store(_ image: UIImage, data: Data?, key: String, flightID: UUID) async {
        guard flights[key]?.id == flightID, !Task.isCancelled else { return }
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        cache.setObject(image, forKey: key as NSString, cost: cost)
        if let data { await diskWrite(data, key: key) }
    }

    /// Decode the original at a higher bounded resolution only for zoom OCR; never OCR translated pixels.
    /// With Censor on, the covered page is read instead, so recognition never sees what Censor covers.
    func translationCrop(_ page: GalleryPage, galleryID: Int64, rect: CGRect) async throws -> UIImage {
        let censor = CensorSettings.loadIfEnabled()
        let data: Data
        if censor.enabled { data = try await censoredData(page, galleryID: galleryID, settings: censor).data }
        else { data = try await originalData(page, galleryID: galleryID) }
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw ContentError.unsupportedFormat }
        return try ReaderTranslationImage.decode(source: source, rect: rect)
    }

    /// The full page's bytes as the website sent them, from the page cache when it has them.
    private func originalData(_ page: GalleryPage, galleryID: Int64) async throws -> Data {
        let key = "\(page.hash):false"
        if let cached = await diskData(key) { return cached }
        let downloaded = try await source.image(page, galleryID: galleryID, thumbnail: false)
        await diskWrite(downloaded, key: key)
        return downloaded
    }

    // MARK: Censor

    /// The name Censor keeps a page's covered copy under; the key adds the models and the recipe, so a change covers again.
    nonisolated static func censorKey(hash: String, galleryID: Int64, settings: CensorSettings) -> String {
        CensorEngine.shared.key("comics-page:\(galleryID):\(hash)", settings: settings)
    }

    /// A covered page already decoded, without waiting.
    nonisolated func cachedCensored(hash: String, galleryID: Int64, settings: CensorSettings) -> UIImage? {
        cache.object(forKey: ("censor|" + Self.censorKey(hash: hash, galleryID: galleryID, settings: settings)) as NSString)
    }

    /// The page checked and covered by Censor: what the reader, translation and text recognition see while Censor is on.
    /// Throws (a `CensorError` among others) when it could not be checked; the original is never handed out instead.
    func censored(_ page: GalleryPage, galleryID: Int64, settings: CensorSettings) async throws -> UIImage {
        let key = Self.censorKey(hash: page.hash, galleryID: galleryID, settings: settings)
        if let done = cache.object(forKey: ("censor|" + key) as NSString) { return done }
        let result = try await censoredData(page, galleryID: galleryID, settings: settings)
        try Task.checkCancellation()
        guard let image = try await PageImageDecodeQueue.shared.perform({ Self.decode(result.data, thumbnail: false) }) else { throw CensorError.unreadableImage }
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        cache.setObject(image, forKey: ("censor|" + key) as NSString, cost: cost)
        return image
    }

    /// The full page as the reader shows it now: covered while Censor is on, the original otherwise.
    func displayed(_ page: GalleryPage, galleryID: Int64) async throws -> UIImage {
        let censor = CensorSettings.loadIfEnabled()
        return censor.enabled ? try await censored(page, galleryID: galleryID, settings: censor) : try await load(page, galleryID: galleryID)
    }

    private func censoredData(_ page: GalleryPage, galleryID: Int64, settings: CensorSettings) async throws -> CensoredImage {
        let key = Self.censorKey(hash: page.hash, galleryID: galleryID, settings: settings)
        return try await CensorEngine.shared.censored(key: key, settings: settings) { [self] in
            try await originalData(page, galleryID: galleryID)
        }
    }

    private func release(_ key: String, waiter: UUID) {
        guard var flight = flights[key], flight.waiters.remove(waiter) != nil else { return }
        if flight.waiters.isEmpty { flight.task.cancel(); flights.removeValue(forKey: key) }
        else { flights[key] = flight }
    }

    #if DEBUG
    func consumerCount(hash: String, thumbnail: Bool = false) -> Int {
        flights["\(hash):\(thumbnail)"]?.waiters.count ?? 0
    }
    #endif

    var canPrefetch: Bool { allowsPrefetch() }

    /// Current and adjacent/next pages are speculatively downloaded in parallel and cancel on navigation.
    func prefetch(_ gallery: NativeGallery, current: Int, count: Int, visibleCount: Int = 1) async {
        guard !Task.isCancelled, allowsPrefetch() else { return }
        let indices = Self.prefetchIndices(total: gallery.pages.count, current: current, count: count, visibleCount: visibleCount)

        await withTaskGroup(of: Void.self) { group in
            var iterator = indices.makeIterator()
            func enqueue(_ index: Int) {
                group.addTask(priority: .utility) { _ = try? await self.load(gallery.pages[index], galleryID: gallery.id) }
            }
            for _ in 0..<3 { if let index = iterator.next() { enqueue(index) } }
            while await group.next() != nil {
                if Task.isCancelled { group.cancelAll(); break }
                if let index = iterator.next() { enqueue(index) }
            }
        }
    }

    nonisolated static func prefetchIndices(total: Int, current: Int, count: Int, visibleCount: Int = 1) -> [Int] {
        guard current >= 0, current < total, count > 0 else { return [] }
        let start = current + min(ReaderLayout.count(visibleCount), total - current)
        let end = start + min(count, total - start)
        var indices = [current] + Array(start..<end)
        if current > 0 { indices.append(current - 1) }
        return indices
    }
}

/// The reader owns a rolling window, rather than cancelling a whole task group
/// on every turn. Downloads shared by the old/new windows survive the handoff.
@MainActor final class ReaderPagePrefetcher {
    private struct Job { let id: UUID; let task: Task<Void, Never> }
    private var jobs: [Int: Job] = [:]
    private var finished = Set<Int>()
    private var window: [Int] = []
    private var visible: [Int] = []
    private var gallery: NativeGallery?
    private var images: PageImageStore?
    private var generation = UUID()
    private let limit = 3

    func update(gallery: NativeGallery, images: PageImageStore, current: Int, count: Int, visibleCount: Int = 1) {
        guard count > 0, gallery.pages.indices.contains(current) else { cancel(); return }
        if self.gallery?.id != gallery.id || self.images !== images { cancel() }
        self.gallery = gallery; self.images = images
        visible = Array(current..<min(gallery.pages.count, current + ReaderLayout.count(visibleCount)))
        window = visible + PageImageStore.prefetchIndices(total: gallery.pages.count, current: current, count: count, visibleCount: visibleCount)
            .filter { !visible.contains($0) }
        let wanted = Set(window)
        for index in jobs.keys.filter({ !wanted.contains($0) }) { jobs.removeValue(forKey: index)?.task.cancel() }
        finished.formIntersection(wanted)
        // A visible page evicted under memory pressure can be requested again.
        // Completed speculation stays bounded instead of cycling evicted pages.
        for index in visible where images.cachedImage(hash: gallery.pages[index].hash) == nil { finished.remove(index) }
        fill()
    }

    func cancel() {
        generation = UUID()
        for job in jobs.values { job.task.cancel() }
        jobs.removeAll(); finished.removeAll(); window = []; visible = []
        gallery = nil; images = nil
    }

    private func fill() {
        guard let gallery, let images else { return }
        for index in visible where jobs[index] == nil && !finished.contains(index)
            && images.cachedImage(hash: gallery.pages[index].hash) == nil {
            start(index, gallery: gallery, images: images, priority: .userInitiated)
        }
        // Give every page in the visible spread the network/decode slots first.
        guard visible.allSatisfy({ images.cachedImage(hash: gallery.pages[$0].hash) != nil }) else { return }
        for index in window where !visible.contains(index) && jobs.count < limit {
            guard jobs[index] == nil, !finished.contains(index), images.cachedImage(hash: gallery.pages[index].hash) == nil else { continue }
            start(index, gallery: gallery, images: images, priority: .utility)
        }
    }

    private func start(_ index: Int, gallery: NativeGallery, images: PageImageStore, priority: TaskPriority) {
        let id = UUID(), token = generation
        let task = Task(priority: priority) { [weak self] in
            _ = try? await images.load(gallery.pages[index], galleryID: gallery.id)
            // With Censor on, a page ahead is covered too, so it is ready when the reader gets there.
            let censor = CensorSettings.loadIfEnabled()
            if censor.enabled, priority != .userInitiated, !Task.isCancelled {
                _ = try? await images.censored(gallery.pages[index], galleryID: gallery.id, settings: censor)
            }
            guard !Task.isCancelled else { return }
            self?.complete(index, id: id, generation: token)
        }
        jobs[index] = Job(id: id, task: task)
    }

    private func complete(_ index: Int, id: UUID, generation token: UUID) {
        guard generation == token, jobs[index]?.id == id else { return }
        jobs[index] = nil; finished.insert(index)
        fill()
    }
}
