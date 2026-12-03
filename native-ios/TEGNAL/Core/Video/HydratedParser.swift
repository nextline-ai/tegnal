import Foundation

/// Reads the hydrated kind of video website: every page ships its whole state as one JSON object
/// (`window.initials = {…}`), its lists as `videoThumbProps`, and its stream addresses hidden as hex
/// (`HydratedCipher`). Built from what yt-dlp's extractor (Unlicense) and lustpress (MIT) read.
struct HydratedParser: Sendable {
    let base: URL

    // MARK: Addresses

    /// The address of a list. `page` is 1-based, as the website counts.
    func feedURL(_ request: VideoFeedRequest, page: Int) -> URL {
        let next = page > 1 ? "/\(page)" : ""
        switch request.scope {
        case .home:
            return page > 1 ? VideoMarkup.address(base, next) : base
        case .browse:
            let period: String = switch request.period {
            case .week: "/weekly"
            case .month: "/monthly"
            default: ""
            }
            switch request.sort {
            case .newest: return VideoMarkup.address(base, "/newest" + next)
            case .topRated: return VideoMarkup.address(base, "/best" + period + next)
            case .mostViewed: return VideoMarkup.address(base, "/most-viewed" + period + next)
            default: return page > 1 ? VideoMarkup.address(base, next) : base
            }
        case .category(let category):
            return VideoMarkup.address(base, "/categories/" + VideoMarkup.escaped(category.id, path: true) + next)
        case .search(let text):
            let words = text.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isWhitespace)
                .map { VideoMarkup.escaped(String($0), path: true) }.joined(separator: "+")
            var query: [(String, String)] = []
            let sorts: [VideoSort: String] = [.newest: "newest", .mostViewed: "views", .topRated: "best", .longest: "longest"]
            if let sort = sorts[request.sort] { query.append(("sort", sort)) }
            let periods: [VideoPeriod: String] = [.day: "latest", .week: "weekly", .month: "monthly", .year: "yearly"]
            if let period = periods[request.period] { query.append(("date", period)) }
            switch request.length {
            case .any: break
            case .short: query.append(("max-duration", "10"))
            case .medium: query.append(("min-duration", "10")); query.append(("max-duration", "30"))
            case .long: query.append(("min-duration", "30"))
            }
            if request.hdOnly { query.append(("quality", "720p")) }
            if page > 1 { query.append(("page", String(page))) }
            return VideoMarkup.address(base, "/search/" + words, query)
        case .person(let person):
            let slug = VideoMarkup.escaped(person.slug, path: true)
            let newest = request.sort == .newest && person.kind != .user ? "/newest" : ""
            switch person.kind {
            case .user: return VideoMarkup.address(base, "/users/\(slug)/videos" + next)
            case .pornstar: return VideoMarkup.address(base, "/pornstars/\(slug)" + newest + next)
            case .model: return VideoMarkup.address(base, "/creators/\(slug)" + newest + next)
            case .channel: return VideoMarkup.address(base, "/channels/\(slug)" + newest + next)
            }
        }
    }

    func videoURL(key: String) -> URL { VideoMarkup.address(base, "/videos/" + VideoMarkup.escaped(key, path: true)) }
    var categoriesURL: URL { VideoMarkup.address(base, "/categories") }
    func suggestionsURL(_ text: String) -> URL {
        VideoMarkup.address(base, "/api/front/search/suggest", [("searchValue", text), ("searchScope", "video")])
    }
    func profileURL(_ person: VideoPerson) -> URL { feedURL(VideoFeedRequest(scope: .person(person)), page: 1) }

    // MARK: The page's state

    /// The JSON object every page carries.
    static func initials(_ html: String) -> [String: Any]? {
        VideoMarkup.json(after: "window\\.initials\\s*=\\s*", in: html) as? [String: Any]
    }

    // MARK: Lists

    func page(_ html: String) throws -> VideoPage {
        guard let state = Self.initials(html) else {
            if Self.isPage(html) { return VideoPage(items: [], hasMore: false, total: nil) }
            throw VideoError.unreadable
        }
        let items = unique(Self.mainList(state).compactMap(item))
        var hasMore = false
        var total: Int?
        if let pagination = Self.find(state, where: { $0["lastPageNumber"] != nil && $0["currentPageNumber"] != nil }) {
            hasMore = (VideoMarkup.int(pagination["currentPageNumber"]) ?? 1) < (VideoMarkup.int(pagination["lastPageNumber"]) ?? 1)
        } else if let pagination = state["pagination"] as? [String: Any] {
            hasMore = VideoMarkup.int(pagination["next"]) != nil
                || (VideoMarkup.int(pagination["active"]) ?? 1) < (VideoMarkup.int(pagination["maxPages"]) ?? 1)
        } else {
            hasMore = items.count >= 30
        }
        if let summary = state["searchTitleSummaryComponent"] as? [String: Any] { total = VideoMarkup.int(summary["videosCount"] ?? summary["count"]) }
        return VideoPage(items: items, hasMore: hasMore && !items.isEmpty, total: total)
    }

    /// The page's own list: the largest list of videos it carries, from its known places first.
    static func mainList(_ state: [String: Any]) -> [[String: Any]] {
        let known: [[String]] = [["searchResult", "videoThumbProps"], ["layoutPage", "videoListProps", "videoThumbProps"],
                                 ["pagesCategoryComponent", "trendingVideoListProps", "videoThumbProps"], ["videoListComponent", "videoThumbProps"],
                                 ["favoritesVideoListComponent", "videoThumbProps"]]
        for path in known {
            var value: Any? = state
            for key in path { value = (value as? [String: Any])?[key] }
            if let rows = value as? [[String: Any]], !rows.isEmpty { return rows }
        }
        var lists: [[[String: Any]]] = []
        collect(state, depth: 0) { key, rows in if key == "videoThumbProps" { lists.append(rows) } }
        return lists.max { $0.count < $1.count } ?? []
    }

    private func item(_ row: [String: Any]) -> VideoItem? {
        guard let page = VideoMarkup.string(row["pageURL"]), let key = Self.key(page) else { return nil }
        let title = VideoMarkup.decode(VideoMarkup.string(row["title"]) ?? "")
        guard !title.isEmpty else { return nil }
        var item = VideoItem(site: VideoEngine.hydrated.rawValue, key: key, title: title)
        item.thumbnailURL = VideoMarkup.link(VideoMarkup.string(row["thumbURL"]) ?? VideoMarkup.string(row["imageURL"]), base: base)
        item.previewURL = [row["trailerFallbackUrl"], row["trailerURL"]].compactMap { VideoMarkup.string($0) }
            .filter { !$0.contains(".av1.") }.lazy.compactMap { VideoMarkup.clip($0, base: base) }.first
        item.duration = VideoMarkup.int(row["duration"]) ?? 0
        item.views = VideoMarkup.int(row["views"])
        if let created = VideoMarkup.int(row["created"]), created > 0 { item.added = VideoMarkup.ago(Date(timeIntervalSince1970: TimeInterval(created))) }
        item.isHD = VideoMarkup.flag(row["isHD"]) || VideoMarkup.flag(row["isFHD"]) || VideoMarkup.flag(row["isUHD"])
        if let landing = row["landing"] as? [String: Any] {
            item.uploader = person(link: VideoMarkup.string(landing["link"]), name: VideoMarkup.string(landing["name"]) ?? "")
        }
        return item
    }

    // MARK: One video

    func detail(_ html: String, key: String) throws -> VideoDetail {
        if html.contains("id=\"videoClosed\"") { throw VideoError.removed }
        guard let state = Self.initials(html) else { throw Self.isPage(html) ? VideoError.removed : VideoError.unreadable }
        let model = state["videoModel"] as? [String: Any] ?? [:]
        var detail = VideoDetail(item: VideoItem(site: VideoEngine.hydrated.rawValue, key: key, title: ""))
        let sources = (state["xplayerSettings"] as? [String: Any])?["sources"] as? [String: Any] ?? [:]
        var masters: [URL] = []
        if let hls = sources["hls"] as? [String: Any] {
            for codec in ["h264", "url"] {
                let entry = hls[codec]
                let text = (entry as? [String: Any]).flatMap { VideoMarkup.string($0["url"]) } ?? VideoMarkup.string(entry)
                if let url = text.flatMap(HydratedCipher.address).flatMap({ VideoMarkup.link($0, base: base) }) { masters.append(url) }
            }
        }
        // The plain-file list's "auto" entry is the same kind of playlist; its files are tied to the visit's address and refused.
        for entry in ((sources["standard"] as? [String: Any])?["h264"] as? [[String: Any]] ?? []) {
            guard let text = VideoMarkup.string(entry["url"]).flatMap(HydratedCipher.address), text.contains(".m3u8"),
                  let url = VideoMarkup.link(text, base: base) else { continue }
            masters.append(url)
        }
        var seen = Set<URL>()
        detail.streams = masters.filter { seen.insert($0).inserted }.map { VideoStream(kind: .hls, height: 0, width: 0, url: $0) }
        if detail.streams.isEmpty {
            if model.isEmpty { throw VideoError.unreadable }
            if VideoMarkup.int(model["status"]).map({ $0 != 2 }) == true { throw VideoError.removed }
            throw VideoError.membersOnly
        }

        var item = detail.item
        item.title = VideoMarkup.decode(VideoMarkup.string(model["title"]) ?? VideoMarkup.string(state["videoTitle"]) ?? "")
        item.thumbnailURL = VideoMarkup.link(VideoMarkup.string(model["thumbURL"]), base: base)
        item.duration = VideoMarkup.int(model["duration"]) ?? 0
        item.views = VideoMarkup.int(model["views"])
        item.isHD = VideoMarkup.flag(model["isHD"]) || VideoMarkup.flag(model["isFHD"]) || VideoMarkup.flag(model["isUHD"])
        item.previewURL = VideoMarkup.clip(VideoMarkup.string(model["trailerURL"]), base: base)
        if let created = VideoMarkup.int(model["created"]), created > 0 {
            detail.uploaded = Date(timeIntervalSince1970: TimeInterval(created))
            item.added = detail.uploaded.map { VideoMarkup.ago($0) }
        }
        let rating = ((state["ratingComponent"] as? [String: Any])?["ratingModel"] as? [String: Any]) ?? (model["rating"] as? [String: Any]) ?? [:]
        detail.likes = VideoMarkup.int(rating["likes"])
        detail.dislikes = VideoMarkup.int(rating["dislikes"])
        item.rating = VideoMarkup.int(rating["value"])
        if let channel = model["channelModel"] as? [String: Any], let link = VideoMarkup.string(channel["channelURL"]) {
            item.uploader = person(link: link, name: VideoMarkup.string(channel["channelName"]) ?? "")
            item.uploader?.avatarURL = VideoMarkup.link(VideoMarkup.string(channel["siteLogoURL"]), base: base)
        } else if let author = model["author"] as? [String: Any], let link = VideoMarkup.string(author["pageURL"]) {
            item.uploader = person(link: link, name: VideoMarkup.string(author["name"]) ?? "")
            item.uploader?.verified = VideoMarkup.flag(author["verified"])
        }
        for tag in (state["videoTagsComponent"] as? [String: Any])?["tags"] as? [[String: Any]] ?? [] {
            let name = VideoMarkup.decode(VideoMarkup.string(tag["nameEn"]) ?? VideoMarkup.string(tag["name"]) ?? "")
            guard !name.isEmpty else { continue }
            if VideoMarkup.flag(tag["isPornstar"]) || VideoMarkup.flag(tag["isCeleb"]) || VideoMarkup.flag(tag["isCreator"]) {
                if var person = person(link: VideoMarkup.string(tag["url"]), name: VideoMarkup.string(tag["name"]) ?? name) {
                    person.avatarURL = VideoMarkup.link(VideoMarkup.string(tag["thumbUrl"]), base: base)
                    if !detail.performers.contains(where: { $0.id == person.id }) { detail.performers.append(person) }
                }
            } else if VideoMarkup.flag(tag["isCategory"]), let slug = VideoMarkup.string(tag["slug"]) {
                if !detail.categories.contains(where: { $0.id == slug }) { detail.categories.append(VideoCategory(id: slug, name: name)) }
            } else if VideoMarkup.flag(tag["isTag"]) {
                if !detail.tags.contains(name) { detail.tags.append(name) }
            }
        }
        detail.item = item
        let related = ((((state["relatedVideosComponent"] as? [String: Any])?["videoTabInitialData"] as? [String: Any])?["videoListProps"] as? [String: Any])?["videoThumbProps"] as? [[String: Any]]) ?? []
        detail.related = unique(related.compactMap(self.item)).filter { $0.key != key }
        return detail
    }

    func categories(_ html: String) throws -> [VideoCategory] {
        guard let state = Self.initials(html) else { throw VideoError.unreadable }
        var seen = Set<String>(), result: [VideoCategory] = []
        Self.collectObjects(state, depth: 0) { row in
            guard let link = VideoMarkup.string(row["url"]), let slug = VideoMarkup.first("/categories/([^/?#]+)$", link),
                  let name = VideoMarkup.string(row["name"]), seen.insert(slug).inserted else { return }
            var category = VideoCategory(id: slug.removingPercentEncoding ?? slug, name: VideoMarkup.decode(name))
            category.imageURL = VideoMarkup.link(VideoMarkup.string(row["thumb"] ?? row["thumbUrl"] ?? row["imageURL"]), base: base)
            category.count = VideoMarkup.int(row["count"] ?? row["videosCount"])
            result.append(category)
        }
        if result.isEmpty { throw VideoError.unreadable }
        return result
    }

    func suggestions(_ json: Data) throws -> VideoSuggestions {
        guard let rows = (try? JSONSerialization.jsonObject(with: json)) as? [[String: Any]] else { throw VideoError.unreadable }
        var result = VideoSuggestions()
        for row in rows {
            let text = VideoMarkup.string(row["plainText"]).map(VideoMarkup.decode) ?? ""
            guard !text.isEmpty else { continue }
            if VideoMarkup.string(row["type2"]) == "search" {
                if !result.queries.contains(text) { result.queries.append(text) }
            } else if var person = person(link: VideoMarkup.string(row["link"]), name: text) {
                person.avatarURL = VideoMarkup.link(VideoMarkup.string(row["avatar"]), base: base)
                if !result.people.contains(where: { $0.id == person.id }) { result.people.append(person) }
            }
        }
        return result
    }

    func profile(_ html: String, person: VideoPerson) -> VideoPerson {
        var person = person
        if let picture = VideoMarkup.first("<meta\\b[^>]*property=\"og:image\"[^>]*content=\"([^\"]+)\"", html) {
            person.avatarURL = VideoMarkup.link(picture, base: base) ?? person.avatarURL
        }
        if let state = Self.initials(html),
           let model = Self.find(state, where: { $0["subscribers"] != nil && ($0["modelName"] as? String)?.hasSuffix("subscriptionModel") != false && $0["id"] != nil }),
           let count = VideoMarkup.int(model["subscribers"]) {
            person.subscribers = VideoMarkup.short(count)
        }
        return person
    }

    // MARK: The signed-in account

    var signInURL: URL { VideoMarkup.address(base, "/login") }
    var favoritesList: VideoFavoriteList { VideoFavoriteList(id: "favorites", name: "", path: "/my/favorites/videos", isDefault: true) }
    var subscriptionsURL: URL { VideoMarkup.address(base, "/my/subscriptions") }

    /// The account's own favorite lists beyond the default one, when its favorites page names them.
    func favoriteLists(_ html: String) -> [VideoFavoriteList] {
        var lists = [favoritesList]
        guard let state = Self.initials(html) else { return lists }
        Self.collectObjects(state, depth: 0) { row in
            guard (row["modelName"] as? String)?.lowercased().contains("collection") == true,
                  let id = VideoMarkup.string(row["id"]), let name = VideoMarkup.string(row["name"] ?? row["title"]),
                  !VideoMarkup.flag(row["default"]), !VideoMarkup.flag(row["isWatchLater"]),
                  !lists.contains(where: { $0.id == id }) else { return }
            let link = VideoMarkup.string(row["url"] ?? row["pageURL"] ?? row["link"]).flatMap { URL(string: $0)?.path }
            lists.append(VideoFavoriteList(id: id, name: VideoMarkup.decode(name), path: link ?? "/my/favorites/videos/\(id)"))
        }
        return lists
    }

    func favoritesURL(_ list: VideoFavoriteList, page: Int) -> URL {
        VideoMarkup.address(base, page > 1 ? list.path + "/\(page)" : list.path)
    }

    func subscriptions(_ html: String) -> [VideoPerson] {
        var seen = Set<String>(), people: [VideoPerson] = []
        let links = VideoMarkup.matches("\"(?:link|url|pageURL)\"\\s*:\\s*\"((?:https?:\\\\?/\\\\?/[^\"/]+)?\\\\?/(?:pornstars|creators|channels|users)\\\\?/[^\"\\\\/?#]+)\"\\s*,[^}]*?\"name\"\\s*:\\s*\"([^\"]*)\"", html)
            + VideoMarkup.matches("<a\\b[^>]*href=\"((?:https?://[^\"/]+)?/(?:pornstars|creators|channels|users)/[^\"/?#]+)\"[^>]*>(.*?)</a>", html)
        for m in links {
            guard let person = person(link: m[1].replacingOccurrences(of: "\\/", with: "/"), name: VideoMarkup.plainText(m[2])),
                  seen.insert(person.id).inserted else { continue }
            people.append(person)
        }
        return people
    }

    /// The account's name in its page address, from a link to `/users/<name>` in a signed-in page.
    static func accountName(link: String) -> String? {
        guard let name = VideoMarkup.first("/users/([^/?#\"']+)", link)?.removingPercentEncoding, !name.isEmpty, name.count <= 100 else { return nil }
        return name
    }

    // MARK: Small readers

    /// The website's key for a video: the end of its page address ("…/videos/some-title-xhAbC12" → "xhAbC12").
    static func key(_ page: String) -> String? {
        guard let path = URL(string: page)?.path ?? Optional(page) else { return nil }
        if let id = VideoMarkup.first("/movies/([0-9A-Za-z]+)/", path) { return id }
        guard let last = VideoMarkup.first("/videos/([^/?#]+)", path) else { return nil }
        let id = last.split(separator: "-").last.map(String.init) ?? last
        return id.isEmpty ? nil : id
    }

    private func person(link: String?, name: String) -> VideoPerson? {
        guard let link, let m = VideoMarkup.matches("^(?:https?://[^/]+)?/(pornstars|creators|channels|users|celebrities)/([^/?#]+)", link).first else { return nil }
        let kind: VideoPerson.Kind = switch m[1].lowercased() {
        case "pornstars", "celebrities": .pornstar
        case "creators": .model
        case "channels": .channel
        default: .user
        }
        let slug = m[2].removingPercentEncoding ?? m[2]
        return VideoPerson(kind: kind, slug: slug, name: name.isEmpty ? slug : VideoMarkup.decode(name))
    }

    private func unique(_ items: [VideoItem]) -> [VideoItem] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.key).inserted }
    }

    private static func find(_ value: Any, depth: Int = 0, where test: ([String: Any]) -> Bool) -> [String: Any]? {
        guard depth < 12 else { return nil }
        if let object = value as? [String: Any] {
            if test(object) { return object }
            for child in object.values { if let found = find(child, depth: depth + 1, where: test) { return found } }
        } else if let array = value as? [Any] {
            for child in array.prefix(200) { if let found = find(child, depth: depth + 1, where: test) { return found } }
        }
        return nil
    }

    private static func collect(_ value: Any, depth: Int, _ found: (String, [[String: Any]]) -> Void) {
        guard depth < 12, let object = value as? [String: Any] else { return }
        for (key, child) in object {
            if let rows = child as? [[String: Any]], rows.first?["pageURL"] != nil { found(key, rows) }
            else { collect(child, depth: depth + 1, found) }
        }
    }

    private static func collectObjects(_ value: Any, depth: Int, _ found: ([String: Any]) -> Void) {
        guard depth < 14 else { return }
        if let object = value as? [String: Any] {
            found(object)
            for child in object.values { collectObjects(child, depth: depth + 1, found) }
        } else if let array = value as? [Any] {
            for child in array { collectObjects(child, depth: depth + 1, found) }
        }
    }

    // MARK: Recognizing

    static func isPage(_ html: String) -> Bool {
        let marks = ["window.initials", "id=\"initials-script\"", "xplayerSettings", "thumb-list__item", "videoThumbProps"]
        return marks.filter(html.contains).count >= 2
    }
}

/// The website writes its stream addresses as hex: the first byte names one of seven number
/// generators, the next four (little-endian) seed it, and every byte after is the text's byte XOR the
/// generator's next low byte. The arithmetic is 32-bit and wraps, as in the page's own script; ported
/// from yt-dlp's `_ByteGenerator` (Unlicense).
enum HydratedCipher {
    /// The text a hex value hides, or nil when it is not one (too short, not hex, an unknown generator).
    static func decode(_ hex: String) -> String? {
        guard hex.count >= 12, hex.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        guard bytes.count > 5, (1...7).contains(bytes[0]) else { return nil }
        let seed = UInt32(bytes[1]) | UInt32(bytes[2]) << 8 | UInt32(bytes[3]) << 16 | UInt32(bytes[4]) << 24
        var generator = Generator(kind: bytes[0], state: seed)
        let plain = bytes[5...].map { $0 ^ generator.next() }
        return String(bytes: plain, encoding: .isoLatin1)
    }

    /// An address as the page writes it: hex, an address whose first path piece is hex, or plain.
    static func address(_ value: String) -> String? {
        let value = value.trimmingCharacters(in: .whitespaces)
        if value.range(of: "^[0-9a-fA-F]{12,}$", options: .regularExpression) != nil { return decode(value) }
        if let url = URL(string: value), let host = url.host,
           let m = VideoMarkup.matches("^/([0-9a-fA-F]{12,})([/,].*)$", url.path).first, let inner = decode(m[1]) {
            let rest = m[2] + (url.query.map { "?" + $0 } ?? "")
            return "\(url.scheme ?? "https")://\(host)/\(inner)\(rest)"
        }
        return value.isEmpty ? nil : value
    }

    struct Generator {
        let kind: UInt8
        var state: UInt32

        mutating func next() -> UInt8 {
            let out: UInt32
            switch kind {
            case 1:
                state = state &* 1664525 &+ 1013904223
                out = state
            case 2:
                var x = state
                x ^= x << 13; x ^= x >> 17; x ^= x << 5
                state = x
                out = x
            case 3:
                state = state &+ 0x9e3779b9
                var x = state
                x ^= x >> 16; x = x &* 0x85ebca77; x ^= x >> 13; x = x &* 0xc2b2ae3d; x ^= x >> 16
                out = x
            case 4:
                state = state &+ 0x6d2b79f5
                var x = (state << 7) | (state >> 25)
                x = x &+ 0x9e3779b9
                x ^= x >> 11
                out = x &* 0x27d4eb2d
            case 5:
                var x = state
                x ^= x << 7; x ^= x >> 9; x ^= x << 8
                state = x &+ 0xa5a5a5a5
                out = state
            case 6:
                state = state &* 0x2c9277b5 &+ 0xac564b05
                let mixed = state ^ (state >> 18)
                out = mixed >> ((state >> 27) & 31)
            default:
                state = state &+ 0x9e3779b9
                var e = state ^ (state << 5)
                e = e &* 0x7feb352d
                e ^= e >> 15
                out = e &* 0x846ca68b
            }
            return UInt8(truncatingIfNeeded: out)
        }
    }
}
