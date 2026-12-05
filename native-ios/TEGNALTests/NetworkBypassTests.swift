import XCTest
import Network
import WebKit
@testable import TEGNAL

final class NetworkBypassTests: XCTestCase {
    /// A TLS 1.2-shaped ClientHello record whose only extension names `host`.
    static func hello(_ host: String) -> [UInt8] {
        let name = Array(host.utf8)
        func short(_ value: Int) -> [UInt8] { [UInt8(value >> 8), UInt8(value & 0xFF)] }
        let serverName = short(0) + short(name.count + 5) + short(name.count + 3) + [0] + short(name.count) + name
        let padding = short(21) + short(4) + [0, 0, 0, 0]
        let extensions = padding + serverName
        var body: [UInt8] = [3, 3] + [UInt8](repeating: 7, count: 32) + [0]
        body += short(2) + [0x13, 0x01] + [1, 0] + short(extensions.count) + extensions
        let handshake = [1, 0] + short(body.count) + body
        return [0x16, 3, 1] + short(handshake.count) + handshake
    }

    func testServerNameIsFoundAndNeverWholeInOnePiece() throws {
        let host = "filtered.example"
        let record = Self.hello(host)
        XCTAssertEqual(ClientHelloSplitter.recordLength(record), record.count)
        let range = try XCTUnwrap(ClientHelloSplitter.serverNameRange(record))
        XCTAssertEqual(String(decoding: record[range], as: UTF8.self), host)

        let segments = ClientHelloSplitter.pieces(record, mode: .segments)
        XCTAssertEqual(segments.count, 2)
        XCTAssertEqual(segments.flatMap { $0 }, record)
        for piece in segments { XCTAssertFalse(String(decoding: piece, as: UTF8.self).contains(host)) }

        let records = ClientHelloSplitter.pieces(record, mode: .records)
        XCTAssertEqual(records.count, 2)
        var joined: [UInt8] = []
        for piece in records {
            XCTAssertEqual(ClientHelloSplitter.recordLength(piece), piece.count)
            XCTAssertEqual(Array(piece[..<3]), Array(record[..<3]))
            XCTAssertFalse(String(decoding: piece, as: UTF8.self).contains(host))
            joined += piece[5...]
        }
        XCTAssertEqual(joined, Array(record[5...]))
    }

    func testBrokenHellosAreLeftAlone() {
        XCTAssertNil(ClientHelloSplitter.recordLength([0x17, 3, 3, 0, 1, 0]))
        XCTAssertNil(ClientHelloSplitter.serverNameRange([0x16, 3, 1, 0, 2, 1, 0]))
        let record = Self.hello("a.example")
        for length in 0..<record.count { _ = ClientHelloSplitter.serverNameRange(Array(record[..<length])) }
        XCTAssertEqual(ClientHelloSplitter.pieces([0x16, 3, 1], mode: .records), [[0x16, 3, 1]])
    }

    func testFilteredHostsAreRememberedByWebsiteForAWeek() {
        let now = Date()
        FilteredHosts.remember("img.bypass-test.example", now: now)
        defer { FilteredHosts.forget("bypass-test.example") }
        XCTAssertTrue(FilteredHosts.contains("www.bypass-test.example", now: now))
        XCTAssertFalse(FilteredHosts.contains("other-test.example", now: now))
        XCTAssertFalse(FilteredHosts.contains("www.bypass-test.example", now: now.addingTimeInterval(8 * 24 * 3600)))
        FilteredHosts.forget("bypass-test.example")
        XCTAssertFalse(FilteredHosts.contains("www.bypass-test.example", now: now))
    }

    /// A website on this device: it cuts the first `refusals` connections after reading the hello,
    /// then answers each later one with what it received, behind a mark.
    private final class Website: @unchecked Sendable {
        let listener: NWListener
        let queue = DispatchQueue(label: "bypass.test.website")
        var refusals: Int
        var received: [[UInt8]] = []
        let expected: Int

        init(refusals: Int, expected: Int) throws {
            self.refusals = refusals
            self.expected = expected
            listener = try NWListener(using: .tcp, on: .any)
        }

        func start() async -> UInt16 {
            await withCheckedContinuation { continuation in
                listener.stateUpdateHandler = { [listener] state in
                    if case .ready = state { continuation.resume(returning: listener.port?.rawValue ?? 0) }
                }
                listener.newConnectionHandler = { [self] connection in
                    connection.start(queue: queue)
                    read(connection, [])
                }
                listener.start(queue: queue)
            }
        }

        private func read(_ connection: NWConnection, _ soFar: [UInt8]) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [self] data, _, complete, error in
                let bytes = soFar + [UInt8](data ?? Data())
                guard bytes.count >= expected || complete || error != nil else { read(connection, bytes); return }
                received.append(bytes)
                if refusals > 0 {
                    refusals -= 1
                    connection.cancel()
                } else {
                    connection.send(content: Data([0xAA] + bytes), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
                }
            }
        }
    }

    private func exchange(proxy port: NWEndpoint.Port, target: UInt16, hello: [UInt8]) async throws -> (head: String, body: [UInt8]) {
        let queue = DispatchQueue(label: "bypass.test.client")
        let client = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        defer { client.cancel() }
        client.start(queue: queue)
        func receive() async throws -> (Data, Bool) {
            try await withCheckedThrowingContinuation { continuation in
                client.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, complete, error in
                    if let error, data == nil { continuation.resume(throwing: error) } else { continuation.resume(returning: (data ?? Data(), complete || error != nil)) }
                }
            }
        }
        client.send(content: Data("CONNECT 127.0.0.1:\(target) HTTP/1.1\r\nHost: 127.0.0.1:\(target)\r\n\r\n".utf8), completion: .contentProcessed { _ in })
        var bytes: [UInt8] = []
        let end = Array("\r\n\r\n".utf8)
        var headEnd: Int?
        while headEnd == nil {
            let (data, complete) = try await receive()
            bytes += data
            headEnd = bytes.indices.first { $0 + 4 <= bytes.count && Array(bytes[$0..<$0 + 4]) == end }
            if complete && headEnd == nil { throw URLError(.networkConnectionLost) }
        }
        let head = String(decoding: bytes[..<headEnd!], as: UTF8.self)
        bytes.removeFirst(headEnd! + 4)
        guard head.contains(" 200 ") else { return (head, []) }
        client.send(content: Data(hello), completion: .contentProcessed { _ in })
        while true {
            let (data, complete) = try await receive()
            bytes += data
            if complete { break }
        }
        return (head, bytes)
    }

    private func started(_ proxy: HelloSplitProxy) async throws -> NWEndpoint.Port {
        await withCheckedContinuation { continuation in
            proxy.onReady = { proxy.onReady = nil; continuation.resume() }
            proxy.start()
        }
        return try XCTUnwrap(proxy.port)
    }

    func testTunnelCarriesTheHelloAndTheAnswer() async throws {
        let record = Self.hello("filtered.example")
        let website = try Website(refusals: 0, expected: record.count)
        let target = await website.start()
        defer { website.listener.cancel() }
        let proxy = HelloSplitProxy(patience: 3)
        let port = try await started(proxy)
        defer { proxy.stop() }

        let reply = try await exchange(proxy: port, target: target, hello: record)
        XCTAssertTrue(reply.head.hasPrefix("HTTP/1.1 200"))
        XCTAssertEqual(reply.body, [0xAA] + ClientHelloSplitter.pieces(record, mode: .records).flatMap { $0 })
    }

    func testACutConnectionIsTriedAgainAnotherWayAndThatWayIsKept() async throws {
        let record = Self.hello("filtered.example")
        let website = try Website(refusals: 1, expected: record.count)
        let target = await website.start()
        defer { website.listener.cancel() }
        let proxy = HelloSplitProxy(patience: 3)
        var attempts: [HelloSplitProxy.Attempt] = []
        proxy.onAttempt = { _, attempt in attempts.append(attempt) }
        let port = try await started(proxy)
        defer { proxy.stop() }

        let reply = try await exchange(proxy: port, target: target, hello: record)
        XCTAssertEqual(reply.body, [0xAA] + record)
        XCTAssertEqual(attempts.map(\.mode), [.records, .segments])

        // The way that worked is the first one tried next time.
        attempts = []
        let again = try await exchange(proxy: port, target: target, hello: record)
        XCTAssertEqual(again.body, [0xAA] + record)
        XCTAssertEqual(attempts.map(\.mode), [.segments])
    }

    func testOnlyTunnelsToWebPortsAreAccepted() async throws {
        let proxy = HelloSplitProxy(patience: 3)
        let port = try await started(proxy)
        defer { proxy.stop() }
        let reply = try await exchange(proxy: port, target: 25, hello: [])
        XCTAssertTrue(reply.head.hasPrefix("HTTP/1.1 403"))
    }
}

final class SiteCooldownTests: XCTestCase {
    private func response(_ status: Int, _ headers: [String: String] = [:]) -> HTTPURLResponse {
        HTTPURLResponse(url: URL(string: "https://cdn.example.test/a.jpg")!, statusCode: status, httpVersion: nil, headerFields: headers)!
    }

    func testRefusalsAreTooManyRequestsOrABotShieldNotAPrivateImage() {
        XCTAssertNotNil(SiteCooldown.refusal(response(429)))
        XCTAssertEqual(SiteCooldown.refusal(response(429, ["Retry-After": "40"])), .some(40))
        XCTAssertNotNil(SiteCooldown.refusal(response(503)))
        XCTAssertNotNil(SiteCooldown.refusal(response(403, ["cf-mitigated": "challenge"])))
        XCTAssertNotNil(SiteCooldown.refusal(response(403, ["Server": "cloudflare", "Content-Type": "text/html; charset=UTF-8"])))
        XCTAssertNil(SiteCooldown.refusal(response(403, ["Content-Type": "image/jpeg"])), "One private image is not a block")
        XCTAssertNil(SiteCooldown.refusal(response(200)))
        XCTAssertNil(SiteCooldown.refusal(response(404)))
    }

    func testEachRefusalInARowPausesTheWholeSiteLongerUntilItAnswers() {
        var clock = Date(timeIntervalSince1970: 1000)
        let cooldown = SiteCooldown(now: { clock }, notifies: false)
        XCTAssertNil(cooldown.cooling("cdn.example.test"))
        cooldown.refused("cdn.example.test", retryAfter: nil)
        XCTAssertEqual(cooldown.cooling("api.example.test"), clock.addingTimeInterval(15), "A refusal pauses every address of the site")
        clock += 16
        XCTAssertNil(cooldown.cooling("cdn.example.test"))
        cooldown.refused("cdn.example.test", retryAfter: nil)
        XCTAssertEqual(cooldown.cooling("cdn.example.test"), clock.addingTimeInterval(60), "The next refusal in a row waits longer")
        clock += 61
        cooldown.refused("cdn.example.test", retryAfter: 900)
        XCTAssertEqual(cooldown.cooling("cdn.example.test"), clock.addingTimeInterval(900), "The website's own wait wins when longer")
        clock += 901
        cooldown.answered("cdn.example.test")
        cooldown.refused("cdn.example.test", retryAfter: nil)
        XCTAssertEqual(cooldown.cooling("cdn.example.test"), clock.addingTimeInterval(15), "An answer starts the count again")
        cooldown.clear("example.test")
        XCTAssertNil(cooldown.cooling("cdn.example.test"), "Try Again ends the pause")
    }

    func testRequestsToOneSiteStartTogetherThenAtSixteenASecond() async throws {
        let cooldown = SiteCooldown(notifies: false)
        let burst = Date()
        for _ in 0..<Int(SiteCooldown.burst) { try await cooldown.pace("img.example.test") }
        XCTAssertLessThan(Date().timeIntervalSince(burst), 0.1, "A screen of thumbnails starts at once")
        let start = Date()
        for _ in 0..<8 { try await cooldown.pace("img.example.test") }
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 0.4, "Then sixteen a second")
        let other = Date()
        try await cooldown.pace("other.test")
        XCTAssertLessThan(Date().timeIntervalSince(other), 0.1, "Another website has its own pace")
    }

    func testAPausedSiteIsNotAskedAndAnsweringSitesAre() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RefusingSite.self]
        RefusingSite.reset()
        let sessions = RoutedSessions(configuration: config, delegate: nil, mode: .image, guarded: true)
        let host = "refuses-\(UUID().uuidString.prefix(8).lowercased()).test"
        let url = URL(string: "https://\(host)/a.jpg")!
        let (_, first) = try await sessions.data(for: URLRequest(url: url))
        XCTAssertEqual((first as? HTTPURLResponse)?.statusCode, 429)
        XCTAssertNotNil(SiteCooldown.shared.cooling(host))
        do { _ = try await sessions.data(for: URLRequest(url: url)); XCTFail("A paused website is not asked") }
        catch { XCTAssertTrue(error is SiteCooldown.Refusing) }
        XCTAssertEqual(RefusingSite.requests, 1)
        SiteCooldown.shared.clear(SiteClearance.domain(of: host))
        RefusingSite.refuse = false
        let (_, again) = try await sessions.data(for: URLRequest(url: url))
        XCTAssertEqual((again as? HTTPURLResponse)?.statusCode, 200)
    }
}

/// A website that answers "too many requests" until told otherwise.
private final class RefusingSite: URLProtocol {
    nonisolated(unsafe) static var refuse = true
    nonisolated(unsafe) static var requests = 0
    static func reset() { refuse = true; requests = 0 }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests += 1
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.refuse ? 429 : 200, httpVersion: nil, headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data([1]))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Strong Network Security's three switches, one per viewing mode, and image mode's quiet route reset.
final class NetworkBypassModeTests: XCTestCase {
    private let keys = [NetworkBypass.legacyKey] + NetworkBypass.Mode.allCases.map(NetworkBypass.key)
    private var saved: [Any?] = []
    private var proxyWasRunning = false

    override func setUp() {
        super.setUp()
        saved = keys.map { ContentPreferences.defaults.object(forKey: $0) }
        proxyWasRunning = NetworkBypass.proxy.port != nil
    }

    override func tearDown() {
        for (key, value) in zip(keys, saved) { ContentPreferences.defaults.set(value, forKey: key) }
        if proxyWasRunning { NetworkBypass.proxy.start() } else { NetworkBypass.proxy.stop() }
        super.tearDown()
    }

    private func set(image: Bool, comics: Bool, video: Bool) {
        let defaults = ContentPreferences.defaults
        defaults.removeObject(forKey: NetworkBypass.legacyKey)
        defaults.set(image, forKey: NetworkBypass.key(.image))
        defaults.set(comics, forKey: NetworkBypass.key(.comics))
        defaults.set(video, forKey: NetworkBypass.key(.video))
    }

    func testTheOldSwitchSeedsEveryModeOnce() throws {
        let name = "bypass-migration-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        for mode in NetworkBypass.Mode.allCases { XCTAssertTrue(NetworkBypass.isOn(mode, in: defaults), "On by default") }

        defaults.set(false, forKey: NetworkBypass.legacyKey)
        for mode in NetworkBypass.Mode.allCases { XCTAssertFalse(NetworkBypass.isOn(mode, in: defaults), "Read through before the move") }
        defaults.set(true, forKey: NetworkBypass.key(.video))
        NetworkBypass.migrate(defaults)
        XCTAssertNil(defaults.object(forKey: NetworkBypass.legacyKey), "The old switch is gone")
        XCTAssertEqual(defaults.object(forKey: NetworkBypass.key(.image)) as? Bool, false)
        XCTAssertEqual(defaults.object(forKey: NetworkBypass.key(.comics)) as? Bool, false)
        XCTAssertEqual(defaults.object(forKey: NetworkBypass.key(.video)) as? Bool, true, "A mode already set keeps its own value")

        defaults.set(true, forKey: NetworkBypass.legacyKey)
        defaults.set(false, forKey: NetworkBypass.key(.image))
        NetworkBypass.migrate(defaults)
        XCTAssertFalse(NetworkBypass.isOn(.image, in: defaults), "A stray old value never overrides a mode")
    }

    func testEachModeTakesTheSplitRouteOnlyWhileItsOwnSwitchIsOn() throws {
        NetworkBypass.proxy.start()
        XCTAssertNotNil(NetworkBypass.proxy.port)
        set(image: false, comics: true, video: false)
        XCTAssertTrue(NetworkBypass.isOn, "The proxy runs while any mode wants it")
        XCTAssertNil(NetworkBypass.route(for: .image))
        XCTAssertNotNil(NetworkBypass.route(for: .comics))
        XCTAssertNil(NetworkBypass.route(for: .video))

        let host = "filtered-\(UUID().uuidString.prefix(8).lowercased()).test"
        FilteredHosts.remember(host)
        defer { FilteredHosts.forget(host) }
        let url = URL(string: "https://\(host)/a.jpg")
        let image = RoutedSessions(configuration: .ephemeral, delegate: nil, mode: .image)
        let comics = RoutedSessions(configuration: .ephemeral, delegate: nil, mode: .comics)
        defer { image.invalidate(); comics.invalidate() }
        XCTAssertNil(image.bypass)
        XCTAssertTrue(image.session(for: url) === image.plain, "Image mode never takes the split route while its switch is off")
        XCTAssertNotNil(comics.bypass)
        XCTAssertFalse(comics.session(for: url) === comics.plain, "Comics still does, for a website it filters")

        set(image: true, comics: false, video: false)
        XCTAssertNotNil(image.bypass, "Turned on, it applies without a relaunch")
        XCTAssertFalse(image.session(for: url) === image.plain)
        XCTAssertTrue(comics.session(for: url) === comics.plain)

        set(image: false, comics: false, video: false)
        XCTAssertFalse(NetworkBypass.isOn)
        XCTAssertTrue(EncryptedDNS.choices.contains(.off))
    }

    @MainActor func testWebProfilesFollowTheirModesSwitch() throws {
        set(image: true, comics: true, video: true)
        NetworkBypass.proxy.start()
        let image = WKWebsiteDataStore.nonPersistent()
        let video = WKWebsiteDataStore.nonPersistent()
        NetworkBypass.apply(to: image, mode: .image)
        NetworkBypass.apply(to: video, mode: .video)
        XCTAssertEqual(image.proxyConfigurations.count, 1)
        XCTAssertEqual(video.proxyConfigurations.count, 1)

        ContentPreferences.defaults.set(false, forKey: NetworkBypass.key(.image))
        NetworkBypass.reapply()
        XCTAssertTrue(image.proxyConfigurations.isEmpty, "A profile already open leaves the route at once")
        XCTAssertEqual(video.proxyConfigurations.count, 1, "Other modes' profiles keep theirs")

        ContentPreferences.defaults.set(true, forKey: NetworkBypass.key(.image))
        NetworkBypass.reapply()
        XCTAssertEqual(image.proxyConfigurations.count, 1)
    }

    func testAConnectionFailureResetsTheRouteAndIsAskedOnceMore() async throws {
        var calls = 0
        var resets: [String?] = []
        let answer = try await RouteReset.retryingOnce(host: "img.example.test", reset: { resets.append($0) }) { () async throws -> Int in
            calls += 1
            if calls == 1 { throw URLError(.secureConnectionFailed) }
            return 7
        }
        XCTAssertEqual(answer, 7)
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(resets, ["img.example.test"])

        // A second failure is the answer: no loop.
        calls = 0; resets = []
        do {
            _ = try await RouteReset.retryingOnce(host: "img.example.test", reset: { resets.append($0) }) { () async throws -> Int in
                calls += 1
                throw URLError(calls == 1 ? .timedOut : .cannotFindHost)
            }
            XCTFail("The second failure is thrown")
        } catch { XCTAssertEqual((error as? URLError)?.code, .cannotFindHost) }
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(resets.count, 1)

        // Refusals and checks keep today's flow: no reset, no second try.
        let refusals: [Error] = [BooruError.validationRequired, BooruError.rateLimited, BooruError.authentication, URLError(.cancelled), URLError(.badServerResponse)]
        for refusal in refusals {
            calls = 0; resets = []
            _ = try? await RouteReset.retryingOnce(host: "img.example.test", reset: { resets.append($0) }) { () async throws -> Int in
                calls += 1
                throw refusal
            }
            XCTAssertEqual(calls, 1, "\(refusal)")
            XCTAssertTrue(resets.isEmpty, "\(refusal)")
        }
        for code in [URLError.secureConnectionFailed, .networkConnectionLost, .timedOut, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed] {
            XCTAssertTrue(RouteReset.isConnectionFailure(URLError(code)), "\(code)")
        }
    }

    func testResettingAWebsiteForgetsItsRouteAndEndsItsPause() {
        let host = "img.reset-\(UUID().uuidString.prefix(8).lowercased()).test"
        FilteredHosts.remember(host)
        SiteCooldown.shared.refused(host, retryAfter: 60)
        XCTAssertTrue(FilteredHosts.contains(host))
        XCTAssertNotNil(SiteCooldown.shared.cooling(host))
        RouteReset.reset(host: host)
        XCTAssertFalse(FilteredHosts.contains(host))
        XCTAssertNil(SiteCooldown.shared.cooling(host))
    }
}
