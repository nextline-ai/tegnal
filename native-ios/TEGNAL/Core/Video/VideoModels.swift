import Foundation
import CoreGraphics

/// Who a video belongs to or shows: an uploader's own page, a performer, or a studio's channel.
struct VideoPerson: Codable, Hashable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case model, pornstar, channel, user }
    var kind: Kind
    /// The name in the page address.
    var slug: String
    var name: String
    var avatarURL: URL?
    var verified = false
    /// As the website writes them ("482K"), when its page gives them.
    var subscribers: String?
    var videoCount: String?
    var id: String { "\(kind.rawValue)/\(slug)" }
}

/// One video in a list. Its picture and preview addresses are signed and stop working within a day,
/// so they are shown from a cache kept by `id`, never stored as the way back to the picture.
/// How a video website is read. Websites are connected by their address and recognized by what
/// their pages are made of, never by name; more kinds join here as they are supported.
enum VideoEngine: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Cards with a video key, the player's variables in one object (`TubeParser`).
    case tube
    /// The player set up by a row of script calls, cards with an encoded id (`ScriptedParser`).
    case scripted
    /// The whole page state in one JSON object, stream addresses hidden as hex (`HydratedParser`).
    case hydrated
    var id: String { rawValue }
    /// The short name the connection sheet's type list uses.
    var shortTitle: String {
        switch self {
        case .tube: "Tube"
        case .scripted: "Script"
        case .hydrated: "State"
        }
    }

    /// The kind of video website a home page belongs to, by its structure.
    static func recognizing(_ html: String) -> VideoEngine? {
        if HydratedParser.isPage(html) { return .hydrated }
        if ScriptedParser.isPage(html) { return .scripted }
        // Lists of cards that carry a video key, a category list by number, and the player's variables.
        let marks = ["data-video-vkey", "pcVideoListItem", "videoCategory", "flashvars_", "data-mediabook"]
        if marks.filter(html.contains).count >= 2 { return .tube }
        // The check this kind of website puts in front of a new visitor is its own, and the reader answers it.
        return TubeParser.isChallenge(html) ? .tube : nil
    }
}

/// A video website the person connected.
struct VideoSite: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var baseURL: URL
    var engine: VideoEngine
    /// The address without its scheme or a leading "www.": what its cookies and pages share.
    var domain: String { Self.domain(of: baseURL) }
    static func domain(of url: URL) -> String {
        let host = url.host?.lowercased() ?? ""
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
    /// Whether a host is the website's own (its address or one under it).
    static func owns(_ host: String?, domain: String) -> Bool {
        guard let host = host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")), !domain.isEmpty else { return false }
        return host == domain || host.hasSuffix("." + domain)
    }
    /// The home address a typed address stands for.
    static func home(_ url: URL) -> URL? {
        guard url.scheme == "https", let host = url.host, !host.isEmpty else { return nil }
        return URL(string: "https://" + host.lowercased())
    }
}

struct VideoItem: Codable, Hashable, Identifiable, Sendable {
    /// The kind of website it is from (`VideoEngine`).
    var site = VideoEngine.tube.rawValue
    /// The website's key for the video's page.
    var key: String
    var title: String
    var thumbnailURL: URL?
    /// A short silent clip of the video, played in place of the picture.
    var previewURL: URL?
    /// In seconds; 0 when the list does not say.
    var duration = 0
    var views: Int?
    /// Percent of votes that liked it.
    var rating: Int?
    var uploader: VideoPerson?
    /// When it was added, as the website writes it ("2 days ago").
    var added: String?
    var isHD = false
    /// The connected website it was kept from (`VideoSite.id`), set when it enters the library; nil for
    /// one kept before websites were told apart, which every website's library shows.
    var origin: String?
    /// The tags and category names its own page gives, kept with a saved video so library search
    /// finds it by them. Nil until the page has been read.
    var tags: [String]?
    var categories: [String]?
    var id: String { "\(site):\(key)" }
}

struct VideoCategory: Codable, Hashable, Identifiable, Sendable {
    /// The website's number for the category, or its name in the address for the few that have no number.
    var id: String
    var name: String
    var imageURL: URL?
    var count: Int?
}

enum VideoSort: String, Codable, CaseIterable, Identifiable, Sendable {
    case featured, hot, mostViewed, topRated, newest, longest
    var id: String { rawValue }
}

enum VideoPeriod: String, Codable, CaseIterable, Identifiable, Sendable {
    case day, week, month, year, all
    var id: String { rawValue }
}

enum VideoLength: String, Codable, CaseIterable, Identifiable, Sendable {
    case any, short, medium, long
    var id: String { rawValue }
}

enum VideoProduction: String, Codable, CaseIterable, Identifiable, Sendable {
    case any, professional, homemade
    var id: String { rawValue }
}

/// What a list of videos is asked for.
struct VideoFeedRequest: Hashable, Codable, Sendable {
    enum Scope: Hashable, Codable, Sendable {
        /// The website's front page.
        case home
        case browse
        case category(VideoCategory)
        case search(String)
        case person(VideoPerson)
    }
    var scope: Scope = .browse
    var sort: VideoSort = .featured
    /// Applies to most viewed and top rated.
    var period: VideoPeriod = .all
    var length: VideoLength = .any
    var production: VideoProduction = .any
    var hdOnly = false
}

struct VideoPage: Sendable {
    var items: [VideoItem]
    var hasMore: Bool
    /// How many the website says match, when it says.
    var total: Int?
}

struct VideoStream: Hashable, Sendable {
    enum Kind: String, Sendable { case hls, mp4 }
    var kind: Kind
    var height: Int
    var width: Int
    var url: URL
}

/// The grid pictures a seek bar previews from: every `interval` seconds one tile, `columns` × `rows` to a sheet.
struct VideoStoryboard: Hashable, Sendable {
    var sheets: [URL]
    var interval: Int
    var tileWidth: Int
    var tileHeight: Int
    var columns = 5
    var rows = 5

    /// The sheet and the tile's place in it (in pixels) for a moment in the video.
    func tile(at seconds: Double) -> (sheet: URL, rect: CGRect)? {
        guard interval > 0, columns > 0, rows > 0, !sheets.isEmpty, seconds.isFinite else { return nil }
        let perSheet = columns * rows
        let last = sheets.count * perSheet - 1
        let index = min(last, max(0, Int(seconds) / interval))
        let place = index % perSheet
        return (sheets[index / perSheet],
                CGRect(x: (place % columns) * tileWidth, y: (place / columns) * tileHeight, width: tileWidth, height: tileHeight))
    }
}

/// A moment the uploader named.
struct VideoChapter: Hashable, Identifiable, Sendable {
    var title: String
    var start: Int
    var id: Int { start }
}

/// Everything a video's own page tells: what to play and what to show around it.
struct VideoDetail: Sendable {
    var item: VideoItem
    var streams: [VideoStream] = []
    /// Asks the website for plain files of the video, when it offers them besides the streams.
    var filesURL: URL?
    var storyboard: VideoStoryboard?
    /// How much each stretch of the video is watched again, 0 to 1, one value per `heatInterval` seconds.
    var heat: [Double] = []
    var heatInterval = 5
    var chapters: [VideoChapter] = []
    var tags: [String] = []
    var categories: [VideoCategory] = []
    var performers: [VideoPerson] = []
    var likes: Int?
    var dislikes: Int?
    var uploaded: Date?
    var isVertical = false
    var related: [VideoItem] = []
    /// The website's address for more related videos.
    var relatedURL: URL?
}

struct VideoSuggestions: Sendable {
    var queries: [String] = []
    var people: [VideoPerson] = []
}

enum VideoError: Error, Equatable, Sendable {
    /// The video was removed or turned off by its uploader or the website.
    case removed
    /// The website does not show it in this country.
    case regionBlocked
    /// Only for paying members.
    case membersOnly
    /// The website keeps this network out, or wants a browser to prove itself.
    case blocked
    /// The page came back, but not in a form this app reads.
    case unreadable
    case http(Int)
}

/// A website videos are read from.
protocol VideoProviding: Sendable {
    func feed(_ request: VideoFeedRequest, page: Int) async throws -> VideoPage
    func detail(key: String) async throws -> VideoDetail
    /// Drops what is remembered of a video's page, whose stream addresses stopped working.
    func forget(key: String) async
    /// Drops the lists remembered for a short while, so a pull to refresh asks the website again.
    func forgetLists() async
    /// More videos like one, from the address its page gave.
    func related(_ detail: VideoDetail) async throws -> [VideoItem]
    /// Plain files of a video, largest first, for saving it to the device.
    func files(_ detail: VideoDetail) async throws -> [VideoStream]
    func categories() async throws -> [VideoCategory]
    func suggestions(_ text: String) async throws -> VideoSuggestions
    /// What is searched for most right now.
    func trending() async throws -> [String]
    /// A person's page header: picture, counts.
    func profile(_ person: VideoPerson) async throws -> VideoPerson
    /// The headers the website's media hosts ask of a player.
    var playbackHeaders: [String: String] { get }
}

extension VideoProviding {
    func forget(key: String) async {}
    func forgetLists() async {}
}

enum VideoFormat {
    /// 754 → "12:34"; 3723 → "1:02:03".
    static func duration(_ seconds: Int) -> String {
        let seconds = max(0, seconds)
        let (h, m, s) = (seconds / 3600, seconds / 60 % 60, seconds % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// "12:34" → 754; "1:02:03" → 3723.
    static func seconds(_ text: String) -> Int {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":").map { Int($0) ?? 0 }
        guard !parts.isEmpty, parts.count <= 3 else { return 0 }
        return parts.reduce(0) { $0 * 60 + $1 }
    }

    /// "2.8M" → 2_800_000; "13.1K" → 13_100; "305,699" → 305_699.
    static func count(_ text: String) -> Int? {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "").uppercased()
        guard let last = cleaned.last else { return nil }
        let scale: Double
        switch last {
        case "K": scale = 1_000
        case "M": scale = 1_000_000
        case "B": scale = 1_000_000_000
        default: return Int(cleaned) ?? Double(cleaned).map { Int($0) }
        }
        return Double(cleaned.dropLast()).map { Int(($0 * scale).rounded()) }
    }
}
