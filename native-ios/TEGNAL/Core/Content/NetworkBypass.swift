import Foundation
import Network
import WebKit

/// Strong Network Security: the app's own way past a network that cuts connections by the website
/// name it reads in the first packet. A small proxy inside the app sends that first packet (the TLS
/// ClientHello) in pieces, so the name never appears whole, and looks names up over encrypted DNS.
/// The website's certificate is still checked end to end by URLSession or WebKit; the proxy only
/// moves bytes. Each viewing mode has its own switch: one network may need it for one kind of
/// website and be broken by it for another.
enum NetworkBypass {
    /// The viewing mode a connection belongs to.
    enum Mode: String, CaseIterable, Sendable {
        case image, comics, video

        var titleKey: String {
            switch self {
            case .image: return "Image Mode"
            case .comics: return "Comics Mode"
            case .video: return "Video Mode"
            }
        }
    }

    /// The one switch from before each mode had its own; a stored value seeds all three, once.
    static let legacyKey = "network.bypass"
    static func key(_ mode: Mode) -> String { legacyKey + "." + mode.rawValue }
    static let proxy = HelloSplitProxy()

    static func isOn(_ mode: Mode, in defaults: UserDefaults = ContentPreferences.defaults) -> Bool {
        defaults.object(forKey: key(mode)) as? Bool ?? defaults.object(forKey: legacyKey) as? Bool ?? true
    }

    /// Whether any mode's switch is on: the proxy runs, and Encrypted DNS can't be Off.
    static var isOn: Bool { Mode.allCases.contains { isOn($0) } }

    /// Turns one mode's switch and applies it at once: the proxy, and the web pages already open.
    static func set(_ on: Bool, for mode: Mode) {
        ContentPreferences.defaults.set(on, forKey: key(mode))
        applyStored()
    }

    /// The old single switch becomes the three.
    static func migrate(_ defaults: UserDefaults = ContentPreferences.defaults) {
        guard let old = defaults.object(forKey: legacyKey) as? Bool else { return }
        for mode in Mode.allCases where defaults.object(forKey: key(mode)) == nil { defaults.set(old, forKey: key(mode)) }
        defaults.removeObject(forKey: legacyKey)
    }

    /// Starts or stops the proxy to match the stored choices, and points the web profiles already
    /// set up at it or away from it. Called at launch, when the app returns to the front, and when a
    /// choice changes.
    static func applyStored() {
        migrate()
        // Off is not a choice while the bypass is on, so a stored Off becomes Auto.
        if isOn, ContentPreferences.defaults.string(forKey: PrivacySettings.encryptedDNSKey) == EncryptedDNS.off.rawValue {
            ContentPreferences.defaults.set(EncryptedDNS.automatic.rawValue, forKey: PrivacySettings.encryptedDNSKey)
        }
        if isOn && !ContentPreferences.isIsolated { proxy.start() } else { proxy.stop() }
        if Thread.isMainThread { MainActor.assumeIsolated { reapply() } } else { Task { @MainActor in reapply() } }
    }

    /// The route through the proxy for one mode's connections, or nil while that mode's switch is off.
    static func route(for mode: Mode) -> ProxyConfiguration? {
        guard isOn(mode), let port = proxy.port else { return nil }
        return ProxyConfiguration(httpCONNECTProxy: .hostPort(host: .ipv4(.loopback), port: port))
    }

    /// Web profiles set up so far, with the mode each belongs to, so a changed switch reaches them.
    @MainActor private static let profiles = NSMapTable<WKWebsiteDataStore, NSString>.weakToStrongObjects()

    /// Web pages have no second try of their own, so their profile always takes the mode's route.
    @MainActor static func apply(to store: WKWebsiteDataStore, mode: Mode) {
        profiles.setObject(mode.rawValue as NSString, forKey: store)
        store.proxyConfigurations = route(for: mode).map { [$0] } ?? []
    }

    @MainActor static func reapply() {
        for case let store as WKWebsiteDataStore in profiles.keyEnumerator().allObjects {
            guard let mode = profiles.object(forKey: store).flatMap({ Mode(rawValue: $0 as String) }) else { continue }
            store.proxyConfigurations = route(for: mode).map { [$0] } ?? []
        }
    }
}

/// A load that failed to connect sends its website back to the usual route (Reset Website Routes,
/// for that website) and is asked once more, quietly, before the failure shows. A network that
/// changed since the route was learned, or a pause that no longer applies, then costs nothing.
/// Refusals and bot checks (401, 403, 429) are answers, not connection failures, and keep their flow.
enum RouteReset {
    /// The failures the connection help speaks to: the connection was cut, never made, or the name never found.
    static func isConnectionFailure(_ error: Error) -> Bool {
        let error = error as NSError
        guard error.domain == NSURLErrorDomain else { return false }
        return [URLError.secureConnectionFailed, .networkConnectionLost, .timedOut, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed]
            .map(\.rawValue).contains(error.code)
    }

    /// The website goes back to its usual route and any pause on it ends.
    static func reset(host: String?) {
        guard let host, !host.isEmpty else { return }
        FilteredHosts.forget(host)
        SiteCooldown.shared.clear(SiteClearance.domain(of: host))
    }

    /// Runs `work`; after a connection failure, resets the website's routes and runs it once more.
    /// The second failure is thrown as it is, so a failing website is never asked in a loop.
    static func retryingOnce<T>(host: String?, isolation: isolated (any Actor)? = #isolation,
                                reset: (String?) -> Void = { RouteReset.reset(host: $0) },
                                _ work: () async throws -> T) async throws -> T {
        do { return try await work() }
        catch {
            guard !Task.isCancelled, isConnectionFailure(error) else { throw error }
            reset(host)
            return try await work()
        }
    }
}

/// Websites that answered only through the split route. They skip the plain route for a week, so a
/// filtered site costs one failed connection rather than one per request.
enum FilteredHosts {
    private static let key = "network.filteredHosts"
    private static let memory: TimeInterval = 7 * 24 * 3600
    private static let lock = NSLock()
    private nonisolated(unsafe) static var loaded: [String: TimeInterval]?

    private static func load() -> [String: TimeInterval] {
        if let loaded { return loaded }
        let stored = ContentPreferences.defaults.dictionary(forKey: key) as? [String: TimeInterval] ?? [:]
        loaded = stored
        return stored
    }

    static func contains(_ host: String?, now: Date = Date()) -> Bool {
        guard let host, !host.isEmpty else { return false }
        return lock.withLock { (load()[SiteClearance.domain(of: host)] ?? 0) > now.timeIntervalSince1970 }
    }

    static func remember(_ host: String?, now: Date = Date()) {
        guard let host, !host.isEmpty else { return }
        lock.withLock {
            var hosts = load().filter { $0.value > now.timeIntervalSince1970 }
            hosts[SiteClearance.domain(of: host)] = now.timeIntervalSince1970 + memory
            loaded = hosts
            ContentPreferences.defaults.set(hosts, forKey: key)
        }
    }

    /// Every website goes back to its plain route; one that still needs the split route finds it again.
    static func forgetAll() {
        lock.withLock {
            loaded = [:]
            ContentPreferences.defaults.removeObject(forKey: key)
        }
    }

    static func forget(_ host: String?) {
        guard let host, !host.isEmpty else { return }
        lock.withLock {
            var hosts = load()
            guard hosts.removeValue(forKey: SiteClearance.domain(of: host)) != nil else { return }
            loaded = hosts
            ContentPreferences.defaults.set(hosts, forKey: key)
        }
    }
}

/// A plain session and, for websites the network filters, the same session through the proxy.
final class RoutedSessions: @unchecked Sendable {
    let plain: URLSession
    private let configuration: URLSessionConfiguration
    private let delegate: URLSessionDelegate?
    private let lock = NSLock()
    private var split: URLSession?
    /// Pictures asked for in bulk (thumbnails, the viewer): paced per website, and held back while a
    /// website is refusing, so scrolling fast through a long list never looks like an attack to it.
    private let guarded: Bool
    /// The mode whose Strong Network Security switch decides whether the split route is there.
    let mode: NetworkBypass.Mode

    init(configuration: URLSessionConfiguration, delegate: URLSessionDelegate?, mode: NetworkBypass.Mode, guarded: Bool = false) {
        self.configuration = configuration
        self.delegate = delegate
        self.mode = mode
        self.guarded = guarded
        plain = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    /// The session through the proxy, or nil while this mode's switch is off.
    var bypass: URLSession? {
        guard let route = NetworkBypass.route(for: mode) else { return nil }
        return lock.withLock {
            if let split { return split }
            let copy = configuration.copy() as! URLSessionConfiguration
            copy.proxyConfigurations = [route]
            let session = URLSession(configuration: copy, delegate: delegate, delegateQueue: nil)
            split = session
            return session
        }
    }

    func session(for url: URL?) -> URLSession {
        guard FilteredHosts.contains(url?.host), let bypass else { return plain }
        return bypass
    }

    /// What name filtering looks like to a request: the connection is cut, or never answers, during the handshake.
    static func looksFiltered(_ error: Error) -> Bool {
        guard let error = error as? URLError else { return false }
        return [.secureConnectionFailed, .networkConnectionLost, .timedOut].contains(error.code)
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await perform(request.url) { try await $0.data(for: request) }
    }

    func download(for request: URLRequest, delegate: URLSessionTaskDelegate? = nil) async throws -> (URL, URLResponse) {
        try await perform(request.url, discard: { try? FileManager.default.removeItem(at: $0) }) { try await $0.download(for: request, delegate: delegate) }
    }

    /// Asks the route the website last answered on, and the other one when that looks filtered.
    /// A website that refuses on one route (too many requests, a block page) is asked once on the
    /// other: a block often holds one route only, and the one that answers is kept from then on.
    private func perform<T>(_ url: URL?, discard: (T) -> Void = { _ in }, _ work: (URLSession) async throws -> (T, URLResponse)) async throws -> (T, URLResponse) {
        let host = url?.host
        if guarded {
            if let until = SiteCooldown.shared.cooling(host) { throw SiteCooldown.Refusing(host: host ?? "", until: until) }
            try await SiteCooldown.shared.pace(host)
        }
        let first = session(for: url)
        let result: (T, URLResponse)
        do { result = try await work(first) }
        catch {
            guard !Task.isCancelled else { throw error }
            // The split route that no longer connects at all (its lookup or tunnel failing) sends the
            // website back to the plain route, as Reset Website Routes would.
            if first !== plain, RouteReset.isConnectionFailure(error) {
                FilteredHosts.forget(host)
                return try await work(plain)
            }
            guard Self.looksFiltered(error), let bypass else { throw error }
            let result = try await work(bypass)
            FilteredHosts.remember(host)
            return result
        }
        guard let retryAfter = SiteCooldown.refusal(result.1) else {
            if guarded { SiteCooldown.shared.answered(host) }
            return result
        }
        // Refused. The other route may still be welcome.
        if !Task.isCancelled, let other = first === plain ? bypass : plain,
           let second = try? await work(other), SiteCooldown.refusal(second.1) == nil {
            discard(result.0)
            if other === plain { FilteredHosts.forget(host) } else { FilteredHosts.remember(host) }
            if guarded { SiteCooldown.shared.answered(host) }
            return second
        }
        if guarded { SiteCooldown.shared.refused(host, retryAfter: retryAfter) }
        return result
    }

    func invalidate() {
        plain.invalidateAndCancel()
        lock.withLock { split }?.invalidateAndCancel()
    }
}

/// Websites asked for pictures too fast, or refusing them for a while. Scrolling through a long
/// library asks one website for hundreds of pictures; a website behind a bot shield answers that
/// with "too many requests" or a block page, and asking on regardless only lengthens the block.
/// Requests to a website start at most `perSecond` a second on average, with a burst of `burst` at
/// once so a screen of thumbnails comes in together, and once it refuses, none are sent
/// until it said to come back, or for 15 seconds, then a minute, then five; a picture that failed
/// meanwhile is asked again when the pause ends (`changed` is posted then).
final class SiteCooldown: @unchecked Sendable {
    static let shared = SiteCooldown()
    static let changed = Notification.Name("siteCooldownChanged")
    static let steps: [TimeInterval] = [15, 60, 300]
    /// A screen of thumbnails is two or three dozen pictures: they start together, and scrolling on
    /// keeps a steady 16 a second. Eight a second without a burst made a fast scroll stall for
    /// seconds at a time, each new screen waiting behind the one before.
    static let perSecond: Double = 16
    static let burst: Double = 32

    struct Refusing: LocalizedError {
        let host: String
        let until: Date
        var errorDescription: String? { L10n.text("network.cooldown.error") }
    }

    private let lock = NSLock()
    private var until: [String: Date] = [:]
    private var strikes: [String: Int] = [:]
    /// Each website's starts in hand (a token bucket), and when it was last filled.
    private var tokens: [String: (count: Double, at: Date)] = [:]
    private let now: () -> Date
    private let notifies: Bool

    init(now: @escaping () -> Date = Date.init, notifies: Bool = true) { self.now = now; self.notifies = notifies }

    private static func site(_ host: String?) -> String? {
        guard let host, !host.isEmpty else { return nil }
        return SiteClearance.domain(of: host)
    }

    /// Whether a website is refusing now, and until when.
    func cooling(_ host: String?) -> Date? {
        guard let site = Self.site(host) else { return nil }
        return lock.withLock {
            guard let date = until[site] else { return nil }
            if date > now() { return date }
            until[site] = nil
            return nil
        }
    }

    /// Websites refusing now, for the notice.
    var refusing: [(site: String, until: Date)] {
        lock.withLock { until.filter { $0.value > now() }.map { ($0.key, $0.value) }.sorted { $0.site < $1.site } }
    }

    /// Waits for this request's turn to start. A request cancelled while it waits (its cell scrolled
    /// away) hands its turn back, so the pictures on screen never queue behind ones no longer wanted.
    func pace(_ host: String?) async throws {
        guard let site = Self.site(host) else { return }
        let wait: TimeInterval = lock.withLock {
            let current = now()
            let held = tokens[site].map { min(Self.burst, $0.count + current.timeIntervalSince($0.at) * Self.perSecond) } ?? Self.burst
            tokens[site] = (held - 1, current)
            return held >= 1 ? 0 : (1 - held) / Self.perSecond
        }
        guard wait > 0 else { return }
        do { try await Task.sleep(for: .seconds(wait)) } catch {
            lock.withLock { if let bucket = tokens[site] { tokens[site] = (min(Self.burst, bucket.count + 1), bucket.at) } }
            throw error
        }
    }

    func answered(_ host: String?) {
        guard let site = Self.site(host) else { return }
        lock.withLock {
            // An answer after the pause ended starts the count again.
            guard (until[site] ?? .distantPast) <= now() else { return }
            until[site] = nil; strikes[site] = nil
        }
    }

    /// Records a refusal; each one in a row pauses the website longer.
    @discardableResult func refused(_ host: String?, retryAfter: TimeInterval?) -> Date? {
        guard let site = Self.site(host) else { return nil }
        let date: Date = lock.withLock {
            let strike = strikes[site, default: 0]
            strikes[site] = strike + 1
            let pause = max(retryAfter ?? 0, Self.steps[min(strike, Self.steps.count - 1)])
            let date = now().addingTimeInterval(min(pause, 30 * 60))
            until[site] = max(until[site] ?? date, date)
            return until[site]!
        }
        guard notifies else { return date }
        NotificationCenter.default.post(name: Self.changed, object: site)
        Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow) + 0.5))
            NotificationCenter.default.post(name: Self.changed, object: site)
        }
        return date
    }

    /// Asked to try again now: the pause ends and the website takes its usual route again.
    func clear(_ site: String) {
        lock.withLock { until[site] = nil; strikes[site] = nil; tokens[site] = nil }
        FilteredHosts.forget(site)
        if notifies { NotificationCenter.default.post(name: Self.changed, object: site) }
    }

    /// Every pause ends; used by Reset Website Routes.
    func clearAll() {
        let sites: [String] = lock.withLock {
            let sites = Array(until.keys)
            until = [:]; strikes = [:]; tokens = [:]
            return sites
        }
        if notifies { for site in sites { NotificationCenter.default.post(name: Self.changed, object: site) } }
    }

    /// A refusal, with how long the website asked to wait, if it said; nil for any other answer.
    /// A 403 is a refusal only when it is a bot shield's block page: one image may be private.
    static func refusal(_ response: URLResponse) -> TimeInterval?? {
        guard let http = response as? HTTPURLResponse else { return nil }
        let header = { (name: String) in http.value(forHTTPHeaderField: name) }
        let retryAfter: TimeInterval? = header("Retry-After").flatMap(TimeInterval.init)
        switch http.statusCode {
        case 429, 503: return .some(retryAfter)
        case 403:
            let shield = header("cf-mitigated") != nil
                || (header("Server")?.lowercased().contains("cloudflare") == true && header("Content-Type")?.lowercased().contains("text/html") == true)
            return shield ? .some(retryAfter) : nil
        default: return nil
        }
    }
}

/// Cuts a TLS ClientHello so the server name is never whole in one piece.
enum ClientHelloSplitter {
    enum Mode: Equatable {
        /// The same bytes in two TCP segments.
        case segments
        /// Two TLS records, each in its own segment, for filters that put segments back together.
        case records
    }

    /// The length of the first TLS record in `bytes` with its header, or nil when it is not a handshake record.
    static func recordLength(_ bytes: [UInt8]) -> Int? {
        guard bytes.count >= 5, bytes[0] == 0x16, bytes[1] == 0x03 else { return nil }
        return 5 + (Int(bytes[3]) << 8 | Int(bytes[4]))
    }

    /// Where the server name's bytes are in a ClientHello record.
    static func serverNameRange(_ record: [UInt8]) -> Range<Int>? {
        guard record.count > 44, record[0] == 0x16, record[5] == 0x01 else { return nil }
        var index = 43 // record header 5, handshake header 4, version 2, random 32
        func byte(_ at: Int) -> Int? { at < record.count ? Int(record[at]) : nil }
        func short(_ at: Int) -> Int? { at + 1 < record.count ? Int(record[at]) << 8 | Int(record[at + 1]) : nil }
        guard let session = byte(index) else { return nil }
        index += 1 + session
        guard let ciphers = short(index) else { return nil }
        index += 2 + ciphers
        guard let compression = byte(index) else { return nil }
        index += 1 + compression
        guard let total = short(index) else { return nil }
        index += 2
        let end = min(record.count, index + total)
        while index + 4 <= end {
            guard let type = short(index), let length = short(index + 2) else { return nil }
            index += 4
            if type == 0 {
                guard index + 5 <= end, let name = short(index + 3), name > 0, index + 5 + name <= end else { return nil }
                return (index + 5)..<(index + 5 + name)
            }
            index += length
        }
        return nil
    }

    static func pieces(_ record: [UInt8], mode: Mode) -> [[UInt8]] {
        guard record.count > 7 else { return [record] }
        let name = serverNameRange(record)
        let cut = min(max(name.map { $0.lowerBound + $0.count / 2 } ?? record.count / 2, 6), record.count - 1)
        switch mode {
        case .segments:
            return [Array(record[..<cut]), Array(record[cut...])]
        case .records:
            guard recordLength(record) == record.count else { return [Array(record[..<cut]), Array(record[cut...])] }
            return [record[5..<cut], record[cut...]].map { part in
                [record[0], record[1], record[2], UInt8(part.count >> 8), UInt8(part.count & 0xFF)] + part
            }
        }
    }
}

/// An HTTP CONNECT proxy on this device's loopback address, for this app's own connections only.
final class HelloSplitProxy: @unchecked Sendable {
    /// One way to reach a website: how the hello is cut, and whether the name is looked up over encrypted DNS.
    struct Attempt: Equatable {
        let mode: ClientHelloSplitter.Mode
        let encryptedDNS: Bool
    }

    /// Two records come first: filters seen in use put plain segments back together and still cut the connection.
    static let attempts = [Attempt(mode: .records, encryptedDNS: true), Attempt(mode: .segments, encryptedDNS: true),
                           Attempt(mode: .records, encryptedDNS: false)]

    fileprivate let queue = DispatchQueue(label: "work.nextline.tegnal.bypass")
    private let lock = NSLock()
    private var listener: NWListener?
    private var chosenPort: NWEndpoint.Port?
    private var running = false
    private var contexts: [EncryptedDNS: NWParameters.PrivacyContext] = [:]
    /// The attempt that last worked for a website; only touched on `queue`.
    fileprivate var working: [String: Int] = [:]
    /// Seconds one attempt may take to connect and to answer.
    let patience: TimeInterval
    /// For tests: called on `queue` each time the listener starts accepting connections.
    var onReady: (() -> Void)?
    /// For tests: called on `queue` with each attempt a tunnel makes.
    var onAttempt: ((String, Attempt) -> Void)?

    init(patience: TimeInterval = 8) { self.patience = patience }

    /// The port the proxy listens on. It stays the same for the life of the app, so sessions
    /// and web profiles set up once keep working after the listener restarts.
    var port: NWEndpoint.Port? { lock.withLock { running ? chosenPort : nil } }

    func start() {
        lock.withLock {
            running = true
            guard listener == nil else { return }
            if chosenPort == nil { chosenPort = Self.freePort() }
            guard let port = chosenPort else { return }
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
            parameters.allowLocalEndpointReuse = true
            guard let listener = try? NWListener(using: parameters) else { return }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                Tunnel(client: connection, proxy: self).start()
            }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                if case .ready = state { self?.onReady?() }
                guard case .failed = state, let self, let listener else { return }
                // iOS takes a suspended app's sockets back; the listener returns on the same port.
                listener.cancel()
                let restart = self.lock.withLock { () -> Bool in
                    guard self.listener === listener else { return false }
                    self.listener = nil
                    return self.running
                }
                if restart { self.queue.asyncAfter(deadline: .now() + 0.3) { if self.lock.withLock({ self.running }) { self.start() } } }
            }
            self.listener = listener
            listener.start(queue: queue)
        }
    }

    func stop() {
        let old = lock.withLock { () -> NWListener? in
            running = false
            defer { listener = nil }
            return listener
        }
        old?.cancel()
    }

    private static func freePort() -> NWEndpoint.Port? {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, length) == 0 && getsockname(descriptor, $0, &length) == 0
            }
        }
        return bound ? NWEndpoint.Port(rawValue: UInt16(bigEndian: address.sin_port)) : nil
    }

    fileprivate func parameters(encryptedDNS: Bool) -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        // Each piece of the hello leaves as its own segment.
        tcp.noDelay = true
        tcp.connectionTimeout = Int(patience.rounded(.up))
        let parameters = NWParameters(tls: nil, tcp: tcp)
        guard encryptedDNS else { return parameters }
        // The person's own resolver when they chose one; otherwise the first on the list.
        let choice = EncryptedDNS.current.resolver == nil ? EncryptedDNS.cloudflare : EncryptedDNS.current
        let context = lock.withLock { () -> NWParameters.PrivacyContext? in
            if let context = contexts[choice] { return context }
            guard let url = choice.resolver else { return nil }
            let context = NWParameters.PrivacyContext(description: "tegnal.bypass." + choice.rawValue)
            let servers: [NWEndpoint] = choice.bootstrapAddresses.compactMap { address in
                IPv4Address(address).map { .hostPort(host: .ipv4($0), port: 443) }
            }
            context.requireEncryptedNameResolution(true, fallbackResolver: .https(url, serverAddresses: servers))
            contexts[choice] = context
            return context
        }
        if let context { parameters.setPrivacyContext(context) }
        return parameters
    }
}

/// One client connection and the website it asked for. Everything runs on the proxy's queue.
private final class Tunnel {
    private let client: NWConnection
    private let proxy: HelloSplitProxy
    private var upstream: NWConnection?
    private var buffer: [UInt8] = []
    private var host = ""
    private var port: NWEndpoint.Port = 443
    private var hello: [UInt8] = []
    private var order: [Int] = []
    private var closed = false
    private var finished = 0
    /// Keeps the tunnel alive until it closes.
    private var keep: Tunnel?

    init(client: NWConnection, proxy: HelloSplitProxy) {
        self.client = client
        self.proxy = proxy
    }

    func start() {
        keep = self
        client.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.close()
            default: break
            }
        }
        client.start(queue: proxy.queue)
        readRequest()
    }

    private func close() {
        guard !closed else { return }
        closed = true
        client.stateUpdateHandler = nil
        client.cancel()
        upstream?.stateUpdateHandler = nil
        upstream?.cancel()
        upstream = nil
        keep = nil
    }

    private func refuse(_ status: String) {
        client.send(content: Data("HTTP/1.1 \(status)\r\nConnection: close\r\n\r\n".utf8), completion: .contentProcessed { [weak self] _ in self?.close() })
    }

    private func readRequest() {
        client.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, complete, error in
            guard let self, !self.closed else { return }
            if let data { self.buffer.append(contentsOf: data) }
            if let end = Self.headerEnd(self.buffer) {
                let head = String(decoding: self.buffer[..<end], as: UTF8.self)
                self.buffer.removeFirst(end + 4)
                self.accept(head)
            } else if error != nil || complete || self.buffer.count > 8192 {
                self.close()
            } else {
                self.readRequest()
            }
        }
    }

    private static func headerEnd(_ bytes: [UInt8]) -> Int? {
        guard bytes.count >= 4 else { return nil }
        return (0...(bytes.count - 4)).first { bytes[$0] == 13 && bytes[$0 + 1] == 10 && bytes[$0 + 2] == 13 && bytes[$0 + 3] == 10 }
    }

    private func accept(_ head: String) {
        let parts = (head.components(separatedBy: "\r\n").first ?? "").split(separator: " ")
        guard parts.count == 3, parts[0] == "CONNECT" else { refuse("405 Method Not Allowed"); return }
        let target = String(parts[1])
        guard let colon = target.lastIndex(of: ":"), let number = UInt16(target[target.index(after: colon)...]),
              let port = NWEndpoint.Port(rawValue: number), number == 443 || number >= 1024 else { refuse("403 Forbidden"); return }
        host = String(target[..<colon]).trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        guard !host.isEmpty else { refuse("400 Bad Request"); return }
        self.port = port
        // The answer comes first: the hello only arrives after it, and the hello decides how to connect.
        client.send(content: Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8), completion: .contentProcessed { [weak self] error in
            guard let self, !self.closed else { return }
            if error != nil { self.close() } else { self.readHello() }
        })
    }

    private func readHello() {
        if buffer.count >= 5 {
            guard let length = ClientHelloSplitter.recordLength(buffer), length <= 5 + 16_384 + 2_048 else {
                // Not TLS: nothing to cut.
                hello = []
                connect()
                return
            }
            if buffer.count >= length {
                hello = Array(buffer[..<length])
                buffer.removeFirst(length)
                connect()
                return
            }
        }
        client.receive(minimumIncompleteLength: 1, maximumLength: 32_768) { [weak self] data, _, complete, error in
            guard let self, !self.closed else { return }
            if let data { self.buffer.append(contentsOf: data) }
            if error != nil || (complete && (data?.isEmpty ?? true)) { self.close() } else { self.readHello() }
        }
    }

    private func connect() {
        let all = Array(HelloSplitProxy.attempts.indices)
        if let known = proxy.working[host], all.contains(known) { order = [known] + all.filter { $0 != known } } else { order = all }
        attempt(0)
    }

    private func attempt(_ position: Int) {
        guard !closed else { return }
        guard position < order.count else { close(); return }
        let index = order[position], attempt = HelloSplitProxy.attempts[index]
        proxy.onAttempt?(host, attempt)
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: proxy.parameters(encryptedDNS: attempt.encryptedDNS))
        upstream = connection
        var settled = false
        let fail: () -> Void = { [weak self] in
            guard let self, !settled, !self.closed, self.upstream === connection else { return }
            settled = true
            connection.stateUpdateHandler = nil
            connection.cancel()
            self.upstream = nil
            self.attempt(position + 1)
        }
        proxy.queue.asyncAfter(deadline: .now() + proxy.patience) { fail() }
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, !self.closed, self.upstream === connection else { return }
            switch state {
            case .ready:
                connection.stateUpdateHandler = { [weak self] state in
                    guard let self, self.upstream === connection else { return }
                    if case .failed = state { if settled { self.close() } else { fail() } }
                }
                let pieces = self.hello.isEmpty ? [] : ClientHelloSplitter.pieces(self.hello, mode: attempt.mode)
                self.send(pieces + (self.buffer.isEmpty ? [] : [self.buffer]), to: connection) { [weak self] sent in
                    guard let self, !self.closed, self.upstream === connection else { return }
                    guard sent else { fail(); return }
                    if self.hello.isEmpty {
                        // Nothing to judge the route by, so it is taken as it is.
                        settled = true
                        self.buffer = []
                        self.pipe(from: self.client, to: connection)
                        self.pipe(from: connection, to: self.client)
                        return
                    }
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
                        guard let self, !self.closed, self.upstream === connection, !settled else { return }
                        // A filter answers the hello by cutting the connection; a website answers with its own hello.
                        guard let data, !data.isEmpty else { fail(); return }
                        settled = true
                        self.proxy.working[self.host] = index
                        self.buffer = []
                        self.client.send(content: data, completion: .contentProcessed { [weak self] failure in
                            guard let self, !self.closed else { return }
                            if failure != nil || error != nil { self.close(); return }
                            self.pipe(from: self.client, to: connection)
                            if complete { self.finish(self.client) } else { self.pipe(from: connection, to: self.client) }
                        })
                    }
                }
            case .failed, .waiting:
                fail()
            default:
                break
            }
        }
        connection.start(queue: proxy.queue)
    }

    private func send(_ pieces: [[UInt8]], to connection: NWConnection, done: @escaping (Bool) -> Void) {
        guard let first = pieces.first else { done(true); return }
        connection.send(content: Data(first), completion: .contentProcessed { [weak self] error in
            guard let self, error == nil else { done(false); return }
            self.send(Array(pieces.dropFirst()), to: connection, done: done)
        })
    }

    private func pipe(from source: NWConnection, to target: NWConnection) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
            guard let self, !self.closed else { return }
            if let data, !data.isEmpty {
                target.send(content: data, completion: .contentProcessed { [weak self] failure in
                    guard let self, !self.closed else { return }
                    if failure != nil || error != nil { self.close() }
                    else if complete { self.finish(target) }
                    else { self.pipe(from: source, to: target) }
                })
            } else if error != nil {
                self.close()
            } else if complete {
                self.finish(target)
            } else {
                self.pipe(from: source, to: target)
            }
        }
    }

    /// One side has said everything; the other is told so, and the tunnel closes when both have.
    private func finish(_ target: NWConnection) {
        target.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in
            guard let self, !self.closed else { return }
            self.finished += 1
            if self.finished >= 2 { self.close() }
        })
    }
}
