import SwiftUI
import WebKit
import ImageIO
import CryptoKit
import UniformTypeIdentifiers

/// NSCache synchronizes lookup/insert/removal internally. Configuration stays
/// immutable after initialization, so cells can safely read completed images.
private final class BooruThumbnailMemoryCache: @unchecked Sendable {
    private let images = NSCache<NSString, UIImage>()
    private let lock = NSLock()
    private var cleared = 0
    init(capacity: Int = 128 * 1024 * 1024, countLimit: Int = 256) {
        images.totalCostLimit = capacity
        images.countLimit = countLimit
    }
    func object(forKey key: NSString) -> UIImage? { images.object(forKey: key) }
    func setObject(_ image: UIImage, forKey key: NSString, cost: Int) { images.setObject(image, forKey: key, cost: cost) }
    /// How many times it was emptied; work started before the last emptying keeps nothing.
    var epoch: Int { lock.withLock { cleared } }
    func setObject(_ image: UIImage, forKey key: NSString, cost: Int, epoch: Int) {
        lock.withLock { if epoch == cleared { images.setObject(image, forKey: key, cost: cost) } }
    }
    func removeAllObjects() { lock.withLock { cleared += 1; images.removeAllObjects() } }
}

/// Work started once per key while it runs; a second ask joins the running one.
private final class OnceWork: @unchecked Sendable {
    private let lock = NSLock()
    private var running: [String: Task<Void, Never>] = [:]
    func start(_ key: String, _ work: @escaping @Sendable () -> Void) -> Task<Void, Never> {
        lock.withLock {
            if let task = running[key] { return task }
            let task = Task.detached(priority: .utility) { [weak self] in
                work()
                self?.lock.withLock { _ = self?.running.removeValue(forKey: key) }
            }
            running[key] = task
            return task
        }
    }
}

actor BooruThumbnailCache {
    static let shared = BooruThumbnailCache()
    private let cache = BooruThumbnailMemoryCache()
    private var disk: BooruThumbnailDiskCache
    /// A download and the cells waiting for it; when every one has gone, it is cancelled.
    private struct Flight { let task: Task<UIImage, Error>; var waiters: Set<UUID> }
    private var inFlight: [String: Flight] = [:]
    /// Sixteen downloads at once, the newest first, so the cells on screen come before ones scrolled
    /// past. A website hears from the app no faster than `SiteCooldown` paces it (16 a second); this
    /// only bounds how many wait on the network together. At six, a first screen of 30 thumbnails
    /// took five round trips on a 200 ms network; at sixteen it takes two.
    static let concurrentDownloads = 16
    private let gate = LoadGate(limit: concurrentDownloads)
    /// Saved images keep their thumbnail here for good, never cleared for space. Out of iCloud backup:
    /// it can be downloaded again, it just should not have to be.
    private nonisolated let keptDirectory: URL
    /// Whether an image is saved, so its thumbnail is kept. Set once the library is open.
    private var isSaved: @Sendable (String, Int64) -> Bool = { _, _ in false }
    func setSaved(_ isSaved: @escaping @Sendable (String, Int64) -> Bool) { self.isSaved = isSaved }
    private var prefetchQueue: [(key: String, url: URL, server: BooruServer)] = []
    private var prefetchKeys = Set<String>()
    private var prefetchWorkers: [UUID: Task<Void, Never>] = [:]
    private var prefetchGeneration = UUID()
    private var generation = UUID()
    private let loadData: (@Sendable (URL, BooruServer) async throws -> Data)?
    private let session: RoutedSessions = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        return RoutedSessions(configuration: config, delegate: BooruRedirectPolicy(publicMedia: true), mode: .image, guarded: true)
    }()
    func clear() {
        generation = UUID(); inFlight.values.forEach { $0.task.cancel() }; inFlight = [:]
        cancelPrefetch()
        cache.removeAllObjects(); disk.clear()
    }
    init(directory: URL = BooruThumbnailDiskCache.defaultDirectory, diskCapacity: Int = 256 * 1024 * 1024,
         keptDirectory: URL? = nil, loadData: (@Sendable (URL, BooruServer) async throws -> Data)? = nil) {
        disk = .init(directory: directory, capacity: diskCapacity); self.loadData = loadData
        self.keptDirectory = keptDirectory ?? AppStorage.sharedContainerURL.appendingPathComponent("BooruPictures", isDirectory: true)
    }

    /// A saved image's kept thumbnail, named by the server and the image, not its address.
    private nonisolated func keptFile(_ post: BooruPost) -> URL {
        keptDirectory.appendingPathComponent(SHA256.hash(data: Data("\(post.serverID):\(post.postID)".utf8)).map { String(format: "%02x", $0) }.joined() + ".img")
    }

    private func keep(_ data: Data, for post: BooruPost) {
        let file = keptFile(post)
        guard !FileManager.default.fileExists(atPath: file.path) else { return }
        if !FileManager.default.fileExists(atPath: keptDirectory.path) {
            try? FileManager.default.createDirectory(at: keptDirectory, withIntermediateDirectories: true)
            var folder = keptDirectory
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
        }
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Removes kept thumbnails of images no longer saved, however they left (a folder deleted, a
    /// change from another device). `saved` holds "server:image" names, as the library writes them.
    nonisolated func pruneKept(saved: Set<String>) {
        let directory = keptDirectory
        Task.detached(priority: .utility) {
            let keep = Set(saved.map { SHA256.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined() + ".img" })
            for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] where !keep.contains(name) {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
        }
    }

    /// Lets go of a kept thumbnail when its image leaves the library.
    nonisolated func release(_ post: BooruPost) {
        let file = keptFile(post)
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: file) }
    }
    nonisolated func cachedImage(url: URL, server: BooruServer) -> UIImage? {
        cache.object(forKey: Self.key(url, server) as NSString)
    }
    nonisolated func prefetch(_ items: [(URL, BooruServer)]) {
        guard !items.isEmpty else { return }
        Task(priority: .utility) { await enqueuePrefetch(items) }
    }
    func cancelPrefetch() {
        prefetchGeneration = UUID()
        // Shared image loads can still serve a visible cell. Keep their worker
        // slots occupied until completion, even when this lookahead is canceled.
        prefetchWorkers.values.forEach { $0.cancel() }
        prefetchQueue = []; prefetchKeys = []
    }
    private func enqueuePrefetch(_ items: [(URL, BooruServer)]) {
        for (url, server) in items {
            let key = cacheKey(url, server)
            guard cache.object(forKey: key as NSString) == nil, inFlight[key] == nil,
                  prefetchKeys.insert(key).inserted else { continue }
            prefetchQueue.append((key, url, server))
        }
        // A fast fling replaces obsolete lookahead instead of starting a new
        // four-worker group for every appearing cell.
        while prefetchQueue.count > 24 {
            prefetchKeys.remove(prefetchQueue.removeFirst().key)
        }
        startPrefetchWorkers()
    }
    private func startPrefetchWorkers() {
        while prefetchWorkers.count < 2, !prefetchQueue.isEmpty {
            let item = prefetchQueue.removeFirst(), id = UUID(), captured = prefetchGeneration
            prefetchWorkers[id] = Task(priority: .utility) {
                _ = try? await image(url: item.url, server: item.server)
                if captured == prefetchGeneration { prefetchKeys.remove(item.key) }
                prefetchWorkers[id] = nil
                startPrefetchWorkers()
            }
        }
    }
    private func cacheKey(_ url: URL, _ server: BooruServer) -> String { Self.key(url, server) }
    /// The prefix names the decode size, so covers saved at the earlier, smaller size are not reused.
    private nonisolated static func key(_ url: URL, _ server: BooruServer) -> String {
        "v2:" + server.canonicalAddress + ":" + server.id + ":" + url.absoluteString
    }
    func translationImage(post: BooruPost, server: BooruServer, rect: CGRect) async throws -> UIImage {
        #if DEBUG
        if BooruUITestSupport.enabled {
            return await MainActor.run {
                UIGraphicsImageRenderer(size: CGSize(width: 800, height: 1000)).image { context in
                    UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 800, height: 1000))
                    ("今日はいい天気です。\n\n一緒に公園に行きましょう。" as NSString).draw(in: CGRect(x: 50, y: 100, width: 700, height: 800), withAttributes: [.font: UIFont.systemFont(ofSize: 42), .foregroundColor: UIColor.black])
                }
            }
        }
        #endif
        guard let url = post.viewerURL(original: true) else { throw BooruError.invalidResponse }
        let data = try await BooruViewerImageCache.shared.data(url: url, server: server)
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { throw BooruError.invalidResponse }
        return try ReaderTranslationImage.decode(source: source, rect: rect)
    }
    /// `post` names the image, so a saved one keeps its thumbnail for good.
    func image(url: URL, server: BooruServer, post: BooruPost? = nil) async throws -> UIImage {
        let key = cacheKey(url, server)
        let kept = post.flatMap { isSaved($0.serverID, $0.postID) ? $0 : nil }
        if let image = cache.object(forKey: key as NSString) {
            if let kept, !FileManager.default.fileExists(atPath: keptFile(kept).path), let data = disk.read(key) { keep(data, for: kept) }
            return image
        }
        for (data, fromKept) in [(kept.flatMap { try? Data(contentsOf: keptFile($0)) }, true), (disk.read(key), false)] {
            guard let data else { continue }
            if let image = await Self.decoded(data) {
                cache.setObject(image, forKey: key as NSString, cost: image.cgImage.map { $0.bytesPerRow * $0.height } ?? data.count)
                if !fromKept, let kept { keep(data, for: kept) }
                return image
            }
            if !fromKept { disk.remove(key) }
        }
        if inFlight[key] == nil {
            let captured = generation, gate = gate
            // A shared load survives cell reuse and feeds both memory and disk caches.
            let task = Task<UIImage, Error> {
                let (source, file) = try await gate.run { try await self.imageSource(url, server: server) }
                defer { if let file { try? FileManager.default.removeItem(at: file) } }
                try Task.checkCancellation()
                let rendered = await Self.rendered(source)
                guard captured == generation, let (image, encoded) = rendered, let cgImage = image.cgImage else { throw BooruError.invalidResponse }
                cache.setObject(image, forKey: key as NSString, cost: cgImage.bytesPerRow * cgImage.height)
                if let data = encoded {
                    disk.write(data, key: key)
                    if let kept { keep(data, for: kept) }
                }
                return image
            }
            inFlight[key] = Flight(task: task, waiters: [])
        }
        let waiter = UUID()
        inFlight[key]?.waiters.insert(waiter)
        guard let task = inFlight[key]?.task else { throw CancellationError() }
        return try await withTaskCancellationHandler {
            defer { leave(key, waiter) }
            return try await task.value
        } onCancel: {
            Task { await self.leave(key, waiter) }
        }
    }

    /// A cell stops waiting. The last one to go cancels a download no one still wants.
    private func leave(_ key: String, _ waiter: UUID) {
        guard var flight = inFlight[key], flight.waiters.remove(waiter) != nil else { return }
        if flight.waiters.isEmpty { inFlight[key] = nil; flight.task.cancel() } else { inFlight[key] = flight }
    }

    /// Pixels kept on the shorter side, and the most kept on the longer one.
    static let thumbnailShortSide = 720, thumbnailLongSide = 2048

    /// The decode size for an image of this size: the shorter side keeps about 720 pixels, so
    /// a tall or wide image cropped to fill a cell stays sharp. Never larger than the file.
    static func thumbnailPixelSize(width: Int, height: Int) -> Int {
        let long = max(width, height), short = max(1, min(width, height))
        let scale = min(1, Double(thumbnailShortSide) / Double(short), Double(thumbnailLongSide) / Double(long))
        return max(1, Int((Double(long) * scale).rounded()))
    }

    /// Decoding and encoding run beside the cache, not on it: on the cache they took turns, one
    /// picture at a time, while the cells behind waited even for pictures already on disk.
    private nonisolated static func decoded(_ data: Data) async -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return thumbnail(source)
    }
    private nonisolated static func rendered(_ source: CGImageSource) async -> (UIImage, Data?)? {
        guard let image = thumbnail(source), let cgImage = image.cgImage else { return nil }
        return (image, encoded(image, cgImage))
    }

    private nonisolated static func thumbnail(_ source: CGImageSource) -> UIImage? {
        var longSide = thumbnailShortSide
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
           width > 0, height > 0 {
            longSide = thumbnailPixelSize(width: width, height: height)
        }
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: longSide, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
        // Disk hits must be decoded off the main actor too; UIImage(data:)
        // leaves that work until SwiftUI first draws the cell.
        return UIImage(cgImage: image)
    }

    /// Opaque covers go to disk as JPEG, which stays small at the larger decode size.
    private nonisolated static func encoded(_ image: UIImage, _ cgImage: CGImage) -> Data? {
        switch cgImage.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return image.jpegData(compressionQuality: 0.9)
        default: return image.pngData()
        }
    }

    private func imageSource(_ url: URL, server: BooruServer) async throws -> (CGImageSource, URL?) {
        #if DEBUG
        if let data = Showcase.data(url), let source = CGImageSourceCreateWithData(data as CFData, nil) { return (source, nil) }
        #endif
        if let loadData {
            let data = try await loadData(url, server)
            guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { throw BooruError.invalidResponse }
            return (source, nil)
        }
        // An image in a connected folder is read where it is.
        if server.isLocalFolder {
            guard let file = LocalFolders.file(for: url),
                  let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { throw BooruError.invalidResponse }
            return (source, nil)
        }
        let request = await BooruBrowserSession.prepare(URLRequest(url: url), server: server)
        do {
            let (file, response) = try await session.download(for: request)
            do {
                try Task.checkCancellation()
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                      let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { throw BooruError.invalidResponse }
                return (source, file)
            } catch { try? FileManager.default.removeItem(at: file); throw error }
        } catch {
            try Task.checkCancellation()
            // A website that is paused is not asked another way: sending every waiting thumbnail
            // through the validation browser instead jammed the main thread and froze scrolling.
            guard !(error is SiteCooldown.Refusing), await BooruWebTransport.hasSession(for: server) else { throw error }
            let data = try await BooruWebTransport.imageData(url: url, server: server)
            guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { throw BooruError.invalidResponse }
            return (source, nil)
        }
    }
}

struct BooruThumbnail: View {
    let post: BooruPost
    let server: BooruServer
    @State private var image: UIImage?
    @State private var failed = false
    @State private var retry = 0
    @SwiftUI.AppStorage("booru.fitThumbnails", store: ReaderPreferences.booruDefaults) private var fitThumbnails = false
    /// Settings → Appearance → Thumbnail Quality picks which of the site's sizes the cell loads.
    @SwiftUI.AppStorage(BooruImageQuality.thumbnailKey, store: ReaderPreferences.booruDefaults) private var quality = BooruImageQuality.automatic
    private var url: URL? { post.thumbnailURL(quality) }
    /// With Censor on, every thumbnail shows only a strong blur; nothing is checked in grids.
    @SwiftUI.AppStorage(CensorSettings.enabledKey, store: ReaderPreferences.booruDefaults) private var censored = false
    @State private var veiled: UIImage?

    init(post: BooruPost, server: BooruServer) {
        self.post = post
        self.server = server
        if let url = post.gridThumbnailURL {
            _image = State(initialValue: BooruThumbnailCache.shared.cachedImage(url: url, server: server))
        }
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color(uiColor: .tertiarySystemFill)
                if censored {
                    if let veiled { Image(uiImage: veiled).resizable().interpolation(.high).aspectRatio(contentMode: fitThumbnails ? .fit : .fill).frame(width: geometry.size.width, height: geometry.size.height).clipped() }
                    else if failed { Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.secondary) }
                    else if image == nil { ProgressView() }
                } else if let image { Image(uiImage: image).resizable().aspectRatio(contentMode: fitThumbnails ? .fit : .fill).frame(width: geometry.size.width, height: geometry.size.height).clipped() }
                else if isFixture {
                    LinearGradient(colors: [.indigo, .cyan.opacity(0.6)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "mountain.2.fill").font(.system(size: 56)).foregroundStyle(.white.opacity(0.8))
                } else if failed { Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.secondary) }
                else { ProgressView() }
            }
        }.allowsHitTesting(false).onReceive(NotificationCenter.default.publisher(for: .booruClientValidated)) { if $0.object as? String == server.id { retry += 1 } }
        // A website that paused this picture's download answers again: a failed cell asks once more.
        .onReceive(NotificationCenter.default.publisher(for: SiteCooldown.changed)) { _ in
            if failed, let host = url?.host, SiteCooldown.shared.cooling(host) == nil { retry += 1 }
        }
        .task(id: "\(post.id):\(url?.absoluteString ?? ""):\(retry)") {
            if image == nil { failed = false }
            #if DEBUG
            if isFixture, ProcessInfo.processInfo.arguments.contains("--taste-recap-demo") {
                image = RecapGeneratedArt.image(seed: Int(truncatingIfNeeded: post.postID)); return
            }
            if isFixture {
                // Exercise the same image rendering path as real wide thumbnails.
                image = UIGraphicsImageRenderer(size: CGSize(width: 1600, height: 300)).image { context in
                    UIColor.systemIndigo.setFill(); context.fill(CGRect(x: 0, y: 0, width: 1600, height: 300))
                    UIColor.systemCyan.setFill(); context.fill(CGRect(x: 800, y: 0, width: 800, height: 300))
                }
                return
            }
            #endif
            guard !isFixture, let url else { failed = true; return }
            if image == nil, let cached = BooruThumbnailCache.shared.cachedImage(url: url, server: server) {
                image = cached
                return
            }
            do {
                let loaded = try await BooruThumbnailCache.shared.image(url: url, server: server, post: post)
                try Task.checkCancellation()
                image = loaded
            }
            catch { if !Task.isCancelled { failed = true } }
        }
        .task(id: censored ? image.map(ObjectIdentifier.init) : nil) {
            guard censored, let image else { veiled = nil; return }
            veiled = await CensorVeil.shared.veil(image)
        }
    }
    private var isFixture: Bool {
        #if DEBUG
        return BooruUITestSupport.enabled && Showcase.library == nil
        #else
        return false
        #endif
    }
}

/// A minimal local media document: no website HTML, ads or third-party scripts.
/// WebKit decodes GIF/WebP lazily and provides pinch zoom and hardware video playback.
enum BooruMediaGesture {
    case tap(CGFloat), hold, swipe(Int), details, zoom(Bool), viewport(CGRect), shortcut(ReaderShortcut)
    /// A double tap given another action than zoom in Gestures in the Viewer.
    case doubleTap
}

/// Holds useful pixels across local-document replacement. A cache miss takes at
/// most one snapshot; rapid swipes replace the pending destination, not the work.
@MainActor
final class BooruMediaTransition {
    let overlay: UIImageView = {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        view.isHidden = true
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        return view
    }()
    private struct Request {
        let id: String
        let capture: (@escaping (UIImage?) -> Void) -> Void
        let load: () -> Void
    }
    private var documentID: String?
    private var pending: Request?
    private var snapshotID: UUID?
    var hasPendingDocument: Bool { pending != nil }

    func install(in view: UIView) {
        reset()
        overlay.frame = view.bounds
        view.addSubview(overlay)
    }
    func replace(id: String, preview: UIImage?, capture: @escaping (@escaping (UIImage?) -> Void) -> Void,
                 load: @escaping () -> Void) {
        pending = Request(id: id, capture: capture, load: load)
        if let preview {
            show(preview)
            commit()
        } else if !overlay.isHidden && overlay.image != nil || documentID == nil {
            commit()
        } else {
            capturePreviousFrame()
        }
    }
    private func show(_ image: UIImage) {
        overlay.image = image; overlay.isHidden = false
        overlay.superview?.bringSubviewToFront(overlay)
    }
    private func commit() {
        guard let request = pending else { return }
        pending = nil; documentID = request.id
        request.load()
    }
    private func capturePreviousFrame() {
        guard snapshotID == nil, let request = pending else { return }
        let token = UUID(), sourceID = documentID
        snapshotID = token
        request.capture { [weak self] image in
            guard let self, self.snapshotID == token else { return }
            self.snapshotID = nil
            guard self.pending != nil else { return }
            // A newer cached destination may already have replaced this source.
            // Its late snapshot cannot cover that document or its successor.
            guard self.documentID == sourceID else { self.capturePreviousFrame(); return }
            if let image { self.show(image) }
            self.commit()
        }
    }
    func presented(id: String) {
        guard documentID == id, pending == nil else { return }
        overlay.isHidden = true; overlay.image = nil
    }
    func failed(id: String) {
        guard documentID == id || pending?.id == id else { return }
        pending = nil
        overlay.isHidden = true; overlay.image = nil
    }
    func reset() {
        snapshotID = nil; pending = nil; documentID = nil
        overlay.isHidden = true; overlay.image = nil
    }
}

/// Native storage survives local WebKit document replacement and viewer reopening.
struct BooruVideoAudioPreferences {
    let defaults: UserDefaults
    init(defaults: UserDefaults = ReaderPreferences.booruDefaults) { self.defaults = defaults }
    var muted: Bool { defaults.object(forKey: "booru.videoMuted") as? Bool ?? true }
    func update(muted: Bool) {
        defaults.set(muted, forKey: "booru.videoMuted")
    }
}

/// The viewer's link to the image on screen, so a tap on the side, an arrow key or auto-advance first moves a screen
/// through a long image (`ReaderLongPage`) and only goes to the next one at its end.
@MainActor final class BooruLongImageSteps {
    weak var view: WKWebView?
    /// Moves through the long image shown, `delta` 1 on and -1 back in reading order; false when it is not
    /// long, is zoomed, or is at its end that way.
    func step(_ delta: Int) async -> Bool {
        guard let view else { return false }
        return await withCheckedContinuation { continuation in
            view.evaluateJavaScript("window.stepLong?.(\(delta))===true") { value, _ in continuation.resume(returning: value as? Bool == true) }
        }
    }
}

struct BooruMediaView: UIViewRepresentable {
    let post: BooruPost
    let server: BooruServer
    /// The Image Quality level the picture loads at.
    let quality: BooruImageQuality
    var active = true
    var failed = false
    let notes: [BooruNote]
    let showNotes: Bool
    let onNote: (BooruNote) -> Void
    let onStatus: (String) -> Void
    let onGesture: (BooruMediaGesture) -> Void
    var onGoldRequired: () -> Void = {}
    var onRemoved: () -> Void = {}
    /// Censor could not check the image; the message says why.
    var onCensorFailed: (String) -> Void = { _ in }
    /// Off, a quick second tap is another tap: it never zooms, and taps do not wait for it.
    var doubleTapZoom = true
    /// Off, a detected double tap is reported as `.doubleTap` instead of zooming.
    var zoomsOnDoubleTap = true
    /// Translated balloons over the image, as the comics reader draws them.
    var translation: [ReaderTextRegion] = []
    var translationStyle = ReaderTranslationStyle()
    /// A downloaded video's file, played from the device instead of the server.
    var localVideo: URL? = nil
    /// Read Right to Left: a wide image opens at its right end and reads leftwards.
    var rtl = false
    /// Taps on the side and auto-advance move through a long image here before going to the next one.
    var steps: BooruLongImageSteps? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> WKWebView {
        // SwiftUI can replace the UIKit view while retaining its coordinator.
        // A cached key describes the old web view, not the new empty document.
        context.coordinator.key = ""
        context.coordinator.ready = false
        context.coordinator.renderedNotes = nil
        let config = WKWebViewConfiguration()
        config.websiteDataStore = BooruBrowserSession.dataStore(for: server)
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.setURLSchemeHandler(context.coordinator.resources, forURLScheme: "tegnal-image")
        config.userContentController.add(context.coordinator, name: "media")
        let view = WKWebView(frame: .zero, configuration: config)
        view.isOpaque = false; view.backgroundColor = .black; view.scrollView.backgroundColor = .black
        view.navigationDelegate = context.coordinator
        view.scrollView.bounces = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.scrollView.showsVerticalScrollIndicator = false
        view.scrollView.showsHorizontalScrollIndicator = false
        view.accessibilityIdentifier = "booru.media"
        context.coordinator.observeLifecycle(of: view)
        context.coordinator.transition.install(in: view)
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onNote = onNote; coordinator.onStatus = onStatus; coordinator.notes = notes
        coordinator.showNotes = showNotes
        coordinator.translation = translation
        coordinator.translationStyle = translationStyle
        coordinator.onGesture = onGesture
        coordinator.zoomsOnDoubleTap = zoomsOnDoubleTap
        if coordinator.doubleTapZoom != doubleTapZoom {
            coordinator.doubleTapZoom = doubleTapZoom
            view.evaluateJavaScript("window.doubleTapZoom=\(doubleTapZoom)")
        }
        if coordinator.rtl != rtl {
            coordinator.rtl = rtl
            view.evaluateJavaScript("window.readsRightToLeft=\(rtl)")
        }
        steps?.view = view
        coordinator.onGoldRequired = onGoldRequired
        coordinator.onRemoved = onRemoved
        let url = post.viewerURL(quality)
        let censor = CensorSettings.loadIfEnabled()
        // A still is checked and covered before WebKit sees it; animation and video are blurred whole.
        let coversStill = censor.enabled && !post.isVideo && !post.isAnimated
        let localVideo = post.isVideo ? localVideo : nil
        let key = post.id + ":" + (url?.absoluteString ?? "") + (localVideo.map { ":file:" + $0.path } ?? "") + (censor.enabled ? ":censor:" + censor.signature : "")
        if coordinator.key != key {
            coordinator.resources.cancel()
            coordinator.key = key
            coordinator.ready = false
            coordinator.restrictedDocumentID = nil
            coordinator.renderedNotes = nil; coordinator.renderedTranslation = nil
            coordinator.width = max(post.width, 1); coordinator.height = max(post.height, 1)
            var displayURL = url
            coordinator.resources.censor = coversStill ? censor : nil
            coordinator.resources.file = localVideo
            if let localVideo {
                displayURL = URL(string: "tegnal-image://media/" + UUID().uuidString + "." + localVideo.pathExtension)
            } else if !post.isVideo, let url, url.scheme == "https" || coversStill {
                coordinator.resources.source = url; coordinator.resources.server = server
                displayURL = URL(string: "tegnal-image://media/" + UUID().uuidString)
            }
            coordinator.documentID = UUID().uuidString
            let expectedDocument = coordinator.documentID
            coordinator.resources.onGoldRequired = { [weak coordinator] in
                coordinator?.rejectGoldRestrictedDocument(expectedDocument)
            }
            coordinator.resources.onRemoved = { [weak coordinator] in
                coordinator?.rejectRemovedDocument(expectedDocument)
            }
            coordinator.resources.onCensorFailed = onCensorFailed
            // A snapshot can finish after activity changes. Every new document
            // starts suspended; didFinish applies the current native policy.
            coordinator.document = url == nil ? "" : Self.document(post: post, url: displayURL, identifier: coordinator.documentID, muted: coordinator.audio.muted, doubleTapZoom: doubleTapZoom, veiled: censor.enabled && !coversStill, rtl: rtl)
            coordinator.baseURL = server.baseURL
            var preview = url.flatMap { BooruViewerImageCache.shared.cachedImage(url: $0, server: server) }
                ?? post.gridThumbnailURL.flatMap { BooruThumbnailCache.shared.cachedImage(url: $0, server: server) }
            if censor.enabled {
                // The held frame never shows the original: the covered copy when ready, otherwise a strong blur.
                let thumbnail = post.gridThumbnailURL.flatMap { BooruThumbnailCache.shared.cachedImage(url: $0, server: server) }
                let covered = coversStill ? url.flatMap { CensorEngine.shared.preview(url: $0, server: server, settings: censor) }.map { UIImage(cgImage: $0) } : nil
                preview = covered ?? (thumbnail ?? preview).flatMap(CensorVeil.shared.veilNow)
            }
            let expected = coordinator.documentID
            coordinator.transition.replace(id: expected, preview: preview, capture: { [weak view] completion in
                guard let view else { completion(nil); return }
                let config = WKSnapshotConfiguration()
                config.afterScreenUpdates = true
                config.snapshotWidth = NSNumber(value: Double(min(view.bounds.width, 480)))
                view.takeSnapshot(with: config) { image, _ in completion(image) }
            }, load: { [weak coordinator, weak view] in
                guard let coordinator, let view, coordinator.documentID == expected else { return }
                if coordinator.document.isEmpty {
                    // Public Gelbooru rows only have a thumbnail. Keep the same
                    // web view and held frame while its media URL resolves.
                    coordinator.pause()
                } else {
                    view.scrollView.setZoomScale(view.scrollView.minimumZoomScale, animated: false)
                    view.loadHTMLString(coordinator.document, baseURL: coordinator.baseURL)
                }
            })
        } else { coordinator.updateNotes(view); coordinator.updateTranslation(view) }
        if failed {
            coordinator.transition.failed(id: coordinator.documentID)
            coordinator.pause()
        }
        if coordinator.active != active {
            coordinator.active = active
            if active { coordinator.resume() }
            else { coordinator.pause() }
        }
    }
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
        coordinator.pause()
        coordinator.view = nil
        coordinator.key = ""; coordinator.ready = false
        view.navigationDelegate = nil
        view.stopLoading()
        coordinator.resources.cancel()
        coordinator.transition.reset()
        view.configuration.userContentController.removeScriptMessageHandler(forName: "media")
        view.loadHTMLString("", baseURL: nil)
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
    static func document(post: BooruPost, url: URL?, identifier: String = "", active: Bool = false, muted: Bool = true, doubleTapZoom: Bool = true, veiled: Bool = false, rtl: Bool = false) -> String {
        var source = url?.absoluteString ?? ""
        #if DEBUG
        if let data = Showcase.data(post.fileURL) { source = "data:image/png;base64," + data.base64EncodedString() }
        else if BooruUITestSupport.enabled {
            var svg = "<svg xmlns='http://www.w3.org/2000/svg' width='1600' height='1200'><rect width='1600' height='1200' fill='#193655'/><path d='M0 1000 L500 250 L850 750 L1150 400 L1600 1000' fill='#65c8cf'/><text x='140' y='160' font-size='64' fill='white'>Booru · Post \(post.postID)</text></svg>"
            if ProcessInfo.processInfo.arguments.contains("--booru-long-image-test") {
                // A strip far taller than the screen.
                svg = "<svg xmlns='http://www.w3.org/2000/svg' width='600' height='4000'><rect width='600' height='4000' fill='#193655'/><rect y='3600' width='600' height='400' fill='#65c8cf'/><text x='40' y='120' font-size='48' fill='white'>Post \(post.postID) top</text></svg>"
            }
            source = "data:image/svg+xml;base64," + Data(svg.utf8).base64EncodedString()
            if post.fileExtension == "gif" { source = BooruTestMedia.gif }
            if post.fileExtension == "mp4" { source = BooruTestMedia.mp4 }
        }
        #endif
        let isVideo = post.isVideo
        let suspendsImage = post.isAnimated && !isVideo
        let sourceAttribute = active || !isVideo && !suspendsImage ? " src='\(escape(source))'" : ""
        let videoOptions = (muted ? " muted" : "") + (post.isUgoira ? " loop" : "")
        let media = isVideo
            ? "<video id='media' data-source='\(escape(source))'\(sourceAttribute) controls playsinline autoplay\(videoOptions) preload='metadata'></video>"
            : "<img id='media' data-source='\(escape(source))'\(sourceAttribute) alt='Post \(post.postID)' />"
        let nonce = UUID().uuidString
        return """
        <!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1, minimum-scale=1, maximum-scale=8, user-scalable=yes">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src https: data: tegnal-image:; media-src https: blob: data: tegnal-image:; style-src 'unsafe-inline'; script-src 'nonce-\(nonce)'; base-uri 'none'; form-action 'none'">
        <meta name="referrer" content="origin"><style>
        html,body{margin:0;width:100%;height:100%;background:#000;color:white;-webkit-touch-callout:none;-webkit-user-select:none}body{display:flex;align-items:center;justify-content:center}
        #canvas{position:relative;flex:none}html.long,html.long body{height:auto}html.long body{display:block}#media{display:block;width:100%;height:100%;object-fit:contain;visibility:hidden}
        #notes{position:absolute;inset:0;pointer-events:none}.note{position:absolute;box-sizing:border-box;border:0;outline:0;border-radius:6px;appearance:none;background:rgba(0,0,0,0.2);color:white;pointer-events:auto;padding:0;min-width:18px;min-height:18px;display:flex;align-items:center;justify-content:center;text-align:center}
        .note span{background:transparent;color:white;padding:0;font:12px -apple-system;text-shadow:none}
        #translation{position:absolute;inset:0;pointer-events:none;overflow:hidden}.balloon{position:absolute;box-sizing:border-box;display:grid;place-items:center;text-align:center;color:black;font-family:-apple-system;font-weight:500;line-height:1.15;word-break:break-word}
        .balloon span{position:relative;isolation:isolate;min-width:0;max-width:100%}
        \(veiled ? "#canvas{overflow:hidden}#media{filter:blur(48px)}" : "")
        .balloon span::before{content:'';position:absolute;z-index:-1;inset:calc(-1 * max(4px,.35em)) calc(-1 * max(6px,.55em));border-radius:min(10px,calc(max(4px,.35em) + 2px));background:var(--label-fill,white)}
        </style></head><body><div id="canvas">\(media)<div id="translation"></div><div id="notes"></div></div>
        <script nonce="\(nonce)">
        window.tegnalDocumentID='\(identifier)';
        const media=document.getElementById('media');
        const send=value=>window.webkit.messageHandlers.media.postMessage({...value,documentID:'\(identifier)'});
        let audioMuted=\(muted ? "true" : "false");
        window.setAudioPreferences=muted=>{
          audioMuted=muted;
          if(media.tagName==='VIDEO')media.muted=muted;
        };
        window.setAudioPreferences(audioMuted);
        media.addEventListener('volumechange',()=>{
          if(media.tagName!=='VIDEO'||audioMuted===media.muted)return;
          audioMuted=media.muted;send({audio:{muted:audioMuted}});
        });
        // A still far taller or wider than the screen is shown at a readable size and scrolled through, as the
        // comics reader's long pages are (ReaderLongPage): 'tall' fills the width, 'wide' the height.
        let long=null;window.readsRightToLeft=\(rtl);
        const longAxis=(w,h,vw,vh)=>{if(media.tagName!=='IMG'||!w||!h||!vw||!vh)return null;const page=h/w,place=vh/vw;
          if(page>=\(ReaderLongPage.elongation)&&page>=place*\(ReaderLongPage.excess))return 'tall';
          if(1/page>=\(ReaderLongPage.elongation)&&place>=page*\(ReaderLongPage.excess))return 'wide';return null;};
        const fit=()=>{const w=media.naturalWidth||media.videoWidth||\(max(post.width, 1));const h=media.naturalHeight||media.videoHeight||\(max(post.height, 1));
          const root=document.documentElement,vw=root.clientWidth,vh=root.clientHeight,axis=longAxis(w,h,vw,vh);
          const scale=axis==='tall'?Math.min(vw,vh*\(ReaderLongPage.widestTallCrop))/w:axis==='wide'?Math.min(vh,vw*\(ReaderLongPage.tallestWideCrop))/h:Math.min(vw/w,vh/h);
          const canvas=document.getElementById('canvas');canvas.style.width=(w*scale)+'px';canvas.style.height=(h*scale)+'px';
          root.classList.toggle('long',!!axis);
          canvas.style.margin=axis==='tall'?'0 auto':axis==='wide'?Math.max(0,(vh-h*scale)/2)+'px 0 0 0':'';
          if(axis!==long){long=axis;if(axis)window.scrollTo(axis==='wide'&&window.readsRightToLeft?root.scrollWidth:0,0);}
          window.renderTranslation?.(window.translationRegions||[]);};
        // Whether a drag moves through the long image: along it, while it has more that way. One across it or past
        // its end is left to the swipes (the next image, closing the viewer, the details).
        const room=(dx,dy)=>{if(!long)return false;const root=document.scrollingElement||document.documentElement;
          const along=long==='tall'?dy:dx,across=long==='tall'?dx:dy;if(Math.abs(along)<=Math.abs(across))return false;
          const offset=long==='tall'?window.scrollY:window.scrollX,end=long==='tall'?root.scrollHeight-root.clientHeight:root.scrollWidth-root.clientWidth;
          return along>0?offset>0.5:offset<end-0.5;};
        // A screen on (1) or back (-1) through a long image in reading order; false at its end, when the next image shows.
        window.stepLong=delta=>{if(!long||zoom()>1.01)return false;const root=document.scrollingElement||document.documentElement;
          const tall=long==='tall',forward=!tall&&window.readsRightToLeft?-1:1,offset=tall?window.scrollY:window.scrollX;
          const end=tall?root.scrollHeight-root.clientHeight:root.scrollWidth-root.clientWidth;
          const target=Math.min(end,Math.max(0,offset+forward*Math.sign(delta)*(tall?root.clientHeight:root.clientWidth)*\(ReaderLongPage.stepFraction)));
          if(Math.abs(target-offset)<1)return false;
          window.scrollTo({left:tall?window.scrollX:target,top:tall?target:window.scrollY,behavior:'smooth'});return true;};
        let retries=0,retryTimer=null,pendingMediaError=false;
        const retryMedia=()=>{
          if(!media.hasAttribute('src'))return;
          if(!playbackAllowed){pendingMediaError=true;return;}
          pendingMediaError=false;
          if(retries>=2){send({status:'error'});return;}
          send({status:'loading'});clearTimeout(retryTimer);
          retryTimer=setTimeout(()=>{retryTimer=null;
            if(!playbackAllowed){pendingMediaError=true;return;}
            retries++;media.removeAttribute('src');media.setAttribute('src',media.dataset.source);
            if(media.tagName==='VIDEO')media.load();},(retries+1)*500);
        };
        media.addEventListener('error',retryMedia);
        let readinessRevision=0;
        const presentMedia=async()=>{
          const revision=++readinessRevision,source=media.getAttribute('src');
          if(media.tagName==='IMG'&&media.decode){try{await media.decode();}catch{return;}}
          if(!source||revision!==readinessRevision||media.getAttribute('src')!==source)return;
          pendingMediaError=false;clearTimeout(retryTimer);retryTimer=null;
          fit();media.style.visibility='visible';
          // Decode completion alone precedes presentation. Keep native transition
          // pixels until the visible media has crossed a browser paint boundary.
          await new Promise(requestAnimationFrame);await new Promise(requestAnimationFrame);
          if(revision!==readinessRevision||media.getAttribute('src')!==source)return;
          const status=media.tagName==='VIDEO'?(media.ended?'ended':media.paused?'ready':'playing'):'ready';
          send({status:status,presented:true});
        };
        media.addEventListener('load',presentMedia);
        media.addEventListener('loadedmetadata',()=>{fit();});
        media.addEventListener('loadeddata',presentMedia);
        media.addEventListener('playing',()=>send({status:'playing'}));
        media.addEventListener('ended',()=>send({status:'ended'}));
        let playTimer=null,playAttempts=0,playbackAllowed=\(active ? "true" : "false");
        const restoreSource=()=>{if(!media.hasAttribute('src'))media.setAttribute('src',media.dataset.source);};
        const play=()=>{
          if(!playbackAllowed||media.tagName!=='VIDEO'||document.hidden)return;
          clearTimeout(playTimer);
          media.playsInline=true;
          const result=media.play();
          result?.catch(()=>{if(++playAttempts<5)playTimer=setTimeout(play,400*playAttempts);});
        };
        const suspendPlayback=()=>{clearTimeout(playTimer);
          if(retryTimer!==null){pendingMediaError=true;clearTimeout(retryTimer);retryTimer=null;}
          if(media.tagName==='VIDEO')media.pause();
          if(\(suspendsImage ? "true" : "false")){readinessRevision++;media.removeAttribute('src');}};
        window.resumePlayback=()=>{playbackAllowed=true;playAttempts=0;restoreSource();if(pendingMediaError)retryMedia();play();};
        window.pausePlayback=()=>{playbackAllowed=false;suspendPlayback();};
        // Page visibility must never override the native viewer's activity gate.
        window.addEventListener('pageshow',()=>{if(playbackAllowed){restoreSource();play();}});
        document.addEventListener('visibilitychange',()=>{
          if(document.hidden)suspendPlayback();else if(playbackAllowed){restoreSource();play();}
        });
        if(media.tagName==='VIDEO') {
          send({status:'loading'});
          media.addEventListener('canplay',play);
          media.addEventListener('loadeddata',play);
          play();
        }
        window.addEventListener('resize',fit);fit();
        let start=null,holdTimer=null,tapTimer=null,lastTap=0,held=false,lastTouchAt=0;
        window.doubleTapZoom=\(doubleTapZoom);
        const zoom=()=>window.visualViewport?.scale||1;
        let viewportFrame=null,lastViewport=null,lastZoom=null;
        const reportViewport=()=>{
          // WebKit's boundingClientRect already includes the visual viewport pan.
          // Use document coordinates throughout, avoiding a second pan offset.
          let imageLeft=0,imageTop=0,node=media;
          while(node){imageLeft+=node.offsetLeft;imageTop+=node.offsetTop;node=node.offsetParent;}
          const width=media.clientWidth,height=media.clientHeight,v=window.visualViewport;
          if(!width||!height)return;
          const left=v?.pageLeft??window.scrollX,top=v?.pageTop??window.scrollY;
          const right=left+(v?.width||innerWidth),bottom=top+(v?.height||innerHeight);
          const x=Math.max(0,Math.min(1,(left-imageLeft)/width)),y=Math.max(0,Math.min(1,(top-imageTop)/height));
          const rect={x:x,y:y,w:Math.max(0,Math.min(1,(right-imageLeft)/width)-x),h:Math.max(0,Math.min(1,(bottom-imageTop)/height)-y)};
          if(!lastViewport||Object.keys(rect).some(key=>Math.abs(rect[key]-lastViewport[key])>0.0001)){
            lastViewport=rect;send({viewport:rect});
          }
          const zoomed=zoom()>1.01;
          if(zoomed!==lastZoom){lastZoom=zoomed;send({scale:zoom()});}
        };
        const viewport=()=>{if(viewportFrame!==null)return;viewportFrame=requestAnimationFrame(()=>{viewportFrame=null;reportViewport();});};
        media.addEventListener('load',viewport);
        window.visualViewport?.addEventListener('resize',viewport);
        window.visualViewport?.addEventListener('scroll',viewport);
        window.addEventListener('scroll',viewport);
        window.addEventListener('resize',viewport);
        const cancelHold=()=>{clearTimeout(holdTimer);holdTimer=null;};
        document.addEventListener('touchstart',e=>{
          lastTouchAt=Date.now();cancelHold();held=false;
          if(e.touches.length!==1||e.target.closest('button')){start=null;return;}
          const t=e.touches[0],video=!!e.target.closest('video');
          if(video&&t.clientY>media.getBoundingClientRect().bottom-56){start=null;return;}
          start={x:t.clientX,y:t.clientY,time:Date.now(),zoom:zoom(),video:video,sx:window.scrollX,sy:window.scrollY};
          holdTimer=setTimeout(()=>{if(start){clearTimeout(tapTimer);held=true;send({gesture:'hold'});}},550);
        },{passive:true});
        document.addEventListener('touchmove',e=>{
          if(!start)return;
          if(e.touches.length!==1){start=null;cancelHold();return;}
          const t=e.touches[0];if(Math.hypot(t.clientX-start.x,t.clientY-start.y)>10)cancelHold();
          if(start.zoom<=1.01&&zoom()<=1.01){
            // Decided on the first clear move, before WebKit starts scrolling: only a long image moves itself.
            const dx=t.clientX-start.x,dy=t.clientY-start.y;
            if(start.scrolls===undefined){if(long&&Math.hypot(dx,dy)<2)return;start.scrolls=room(dx,dy);}
            if(!start.scrolls)e.preventDefault();
          }
        },{passive:false});
        document.addEventListener('touchcancel',()=>{start=null;cancelHold();},{passive:true});
        document.addEventListener('touchend',e=>{
          lastTouchAt=Date.now();cancelHold();if(!start)return;
          const s=start;start=null;if(held||e.touches.length)return;
          const t=e.changedTouches[0],dx=t.clientX-s.x,dy=t.clientY-s.y,elapsed=Math.max(1,Date.now()-s.time);
          const atOriginal=s.zoom<=1.01&&zoom()<=1.01;
          // A touch that moved a long image is no swipe, whatever was decided at its start.
          if(Math.abs(window.scrollX-s.sx)>2||Math.abs(window.scrollY-s.sy)>2)s.scrolls=true;
          if(atOriginal&&!s.scrolls&&Math.abs(dx)>50&&Math.abs(dx)>Math.abs(dy)*1.3){clearTimeout(tapTimer);send({gesture:'swipe',delta:dx<0?1:-1});return;}
          if(atOriginal&&!s.scrolls&&s.y>=innerHeight*0.75&&-dy>Math.abs(dx)*1.25&&(-dy>=96||(-dy>=24&&-dy/elapsed>=0.55))){clearTimeout(tapTimer);send({gesture:'details'});return;}
          if(Math.hypot(dx,dy)>10||s.video)return;
          // Without double tap zoom a tap acts at once, and WebKit never zooms on a quick second one.
          if(!window.doubleTapZoom){e.preventDefault();clearTimeout(tapTimer);send({gesture:'tap',x:atOriginal?t.clientX/innerWidth:0.5});return;}
          const now=Date.now();
          if(now-lastTap<300){clearTimeout(tapTimer);lastTap=0;e.preventDefault();send({gesture:'double',x:t.clientX/innerWidth,y:t.clientY/innerHeight});}
          else{lastTap=now;tapTimer=setTimeout(()=>send({gesture:'tap',x:atOriginal?t.clientX/innerWidth:0.5}),300);}
        },{passive:false});
        // Mouse clicks are not touch events. Ignore compatibility clicks generated
        // after touch so a tap never navigates twice; leave video controls intact.
        document.addEventListener('click',e=>{
          if(Date.now()-lastTouchAt<700||e.target.closest('button,video'))return;
          clearTimeout(tapTimer);
          if(!window.doubleTapZoom){send({gesture:'tap',x:zoom()<=1.01?e.clientX/innerWidth:0.5});return;}
          if(e.detail>1)return;
          tapTimer=setTimeout(()=>send({gesture:'tap',x:zoom()<=1.01?e.clientX/innerWidth:0.5}),300);
        });
        document.addEventListener('dblclick',e=>{
          if(!window.doubleTapZoom||Date.now()-lastTouchAt<700||e.target.closest('button,video'))return;
          clearTimeout(tapTimer);e.preventDefault();
          send({gesture:'double',x:e.clientX/innerWidth,y:e.clientY/innerHeight});
        });
        document.addEventListener('contextmenu',e=>{
          if(e.target.closest('button,video'))return;
          e.preventDefault();clearTimeout(tapTimer);send({gesture:'tap',x:0.5});
        });
        document.addEventListener('keydown',e=>{
          if(e.metaKey||e.ctrlKey||e.altKey||e.shiftKey||e.target.closest('input,textarea,[contenteditable="true"]'))return;
          const key=e.key.length===1?e.key.toLowerCase():e.key;
          if(!['Escape','ArrowLeft','ArrowRight','m','f','i'].includes(key))return;
          // Space and up/down retain native video playback/volume behavior.
          e.preventDefault();e.stopPropagation();
          if(!e.repeat)send({gesture:'shortcut',key:key});
        },true);
        // The padded backing follows the wrapped text through zoom.
        window.renderTranslation=regions=>{window.translationRegions=regions;const layer=document.getElementById('translation'),canvas=document.getElementById('canvas');layer.replaceChildren();
          const W=canvas.clientWidth,H=canvas.clientHeight;
          regions.forEach(r=>{const b=document.createElement('div');b.className='balloon';
            const pad=r.fitted?0:3,left=Math.max(0,r.x*W/100-pad),top=Math.max(0,r.y*H/100-pad),w=Math.min(W-left,r.w*W/100+pad*2),h=Math.min(H-top,r.h*H/100+pad*2);
            b.style.left=left+'px';b.style.top=top+'px';b.style.width=w+'px';b.style.height=h+'px';if(r.fitted&&/[가-힣]/.test(r.text)){b.style.wordBreak='keep-all';b.style.overflowWrap='normal';}
            const style=window.translationStyle;if(style){b.style.setProperty('--label-fill',r.fill||style.fill);b.style.color=r.color||style.text;}
            const text=document.createElement('span');text.textContent=r.text;b.appendChild(text);layer.appendChild(b);
            let size=r.fitted?Math.max(3,Math.min(25,h*0.77)):Math.max(8,Math.min(22,(r.vertical?w*0.6:h*0.78)/Math.max(1,r.lines)));b.style.fontSize=size+'px';
            while(size>4&&(text.offsetHeight>h+1||text.scrollWidth>w+1)){size-=0.5;b.style.fontSize=size+'px';}});};
        window.renderNotes=(notes,visible)=>{const layer=document.getElementById('notes');layer.replaceChildren();layer.hidden=!visible;
          notes.forEach((note,index)=>{const b=document.createElement('button');b.className='note';b.setAttribute('aria-label','Note '+(index+1));
          b.style.left=note.x+'%';b.style.top=note.y+'%';b.style.width=note.w+'%';b.style.height=note.h+'%';
          const label=document.createElement('span');label.textContent=index+1;b.appendChild(label);b.onclick=()=>send({note:index});layer.appendChild(b);});};
        </script></body></html>
        """
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let audio: BooruVideoAudioPreferences
        init(audioDefaults: UserDefaults = ReaderPreferences.booruDefaults) {
            audio = BooruVideoAudioPreferences(defaults: audioDefaults)
            super.init()
        }
        var doubleTapZoom = true
        var zoomsOnDoubleTap = true
        var rtl = false
        weak var view: WKWebView?
        func observeLifecycle(of view: WKWebView) {
            NotificationCenter.default.removeObserver(self)
            self.view = view
            NotificationCenter.default.addObserver(self, selector: #selector(resume), name: UIApplication.didBecomeActiveNotification, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(pause), name: UIApplication.willResignActiveNotification, object: nil)
        }
        private var playbackGeneration: UInt = 0
        private var resumeRetry: Task<Void, Never>?
        @objc func pause() {
            playbackGeneration &+= 1
            resumeRetry?.cancel(); resumeRetry = nil
            view?.evaluateJavaScript("window.pausePlayback?.()", completionHandler: nil)
        }
        @objc func resume() {
            playbackGeneration &+= 1
            resumeRetry?.cancel(); resumeRetry = nil
            resumeCheckingDocument(retryAllowed: true)
        }
        private func resumeCheckingDocument(retryAllowed: Bool) {
            guard active, restrictedDocumentID != documentID, UIApplication.shared.applicationState == .active, !transition.hasPendingDocument,
                  let view, !document.isEmpty else { return }
            let expected = documentID, generation = playbackGeneration
            // Validate the document as well as playback: WebKit may suspend a
            // pending page transition while the app is in the background.
            view.evaluateJavaScript("window.tegnalDocumentID === '\(expected)'") { [weak self, weak view] value, error in
                guard let self, let view, self.active, UIApplication.shared.applicationState == .active,
                      self.playbackGeneration == generation, self.view === view, self.documentID == expected else { return }
                guard error == nil, let matchesDocument = value as? Bool else {
                    // A temporarily suspended JavaScript context is not evidence
                    // that the document disappeared. Retry playback once, preserving
                    // the existing document, zoom and scroll position on failure.
                    guard retryAllowed else { return }
                    self.resumeRetry?.cancel()
                    self.resumeRetry = Task { [weak self, weak view] in
                        do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                        guard let self, let view, self.playbackGeneration == generation,
                              self.view === view, self.documentID == expected else { return }
                        self.resumeRetry = nil
                        self.resumeCheckingDocument(retryAllowed: false)
                    }
                    return
                }
                if matchesDocument {
                    view.evaluateJavaScript("window.resumePlayback?.()", completionHandler: nil)
                } else {
                    self.ready = false
                    view.loadHTMLString(self.document, baseURL: self.baseURL)
                }
            }
        }
        let resources = BooruImageResourceHandler()
        let transition = BooruMediaTransition()
        var key = ""
        var ready = false
        var active = true
        var documentID = ""
        var restrictedDocumentID: String?
        var document = ""
        var baseURL: URL?
        var width = 1
        var height = 1
        var notes: [BooruNote] = []
        var showNotes = false
        var renderedNotes: [BooruNote]?
        private var renderedShowNotes = false
        var translation: [ReaderTextRegion] = []
        var translationStyle = ReaderTranslationStyle()
        var renderedTranslation: [ReaderTextRegion]?
        private var renderedStyle: ReaderTranslationStyle?
        var onNote: ((BooruNote) -> Void)?
        var onStatus: ((String) -> Void)?
        var onGesture: ((BooruMediaGesture) -> Void)?
        var onGoldRequired: (() -> Void)?
        var onRemoved: (() -> Void)?
        func rejectRemovedDocument(_ id: String) {
            guard documentID == id, restrictedDocumentID != id else { return }
            restrictedDocumentID = id
            transition.failed(id: id)
            pause()
            onRemoved?()
        }
        func rejectGoldRestrictedDocument(_ id: String) {
            guard documentID == id, restrictedDocumentID != id else { return }
            restrictedDocumentID = id
            pause()
            onGoldRequired?()
        }
        func updateNotes(_ view: WKWebView) {
            guard ready, renderedNotes != notes || renderedShowNotes != showNotes else { return }
            let values = notes.map { note -> [String: Double] in
                ["x": max(0, min(100, note.x / Double(width) * 100)), "y": max(0, min(100, note.y / Double(height) * 100)),
                 "w": max(0, min(100, note.width / Double(width) * 100)), "h": max(0, min(100, note.height / Double(height) * 100))]
            }
            guard let data = try? JSONSerialization.data(withJSONObject: values), let json = String(data: data, encoding: .utf8) else { return }
            renderedNotes = notes; renderedShowNotes = showNotes
            view.evaluateJavaScript("window.renderNotes(\(json), \(showNotes ? "true" : "false"));", completionHandler: nil)
        }
        func updateTranslation(_ view: WKWebView) {
            guard ready, renderedTranslation != translation || renderedStyle != translationStyle else { return }
            // Vision's boxes have their origin at the bottom left; the page's at the top left.
            let values = translation.map { region -> [String: Any] in
                let box = region.placement?.bounds ?? region.bounds
                var value: [String: Any] = ["x": box.minX * 100, "y": (1 - box.maxY) * 100, "w": box.width * 100,
                                            "h": box.height * 100, "text": region.text, "lines": region.lines,
                                            "vertical": region.vertical, "fitted": region.placement != nil]
                if let color = region.placement?.background {
                    let red = (color >> 16) & 255, green = (color >> 8) & 255, blue = color & 255
                    value["fill"] = "rgba(\(red),\(green),\(blue),\(translationStyle.opacity))"
                    value["color"] = Double(red) * 0.213 + Double(green) * 0.715 + Double(blue) * 0.072 >= 135.15 ? "#000" : "#fff"
                }
                return value
            }
            guard let data = try? JSONSerialization.data(withJSONObject: values), let json = String(data: data, encoding: .utf8) else { return }
            renderedTranslation = translation; renderedStyle = translationStyle
            view.evaluateJavaScript("window.translationStyle={fill:'\(translationStyle.cssFill)',text:'\(translationStyle.cssText)'};window.renderTranslation?.(\(json));", completionHandler: nil)
        }
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard restrictedDocumentID != documentID, message.frameInfo.isMainFrame,
                  let value = message.body as? [String: Any], value["documentID"] as? String == documentID else { return }
            if let settings = value["audio"] as? [String: Any], let muted = settings["muted"] as? Bool {
                audio.update(muted: muted)
            }
            if let index = value["note"] as? Int, notes.indices.contains(index) { onNote?(notes[index]) }
            if value["presented"] as? Bool == true { transition.presented(id: documentID) }
            if let status = value["status"] as? String {
                if status == "error" { transition.failed(id: documentID) }
                onStatus?(status)
            }
            if let rect = value["viewport"] as? [String: Double], let x = rect["x"], let y = rect["y"], let w = rect["w"], let h = rect["h"], w > 0, h > 0 {
                onGesture?(.viewport(CGRect(x: x, y: y, width: w, height: h)))
            }
            if let scale = value["scale"] as? Double { onGesture?(.zoom(scale > 1.01)) }
            switch value["gesture"] as? String {
            case "shortcut":
                if let key = value["key"] as? String, let command = ReaderShortcut(rawValue: key) { onGesture?(.shortcut(command)) }
            case "tap": onGesture?(.tap(value["x"] as? Double ?? 0.5))
            case "hold": onGesture?(.hold)
            case "swipe": onGesture?(.swipe(value["delta"] as? Int ?? 0))
            case "details": onGesture?(.details)
            case "double":
                guard zoomsOnDoubleTap else { onGesture?(.doubleTap); return }
                guard let view = message.webView else { return }
                let scroll = view.scrollView
                if scroll.zoomScale > scroll.minimumZoomScale * 1.01 { scroll.setZoomScale(scroll.minimumZoomScale, animated: true) }
                else {
                    let scale = min(scroll.maximumZoomScale, scroll.minimumZoomScale * 2.5)
                    // In the page's coordinates: a long image may be scrolled along.
                    let point = CGPoint(x: (scroll.contentOffset.x + (value["x"] as? Double ?? 0.5) * scroll.bounds.width) / scroll.zoomScale,
                                        y: (scroll.contentOffset.y + (value["y"] as? Double ?? 0.5) * scroll.bounds.height) / scroll.zoomScale)
                    let size = CGSize(width: scroll.bounds.width / scale, height: scroll.bounds.height / scale)
                    scroll.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
                }
            default: break
            }
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            ready = true; renderedNotes = nil; renderedTranslation = nil; updateNotes(webView); updateTranslation(webView)
            let canPlay = active && restrictedDocumentID != documentID && !document.isEmpty && !transition.hasPendingDocument && UIApplication.shared.applicationState == .active
            let playback = canPlay ? "window.resumePlayback?.()" : "window.pausePlayback?.()"
            webView.evaluateJavaScript("window.setAudioPreferences?.(\(audio.muted ? "true" : "false"));" + playback, completionHandler: nil)
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            guard restrictedDocumentID != documentID, (error as NSError).code != NSURLErrorCancelled else { return }
            transition.failed(id: documentID)
            onStatus?("error")
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            ready = false; renderedNotes = nil; renderedTranslation = nil
            resources.cancel()
            guard active, restrictedDocumentID != documentID, UIApplication.shared.applicationState == .active else { return }
            onStatus?("loading")
            webView.loadHTMLString(document, baseURL: baseURL)
        }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.navigationType == .linkActivated ? .cancel : .allow)
        }
    }
}

/// Local HTML documents do not reliably send a Referer from WebKit. Gelbooru's
/// CDN requires it. Download images with the server-scoped headers, then hand
/// the original bytes to WebKit so GIFs and large images retain native decoding.
@MainActor
final class BooruImageResourceHandler: NSObject, WKURLSchemeHandler {
    var source: URL?
    var server: BooruServer?
    var onGoldRequired: (() -> Void)?
    var onRemoved: (() -> Void)?
    /// Set, the image is checked and covered before WebKit receives it.
    var censor: CensorSettings?
    var onCensorFailed: ((String) -> Void)?
    /// A downloaded video, served from the device in the ranges WebKit asks for.
    var file: URL?
    private var pending: [ObjectIdentifier: Task<Void, Never>] = [:]
    func cancel() {
        for task in pending.values { task.cancel() }
        pending.removeAll()
    }
    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        let id = ObjectIdentifier(urlSchemeTask)
        if let file, let localURL = urlSchemeTask.request.url {
            do {
                let part = try Self.filePart(file, range: urlSchemeTask.request.value(forHTTPHeaderField: "Range"))
                var headers = ["Content-Type": UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "video/mp4",
                               "Content-Length": String(part.data.count), "Accept-Ranges": "bytes"]
                if let range = part.range { headers["Content-Range"] = range }
                guard let response = HTTPURLResponse(url: localURL, statusCode: part.range == nil ? 200 : 206, httpVersion: "HTTP/1.1", headerFields: headers) else { throw BooruError.invalidResponse }
                urlSchemeTask.didReceive(response)
                urlSchemeTask.didReceive(part.data)
                urlSchemeTask.didFinish()
            } catch { urlSchemeTask.didFailWithError(error) }
            return
        }
        guard let source, let server, let localURL = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(BooruError.invalidResponse); return
        }
        let goldRequired = onGoldRequired
        let removed = onRemoved
        let censor = censor, censorFailed = onCensorFailed
        pending[id] = Task {
            defer { pending[id] = nil }
            do {
                if let censor {
                    let covered = try await CensorEngine.shared.censored(url: source, server: server, settings: censor)
                    try Task.checkCancellation()
                    urlSchemeTask.didReceive(URLResponse(url: localURL, mimeType: covered.mime, expectedContentLength: covered.data.count, textEncodingName: nil))
                    urlSchemeTask.didReceive(covered.data)
                    urlSchemeTask.didFinish()
                    return
                }
                let data = try await BooruViewerImageCache.shared.data(url: source, server: server)
                try Task.checkCancellation()
                guard let image = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                      let type = CGImageSourceGetType(image), let mime = UTType(type as String)?.preferredMIMEType else { throw BooruError.invalidResponse }
                urlSchemeTask.didReceive(URLResponse(url: localURL, mimeType: mime, expectedContentLength: data.count, textEncodingName: nil))
                urlSchemeTask.didReceive(data)
                try Task.checkCancellation()
                urlSchemeTask.didFinish()
            } catch {
                if !Task.isCancelled {
                    if error as? BooruPostAccessError == .goldRequired { goldRequired?() }
                    if error as? BooruPostAccessError == .removed { removed?() }
                    if let error = error as? CensorError { censorFailed?(error.errorDescription ?? "") }
                    urlSchemeTask.didFailWithError(error)
                }
            }
        }
    }
    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        pending.removeValue(forKey: ObjectIdentifier(urlSchemeTask))?.cancel()
    }

    /// The bytes of a file a `Range: bytes=a-b` header asks for, at most 4 MB at a time, with the
    /// `Content-Range` to answer with; the whole file without a range.
    nonisolated static func filePart(_ file: URL, range header: String?) throws -> (data: Data, range: String?) {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let size = Int(try handle.seekToEnd())
        guard let header, header.hasPrefix("bytes="), size > 0 else {
            try handle.seek(toOffset: 0)
            return (try handle.readToEnd() ?? Data(), nil)
        }
        let bounds = header.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false).map { Int($0.trimmingCharacters(in: .whitespaces)) }
        var start = bounds.first.flatMap { $0 } ?? 0, end = bounds.count > 1 ? bounds[1] ?? size - 1 : size - 1
        // A suffix range ("bytes=-500") asks for the last bytes.
        if bounds.first.flatMap({ $0 }) == nil, bounds.count > 1, let suffix = bounds[1] { start = max(0, size - suffix); end = size - 1 }
        end = min(end, size - 1, start + 4 * 1024 * 1024 - 1)
        guard start <= end else { throw BooruError.invalidResponse }
        try handle.seek(toOffset: UInt64(start))
        let data = try handle.read(upToCount: end - start + 1) ?? Data()
        return (data, "bytes \(start)-\(start + data.count - 1)/\(size)")
    }
}

/// Original encoded image bytes, separate from the small grid-thumbnail cache.
/// Visible and speculative consumers share requests. Unused downloads cancel on
/// swipe/dismissal; completed originals remain in bounded disk storage.
actor BooruViewerImageCache {
    static let shared = BooruViewerImageCache()
    private let displayImages = BooruThumbnailMemoryCache(capacity: 48 * 1024 * 1024, countLimit: 6)
    private let displayWork = OnceWork()
    private var disk: BooruThumbnailDiskCache
    private struct Flight {
        let id: UUID
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<Data, Error>]
    }
    private var inFlight: [String: Flight] = [:]
    private let loadData: (@Sendable (URL, BooruServer) async throws -> Data)?
    private let session: RoutedSessions = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 60
        return RoutedSessions(configuration: config, delegate: BooruRedirectPolicy(publicMedia: true), mode: .image, guarded: true)
    }()
    init(directory: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("BooruViewerImages"),
         capacity: Int = 512 * 1024 * 1024, loadData: (@Sendable (URL, BooruServer) async throws -> Data)? = nil) {
        disk = .init(directory: directory, capacity: capacity, fileExtension: "media")
        self.loadData = loadData
    }
    func clear() {
        let flights = inFlight
        inFlight.removeAll()
        for flight in flights.values {
            flight.task.cancel()
            for waiter in flight.waiters.values { waiter.resume(throwing: CancellationError()) }
        }
        displayImages.removeAllObjects(); disk.clear()
    }
    nonisolated func cachedImage(url: URL, server: BooruServer) -> UIImage? {
        displayImages.object(forKey: (server.canonicalAddress + ":" + server.id + ":" + url.absoluteString) as NSString)
    }
    /// Decodes the pixels a reopened viewer shows at once. It runs beside the cache, after the bytes
    /// were handed over: before, the viewer waited for this decode (about 100 ms for a large
    /// original) and for the disk write before WebKit got the picture.
    private nonisolated func prepareDisplay(_ data: Data, key: String, epoch: Int) {
        guard displayImages.object(forKey: key as NSString) == nil,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let pixels = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048, kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return }
        displayImages.setObject(UIImage(cgImage: pixels), forKey: key as NSString, cost: pixels.bytesPerRow * pixels.height, epoch: epoch)
    }
    func data(url: URL, server: BooruServer) async throws -> Data {
        try Task.checkCancellation()
        // An image in a connected folder is read where it is, never copied into the cache.
        if server.isLocalFolder {
            guard let file = LocalFolders.file(for: url) else { throw BooruError.invalidResponse }
            return try await Task.detached(priority: .userInitiated) { try Data(contentsOf: file, options: .mappedIfSafe) }.value
        }
        // A downloaded image is read from the device; the server only when its file is gone.
        if let file = DownloadedPosts.shared.file(for: url), let data = try? Data(contentsOf: file, options: .mappedIfSafe),
           let image = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary), CGImageSourceGetCount(image) > 0 {
            return data
        }
        let key = server.canonicalAddress + ":" + server.id + ":" + url.absoluteString
        if let data = disk.read(key) {
            if let image = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary), CGImageSourceGetCount(image) > 0 {
                prepareDisplayLater(data, key: key)
                return data
            }
            disk.remove(key)
        }
        let waiter = UUID()
        return try await withTaskCancellationHandler {
            let result: Data = try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
                if var flight = inFlight[key] {
                    flight.waiters[waiter] = continuation
                    inFlight[key] = flight
                    return
                }
                let token = UUID()
                let task = Task {
                    do { finish(key, token: token, result: .success(try await download(url: url, server: server))) }
                    catch { finish(key, token: token, result: .failure(error)) }
                }
                inFlight[key] = Flight(id: token, task: task, waiters: [waiter: continuation])
            }
            try Task.checkCancellation()
            return result
        } onCancel: { Task { await self.cancel(key, waiter: waiter) } }
    }

    private func download(url: URL, server: BooruServer) async throws -> Data {
        #if DEBUG
        if let data = Showcase.data(url) { return data }
        #endif
        try Task.checkCancellation()
        let data: Data
        if let loadData { data = try await loadData(url, server) }
        else {
            let request = await BooruBrowserSession.prepare(URLRequest(url: url), server: server)
            try Task.checkCancellation()
            do {
                let (file, response) = try await session.download(for: request)
                defer { try? FileManager.default.removeItem(at: file) }
                try Task.checkCancellation()
                guard let http = response as? HTTPURLResponse,
                      (try file.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0 <= 128 * 1024 * 1024 else { throw BooruError.invalidResponse }
                let downloaded = try Data(contentsOf: file, options: .mappedIfSafe)
                if server.engine == .danbooru, http.statusCode == 451 { throw BooruPostAccessError.removed }
                guard (200..<300).contains(http.statusCode),
                      let image = CGImageSourceCreateWithData(downloaded as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                      CGImageSourceGetCount(image) > 0 else {
                    if let restriction = BooruPostAccessError.detect(downloaded, server: server) { throw restriction }
                    throw BooruError.invalidResponse
                }
                try Task.checkCancellation()
                return downloaded
            } catch {
                try Task.checkCancellation()
                if error is BooruPostAccessError || error is SiteCooldown.Refusing { throw error }
                guard await BooruWebTransport.hasSession(for: server) else { throw error }
                data = try await BooruWebTransport.imageData(url: url, server: server)
            }
        }
        try Task.checkCancellation()
        guard data.count <= 128 * 1024 * 1024,
              let image = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(image) > 0 else {
            if let restriction = BooruPostAccessError.detect(data, server: server) { throw restriction }
            throw BooruError.invalidResponse
        }
        return data
    }

    private func cancel(_ key: String, waiter: UUID) {
        guard var flight = inFlight[key], let continuation = flight.waiters.removeValue(forKey: waiter) else { return }
        if flight.waiters.isEmpty { inFlight.removeValue(forKey: key); flight.task.cancel() }
        else { inFlight[key] = flight }
        continuation.resume(throwing: CancellationError())
    }

    private func finish(_ key: String, token: UUID, result: Result<Data, Error>) {
        guard let flight = inFlight[key], flight.id == token else { return }
        inFlight.removeValue(forKey: key)
        if case .success(let data) = result { disk.write(data, key: key); prepareDisplayLater(data, key: key) }
        for waiter in flight.waiters.values { waiter.resume(with: result) }
    }
    /// Starts decoding the display pixels, once per picture however many ask.
    @discardableResult private nonisolated func prepareDisplayLater(_ data: Data, key: String) -> Task<Void, Never>? {
        guard displayImages.object(forKey: key as NSString) == nil else { return nil }
        let epoch = displayImages.epoch
        return displayWork.start(key) { self.prepareDisplay(data, key: key, epoch: epoch) }
    }

    #if DEBUG
    func consumerCount(url: URL, server: BooruServer) -> Int {
        inFlight[server.canonicalAddress + ":" + server.id + ":" + url.absoluteString]?.waiters.count ?? 0
    }
    #endif

    func prefetch(url: URL, server: BooruServer) async {
        // Prepare display pixels as well as bytes, including after a relaunch.
        guard cachedImage(url: url, server: server) == nil, !Task.isCancelled else { return }
        guard let data = try? await data(url: url, server: server) else { return }
        await prepareDisplayLater(data, key: server.canonicalAddress + ":" + server.id + ":" + url.absoluteString)?.value
    }
}
