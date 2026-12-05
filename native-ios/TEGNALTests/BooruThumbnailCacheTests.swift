import XCTest
import UIKit
@testable import TEGNAL

final class BooruThumbnailCacheTests: XCTestCase {
    private func directory() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true) }
    /// A 2400 × 1200 pixel preview, whatever the device scale.
    @MainActor private func preview() -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 2400, height: 1200), format: format).image { context in
            UIColor.systemBlue.setFill(); context.fill(CGRect(x: 0, y: 0, width: 2400, height: 1200))
        }.pngData()!
    }
    func testThumbnailsKeepTheShorterSideSharpWithinBounds() {
        XCTAssertEqual(BooruThumbnailCache.thumbnailPixelSize(width: 2400, height: 1200), 1440, "A wide image keeps 720 pixels of height")
        XCTAssertEqual(BooruThumbnailCache.thumbnailPixelSize(width: 1000, height: 1500), 1080, "A tall image keeps 720 pixels of width")
        XCTAssertEqual(BooruThumbnailCache.thumbnailPixelSize(width: 800, height: 400), 800, "A small file is never enlarged")
        XCTAssertEqual(BooruThumbnailCache.thumbnailPixelSize(width: 1000, height: 6000), 2048, "A long strip stops at the longest size")
    }
    /// A first screen of thumbnails starts together, up to the gate: at six at once, thirty
    /// thumbnails took five round trips before the last one showed.
    @MainActor func testAScreenOfThumbnailsDownloadsTogetherUpToTheGate() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let loader = ThumbnailLoader(data: preview(), delay: .milliseconds(150))
        let cache = BooruThumbnailCache(directory: root, loadData: { url, _ in try await loader.load(url) })
        let server = BooruServer.presets[0]
        let urls = (0..<30).map { URL(string: "https://example.test/screen-\($0).png")! }
        await withTaskGroup(of: Void.self) { group in
            for url in urls { group.addTask { _ = try? await cache.image(url: url, server: server) } }
        }
        XCTAssertTrue(urls.allSatisfy { cache.cachedImage(url: $0, server: server) != nil })
        let peak = await loader.peakActive
        XCTAssertEqual(peak, BooruThumbnailCache.concurrentDownloads, "A screen's thumbnails start together, up to the gate")
        XCTAssertEqual(BooruThumbnailCache.concurrentDownloads, Int(SiteCooldown.perSecond), "The gate holds about one second of the pace")
    }

    /// Every thumbnail asked the cookie store before it could start, and the store took 0.5–0.7 s to
    /// answer while pictures downloaded. Requests share one read until the profile's cookies change.
    @MainActor func testRequestsShareOneCookieReadUntilTheCookiesChange() async throws {
        let server = BooruServer(id: "cookie-cache-\(UUID().uuidString)", name: "Images", baseURL: URL(string: "https://images.example")!, engine: .moebooru)
        let before = BooruBrowserSession.cookieStoreReads
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<40 { group.addTask { _ = await BooruBrowserSession.requestCookies(for: server) } }
        }
        XCTAssertEqual(BooruBrowserSession.cookieStoreReads - before, 1, "Forty requests read the store once")
        // An answer that sets a cookie is sent with the very next request.
        let response = try XCTUnwrap(HTTPURLResponse(url: URL(string: "https://images.example/post.json")!, statusCode: 200, httpVersion: "HTTP/1.1",
                                                     headerFields: ["Set-Cookie": "session=answered; Path=/; Secure"]))
        await BooruBrowserSession.receive(response, server: server)
        let afterAnswer = await BooruBrowserSession.requestCookies(for: server)
        XCTAssertEqual(afterAnswer.first { $0.name == "session" }?.value, "answered")
        // A cookie a web page sets (a passed browser check) reaches requests too.
        let pass = try XCTUnwrap(HTTPCookie(properties: [.name: "cf_clearance", .value: "passed", .domain: "images.example", .path: "/", .secure: "TRUE"]))
        await BooruBrowserSession.dataStore(for: server).httpCookieStore.setCookie(pass)
        var seen = false
        for _ in 0..<100 where !seen {
            seen = await BooruBrowserSession.requestCookies(for: server).contains { $0.name == "cf_clearance" && $0.value == "passed" }
            if !seen { try await Task.sleep(for: .milliseconds(20)) }
        }
        XCTAssertTrue(seen, "The profile's own change reaches the next requests")
        let prepared = await BooruBrowserSession.prepare(URLRequest(url: URL(string: "https://images.example/data/a.jpg")!), server: server)
        XCTAssertTrue(prepared.value(forHTTPHeaderField: "Cookie")?.contains("cf_clearance=passed") == true)
        await BooruBrowserSession.reset(server)
        let cleared = await BooruBrowserSession.requestCookies(for: server)
        XCTAssertTrue(cleared.isEmpty, "Reset forgets the kept cookies with the profile's own")
    }

    /// Reading WebKit's agent started a web process, 1.2–1.9 s before the first request of every
    /// launch. The agent is kept for the system and device it was read on.
    @MainActor func testTheBrowserAgentIsKeptForThisSystemAndReadAgainAfterAnUpdate() async throws {
        let suite = "agent-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); BooruBrowserSession.forgetNativeUserAgent() }
        defaults.set(["identity": BooruBrowserSession.agentIdentity, "agent": "Kept Agent"], forKey: BooruBrowserSession.agentKey)
        BooruBrowserSession.forgetNativeUserAgent()
        let kept = await BooruBrowserSession.nativeUserAgent(defaults: defaults)
        XCTAssertEqual(kept, "Kept Agent", "This system's agent is used without starting a web process")
        defaults.set(["identity": "an older system", "agent": "Old Agent"], forKey: BooruBrowserSession.agentKey)
        BooruBrowserSession.forgetNativeUserAgent()
        let read = await BooruBrowserSession.nativeUserAgent(defaults: defaults)
        XCTAssertNotEqual(read, "Old Agent", "After an update the agent is read again")
        XCTAssertTrue(read.contains("AppleWebKit"))
        XCTAssertEqual((defaults.dictionary(forKey: BooruBrowserSession.agentKey) as? [String: String])?["identity"], BooruBrowserSession.agentIdentity)
    }

    func testDiskCacheBoundsRecencyAndClearAcrossRelaunch() throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        var disk = BooruThumbnailDiskCache(directory: root, capacity: 8)
        let start = Date(timeIntervalSince1970: 100)
        disk.write(Data([1, 2, 3, 4]), key: "https://private.test/a", now: start)
        disk.write(Data([5, 6, 7, 8]), key: "second", now: start.addingTimeInterval(1))
        XCTAssertNotNil(disk.read("https://private.test/a", now: start.addingTimeInterval(2)))
        disk.write(Data([9, 10, 11, 12]), key: "third", now: start.addingTimeInterval(3))
        XCTAssertNil(disk.read("second"))
        var relaunched = BooruThumbnailDiskCache(directory: root, capacity: 8)
        XCTAssertEqual(relaunched.read("https://private.test/a"), Data([1, 2, 3, 4]))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, 2)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).allSatisfy { !$0.contains("private") })
        relaunched.clear()
        var cleared = BooruThumbnailDiskCache(directory: root)
        XCTAssertNil(cleared.read("third"))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }
    @MainActor func testRelaunchUsesDiskPreviewWithoutNetworkAndClearRemovesIt() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let loader = ThumbnailLoader(data: preview())
        let url = URL(string: "https://example.test/preview.png")!, server = BooruServer.presets[0]
        let first = BooruThumbnailCache(directory: root, loadData: { url, _ in try await loader.load(url) })
        let downloaded = try await first.image(url: url, server: server)
        XCTAssertEqual(downloaded.size.width, 1440)
        await loader.goOffline()
        let relaunched = BooruThumbnailCache(directory: root, loadData: { url, _ in try await loader.load(url) })
        let restored = try await relaunched.image(url: url, server: server)
        XCTAssertEqual(restored.size, downloaded.size)
        let calls = await loader.calls; XCTAssertEqual(calls, 1)
        await relaunched.clear()
        do { _ = try await relaunched.image(url: url, server: server); XCTFail("Clearing must remove both memory and disk copies") }
        catch { }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }
    @MainActor func testSimultaneousCellsShareOneDownloadAndSourcesStaySeparate() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let loader = ThumbnailLoader(data: preview())
        let cache = BooruThumbnailCache(directory: root, loadData: { url, _ in try await loader.load(url) })
        let url = URL(string: "https://example.test/same.png")!, server = BooruServer.presets[0]
        async let one = cache.image(url: url, server: server)
        async let two = cache.image(url: url, server: server)
        let images = try await [one, two]
        XCTAssertEqual(images[0].size, images[1].size)
        let calls = await loader.calls; XCTAssertEqual(calls, 1)
        _ = try await cache.image(url: url, server: BooruServer.presets[1])
        let separatedCalls = await loader.calls; XCTAssertEqual(separatedCalls, 2)
    }
    @MainActor func testCorruptPreviewIsRefetched() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let loader = ThumbnailLoader(data: preview())
        let url = URL(string: "https://example.test/corrupt.png")!, server = BooruServer.presets[0]
        var disk = BooruThumbnailDiskCache(directory: root)
        disk.write(Data("invalid image".utf8), key: "v2:" + server.canonicalAddress + ":" + server.id + ":" + url.absoluteString)
        let cache = BooruThumbnailCache(directory: root, loadData: { url, _ in try await loader.load(url) })
        let image = try await cache.image(url: url, server: server)
        XCTAssertEqual(image.size.width, 1440)
        let calls = await loader.calls; XCTAssertEqual(calls, 1)
    }
    @MainActor func testViewerCachesFullPixelsAndDeduplicatesAcrossRelaunch() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let bytes = preview(), loader = ThumbnailLoader(data: preview())
        let url = URL(string: "https://example.test/full.png")!, server = BooruServer.presets[0]
        let cache = BooruViewerImageCache(directory: root, loadData: { url, _ in try await loader.load(url) })
        async let before = cache.data(url: url, server: server)
        async let current = cache.data(url: url, server: server)
        let values = try await [before, current]
        XCTAssertEqual(values[0], bytes); XCTAssertEqual(values[1], bytes)
        XCTAssertEqual(UIImage(data: values[0])?.size, UIImage(data: bytes)?.size)
        let calls = await loader.calls; XCTAssertEqual(calls, 1)
        await loader.goOffline()
        let relaunched = BooruViewerImageCache(directory: root, loadData: { url, _ in try await loader.load(url) })
        let restored = try await relaunched.data(url: url, server: server)
        XCTAssertEqual(restored, bytes)
        await relaunched.clear()
        do { _ = try await relaunched.data(url: url, server: server); XCTFail("Clear removes original bytes too") } catch { }
    }
    @MainActor func testPrefetchedViewerHasImmediateDisplayPixelsAndRestoresThemFromDiskOffline() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let loader = ThumbnailLoader(data: preview()), url = URL(string: "https://example.test/prepared.png")!, server = BooruServer.presets[0]
        let cache = BooruViewerImageCache(directory: root, loadData: { url, _ in try await loader.load(url) })
        XCTAssertNil(cache.cachedImage(url: url, server: server))
        await cache.prefetch(url: url, server: server)
        XCTAssertNotNil(cache.cachedImage(url: url, server: server), "Prepared bytes must also provide immediate viewer pixels")
        await loader.goOffline()
        let relaunched = BooruViewerImageCache(directory: root, loadData: { url, _ in try await loader.load(url) })
        XCTAssertNil(relaunched.cachedImage(url: url, server: server))
        await relaunched.prefetch(url: url, server: server)
        XCTAssertNotNil(relaunched.cachedImage(url: url, server: server), "Disk-cached images must become ready without a network request")
        let requests = await loader.calls
        XCTAssertEqual(requests, 1)
        await relaunched.clear()
        XCTAssertNil(relaunched.cachedImage(url: url, server: server))
    }

    func testViewerNeverUsesPreviewAsFullMedia() {
        let server = BooruServer.presets[0]
        var post = BooruFixtureSource.post(1, server: server)
        post.fileURL = nil; post.sampleURL = nil
        XCTAssertNotNil(post.displayURL)
        XCTAssertNil(post.viewerURL(original: false))
        post.fileURL = URL(string: "https://example.test/animated.gif")
        post.sampleURL = URL(string: "https://example.test/still.jpg")
        post.fileExtension = "gif"
        XCTAssertEqual(post.viewerURL(original: false), post.fileURL)
    }
    @MainActor func testClearDuringDownloadCannotResurrectPreview() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let loader = ThumbnailLoader(data: preview(), delay: .seconds(1))
        let cache = BooruThumbnailCache(directory: root, loadData: { url, _ in try await loader.load(url) })
        let task = Task { try await cache.image(url: URL(string: "https://example.test/late.png")!, server: BooruServer.presets[0]) }
        for _ in 0..<100 {
            if await loader.calls > 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let calls = await loader.calls; XCTAssertEqual(calls, 1)
        await cache.clear()
        do { _ = try await task.value; XCTFail("An invalidated request must not repopulate the cache") } catch { }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        XCTAssertTrue(files.isEmpty)
    }
    @MainActor func testPrefetchPopulatesMemoryCacheForImmediateSynchronousRead() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let loader = ThumbnailLoader(data: preview(), delay: .milliseconds(5))
        let cache = BooruThumbnailCache(directory: root, loadData: { url, _ in try await loader.load(url) })
        let url = URL(string: "https://example.test/prefetch.png")!, server = BooruServer.presets[0]
        XCTAssertNil(cache.cachedImage(url: url, server: server))
        cache.prefetch([(url, server)])
        for _ in 0..<100 {
            if cache.cachedImage(url: url, server: server) != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNotNil(cache.cachedImage(url: url, server: server))
        let calls = await loader.calls
        XCTAssertEqual(calls, 1)
    }

    @MainActor func testOverlappingPrefetchWindowsShareGlobalConcurrencyLimit() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let loader = ThumbnailLoader(data: preview(), delay: .milliseconds(40))
        let cache = BooruThumbnailCache(directory: root, loadData: { url, _ in try await loader.load(url) })
        let server = BooruServer.presets[0]
        let urls = (0..<8).map { URL(string: "https://example.test/\($0).png")! }
        for _ in 0..<12 { cache.prefetch(urls.map { ($0, server) }) }
        for _ in 0..<300 {
            if urls.allSatisfy({ cache.cachedImage(url: $0, server: server) != nil }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(urls.allSatisfy { cache.cachedImage(url: $0, server: server) != nil })
        let calls = await loader.calls, peak = await loader.peakActive
        XCTAssertEqual(calls, urls.count, "Overlapping cells must share the same work")
        XCTAssertLessThanOrEqual(peak, 2, "The limit must apply across all prefetch calls")
    }

    @MainActor func testCancellingPrefetchDiscardsQueuedWork() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let loader = ThumbnailLoader(data: preview(), delay: .milliseconds(100))
        let cache = BooruThumbnailCache(directory: root, loadData: { url, _ in try await loader.load(url) })
        let server = BooruServer.presets[0]
        cache.prefetch((0..<12).map { (URL(string: "https://example.test/cancel-\($0).png")!, server) })
        for _ in 0..<100 {
            if await loader.calls == 2 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        await cache.cancelPrefetch()
        try await Task.sleep(for: .milliseconds(250))
        let calls = await loader.calls
        XCTAssertEqual(calls, 2, "Leaving the image mode must discard speculative queued downloads")
    }

    @MainActor func testRepeatedPrefetchCancellationKeepsSharedDownloadsWithinLimit() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let loader = ThumbnailLoader(data: preview(), delay: .milliseconds(200))
        let cache = BooruThumbnailCache(directory: root, loadData: { url, _ in try await loader.load(url) })
        let server = BooruServer.presets[0]
        cache.prefetch((0..<8).map { (URL(string: "https://example.test/initial-\($0).png")!, server) })
        for _ in 0..<100 {
            if await loader.calls == 2 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        var finalURLs: [URL] = []
        for wave in 0..<4 {
            await cache.cancelPrefetch()
            finalURLs = (0..<4).map { URL(string: "https://example.test/wave-\(wave)-\($0).png")! }
            cache.prefetch(finalURLs.map { ($0, server) })
            try await Task.sleep(for: .milliseconds(10))
        }
        for _ in 0..<300 {
            if finalURLs.allSatisfy({ cache.cachedImage(url: $0, server: server) != nil }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(finalURLs.allSatisfy { cache.cachedImage(url: $0, server: server) != nil })
        let peak = await loader.peakActive
        XCTAssertLessThanOrEqual(peak, 2, "Cancelled workers must count until their shared downloads finish")
    }
}

final class ThumbnailLoadingTests: XCTestCase {
    private func directory() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true) }
    @MainActor private func preview() -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { context in UIColor.systemRed.setFill(); context.fill(CGRect(x: 0, y: 0, width: 40, height: 40)) }.pngData()!
    }

    func testGateRunsAFewAtOnceNewestFirstAndDropsCancelledWaiters() async throws {
        let gate = LoadGate(limit: 2)
        let log = OrderLog()
        // The test lets each blocker finish when it chooses, and waits for each step to land, rather than racing
        // sleeps: when both blockers ended together, "old" and "new" ran at once and either could log first.
        let holds = [Latch(), Latch()]
        func waiting(_ count: Int) async throws {
            for _ in 0..<400 where await gate.waitingCount != count { try await Task.sleep(for: .milliseconds(5)) }
            let now = await gate.waitingCount
            XCTAssertEqual(now, count)
        }
        let started = OrderLog()
        let blockers = (0..<2).map { index in
            Task { try await gate.run { await started.add("b\(index)"); await holds[index].wait(); await log.add("b\(index)") } }
        }
        for _ in 0..<400 where await started.items.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        let old = Task { try await gate.run { await log.add("old") } }
        try await waiting(1)
        let gone = Task { try await gate.run { await log.add("gone") } }
        try await waiting(2)
        let new = Task { try await gate.run { await log.add("new") } }
        try await waiting(3)
        // Two run; the rest wait.
        gone.cancel()
        try await waiting(2)
        // One slot frees while the other blocker still holds its own, so the two waiting run one after the other.
        await holds[0].open()
        try await blockers[0].value
        try await new.value; try await old.value
        let order = await log.items
        XCTAssertEqual(order, ["b0", "new", "old"], "The newest waiting runs first")
        await holds[1].open()
        try await blockers[1].value
        do { try await gone.value; XCTFail("A cancelled waiter never runs") } catch {}
        let final = await log.items
        XCTAssertFalse(final.contains("gone"))
    }

    @MainActor func testADownloadNoCellWaitsForIsCancelled() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let loader = SlowLoader(data: preview())
        let cache = BooruThumbnailCache(directory: root, keptDirectory: root.appendingPathComponent("kept"), loadData: { url, _ in try await loader.load(url) })
        let server = BooruServer.presets[0]
        let cell = Task { try await cache.image(url: URL(string: "https://example.test/left.png")!, server: server) }
        for _ in 0..<100 where await loader.started == 0 { try await Task.sleep(for: .milliseconds(5)) }
        cell.cancel()
        try await Task.sleep(for: .milliseconds(100))
        let finished = await loader.finished, cancelled = await loader.cancelled
        XCTAssertEqual(finished, 0)
        XCTAssertEqual(cancelled, 1, "A cell scrolled past stops its download")
    }

    @MainActor func testASavedImageKeepsItsThumbnailWhenTheCacheIsCleared() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let kept = root.appendingPathComponent("kept")
        let loader = SlowLoader(data: preview(), delay: .milliseconds(5))
        let cache = BooruThumbnailCache(directory: root.appendingPathComponent("cache"), keptDirectory: kept, loadData: { url, _ in try await loader.load(url) })
        let server = BooruServer.presets[0]
        let saved = BooruPost(serverID: server.id, postID: 7, width: 40, height: 40, tags: [], artists: [], rating: "g", score: 0, fileExtension: "png")
        let other = BooruPost(serverID: server.id, postID: 8, width: 40, height: 40, tags: [], artists: [], rating: "g", score: 0, fileExtension: "png")
        await cache.setSaved { _, post in post == 7 }
        let first = try await cache.image(url: URL(string: "https://example.test/7.png")!, server: server, post: saved)
        _ = try await cache.image(url: URL(string: "https://example.test/8.png")!, server: server, post: other)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: kept.path).count, 1, "Only the saved image is kept")

        await cache.clear()
        await loader.goOffline()
        let back = try await cache.image(url: URL(string: "https://example.test/7.png")!, server: server, post: saved)
        XCTAssertEqual(back.size, first.size, "A saved image shows with the cache emptied and no network")

        cache.pruneKept(saved: ["\(server.id):8"])
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: kept.path).isEmpty, "An image no longer saved lets its thumbnail go")
    }
}

private actor OrderLog {
    var items: [String] = []
    func add(_ item: String) { items.append(item) }
}

/// Holds whoever waits on it until it is opened.
private actor Latch {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }; waiters = []
    }
}

private actor SlowLoader {
    let data: Data
    let delay: Duration
    var started = 0, finished = 0, cancelled = 0
    var offline = false
    init(data: Data, delay: Duration = .seconds(2)) { self.data = data; self.delay = delay }
    func goOffline() { offline = true }
    func load(_ url: URL) async throws -> Data {
        guard !offline else { throw URLError(.notConnectedToInternet) }
        started += 1
        do { try await Task.sleep(for: delay) } catch { cancelled += 1; throw error }
        finished += 1
        return data
    }
}

final class PageImageDecodeQueueTests: XCTestCase {
    @MainActor func testDecodeQueueLimitsIndependentRequests() async throws {
        let queue = PageImageDecodeQueue(limit: 2), probe = BlockingImageDecodeProbe()
        defer { probe.release() }
        let requests = (0..<8).map { id in Task { try await queue.perform { probe.decode(id) } } }
        try await waitForTwoDecodes(probe)
        XCTAssertEqual(probe.started.count, 2, "Only two independent decodes may enter ImageIO together")
        probe.release()
        var values: [Int] = []
        for request in requests { values.append(try await request.value) }
        XCTAssertEqual(Set(values), Set(0..<8))
        XCTAssertLessThanOrEqual(probe.peak, 2)
    }

    @MainActor func testCancellationSkipsQueuedDecodeAndKeepsRunningPermit() async throws {
        let queue = PageImageDecodeQueue(limit: 2), probe = BlockingImageDecodeProbe()
        defer { probe.release() }
        let first = Task { try await queue.perform { probe.decode(0) } }
        let second = Task { try await queue.perform { probe.decode(1) } }
        try await waitForTwoDecodes(probe)
        first.cancel()
        let obsolete = Task { try await queue.perform { probe.decode(2) } }
        let next = Task { try await queue.perform { probe.decode(3) } }
        await Task.yield()
        obsolete.cancel()
        do { _ = try await obsolete.value; XCTFail("Queued cancelled work must not decode") } catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertEqual(Set(probe.started), [0, 1], "Cancelling a running decode must not free its slot early")
        probe.release()
        do { _ = try await first.value; XCTFail("The cancelled caller must not receive decoded pixels") } catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
        let secondValue = try await second.value, nextValue = try await next.value
        XCTAssertEqual(secondValue, 1); XCTAssertEqual(nextValue, 3)
        XCTAssertFalse(probe.started.contains(2))
        XCTAssertLessThanOrEqual(probe.peak, 2)
    }

    @MainActor private func waitForTwoDecodes(_ probe: BlockingImageDecodeProbe) async throws {
        for _ in 0..<200 {
            if probe.started.count >= 2 { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Decode workers did not start")
    }
}

private final class BlockingImageDecodeProbe: @unchecked Sendable {
    private let condition = NSCondition()
    private var blocked = true
    private var active = 0
    private var peakActive = 0
    private var startedIDs: [Int] = []
    var started: [Int] { condition.withLock { startedIDs } }
    var peak: Int { condition.withLock { peakActive } }
    func decode(_ id: Int) -> Int {
        condition.lock()
        active += 1; peakActive = max(peakActive, active); startedIDs.append(id)
        while blocked { condition.wait() }
        active -= 1
        condition.unlock()
        return id
    }
    func release() {
        condition.lock(); blocked = false; condition.broadcast(); condition.unlock()
    }
}

private actor ThumbnailLoader {
    let data: Data
    let delay: Duration
    var calls = 0
    var active = 0
    var peakActive = 0
    var offline = false
    init(data: Data, delay: Duration = .milliseconds(30)) { self.data = data; self.delay = delay }
    func goOffline() { offline = true }
    func load(_ url: URL) async throws -> Data {
        calls += 1
        guard !offline else { throw URLError(.notConnectedToInternet) }
        active += 1; peakActive = max(peakActive, active)
        defer { active -= 1 }
        try await Task.sleep(for: delay)
        return data
    }
}

final class ViewerDownloadLifetimeTests: XCTestCase {
    private let server = BooruServer.presets[0]
    private let url = URL(string: "https://example.test/viewer-original.png")!

    @MainActor private func png(_ color: UIColor) -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
            color.setFill(); context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }.pngData()!
    }

    @MainActor func testCancelingSpeculationPreservesVisibleOriginalRequest() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = png(.blue), loader = ControlledViewerDownload(payloads: [bytes])
        defer { Task { await loader.releaseAll() } }
        let cache = BooruViewerImageCache(directory: root, loadData: { _, _ in await loader.load() })
        let speculative = Task { try await cache.data(url: url, server: server) }
        let visible = Task { try await cache.data(url: url, server: server) }
        try await waitUntil { await cache.consumerCount(url: self.url, server: self.server) == 2 }
        speculative.cancel()
        do { _ = try await speculative.value; XCTFail("Canceled caller must return before the download completes") }
        catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
        let consumers = await cache.consumerCount(url: url, server: server)
        XCTAssertEqual(consumers, 1)
        await loader.release(1)
        let image = try await visible.value
        XCTAssertEqual(image, bytes)
        let count = await loader.requests
        XCTAssertEqual(count, 1)
    }

    @MainActor func testLastConsumerCancellationAllowsFreshRequestWithoutStaleCacheWrite() async throws {
        try await verifyRestart(clear: false)
    }

    @MainActor func testClearingCacheCancelsConsumersAndRejectsLateResponse() async throws {
        try await verifyRestart(clear: true)
    }

    @MainActor private func verifyRestart(clear: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let oldBytes = png(.blue), newBytes = png(.red)
        let loader = ControlledViewerDownload(payloads: [oldBytes, newBytes])
        defer { Task { await loader.releaseAll() } }
        let cache = BooruViewerImageCache(directory: root, loadData: { _, _ in await loader.load() })
        let old = Task { try await cache.data(url: url, server: server) }
        try await waitUntil { await loader.requests == 1 }
        if clear { await cache.clear() } else { old.cancel() }
        do { _ = try await old.value; XCTFail("The unused consumer must finish immediately") }
        catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
        let current = Task { try await cache.data(url: url, server: server) }
        try await waitUntil { await loader.requests == 2 }
        // Simulate a transport that finishes after cancellation, out of order.
        await loader.release(2)
        let value = try await current.value
        XCTAssertEqual(value, newBytes)
        await loader.release(1)
        let cached = try await cache.data(url: url, server: server)
        XCTAssertEqual(cached, newBytes)
        let count = await loader.requests
        XCTAssertEqual(count, 2)
    }

    @MainActor private func waitUntil(_ condition: () async -> Bool) async throws {
        for _ in 0..<200 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Viewer download did not reach the expected state")
        throw URLError(.timedOut)
    }
}

private actor ControlledViewerDownload {
    let payloads: [Data]
    private(set) var requests = 0
    private var gates: [Int: CheckedContinuation<Void, Never>] = [:]
    init(payloads: [Data]) { self.payloads = payloads }
    func load() async -> Data {
        requests += 1
        let index = requests
        await withCheckedContinuation { gates[index] = $0 }
        return payloads[min(index - 1, payloads.count - 1)]
    }
    func release(_ request: Int) { gates.removeValue(forKey: request)?.resume() }
    func releaseAll() {
        let pending = gates.values
        gates.removeAll()
        for continuation in pending { continuation.resume() }
    }
}
