import Foundation
import WebKit

/// Everything a video website's page request carries, kept in one place per connected website so the
/// readers never build requests themselves (the downloader the readers are handed owns the identity, as
/// in NewPipe's design). It is one person browsing, and it behaves like one browser doing so:
///
/// - **One identity.** Desktop Safari: the requests run on Apple's own TLS stack, so Safari is the one
///   browser they can honestly claim to be. The sign-in and check web views claim the same, and a passed
///   bot check's own browser identity replaces it for that website (its cookie is bound to it).
/// - **Paced.** At most two page requests at once per website, their starts spaced by a jittered
///   0.6–1.4 s (yt-dlp's `--sleep-requests`, Mihon's per-host rate limit). Answers from the short cache
///   and requests joined to one already on the way take no turn.
/// - **Retries that listen.** Only timeouts, 429 and 502–504 are asked again, at most twice, after the
///   website's `Retry-After` or 1 s, 2 s (+ jitter); a 403 is never repeated blind (yt-dlp's retry rules).
/// - **A pause that holds for everything.** A website that keeps refusing is paused in `SiteCooldown`,
///   which also holds back its thumbnails, previews and imports until the pause ends.
/// - **Bot checks are passed, not dodged.** A check the reader knows (the tube engine's arithmetic) is
///   answered by its reader; a Cloudflare check is passed once in a web view with the same identity
///   (Mihon's interceptor), one at a time per website, and the request is asked again once.
actor VideoTransport {
    typealias Send = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    /// Passes a bot check in a browser for an address; true when a new clearance was kept.
    typealias Solve = @Sendable (URL, String) async -> Bool

    /// The desktop layout carries the most for each video, so it is the layout asked for.
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Safari/605.1.15"

    enum Kind: Sendable {
        /// A page the reader reads as a browser opens it.
        case document
        /// A request a page's own script would make (`X-Requested-With` only when the website's script sends it).
        case xhr(requestedWith: Bool)
    }

    struct Politeness: Sendable {
        var concurrent: Int
        var gap: ClosedRange<Double>
        var retries: Int
        var retryBase: Double
        /// The browser identity and pace of a person browsing.
        static let browser = Politeness(concurrent: 2, gap: 0.6...1.4, retries: 2, retryBase: 1)
        /// Tests: no waiting, no retries.
        static let immediate = Politeness(concurrent: 8, gap: 0...0, retries: 0, retryBase: 0)
    }

    private let base: @Sendable () -> URL
    private let send: Send
    private let account: @Sendable () -> [String: String]
    private let politeness: Politeness
    private let cooldown: SiteCooldown
    private let solve: Solve?
    /// The cookies a fresh visit starts with (consents and the like the reader always answers).
    private let seeds: [String: String]
    /// Kept by hand: nothing else shares the session, and some answers need the same visit's cookies.
    private var cookies: [String: String]
    private var cache: [URL: (value: Data, until: Date)] = [:]
    private var pending: [URL: Task<(Data, HTTPURLResponse), Error>] = [:]
    private var active = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var nextStart = Date.distantPast
    private var solving: Task<Bool, Never>?

    init(base: @escaping @Sendable () -> URL, send: Send? = nil, politeness: Politeness? = nil, cooldown: SiteCooldown? = nil,
         cookies: [String: String] = [:], account: @escaping @Sendable () -> [String: String], solve: Solve? = nil) {
        self.base = base
        self.account = account
        self.seeds = cookies
        self.cookies = cookies
        if let send {
            self.send = send
            self.politeness = politeness ?? .immediate
            self.cooldown = cooldown ?? SiteCooldown(notifies: false)
            self.solve = solve
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil
            config.httpShouldSetCookies = false
            config.timeoutIntervalForRequest = 25
            config.httpMaximumConnectionsPerHost = 4
            let sessions = RoutedSessions(configuration: config, delegate: nil, mode: .video)
            self.send = { try await sessions.data(for: $0) }
            self.politeness = politeness ?? .browser
            self.cooldown = cooldown ?? .shared
            self.solve = solve ?? { url, agent in await VideoChallengeSolver.solve(url, userAgent: agent) }
        }
    }

    // MARK: Identity

    /// The browser the website is told it is talking to.
    nonisolated func userAgent(for url: URL) -> String {
        url.host.flatMap { SiteClearance.entry(forHost: $0)?.userAgent } ?? Self.userAgent
    }

    func setCookie(_ name: String, _ value: String) { cookies[name] = value }
    func cookie(_ name: String) -> String? { cookies[name] }

    /// Starts the visit over: signing in or out changes what every page says.
    func reset() {
        cookies = seeds
        cache = [:]
    }

    func forget(_ url: URL) { cache[url] = nil }

    /// Everything remembered for a while (lists, suggestions, profiles), for a pull to refresh.
    func forgetAll() { cache = [:] }

    // MARK: Requests

    /// A page's text. `cacheFor` keeps the answer that long; requests for the same address on the way are joined.
    func text(_ url: URL, kind: Kind = .document, referer: URL? = nil, headers: [String: String] = [:], cacheFor: TimeInterval = 0) async throws -> String {
        String(decoding: try await data(url, kind: kind, referer: referer, headers: headers, cacheFor: cacheFor).0, as: UTF8.self)
    }

    func data(_ url: URL, kind: Kind = .document, referer: URL? = nil, headers: [String: String] = [:], cacheFor: TimeInterval = 0) async throws -> (Data, HTTPURLResponse) {
        if cacheFor > 0, let hit = cache[url], hit.until > Date() {
            return (hit.value, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        if let pending = pending[url] { return try await pending.value }
        let task = Task { try await self.fetch(url, kind: kind, referer: referer, headers: headers) }
        pending[url] = task
        defer { pending[url] = nil }
        let result = try await task.value
        if cacheFor > 0 {
            cache[url] = (result.0, Date().addingTimeInterval(cacheFor))
            if cache.count > 60 { cache = cache.filter { $0.value.until > Date() } }
        }
        return result
    }

    private func fetch(_ url: URL, kind: Kind, referer: URL?, headers: [String: String]) async throws -> (Data, HTTPURLResponse) {
        var solved = false
        var attempt = 0
        while true {
            if let until = cooldown.cooling(url.host) { throw SiteCooldown.Refusing(host: url.host ?? "", until: until) }
            let request = request(url, kind: kind, referer: referer, headers: headers)
            let data: Data, http: HTTPURLResponse
            do {
                await acquire()
                defer { release() }
                try Task.checkCancellation()
                let (body, response) = try await send(request)
                guard let response = response as? HTTPURLResponse else { throw VideoError.unreadable }
                (data, http) = (body, response)
            } catch let error as URLError where Self.retriable(error) && attempt < politeness.retries {
                attempt += 1
                try await Task.sleep(for: .seconds(backoff(attempt, retryAfter: nil)))
                continue
            }
            store(http, for: url)
            if Self.isBotCheck(http, data) {
                // A check that comes back right after it was passed is not passed by passing it again.
                VideoChallenges.record(url)
                if !solved, let solve {
                    solved = true
                    if await solveOnce(url, solve: solve) { continue }
                }
                throw VideoError.blocked
            }
            switch http.statusCode {
            case 200..<300:
                cooldown.answered(url.host)
                return (data, http)
            case 404:
                throw VideoError.removed
            case 429, 502, 503, 504:
                let wait = Self.retryAfter(http)
                if attempt < politeness.retries, (wait ?? 0) <= 30 {
                    attempt += 1
                    try await Task.sleep(for: .seconds(backoff(attempt, retryAfter: wait)))
                    continue
                }
                if http.statusCode == 429 || http.statusCode == 503 { cooldown.refused(url.host, retryAfter: wait) }
                throw http.statusCode == 429 ? VideoError.blocked : VideoError.http(http.statusCode)
            case 403, 410:
                throw VideoError.blocked
            default:
                throw VideoError.http(http.statusCode)
            }
        }
    }

    private func request(_ url: URL, kind: Kind, referer: URL?, headers: [String: String]) -> URLRequest {
        var request = URLRequest(url: url)
        let home = base()
        let sameSite = url.host.map { SiteClearance.domain(of: $0) } == home.host.map { SiteClearance.domain(of: $0) }
        request.setValue(userAgent(for: url), forHTTPHeaderField: "User-Agent")
        switch kind {
        case .document:
            request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
            request.setValue("document", forHTTPHeaderField: "Sec-Fetch-Dest")
            request.setValue("navigate", forHTTPHeaderField: "Sec-Fetch-Mode")
        case .xhr(let requestedWith):
            request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
            request.setValue("empty", forHTTPHeaderField: "Sec-Fetch-Dest")
            request.setValue("cors", forHTTPHeaderField: "Sec-Fetch-Mode")
            if requestedWith { request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With") }
        }
        request.setValue(sameSite ? "same-origin" : "cross-site", forHTTPHeaderField: "Sec-Fetch-Site")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        let origin = home.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        request.setValue((referer ?? URL(string: origin + "/"))?.absoluteString, forHTTPHeaderField: "Referer")
        // The account's cookies go with the visit's own; the website's newer answers to the same names win.
        var sent = account().merging(cookies) { _, visit in visit }
        if let host = url.host, let clearance = SiteClearance.entry(forHost: host) { sent.merge(clearance.cookies) { _, passed in passed } }
        if !sent.isEmpty {
            request.setValue(sent.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; "), forHTTPHeaderField: "Cookie")
        }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpShouldHandleCookies = false
        return request
    }

    private func store(_ response: HTTPURLResponse, for url: URL) {
        guard let fields = response.allHeaderFields as? [String: String] else { return }
        for cookie in HTTPCookie.cookies(withResponseHeaderFields: fields, for: url) {
            // Some websites clear their age cookie on every page; the reader keeps answering it.
            if cookie.value == "deleted" || cookie.value.isEmpty { continue }
            if SiteClearance.isClearanceCookie(cookie.name) { continue }
            cookies[cookie.name] = cookie.value
        }
    }

    // MARK: Pace

    private func acquire() async {
        if active >= politeness.concurrent {
            await withCheckedContinuation { waiting.append($0) }
        }
        active += 1
        let now = Date()
        let start = max(now, nextStart)
        nextStart = start.addingTimeInterval(Double.random(in: politeness.gap))
        let wait = start.timeIntervalSince(now)
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
    }

    private func release() {
        active -= 1
        if !waiting.isEmpty { waiting.removeFirst().resume() }
    }

    private func backoff(_ attempt: Int, retryAfter: TimeInterval?) -> Double {
        if let retryAfter { return retryAfter }
        guard politeness.retryBase > 0 else { return 0 }
        return politeness.retryBase * pow(2, Double(attempt - 1)) + Double.random(in: 0...0.5)
    }

    /// One check passed at a time: a request that finds a pass under way waits for it.
    private func solveOnce(_ url: URL, solve: @escaping Solve) async -> Bool {
        if let solving { return await solving.value }
        let agent = userAgent(for: url)
        let task = Task { await solve(url, agent) }
        solving = task
        let passed = await task.value
        solving = nil
        return passed
    }

    // MARK: Reading answers

    nonisolated static func retriable(_ error: URLError) -> Bool {
        [.timedOut, .networkConnectionLost, .cannotConnectToHost].contains(error.code)
    }

    /// `Retry-After` in seconds or as a date.
    nonisolated static func retryAfter(_ response: HTTPURLResponse, now: Date = Date()) -> TimeInterval? {
        guard let value = response.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        if let seconds = Double(value) { return max(0, seconds) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: value).map { max(0, $0.timeIntervalSince(now)) }
    }

    /// A website's bot check answered instead of the page: the header Cloudflare puts on every check
    /// first, then the marks its check pages carry.
    nonisolated static func isBotCheck(_ response: HTTPURLResponse, _ body: Data) -> Bool {
        if ContentTransport.isBotCheck(response) { return true }
        guard [403, 429, 503].contains(response.statusCode) || body.count < 60_000 else { return false }
        let head = String(decoding: body.prefix(60_000), as: UTF8.self)
        let marks = ["<title>Just a moment...</title>", "Attention Required! | Cloudflare", "/cdn-cgi/challenge-platform/", "__cf_chl_", "cf_chl_opt"]
        return marks.contains { head.contains($0) }
    }
}

/// The page each video website's bot check stopped last, so the person can pass it there.
enum VideoChallenges {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var pages: [String: URL] = [:]
    static let changed = Notification.Name("videoChallengesChanged")

    static func record(_ url: URL) {
        guard let host = url.host else { return }
        lock.withLock { pages[SiteClearance.domain(of: host)] = url }
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static func page(forHost host: String) -> URL? { lock.withLock { pages[SiteClearance.domain(of: host)] } }

    static func clear(host: String) {
        _ = lock.withLock { pages.removeValue(forKey: SiteClearance.domain(of: host)) }
        NotificationCenter.default.post(name: changed, object: nil)
    }
}

/// Passes a Cloudflare check the way a browser does: the page opens out of sight in the website's own
/// browser profile with the same identity the reader uses, and once the check hands over a new
/// clearance it is kept with that identity. A check that wants a click is never clicked here: it is
/// left for the person (`VideoChallenges` keeps the page), as Mihon and NewPipe leave it.
@MainActor enum VideoChallengeSolver {
    private static var running: [String: Task<Bool, Never>] = [:]

    nonisolated static func solve(_ url: URL, userAgent: String) async -> Bool {
        await MainActor.run { start(url, userAgent: userAgent) }.value
    }

    private static func start(_ url: URL, userAgent: String) -> Task<Bool, Never> {
        let site = SiteClearance.domain(of: url.host ?? "")
        if let task = running[site] { return task }
        let task = Task { @MainActor () -> Bool in
            defer { running[site] = nil }
            guard let host = url.host else { return false }
            let configuration = ComicsBrowserProfile.configuration(forHost: host)
            let store = configuration.websiteDataStore.httpCookieStore
            let before = await store.allCookies().first { $0.name == "cf_clearance" }?.value
            let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
            view.customUserAgent = userAgent
            view.load(URLRequest(url: url))
            defer { view.stopLoading() }
            for _ in 0..<60 {
                try? await Task.sleep(for: .milliseconds(500))
                if Task.isCancelled { return false }
                let now = await store.allCookies().first { $0.name == "cf_clearance" }?.value
                if let now, now != before {
                    let kept = await ComicsBrowserProfile.adoptClearance(from: view, host: host)
                    if kept { VideoChallenges.clear(host: host) }
                    return kept
                }
            }
            return false
        }
        running[site] = task
        return task
    }
}
