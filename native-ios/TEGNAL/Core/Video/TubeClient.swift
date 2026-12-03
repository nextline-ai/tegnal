import Foundation

/// Reads a tube website's public pages. The website has no list interface of its own for apps, so lists and
/// videos are read from the same pages a browser gets; `TubeParser` turns them into models.
/// Nothing is sent but page requests: no account, no votes, no viewing reports.
actor TubeClient: VideoSiteClient {
    static let shared = TubeClient()

    typealias Transport = VideoTransport.Send

    /// The desktop pages carry the most for each video, so that is the layout asked for.
    static let userAgent = VideoTransport.userAgent
    nonisolated var playbackHeaders: [String: String] { TubeParser.playbackHeaders }
    nonisolated var engine: VideoEngine { .tube }

    /// The polite transport (identity, pace, retries, pauses, bot checks); the visit's cookies live there.
    private let transport: VideoTransport
    /// How long to wait before asking again after the website's browser check; tests wait no time.
    private let challengeDelay: Duration
    /// Answers the website's consent and age questions, on every visit.
    static let visitCookies: [String: String] = [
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

    init(transport: Transport? = nil, challengeDelay: Duration = .milliseconds(1500), account: @escaping @Sendable () -> [String: String] = { VideoAccount.cookies(forDomain: TubeParser.domain) }) {
        self.transport = VideoTransport(base: { TubeParser.base }, send: transport, cookies: Self.visitCookies, account: account)
        self.challengeDelay = challengeDelay
    }

    nonisolated func shareURL(key: String) -> URL { TubeParser.videoURL(key: key) }
    nonisolated var signInURL: URL { TubeParser.base.appendingPathComponent("login") }
    nonisolated func isOwn(host: String?) -> Bool { TubeParser.isOwn(host: host) }
    nonisolated func accountName(link: String) -> String? { TubeParser.accountName(link: link) }

    // MARK: Lists

    func feed(_ request: VideoFeedRequest, page: Int) async throws -> VideoPage {
        let html = try await html(TubeParser.feedURL(request, page: page))
        // The main feed starts on the front page, whose list has its own name, and goes on as the featured list.
        let front = TubeParser.isFrontPage(request)
        let scope: VideoFeedRequest.Scope = front ? (page == 1 ? .home : .browse) : request.scope
        return try TubeParser.page(html, scope: scope)
    }

    func categories() async throws -> [VideoCategory] {
        if let categoryList, Date().timeIntervalSince(categoryList.at) < 24 * 3600 { return categoryList.value }
        let value = try TubeParser.categories(try await html(TubeParser.categoriesURL))
        categoryList = (value, Date())
        return value
    }

    func profile(_ person: VideoPerson) async throws -> VideoPerson {
        let html = try await html(TubeParser.feedURL(VideoFeedRequest(scope: .person(person)), page: 1))
        return TubeParser.profile(html, person: person)
    }

    // MARK: One video

    func detail(key: String) async throws -> VideoDetail {
        if let cached = details[key], Date().timeIntervalSince(cached.at) < Self.detailLife { return cached.value }
        if let pending = pendingDetails[key] { return try await pending.value }
        let task = Task { try TubeParser.detail(try await self.html(TubeParser.videoURL(key: key)), key: key) }
        pendingDetails[key] = task
        defer { pendingDetails[key] = nil }
        let value = try await task.value
        details[key] = (value, Date())
        // A long session never keeps every page it opened.
        if details.count > 40, let oldest = details.min(by: { $0.value.at < $1.value.at })?.key { details[oldest] = nil }
        return value
    }

    /// Signing in or out changes what every page says: nothing read before is kept.
    func accountChanged() async {
        details = [:]; categoryList = nil; searchToken = nil
        await transport.reset()
    }

    /// Forgets a page whose stream addresses stopped working, so the next ask reads a fresh one.
    func forget(key: String) { details[key] = nil }

    func related(_ detail: VideoDetail) async throws -> [VideoItem] {
        guard let url = detail.relatedURL else { return [] }
        return try TubeParser.related(try await data(url, accept: "application/json"))
    }

    func files(_ detail: VideoDetail) async throws -> [VideoStream] {
        guard let url = detail.filesURL else { return [] }
        return try TubeParser.files(try await data(url, accept: "application/json"))
    }

    // MARK: Search help

    func suggestions(_ text: String) async throws -> VideoSuggestions {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return VideoSuggestions() }
        for attempt in 0..<2 {
            if searchToken == nil { _ = try await html(TubeParser.base) }
            guard let token = searchToken else { throw VideoError.unreadable }
            do { return try TubeParser.suggestions(try await data(TubeParser.suggestionsURL(text, token: token), accept: "application/json")) }
            catch VideoError.blocked where attempt == 0 { searchToken = nil } // The token is good for a while only.
        }
        throw VideoError.blocked
    }

    func trending() async throws -> [String] {
        if trendingSearches.isEmpty { _ = try await html(TubeParser.base) }
        return trendingSearches
    }

    // MARK: The signed-in account

    /// The account's name: what the sign-in page showed, or what the front page says once signed in.
    func accountName() async throws -> String {
        if let name = VideoAccount.name { return name }
        guard VideoAccount.isSignedIn else { throw VideoError.membersOnly }
        guard let name = TubeParser.accountName(try await html(TubeParser.base)) else { throw VideoError.unreadable }
        VideoAccount.setName(name)
        return name
    }

    /// The website keeps one list of favorites per account.
    func favoriteLists() async throws -> [VideoFavoriteList] {
        let name = try await accountName()
        return [VideoFavoriteList(id: "favorites", name: "", path: TubeParser.favoritesURL(account: name, page: 1).path, isDefault: true)]
    }

    func favorites(_ list: VideoFavoriteList, page: Int) async throws -> VideoPage { try await accountFavorites(page: page) }
    func subscriptions() async throws -> [VideoPerson] { try await accountSubscriptions() }

    /// One page of the videos the account marked as favorites on the website.
    func accountFavorites(page: Int) async throws -> VideoPage {
        let name = try await accountName()
        let html = try await html(TubeParser.favoritesURL(account: name, page: page))
        return try TubeParser.page(html, scope: .person(VideoPerson(kind: .user, slug: name, name: name)))
    }

    /// Everyone the account subscribes to.
    func accountSubscriptions() async throws -> [VideoPerson] {
        let name = try await accountName()
        return TubeParser.subscriptions(try await html(TubeParser.subscriptionsURL(account: name)), account: name)
    }

    // MARK: Transport

    /// A page of the website, past its browser check when it asks for one.
    private func html(_ url: URL) async throws -> String {
        for _ in 0..<4 {
            let html = try await transport.text(url)
            if let cookie = TubeParser.challengeCookie(html) {
                // The website sends a small sum for a browser to work out; its answer is a cookie.
                await transport.setCookie(cookie.name, cookie.value)
                try await Task.sleep(for: challengeDelay)
                continue
            }
            if TubeParser.isChallenge(html) { throw VideoError.blocked }
            if let token = TubeParser.searchToken(html) { searchToken = token }
            let trending = TubeParser.trending(html)
            if !trending.isEmpty { trendingSearches = trending }
            return html
        }
        throw VideoError.blocked
    }

    private func data(_ url: URL, accept: String) async throws -> Data {
        try await transport.data(url, kind: .xhr(requestedWith: false)).0
    }
}
