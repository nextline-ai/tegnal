import Foundation
import WebKit
import CryptoKit

/// Browser validation, API requests and media share one profile per Booru server.
/// Manga mode's default WebKit profile and shared URLSession cookie jar are never used.
@MainActor
enum BooruBrowserSession {
    private static var stores: [String: WKWebsiteDataStore] = [:]
    private static var challengedPages: [String: URL] = [:]
    private static var accessRevisions: [String: UInt] = [:]

    static func challengePage(for server: BooruServer) -> URL? { challengedPages[server.id] }
    static func recordChallenge(_ url: URL, server: BooruServer) {
        guard BooruWebTransport.sameOrigin(url, server.baseURL) else { return }
        challengedPages[server.id] = url
    }
    static func clearChallenge(for server: BooruServer) {
        challengedPages.removeValue(forKey: server.id)
        accessRevisions[server.id, default: 0] &+= 1
        // A passed check leaves its pass in the cookies.
        cookiesChanged(server.id)
    }
    static func accessRevision(for server: BooruServer) -> UInt { accessRevisions[server.id] ?? 0 }
    nonisolated static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    private static var nativeAgentTask: Task<String, Never>?
    /// The agent WebKit sends, which a website's browser check ties its pass to. Reading it starts a
    /// web process, a second or two before the first request of every launch, so the answer is kept
    /// for this system and device: it changes only with them.
    static func nativeUserAgent(defaults: UserDefaults = .standard) async -> String {
        if let task = nativeAgentTask { return await task.value }
        let identity = agentIdentity
        if let stored = defaults.dictionary(forKey: agentKey) as? [String: String], stored["identity"] == identity,
           let agent = stored["agent"], !agent.isEmpty {
            nativeAgentTask = Task { agent }
            return agent
        }
        let task = Task { @MainActor in
            let probe = WKWebView(frame: .zero)
            guard let agent = try? await probe.evaluateJavaScript("navigator.userAgent") as? String, !agent.isEmpty else { return userAgent }
            defaults.set(["identity": identity, "agent": agent], forKey: agentKey)
            return agent
        }
        nativeAgentTask = task
        return await task.value
    }
    nonisolated static let agentKey = "booru.nativeUserAgent"
    /// What the agent depends on: the system's version and build, and the kind of device.
    static var agentIdentity: String {
        ProcessInfo.processInfo.operatingSystemVersionString + "|" + UIDevice.current.model
    }
    #if DEBUG
    /// For tests: forgets the agent read in this launch.
    static func forgetNativeUserAgent() { nativeAgentTask = nil }
    #endif

    static func dataStore(for server: BooruServer) -> WKWebsiteDataStore {
        if let store = stores[server.id] { NetworkBypass.apply(to: store, mode: .image); return store }
        let store: WKWebsiteDataStore
        #if DEBUG
        if ContentUITestSupport.enabled || ContentUITestSupport.unitTestsEnabled { store = .nonPersistent() }
        else { store = WKWebsiteDataStore(forIdentifier: identifier(server.id)) }
        #else
        store = WKWebsiteDataStore(forIdentifier: identifier(server.id))
        #endif
        stores[server.id] = store
        NetworkBypass.apply(to: store, mode: .image)
        return store
    }

    nonisolated static func identifier(_ serverID: String) -> UUID {
        let bytes = Array(SHA256.hash(data: Data(("tegnal.booru.profile." + serverID).utf8)).prefix(16))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7], bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// Every cookie of the server's profile, read fresh. Requests use `requestCookies(for:)`.
    static func cookies(for server: BooruServer) async -> [HTTPCookie] {
        let generation = cookieGenerations[server.id, default: 0]
        let cookies = await dataStore(for: server).httpCookieStore.allCookies()
        if cookieGenerations[server.id, default: 0] == generation { cookieCache[server.id] = (cookies, Date()) }
        return cookies
    }

    /// The profile's cookies as requests send them. Reading the cookie store asks WebKit's network
    /// process, which answered in 0.5–0.7 s while pictures were downloading, and every thumbnail
    /// asked again before it could start. The answer is kept until the profile's cookies change
    /// (the store says so, and this app's own changes say so too), and for a minute at most.
    static func requestCookies(for server: BooruServer, now: Date = Date()) async -> [HTTPCookie] {
        if let cached = cookieCache[server.id], now >= cached.at, now.timeIntervalSince(cached.at) < cookieLifetime { return cached.cookies }
        if let reading = cookieReads[server.id] { return await reading.value }
        let store = dataStore(for: server)
        watchCookies(of: store, serverID: server.id)
        let generation = cookieGenerations[server.id, default: 0]
        #if DEBUG
        cookieStoreReads += 1
        #endif
        let reading = Task { @MainActor in await store.httpCookieStore.allCookies() }
        cookieReads[server.id] = reading
        let cookies = await reading.value
        if cookieReads[server.id] == reading { cookieReads[server.id] = nil }
        // A change while the store was read may be missing from this answer: it is used once, not kept.
        if cookieGenerations[server.id, default: 0] == generation { cookieCache[server.id] = (cookies, Date()) }
        return cookies
    }
    nonisolated static let cookieLifetime: TimeInterval = 60
    #if DEBUG
    /// For tests: how many times requests have read the cookie store.
    static var cookieStoreReads = 0
    #endif
    private static var cookieCache: [String: (cookies: [HTTPCookie], at: Date)] = [:]
    private static var cookieReads: [String: Task<[HTTPCookie], Never>] = [:]
    private static var cookieGenerations: [String: UInt] = [:]
    private static var cookieWatchers: [String: CookieWatcher] = [:]

    /// The server's cookies are read again at the next request.
    static func cookiesChanged(_ serverID: String) {
        cookieGenerations[serverID, default: 0] &+= 1
        cookieCache[serverID] = nil
        cookieReads[serverID] = nil
    }

    private static func watchCookies(of store: WKWebsiteDataStore, serverID: String) {
        guard cookieWatchers[serverID]?.store !== store else { return }
        if let old = cookieWatchers[serverID] { old.store?.httpCookieStore.remove(old) }
        let watcher = CookieWatcher(serverID: serverID, store: store)
        store.httpCookieStore.add(watcher)
        cookieWatchers[serverID] = watcher
    }

    /// Hears every change to a profile's cookies, a website's own included.
    private final class CookieWatcher: NSObject, WKHTTPCookieStoreObserver {
        let serverID: String
        weak var store: WKWebsiteDataStore?
        init(serverID: String, store: WKWebsiteDataStore) { self.serverID = serverID; self.store = store }
        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            let id = serverID
            Task { @MainActor in BooruBrowserSession.cookiesChanged(id) }
        }
    }

    nonisolated static func matches(_ cookie: HTTPCookie, url: URL, now: Date = Date()) -> Bool {
        guard let host = url.host?.lowercased(), !cookie.isSecure || url.scheme == "https",
              cookie.expiresDate.map({ $0 > now }) ?? true else { return false }
        let domain = cookie.domain.lowercased()
        let bare = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
        guard host == bare || (domain.hasPrefix(".") && host.hasSuffix("." + bare)) else { return false }
        let path = url.path.isEmpty ? "/" : url.path
        return path == cookie.path || (path.hasPrefix(cookie.path) && (cookie.path.hasSuffix("/") || path.dropFirst(cookie.path.count).hasPrefix("/")))
    }

    static func prepare(_ request: URLRequest, server: BooruServer) async -> URLRequest {
        var request = request
        request.httpShouldHandleCookies = false
        request.setValue(await nativeUserAgent(), forHTTPHeaderField: "User-Agent")
        request.setValue(server.baseURL.absoluteString + "/", forHTTPHeaderField: "Referer")
        if let url = request.url {
            let matching = await requestCookies(for: server).filter { matches($0, url: url) }.sorted { $0.path.count > $1.path.count }
            request.setValue(matching.isEmpty ? nil : HTTPCookie.requestHeaderFields(with: matching)["Cookie"], forHTTPHeaderField: "Cookie")
        }
        return request
    }

    static func receive(_ response: URLResponse, server: BooruServer) async {
        guard let response = response as? HTTPURLResponse, let url = response.url,
              url.host == server.baseURL.host, let fields = response.allHeaderFields as? [String: String] else { return }
        let jar = dataStore(for: server).httpCookieStore
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
        guard !cookies.isEmpty else { return }
        for cookie in cookies { await jar.setCookie(cookie) }
        cookiesChanged(server.id)
    }

    static func reset(_ server: BooruServer) async {
        clearChallenge(for: server)
        BooruWebTransport.reset(server)
        await dataStore(for: server).removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        cookiesChanged(server.id)
    }
}

enum BooruConnectionMessage {
    /// `inBrowser` is for the validation browser itself, where sending people to Validate Client goes in a circle.
    static func describe(_ error: Error, inBrowser: Bool = false) -> String {
        let browserless = inBrowser && ((error as? URLError).map { [.secureConnectionFailed, .networkConnectionLost].contains($0.code) } ?? false
            || (error as NSError).domain == WKError.errorDomain)
        return ContentError.withConnectionHelp(browserless ? L10n.text("Couldn’t reach the website. Check the connection and try again.") : detail(error), for: error)
    }
    private static func detail(_ error: Error) -> String {
        if let error = error as? URLError, error.code == .secureConnectionFailed {
            return L10n.text("Unable to connect securely. Open Validate Client and complete the server’s browser check, then tap Done to retry.")
        }
        if let error = error as? URLError, error.code == .networkConnectionLost {
            return L10n.text("The server interrupted the connection. Open Validate Client, complete the browser check, then tap Done to retry.")
        }
        if (error as NSError).domain == WKError.errorDomain {
            return L10n.text("The browser connection was interrupted. Open Validate Client and try again.")
        }
        return error.localizedDescription
    }
}
