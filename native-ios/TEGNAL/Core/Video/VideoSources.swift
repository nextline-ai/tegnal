import Foundation

/// One of the signed-in account's lists of favorite videos on its website.
struct VideoFavoriteList: Hashable, Codable, Identifiable, Sendable {
    var id: String
    /// As the website names it; empty for the website's one default list.
    var name: String
    /// The list's page on the website.
    var path: String
    var isDefault = false
}

/// What a kind of video website offers its lists, so Explore shows only filters it can apply.
struct VideoCapabilities: Sendable {
    var browseSorts: [VideoSort]
    var searchSorts: [VideoSort]
    var personSorts: [VideoSort]
    /// The sorts a period applies to, and the periods offered.
    var periodSorts: Set<VideoSort>
    var periods: [VideoPeriod]
    var lengths: Bool
    var productions: Bool
    var hdOnly: Bool
    /// Lists in a browse filter only by the search page (the front page takes no filters).
    var filtersOnlySearch: Bool
    /// Downloads keep the HLS stream rather than a plain file: the plain files are small or refused.
    var downloadsHLS: Bool
}

extension VideoEngine {
    var capabilities: VideoCapabilities {
        switch self {
        case .tube:
            return VideoCapabilities(browseSorts: [.featured, .hot, .mostViewed, .topRated, .newest, .longest],
                                     searchSorts: [.featured, .newest, .mostViewed, .topRated, .longest],
                                     personSorts: [.newest, .mostViewed, .topRated, .longest],
                                     periodSorts: [.mostViewed, .topRated], periods: VideoPeriod.allCases,
                                     lengths: true, productions: true, hdOnly: true, filtersOnlySearch: false, downloadsHLS: false)
        case .scripted:
            return VideoCapabilities(browseSorts: [.featured],
                                     searchSorts: [.featured, .newest, .topRated, .mostViewed, .longest],
                                     personSorts: [.topRated, .newest],
                                     periodSorts: [.featured, .newest, .topRated, .mostViewed, .longest], periods: [.day, .week, .month, .all],
                                     lengths: true, productions: false, hdOnly: true, filtersOnlySearch: true, downloadsHLS: true)
        case .hydrated:
            return VideoCapabilities(browseSorts: [.featured, .newest, .mostViewed, .topRated],
                                     searchSorts: [.featured, .newest, .mostViewed, .topRated, .longest],
                                     personSorts: [.featured, .newest],
                                     periodSorts: [.mostViewed, .topRated], periods: [.week, .month, .all],
                                     lengths: true, productions: false, hdOnly: true, filtersOnlySearch: true, downloadsHLS: true)
        }
    }
}

/// A connected video website's reader, with what its account offers.
protocol VideoSiteClient: VideoProviding {
    nonisolated var engine: VideoEngine { get }
    /// The video's page on the website, for sharing.
    nonisolated func shareURL(key: String) -> URL
    /// The website's own sign-in page.
    nonisolated var signInURL: URL { get }
    nonisolated func isOwn(host: String?) -> Bool
    /// The account's name from a link in a signed-in page, when the website names accounts in addresses.
    nonisolated func accountName(link: String) -> String?
    /// The account's lists of favorite videos.
    func favoriteLists() async throws -> [VideoFavoriteList]
    /// One page (1-based) of a favorite list.
    func favorites(_ list: VideoFavoriteList, page: Int) async throws -> VideoPage
    /// Everyone the account subscribes to.
    func subscriptions() async throws -> [VideoPerson]
    /// Signing in or out changes what every page says.
    func accountChanged() async
}

/// The readers of the connected video websites: one for each website, made when first asked for.
/// The tube engine keeps its one shared reader (`TubeClient.shared`), pointed at the chosen website.
enum VideoSources {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var clients: [String: any VideoSiteClient] = [:]
    private nonisolated(unsafe) static var chosen: VideoSite?
    /// Tests and UI fixtures put their own reader in.
    nonisolated(unsafe) static var override: (any VideoSiteClient)?

    /// The chosen website's reader (the tube reader when none is chosen).
    static var current: any VideoSiteClient {
        if let override { return override }
        return lock.withLock { chosen }.map(client(for:)) ?? TubeClient.shared
    }

    static var currentSite: VideoSite? { lock.withLock { chosen } }
    static var currentEngine: VideoEngine { lock.withLock { chosen?.engine } ?? .tube }
    /// What the chosen website's cookies and pages share (its address without "www.").
    static var currentDomain: String { lock.withLock { chosen?.domain } ?? TubeParser.domain }

    static func select(_ site: VideoSite?) { lock.withLock { chosen = site } }

    static func client(for site: VideoSite) -> any VideoSiteClient {
        switch site.engine {
        case .tube: return TubeClient.shared
        case .scripted, .hydrated:
            return lock.withLock {
                if let client = clients[site.id], (client as? any VideoAddressed)?.base == site.baseURL { return client }
                let client: any VideoSiteClient = site.engine == .scripted ? ScriptedClient(base: site.baseURL) : HydratedClient(base: site.baseURL)
                clients[site.id] = client
                return client
            }
        }
    }

    /// The reader for a video kept from a website: the website it came from when still connected, else the chosen one.
    static func client(for item: VideoItem, sites: [VideoSite]) -> any VideoSiteClient {
        if let origin = item.origin, let site = sites.first(where: { $0.id == origin }) { return client(for: site) }
        return current
    }
}

/// A reader pointed at one website's address.
protocol VideoAddressed { nonisolated var base: URL { get } }
