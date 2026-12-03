import Foundation

/// The parts the scripted and hydrated readers share: one polite transport per website, a short
/// memory of video pages (their stream addresses last a few hours), and the HLS master playlist
/// opened into one stream per picture height so quality can be chosen and downloads can pick one.
private actor VideoPageMemory {
    private var details: [String: (value: VideoDetail, at: Date)] = [:]
    private var pending: [String: Task<VideoDetail, Error>] = [:]
    static let life: TimeInterval = 20 * 60

    func detail(_ key: String, load: @escaping @Sendable () async throws -> VideoDetail) async throws -> VideoDetail {
        if let cached = details[key], Date().timeIntervalSince(cached.at) < Self.life { return cached.value }
        if let task = pending[key] { return try await task.value }
        let task = Task { try await load() }
        pending[key] = task
        defer { pending[key] = nil }
        let value = try await task.value
        details[key] = (value, Date())
        if details.count > 40, let oldest = details.min(by: { $0.value.at < $1.value.at })?.key { details[oldest] = nil }
        return value
    }

    func forget(_ key: String) { details[key] = nil }
    func clear() { details = [:] }
}

extension VideoHLS {
    /// Opens a detail's master playlists into one stream per height; a master that cannot be read stays as it is.
    static func expand(_ detail: VideoDetail, read: (URL) async throws -> String) async -> VideoDetail {
        var detail = detail
        var streams: [VideoStream] = []
        for stream in detail.streams {
            guard stream.kind == .hls, stream.height == 0, let text = try? await read(stream.url), isMaster(text) else { streams.append(stream); continue }
            let variants = variants(text, base: stream.url).filter { $0.height > 0 }
            if variants.isEmpty { streams.append(stream); continue }
            for variant in variants where !streams.contains(where: { $0.kind == .hls && $0.height == variant.height }) {
                streams.append(VideoStream(kind: .hls, height: variant.height, width: variant.width, url: variant.url))
            }
        }
        detail.streams = streams.sorted { ($0.kind == .hls ? 1 : 0, $0.height) > ($1.kind == .hls ? 1 : 0, $1.height) }
        return detail
    }
}

private func accountCookies(_ base: URL) -> @Sendable () -> [String: String] {
    let domain = VideoSite.domain(of: base)
    return { VideoAccount.cookies(forDomain: domain) }
}

/// Reads a scripted video website (`ScriptedParser`).
actor ScriptedClient: VideoSiteClient, VideoAddressed {
    nonisolated let base: URL
    nonisolated let parser: ScriptedParser
    private let transport: VideoTransport
    private let memory = VideoPageMemory()
    private var categoryList: (value: [VideoCategory], at: Date)?

    init(base: URL, send: VideoTransport.Send? = nil, account: (@Sendable () -> [String: String])? = nil) {
        self.base = base
        parser = ScriptedParser(base: base)
        transport = VideoTransport(base: { base }, send: send, account: account ?? accountCookies(base))
    }

    nonisolated var engine: VideoEngine { .scripted }
    nonisolated var playbackHeaders: [String: String] {
        let origin = base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return ["Referer": origin + "/"]
    }
    nonisolated func shareURL(key: String) -> URL { parser.videoURL(key: key) }
    nonisolated var signInURL: URL { parser.signInURL }
    nonisolated func isOwn(host: String?) -> Bool { VideoSite.owns(host, domain: VideoSite.domain(of: base)) }
    nonisolated func accountName(link: String) -> String? { nil }

    func feed(_ request: VideoFeedRequest, page: Int) async throws -> VideoPage {
        let url = parser.feedURL(request, page: page)
        if case .person(let person) = request.scope {
            return try parser.personPage(try await transport.data(url, kind: .xhr(requestedWith: true), referer: parser.profileURL(person), cacheFor: 180).0, person: person)
        }
        return try parser.page(try await transport.text(url, cacheFor: 180))
    }

    func detail(key: String) async throws -> VideoDetail {
        try await memory.detail(key) { [parser, transport] in
            let detail = try parser.detail(try await transport.text(parser.videoURL(key: key)), key: key)
            return await VideoHLS.expand(detail) { try await transport.text($0, kind: .xhr(requestedWith: false)) }
        }
    }

    func forget(key: String) async {
        await memory.forget(key)
        await transport.forget(parser.videoURL(key: key))
    }

    func forgetLists() async { await transport.forgetAll() }

    func related(_ detail: VideoDetail) async throws -> [VideoItem] { [] }
    func files(_ detail: VideoDetail) async throws -> [VideoStream] { detail.streams.filter { $0.kind == .mp4 }.sorted { $0.height > $1.height } }

    func categories() async throws -> [VideoCategory] {
        if let categoryList, Date().timeIntervalSince(categoryList.at) < 24 * 3600 { return categoryList.value }
        let value = try parser.categories(try await transport.text(base, cacheFor: 180))
        categoryList = (value, Date())
        return value
    }

    func suggestions(_ text: String) async throws -> VideoSuggestions {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return VideoSuggestions() }
        return try parser.suggestions(try await transport.data(parser.suggestionsURL(text), kind: .xhr(requestedWith: true), cacheFor: 600).0)
    }

    func trending() async throws -> [String] { [] }

    func profile(_ person: VideoPerson) async throws -> VideoPerson {
        parser.profile(try await transport.text(parser.profileURL(person), cacheFor: 600), person: person)
    }

    // MARK: The signed-in account

    func favoriteLists() async throws -> [VideoFavoriteList] {
        let html = try await transport.text(parser.playlistsURL)
        if parser.isSignedOut(html) { throw VideoError.membersOnly }
        let lists = parser.favoriteLists(html)
        return lists.isEmpty ? [VideoFavoriteList(id: "favorites", name: "", path: "/account/activities/favorite", isDefault: true)] : lists
    }

    func favorites(_ list: VideoFavoriteList, page: Int) async throws -> VideoPage {
        let html = try await transport.text(parser.favoritesURL(list, page: page))
        if parser.isSignedOut(html) { throw VideoError.membersOnly }
        return try parser.page(html)
    }

    func subscriptions() async throws -> [VideoPerson] {
        var people: [VideoPerson] = []
        for page in 1...5 {
            let found = parser.subscriptions(try await transport.text(parser.subscriptionsURL(page: page)))
            let new = found.filter { person in !people.contains { $0.id == person.id } }
            if new.isEmpty { break }
            people += new
        }
        return people
    }

    func accountChanged() async {
        await transport.reset()
        await memory.clear()
        categoryList = nil
    }
}

/// Reads a hydrated video website (`HydratedParser`).
actor HydratedClient: VideoSiteClient, VideoAddressed {
    nonisolated let base: URL
    nonisolated let parser: HydratedParser
    private let transport: VideoTransport
    private let memory = VideoPageMemory()
    private var categoryList: (value: [VideoCategory], at: Date)?

    init(base: URL, send: VideoTransport.Send? = nil, account: (@Sendable () -> [String: String])? = nil) {
        self.base = base
        parser = HydratedParser(base: base)
        // The website's own script answers its request check with this pair; the reader does the same.
        transport = VideoTransport(base: { base }, send: send, cookies: ["x_csrf_token": "1"], account: account ?? accountCookies(base))
    }

    nonisolated var engine: VideoEngine { .hydrated }
    nonisolated var playbackHeaders: [String: String] {
        let origin = base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return ["Referer": origin + "/", "Origin": origin]
    }
    nonisolated func shareURL(key: String) -> URL { parser.videoURL(key: key) }
    nonisolated var signInURL: URL { parser.signInURL }
    nonisolated func isOwn(host: String?) -> Bool { VideoSite.owns(host, domain: VideoSite.domain(of: base)) }
    nonisolated func accountName(link: String) -> String? { HydratedParser.accountName(link: link) }

    func feed(_ request: VideoFeedRequest, page: Int) async throws -> VideoPage {
        var page = try parser.page(try await transport.text(parser.feedURL(request, page: page), cacheFor: 180))
        if case .person(let person) = request.scope {
            page.items = page.items.map { item in var item = item; if item.uploader == nil { item.uploader = person }; return item }
        }
        return page
    }

    func detail(key: String) async throws -> VideoDetail {
        try await memory.detail(key) { [parser, transport] in
            let detail = try parser.detail(try await transport.text(parser.videoURL(key: key)), key: key)
            return await VideoHLS.expand(detail) { try await transport.text($0, kind: .xhr(requestedWith: false)) }
        }
    }

    func forget(key: String) async {
        await memory.forget(key)
        await transport.forget(parser.videoURL(key: key))
    }

    func forgetLists() async { await transport.forgetAll() }

    func related(_ detail: VideoDetail) async throws -> [VideoItem] { [] }
    /// The plain files are tied to the address that read the page and refused to anyone else: there are none to offer.
    func files(_ detail: VideoDetail) async throws -> [VideoStream] { [] }

    func categories() async throws -> [VideoCategory] {
        if let categoryList, Date().timeIntervalSince(categoryList.at) < 24 * 3600 { return categoryList.value }
        let value = try parser.categories(try await transport.text(parser.categoriesURL, cacheFor: 600))
        categoryList = (value, Date())
        return value
    }

    func suggestions(_ text: String) async throws -> VideoSuggestions {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return VideoSuggestions() }
        let token = await transport.cookie("x_csrf_token") ?? "1"
        return try parser.suggestions(try await transport.data(parser.suggestionsURL(text), kind: .xhr(requestedWith: true),
                                                               headers: ["x-csrf-token": token], cacheFor: 600).0)
    }

    func trending() async throws -> [String] { [] }

    func profile(_ person: VideoPerson) async throws -> VideoPerson {
        parser.profile(try await transport.text(parser.profileURL(person), cacheFor: 180), person: person)
    }

    // MARK: The signed-in account

    func favoriteLists() async throws -> [VideoFavoriteList] {
        let (data, response) = try await transport.data(VideoMarkup.address(base, parser.favoritesList.path))
        if Self.isSignInPage(response) { throw VideoError.membersOnly }
        return parser.favoriteLists(String(decoding: data, as: UTF8.self))
    }

    func favorites(_ list: VideoFavoriteList, page: Int) async throws -> VideoPage {
        let (data, response) = try await transport.data(parser.favoritesURL(list, page: page))
        if Self.isSignInPage(response) { throw VideoError.membersOnly }
        return try parser.page(String(decoding: data, as: UTF8.self))
    }

    func subscriptions() async throws -> [VideoPerson] {
        let (data, response) = try await transport.data(parser.subscriptionsURL)
        if Self.isSignInPage(response) { throw VideoError.membersOnly }
        return parser.subscriptions(String(decoding: data, as: UTF8.self))
    }

    func accountChanged() async {
        await transport.reset()
        await memory.clear()
        categoryList = nil
    }

    /// The account pages send a visitor who is not signed in to the sign-in page.
    private static func isSignInPage(_ response: HTTPURLResponse) -> Bool {
        response.url?.path.hasPrefix("/login") == true
    }
}
