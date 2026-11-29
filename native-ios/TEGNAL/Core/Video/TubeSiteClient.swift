import Foundation

/// Reads TubeSite's public pages. The website has no list interface of its own for apps, so lists and
/// videos are read from the same pages a browser gets; `TubeSiteParser` turns them into models.
/// Nothing is sent but page requests: no account, no votes, no viewing reports.
actor TubeSiteClient: VideoProviding {
    static let shared = TubeSiteClient()

    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    /// The desktop pages carry the most for each video, so that is the layout asked for.
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Safari/605.1.15"
    nonisolated let playbackHeaders = ["Referer": "https://www.tubesite.com/", "Origin": "https://www.tubesite.com"]

    private let transport: Transport
    /// The signed-in account's cookies, read for every request so signing in or out takes effect at once.
    private let account: @Sendable () -> [String: String]
    /// How long to wait before asking again after the website's browser check; tests wait no time.
    private let challengeDelay: Duration
    /// Kept by hand: the session is shared by nothing else, and the website's search needs the
    /// same visit's cookies as the page that carried its token.
    private var cookies: [String: String] = [
        "platform": "pc", "accessAgeDisclaimerPH": "1", "accessAgeDisclaimerUK": "1", "accessPH": "1", "age_verified": "1",
        "cookiesBannerSeen": "1", "hasVisited": "1", "lang": "en"
    ]
    private var searchToken: String?
    private var trendingSearches: [String] = []
    private var categoryList: (value: [VideoCategory], at: Date)?
    private var details: [String: (value: VideoDetail, at: Date)] = [:]
    private var pendingDetails: [String: Task<VideoDetail, Error>] = [:]
    /// Stream addresses last two hours from an hour before the page was made; a page is reused for less.
    private static let detailLife: TimeInterval = 20 * 60

    init(transport: Transport? = nil, challengeDelay: Duration = .milliseconds(1500), account: @escaping @Sendable () -> [String: String] = { VideoAccount.cookies }) {
        self.account = account
        if let transport { self.transport = transport }
        else {
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil
            config.httpShouldSetCookies = false
            config.timeoutIntervalForRequest = 25
            config.httpMaximumConnectionsPerHost = 4
            let sessions = RoutedSessions(configuration: config, delegate: nil)
            self.transport = { try await sessions.data(for: $0) }
        }
        self.challengeDelay = challengeDelay
    }

    // MARK: Lists

    func feed(_ request: VideoFeedRequest, page: Int) async throws -> VideoPage {
        let html = try await html(TubeSiteParser.feedURL(request, page: page))
        return try TubeSiteParser.page(html, scope: request.scope)
    }

    func categories() async throws -> [VideoCategory] {
        if let categoryList, Date().timeIntervalSince(categoryList.at) < 24 * 3600 { return categoryList.value }
        let value = try TubeSiteParser.categories(try await html(TubeSiteParser.categoriesURL))
        categoryList = (value, Date())
        return value
    }

    func profile(_ person: VideoPerson) async throws -> VideoPerson {
        let html = try await html(TubeSiteParser.feedURL(VideoFeedRequest(scope: .person(person)), page: 1))
        return TubeSiteParser.profile(html, person: person)
    }

    // MARK: One video

    func detail(key: String) async throws -> VideoDetail {
        if let cached = details[key], Date().timeIntervalSince(cached.at) < Self.detailLife { return cached.value }
        if let pending = pendingDetails[key] { return try await pending.value }
        let task = Task { try TubeSiteParser.detail(try await self.html(TubeSiteParser.videoURL(key: key)), key: key) }
        pendingDetails[key] = task
        defer { pendingDetails[key] = nil }
        let value = try await task.value
        details[key] = (value, Date())
        // A long session never keeps every page it opened.
        if details.count > 40, let oldest = details.min(by: { $0.value.at < $1.value.at })?.key { details[oldest] = nil }
        return value
    }

    /// Signing in or out changes what every page says: nothing read before is kept.
    func accountChanged() {
        details = [:]; categoryList = nil; searchToken = nil
        cookies = cookies.filter { ["platform", "accessAgeDisclaimerPH", "accessAgeDisclaimerUK", "accessPH", "age_verified", "cookiesBannerSeen", "hasVisited", "lang"].contains($0.key) }
    }

    /// Forgets a page whose stream addresses stopped working, so the next ask reads a fresh one.
    func forget(key: String) { details[key] = nil }

    func related(_ detail: VideoDetail) async throws -> [VideoItem] {
        guard let url = detail.relatedURL else { return [] }
        return try TubeSiteParser.related(try await data(url, accept: "application/json"))
    }

    func files(_ detail: VideoDetail) async throws -> [VideoStream] {
        guard let url = detail.filesURL else { return [] }
        return try TubeSiteParser.files(try await data(url, accept: "application/json"))
    }

    // MARK: Search help

    func suggestions(_ text: String) async throws -> VideoSuggestions {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return VideoSuggestions() }
        for attempt in 0..<2 {
            if searchToken == nil { _ = try await html(TubeSiteParser.base) }
            guard let token = searchToken else { throw VideoError.unreadable }
            do { return try TubeSiteParser.suggestions(try await data(TubeSiteParser.suggestionsURL(text, token: token), accept: "application/json")) }
            catch VideoError.blocked where attempt == 0 { searchToken = nil } // The token is good for a while only.
        }
        throw VideoError.blocked
    }

    func trending() async throws -> [String] {
        if trendingSearches.isEmpty { _ = try await html(TubeSiteParser.base) }
        return trendingSearches
    }

    // MARK: Transport

    /// A page of the website, past its browser check when it asks for one.
    private func html(_ url: URL) async throws -> String {
        for _ in 0..<4 {
            let html = String(decoding: try await data(url, accept: "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"), as: UTF8.self)
            if let cookie = TubeSiteParser.challengeCookie(html) {
                // The website sends a small sum for a browser to work out; its answer is a cookie.
                cookies[cookie.name] = cookie.value
                try await Task.sleep(for: challengeDelay)
                continue
            }
            if TubeSiteParser.isChallenge(html) { throw VideoError.blocked }
            if let token = TubeSiteParser.searchToken(html) { searchToken = token }
            let trending = TubeSiteParser.trending(html)
            if !trending.isEmpty { trendingSearches = trending }
            return html
        }
        throw VideoError.blocked
    }

    private func data(_ url: URL, accept: String) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue(playbackHeaders["Referer"], forHTTPHeaderField: "Referer")
        // The account's cookies go with the visit's own; the website's newer answers to the same names win.
        let sent = account().merging(cookies) { _, visit in visit }
        request.setValue(sent.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; "), forHTTPHeaderField: "Cookie")
        request.httpShouldHandleCookies = false
        let (data, response) = try await transport(request)
        guard let http = response as? HTTPURLResponse else { throw VideoError.unreadable }
        store(http, for: url)
        switch http.statusCode {
        case 200..<300: return data
        case 404: throw VideoError.removed
        case 403, 410, 429: throw VideoError.blocked
        default: throw VideoError.http(http.statusCode)
        }
    }

    private func store(_ response: HTTPURLResponse, for url: URL) {
        guard let fields = response.allHeaderFields as? [String: String] else { return }
        for cookie in HTTPCookie.cookies(withResponseHeaderFields: fields, for: url) {
            // The website clears its age cookie on every page; the app keeps answering it.
            if cookie.value == "deleted" || cookie.value.isEmpty { continue }
            cookies[cookie.name] = cookie.value
        }
    }
}
