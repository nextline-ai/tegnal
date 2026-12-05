import Foundation
import Network
import WebKit

/// Bounded chunked downloads. The delegate rejects foreign redirects before following them.
final class ContentTransport: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = ContentTransport(splitRoute: { NetworkBypass.route(for: .comics) })
    /// The route through the app's own proxy, which sends the first packet in pieces; nil when there is none.
    typealias SplitRoute = @Sendable () -> ProxyConfiguration?
    typealias BrowserFetch = @Sendable (URL, URL, Int, Range<Int>?, TimeInterval) async throws -> (Data, HTTPURLResponse)
    typealias BrowserPost = @Sendable (URL, URL, Data, String, Int, TimeInterval) async throws -> (Data, HTTPURLResponse)
    private let browserFetch: BrowserFetch
    private let browserPost: BrowserPost
    private var session: URLSession!
    private let splitRoute: SplitRoute?
    private let splitConfiguration: URLSessionConfiguration
    private var splitSession: URLSession?
    private let lock = NSLock()
    private var requests: [TaskKey: Download] = [:]
    private var browserOrigins = Set<String>()
    private var foreignRedirects: [URL: URL] = [:]

    private final class Download {
        let limit: Int
        /// The website the request was made for; the delegate answers for it.
        let scope = SiteScope.site
        let continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>
        var response: HTTPURLResponse?
        var data = Data()
        init(limit: Int, continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>) {
            self.limit = limit
            self.continuation = continuation
        }
    }

    /// Task numbers start over in each session.
    private struct TaskKey: Hashable {
        let session: ObjectIdentifier
        let task: Int
        init(_ session: URLSession, _ task: URLSessionTask) {
            self.session = ObjectIdentifier(session)
            self.task = task.taskIdentifier
        }
    }

    private final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var task: URLSessionTask?
        private var cancelled = false
        func attach(_ task: URLSessionTask) {
            lock.withLock { self.task = task; if cancelled { task.cancel() } }
        }
        func cancel() { lock.withLock { cancelled = true; task?.cancel() } }
    }

    init(configuration: URLSessionConfiguration = .ephemeral, splitRoute: SplitRoute? = nil,
         browserFetch: @escaping BrowserFetch = { url, origin, limit, range, timeout in
             try await ContentBrowserTransport.get(url, origin: origin, limit: limit, range: range, timeout: timeout)
         },
         browserPost: @escaping BrowserPost = { url, origin, body, type, limit, timeout in
             try await ContentBrowserTransport.post(url, origin: origin, body: body, contentType: type, limit: limit, timeout: timeout)
         }) {
        self.browserFetch = browserFetch
        self.browserPost = browserPost
        self.splitRoute = splitRoute
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 45
        configuration.httpMaximumConnectionsPerHost = 6
        splitConfiguration = configuration.copy() as! URLSessionConfiguration
        super.init()
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    /// The session that goes through the split route, while there is one.
    private func splitRouteSession() -> URLSession? {
        guard let route = splitRoute?() else { return nil }
        return lock.withLock {
            if let splitSession { return splitSession }
            splitConfiguration.proxyConfigurations = [route]
            let made = URLSession(configuration: splitConfiguration, delegate: self, delegateQueue: nil)
            splitSession = made
            return made
        }
    }

    static func allows(_ url: URL) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil, let host = url.host?.lowercased() else { return false }
        guard url.port == nil || url.port == 443 else {
            // Volunteer image hosts of keyed catalogs listen on their own ports.
            return MangaUrls.backend == .keyed && MangaUrls.allowsMedia(host) && KeyedCatalogSource.safeMediaURL(url)
        }
        let configured = MangaUrls.configuredHost
        guard !configured.isEmpty else { return false }
        if host == configured || host.hasSuffix("." + configured) { return true }
        let cdn = MangaUrls.cdnHost
        if !cdn.isEmpty && (host == cdn || host.hasSuffix("." + cdn)) { return true }
        let dataHost = MangaUrls.dataHost
        if !dataHost.isEmpty && (host == dataHost || host.hasSuffix("." + dataHost)) { return true }
        if MangaUrls.allowsMedia(host) { return true }
        return false
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        let scope = lock.withLock { requests[TaskKey(session, task)]?.scope }
        if SiteScope.$site.withValue(scope, operation: { request.url.map(Self.allows) == true }) { completionHandler(request); return }
        if let origin = task.originalRequest?.url, let target = request.url {
            lock.withLock {
                if foreignRedirects.count > 16 { foreignRedirects.removeAll() }
                foreignRedirects[origin] = target
            }
        }
        completionHandler(nil)
    }

    /// Where the site tried to send a request it was refused to follow.
    func foreignRedirect(from url: URL) -> URL? { lock.withLock { foreignRedirects[url] } }

    func get(_ url: URL, limit: Int, range: Range<Int>? = nil, galleryID: Int64? = nil, timeout: TimeInterval = 20) async throws -> (Data, HTTPURLResponse) {
        guard Self.allows(url), limit > 0 else { throw URLError(.unsupportedURL) }
        let site = MangaUrls.home
        var attempt = 0, triedCheck = false
        while true {
            try Task.checkCancellation()
            guard MangaUrls.home == site else { throw CancellationError() }
            do {
                let result = try await getOnce(url, site: site, limit: limit, range: range, galleryID: galleryID, timeout: timeout)
                try Task.checkCancellation()
                guard MangaUrls.home == site else { throw CancellationError() }
                return result
            } catch ContentError.verificationRequired where !triedCheck {
                // The bot check is tried once out of sight before the person is asked to open it.
                triedCheck = true
                guard await BotCheckAutoPass.attempt(url) else { throw ContentError.verificationRequired }
                try Task.checkCancellation()
            } catch {
                try Task.checkCancellation()
                guard MangaUrls.home == site else { throw CancellationError() }
                guard attempt < 2, Self.isTransient(error) else { throw error }
                attempt += 1
                try await Task.sleep(for: .milliseconds(250 * attempt))
            }
        }
    }

    private func getOnce(_ url: URL, site: String, limit: Int, range: Range<Int>?, galleryID: Int64?, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        let usesBrowser = lock.withLock { browserOrigins.contains(site) }
        if usesBrowser, url.host == MangaUrls.configuredHost, let origin = URL(string: site) {
            do { return try await browserFetch(url, origin, limit, range, timeout) }
            catch {
                // Filtered networks come and go; a browser that cannot connect hands the request back.
                try Task.checkCancellation()
                guard MangaUrls.home == site, Self.isTransient(error) else { throw error }
                let result = try await direct(url, limit: limit, range: range, galleryID: galleryID, timeout: timeout)
                _ = lock.withLock { browserOrigins.remove(site) }
                return result
            }
        }
        // A website the network filters by name answers through the split route, and is asked there first for a while.
        var triedSplit = false
        if FilteredHosts.contains(url.host), let split = splitRouteSession() {
            triedSplit = true
            do { return try await direct(url, limit: limit, range: range, galleryID: galleryID, timeout: timeout, session: split) }
            catch {
                try Task.checkCancellation()
                guard MangaUrls.home == site, Self.isTransient(error) else { throw error }
                FilteredHosts.forget(url.host)
            }
        }
        do { return try await direct(url, limit: limit, range: range, galleryID: galleryID, timeout: timeout) }
        catch {
            try Task.checkCancellation()
            guard MangaUrls.home == site, let network = error as? URLError,
                  [.secureConnectionFailed, .networkConnectionLost].contains(network.code)
                    || (url.host == MangaUrls.configuredHost && [.timedOut, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed].contains(network.code)),
                  let origin = URL(string: site) else { throw error }
            if !triedSplit, let split = splitRouteSession() {
                do {
                    let result = try await direct(url, limit: limit, range: range, galleryID: galleryID, timeout: timeout, session: split)
                    FilteredHosts.remember(url.host)
                    return result
                } catch {
                    try Task.checkCancellation()
                    guard MangaUrls.home == site, Self.isTransient(error) else { throw error }
                }
            }
            let result = try await browserFetch(url, origin, limit, range, timeout)
            if url.host == origin.host { _ = lock.withLock { browserOrigins.insert(site) } }
            return result
        }
    }

    static func isTransient(_ error: Error) -> Bool {
        let error = error as NSError
        if error.domain == NSURLErrorDomain {
            return [.secureConnectionFailed, .networkConnectionLost, .timedOut, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed]
                .contains(URLError.Code(rawValue: error.code))
        }
        return error.domain == WKError.errorDomain && error.code == WKError.webContentProcessTerminated.rawValue
    }

    /// Sends a form or JSON body to the connected site, through the browser when the network only lets WebKit reach it.
    func post(_ url: URL, body: Data, contentType: String, limit: Int, timeout: TimeInterval = 20, method: String = "POST") async throws -> (Data, HTTPURLResponse) {
        guard Self.allows(url), limit > 0 else { throw URLError(.unsupportedURL) }
        let site = MangaUrls.home
        let usesBrowser = lock.withLock { browserOrigins.contains(site) }
        if usesBrowser, url.host == MangaUrls.configuredHost, let origin = URL(string: site) {
            return try await browserPost(url, origin, body, contentType, limit, timeout)
        }
        do {
            let split = FilteredHosts.contains(url.host) ? splitRouteSession() : nil
            return try await direct(url, limit: limit, range: nil, galleryID: nil, timeout: timeout, body: body, contentType: contentType, method: method, session: split)
        } catch {
            try Task.checkCancellation()
            guard MangaUrls.home == site, url.host == MangaUrls.configuredHost, let network = error as? URLError,
                  [.secureConnectionFailed, .networkConnectionLost, .timedOut, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed].contains(network.code),
                  let origin = URL(string: site) else { throw error }
            if let split = splitRouteSession() {
                do {
                    let result = try await direct(url, limit: limit, range: nil, galleryID: nil, timeout: timeout, body: body, contentType: contentType, method: method, session: split)
                    FilteredHosts.remember(url.host)
                    return result
                } catch {
                    try Task.checkCancellation()
                    guard MangaUrls.home == site, Self.isTransient(error) else { throw error }
                }
            }
            let result = try await browserPost(url, origin, body, contentType, limit, timeout)
            _ = lock.withLock { browserOrigins.insert(site) }
            return result
        }
    }

    private func direct(_ url: URL, limit: Int, range: Range<Int>?, galleryID: Int64?, timeout: TimeInterval,
                        body: Data? = nil, contentType: String? = nil, method: String = "POST", session route: URLSession? = nil) async throws -> (Data, HTTPURLResponse) {
        let session: URLSession = route ?? self.session
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        if let body {
            request.httpMethod = method
            request.httpBody = body
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        // A paged catalog's interface knows the account by the token its pages keep.
        if let token = PagedCatalogSource.accountToken(for: url) { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        let clearance = SiteClearance.entry(for: url)
        if let cookies = Self.cookieHeader(account: SiteAccount.cookieHeader(for: url), clearance: clearance) {
            request.setValue(cookies, forHTTPHeaderField: "Cookie")
        }
        // A passed bot check counts only for the browser that passed it.
        request.setValue(clearance?.userAgent ?? Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(galleryID.map { MangaUrls.readerUrl(for: $0) } ?? MangaUrls.home, forHTTPHeaderField: "Referer")
        if let range { request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range") }
        let cancellation = Cancellation()
        return try await withTaskCancellationHandler {
            let result: (Data, HTTPURLResponse) = try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: request)
                lock.withLock { requests[TaskKey(session, task)] = Download(limit: limit, continuation: continuation) }
                cancellation.attach(task)
                task.resume()
            }
            try Task.checkCancellation()
            return result
        } onCancel: { cancellation.cancel() }
    }

    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    static func cookieHeader(account: String?, clearance: SiteClearance.Entry?) -> String? {
        var parts: [String] = []
        if let account, !account.isEmpty { parts.append(account) }
        if let clearance, !clearance.cookies.isEmpty {
            parts.append(clearance.cookies.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; "))
        }
        return parts.isEmpty ? nil : parts.joined(separator: "; ")
    }

    /// A website's bot check answers in its own way instead of with the page.
    static func isBotCheck(_ response: HTTPURLResponse) -> Bool {
        if response.value(forHTTPHeaderField: "cf-mitigated")?.lowercased() == "challenge" { return true }
        guard [403, 429, 503].contains(response.statusCode),
              response.value(forHTTPHeaderField: "Server")?.lowercased().contains("cloudflare") == true else { return false }
        return response.mimeType?.lowercased().contains("html") == true
    }

    private static let challengeLock = NSLock()
    private nonisolated(unsafe) static var challenged: [String: URL] = [:]

    /// The page a website's bot check stopped last, so the check can be passed on that page.
    static func challengedPage(forHost host: String) -> URL? {
        challengeLock.withLock { challenged[SiteClearance.domain(of: host)] }
    }

    static func clearChallenge(forHost host: String) {
        _ = challengeLock.withLock { challenged.removeValue(forKey: SiteClearance.domain(of: host)) }
    }

    private static func recordChallenge(_ url: URL) {
        guard let host = url.host?.lowercased() else { return }
        challengeLock.withLock { challenged[SiteClearance.domain(of: host)] = url }
        // The check asked again, so whatever it accepted before no longer counts.
        SiteClearance.remove(host: host)
    }

    static func backendConnectionFailed(_ error: Error) -> Bool {
        guard let error = error as? URLError else { return false }
        return [.cannotFindHost, .dnsLookupFailed, .cannotConnectToHost, .secureConnectionFailed, .networkConnectionLost, .timedOut].contains(error.code)
    }

    /// Resolve once before the first data request, then reuse the site's saved
    /// endpoints. Refresh only when the saved endpoint actually stops responding.
    func getData(_ path: String, limit: Int, range: Range<Int>? = nil, galleryID: Int64? = nil) async throws -> (Data, HTTPURLResponse) {
        let site = MangaUrls.home
        guard !site.isEmpty else { throw URLError(.unsupportedURL) }
        await MangaUrls.resolveBackend(transport: self)
        try Task.checkCancellation()
        guard MangaUrls.home == site else { throw CancellationError() }
        let host = MangaUrls.dataHost
        guard let target = URL(string: MangaUrls.dataBaseURL + path) else { throw URLError(.badURL) }
        do { return try await get(target, limit: limit, range: range, galleryID: galleryID) }
        catch {
            try Task.checkCancellation()
            let connectionFailed = Self.backendConnectionFailed(error)
            let endpointRemoved: Bool
            if case ContentError.unavailable(let status) = error {
                endpointRemoved = [403, 404].contains(status) && (path == "gg.js" || path.hasSuffix(".nozomi") || path == "galleriesindex/version")
            } else { endpointRemoved = false }
            guard connectionFailed || endpointRemoved, MangaUrls.home == site else { throw error }
            if MangaUrls.dataHost == host { await MangaUrls.resolveBackend(transport: self, force: true) }
            try Task.checkCancellation()
            guard MangaUrls.home == site else { throw CancellationError() }
            guard MangaUrls.dataHost != host, let updated = URL(string: MangaUrls.dataBaseURL + path) else { throw error }
            return try await get(updated, limit: limit, range: range, galleryID: galleryID)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let download = lock.withLock({ requests[TaskKey(session, dataTask)] }), let http = response as? HTTPURLResponse else {
            finish(session, dataTask, error: ContentError.invalidResponse); completionHandler(.cancel); return
        }
        SiteScope.$site.withValue(download.scope) { SiteAccount.store(http) }
        guard [200, 206, 416].contains(http.statusCode) else {
            if Self.isBotCheck(http), let url = dataTask.originalRequest?.url ?? http.url {
                Self.recordChallenge(url)
                finish(session, dataTask, error: ContentError.verificationRequired); completionHandler(.cancel); return
            }
            finish(session, dataTask, error: ContentError.unavailable(http.statusCode)); completionHandler(.cancel); return
        }
        download.response = http
        if http.statusCode == 416 { finish(session, dataTask); completionHandler(.cancel); return }
        guard response.expectedContentLength <= Int64(download.limit) else {
            finish(session, dataTask, error: ContentError.tooLarge); completionHandler(.cancel); return
        }
        download.data.reserveCapacity(min(download.limit, max(0, Int(response.expectedContentLength))))
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let download = lock.withLock({ requests[TaskKey(session, dataTask)] }) else { return }
        guard data.count <= download.limit - download.data.count else {
            finish(session, dataTask, error: ContentError.tooLarge); dataTask.cancel(); return
        }
        download.data.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) { finish(session, task, error: error) }

    // URLSession's delegate queue is serial; only dictionary registration/removal crosses queues.
    private func finish(_ session: URLSession, _ task: URLSessionTask, error: Error? = nil) {
        guard let download = lock.withLock({ requests.removeValue(forKey: TaskKey(session, task)) }) else { return }
        if let error { download.continuation.resume(throwing: error) }
        else if let response = download.response { download.continuation.resume(returning: (download.data, response)) }
        else { download.continuation.resume(throwing: ContentError.invalidResponse) }
    }
}
