import Foundation

/// Reads the scripted kind of video website: a page whose player is set up by a row of script calls
/// (`…setVideoHLS('…')`), lists of `thumb-block` cards with an encoded id (`data-eid`), and people's
/// lists answered as JSON. Built from what yt-dlp's extractor (Unlicense) and the MIT/BSD scrapers read.
struct ScriptedParser: Sendable {
    let base: URL

    // MARK: Addresses

    /// The address of a list. `page` is 1-based; the website counts its pages from 0.
    func feedURL(_ request: VideoFeedRequest, page: Int) -> URL {
        let index = max(0, page - 1)
        switch request.scope {
        case .home, .browse:
            return index == 0 ? base : VideoMarkup.address(base, "/new/\(index)")
        case .category(let category):
            let path = "/c/" + VideoMarkup.escaped(category.id, path: true)
            return VideoMarkup.address(base, index == 0 ? path : path + "/\(index)")
        case .search(let text):
            var query: [(String, String)] = [("k", text.trimmingCharacters(in: .whitespacesAndNewlines))]
            let sorts: [VideoSort: String] = [.newest: "uploaddate", .topRated: "rating", .longest: "length", .mostViewed: "views"]
            if let sort = sorts[request.sort] { query.append(("sort", sort)) }
            let periods: [VideoPeriod: String] = [.day: "today", .week: "week", .month: "month"]
            if let period = periods[request.period] { query.append(("datef", period)) }
            let lengths: [VideoLength: String] = [.short: "3-10min", .medium: "10-20min", .long: "20min_more"]
            if let length = lengths[request.length] { query.append(("durf", length)) }
            if request.hdOnly { query.append(("quality", "hd")) }
            if index > 0 { query.append(("p", String(index))) }
            return VideoMarkup.address(base, "/", query)
        case .person(let person):
            let order = request.sort == .newest ? "new" : "best"
            return VideoMarkup.address(base, "/\(segment(person.kind))/\(VideoMarkup.escaped(person.slug, path: true))/videos/\(order)/\(index)")
        }
    }

    func videoURL(key: String) -> URL { VideoMarkup.address(base, "/video." + VideoMarkup.escaped(key, path: true) + "/_") }
    func suggestionsURL(_ text: String) -> URL { VideoMarkup.address(base, "/search-suggest/" + VideoMarkup.escaped(text, path: true)) }
    func profileURL(_ person: VideoPerson) -> URL {
        VideoMarkup.address(base, "/\(segment(person.kind))/\(VideoMarkup.escaped(person.slug, path: true))")
    }

    // MARK: Lists

    /// The cards of a listing, search or category page.
    func page(_ html: String) throws -> VideoPage {
        let items = cards(html)
        if items.isEmpty, !looksLikeSite(html) { throw VideoError.unreadable }
        let hasMore = !items.isEmpty && html.range(of: "class=\"[^\"]*\\bnext-page\\b", options: .regularExpression) != nil
        return VideoPage(items: items, hasMore: hasMore, total: nil)
    }

    /// A person's videos, answered as JSON: `{nb_videos, nb_per_page, current_page, videos: [...]}`.
    func personPage(_ json: Data, person: VideoPerson) throws -> VideoPage {
        guard let object = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else { throw VideoError.unreadable }
        let rows = object["videos"] as? [[String: Any]] ?? []
        let items = unique(rows.compactMap { row(from: $0) }.map { item in
            var item = item
            if item.uploader == nil { item.uploader = person }
            return item
        })
        let total = VideoMarkup.int(object["nb_videos"])
        let perPage = VideoMarkup.int(object["nb_per_page"]) ?? 36
        let current = VideoMarkup.int(object["current_page"]) ?? 0
        let hasMore = !items.isEmpty && (total.map { (current + 1) * perPage < $0 } ?? (rows.count >= perPage))
        return VideoPage(items: items, hasMore: hasMore, total: total)
    }

    func cards(_ html: String) -> [VideoItem] {
        let blocks = VideoMarkup.pieces(html, opening: "<div\\b[^>]*class=\"[^\"]*\\bthumb-block\\b[^\"]*\"[^>]*>")
        return unique(blocks.compactMap { card($0.tag, $0.body) })
    }

    private func card(_ tag: String, _ body: String) -> VideoItem? {
        let attrs = VideoMarkup.attributes(tag)
        guard let key = attrs["data-eid"].flatMap({ $0.isEmpty ? nil : $0 })
                ?? VideoMarkup.first("href=\"/video\\.?([0-9a-z]+)/", body) else { return nil }
        let titleLink = VideoMarkup.first("<p\\b[^>]*class=\"title\"[^>]*>\\s*<a\\b([^>]*)>", body).map(VideoMarkup.attributes)
        var title = titleLink?["title"] ?? ""
        if title.isEmpty { title = VideoMarkup.first("<p\\b[^>]*class=\"title\"[^>]*>(.*?)</p>", body).map(VideoMarkup.plainText) ?? "" }
        guard !title.isEmpty else { return nil }
        var item = VideoItem(site: VideoEngine.scripted.rawValue, key: key, title: title)
        if let image = VideoMarkup.first("<img\\b([^>]*)>", body).map(VideoMarkup.attributes) {
            // A card that rotates its picture writes "THUMBNUM" in its address; its fixed picture is beside it.
            let picture = [image["data-sfwthumb"], image["data-src"], image["src"]].compactMap { $0 }
                .first { !$0.contains("THUMBNUM") && !$0.contains("lightbox-blank") }
            item.thumbnailURL = VideoMarkup.link(picture ?? image["data-src"]?.replacingOccurrences(of: "THUMBNUM", with: "1"), base: base)
            item.previewURL = VideoMarkup.clip(image["data-pvv"], base: base)
        }
        let metadata = VideoMarkup.first("<p\\b[^>]*class=\"metadata\"[^>]*>(.*?)</p>", body) ?? ""
        item.duration = VideoMarkup.first("<span\\b[^>]*class=\"duration\"[^>]*>([^<]*)", body).map(Self.minutes) ?? 0
        item.isHD = body.contains("video-hd-mark")
        if let views = VideoMarkup.first("([0-9][0-9.,]*[KMBkmb]?)\\s*<span\\b[^>]*class=\"sprfluous\"[^>]*>\\s*Views", metadata) {
            item.views = VideoFormat.count(views)
        }
        item.added = VideoMarkup.first("<span\\b[^>]*class=\"text-disabled\"[^>]*>(.*?)</span>\\s*(?:<span|$)", metadata)
            .map(VideoMarkup.plainText).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " -")) }.flatMap { $0.isEmpty ? nil : $0 }
        if let m = VideoMarkup.matches("<a\\b[^>]*href=\"(/[^\"]+)\"[^>]*>\\s*<span\\b[^>]*class=\"name\"[^>]*>(.*?)</span>", metadata).first,
           let person = person(href: m[1], name: VideoMarkup.plainText(m[2]), channel: attrs["data-is-channel"] == "1") {
            item.uploader = person
        }
        return item
    }

    /// A video in the website's JSON lists (related videos, people's lists).
    private func row(from row: [String: Any]) -> VideoItem? {
        guard let key = VideoMarkup.string(row["eid"]) else { return nil }
        let title = VideoMarkup.decode(VideoMarkup.string(row["tf"]) ?? VideoMarkup.string(row["t"]) ?? "")
        guard !title.isEmpty else { return nil }
        var item = VideoItem(site: VideoEngine.scripted.rawValue, key: key, title: title)
        let pictures = [row["il"], row["i"], row["if"], row["st1"]].compactMap { VideoMarkup.string($0) }.filter { !$0.contains("THUMBNUM") }
        item.thumbnailURL = VideoMarkup.link(pictures.first, base: base)
        item.previewURL = VideoMarkup.clip(VideoMarkup.string(row["ipu"]), base: base)
        item.duration = VideoMarkup.string(row["d"]).map(Self.minutes) ?? 0
        item.views = VideoMarkup.string(row["n"]).flatMap { VideoFormat.count($0) }
        item.rating = VideoMarkup.string(row["r"]).flatMap { Int($0.replacingOccurrences(of: "%", with: "")) }
        item.isHD = VideoMarkup.flag(row["hp"]) || VideoMarkup.flag(row["hm"])
        if let path = VideoMarkup.string(row["pu"]), let name = VideoMarkup.string(row["pn"]) {
            item.uploader = person(href: path, name: VideoMarkup.decode(name), channel: VideoMarkup.flag(row["ch"]))
        }
        return item
    }

    // MARK: One video

    func detail(_ html: String, key: String) throws -> VideoDetail {
        if html.contains("class=\"inlineError\"") || html.contains("This video has been deleted") { throw VideoError.removed }
        let calls = Dictionary(VideoMarkup.matches("html5player\\.set([A-Za-z0-9]+)\\(\\s*(['\"])(.*?)\\2\\s*\\)", html).map { ($0[1], $0[3]) },
                               uniquingKeysWith: { first, _ in first })
        var detail = VideoDetail(item: VideoItem(site: VideoEngine.scripted.rawValue, key: key, title: ""))
        if let hls = calls["VideoHLS"].flatMap({ VideoMarkup.link($0, base: base) }) {
            detail.streams.append(VideoStream(kind: .hls, height: 0, width: 0, url: hls))
        }
        var files: [VideoStream] = []
        if let high = calls["VideoUrlHigh"].flatMap({ VideoMarkup.link($0, base: base) }) {
            files.append(VideoStream(kind: .mp4, height: Self.height(in: high) ?? 360, width: 0, url: high))
        }
        if let low = calls["VideoUrlLow"].flatMap({ VideoMarkup.link($0, base: base) }) {
            files.append(VideoStream(kind: .mp4, height: Self.height(in: low) ?? 240, width: 0, url: low))
        }
        detail.streams += files
        if detail.streams.isEmpty {
            if html.contains("html5player") || html.contains("thumb-block") { throw VideoError.removed }
            throw VideoError.unreadable
        }

        let schema = VideoMarkup.json(after: "<script\\b[^>]*type=\"application/ld\\+json\"[^>]*>", in: html) as? [String: Any] ?? [:]
        var item = detail.item
        item.title = calls["VideoTitle"].map(Self.unescape) ?? VideoMarkup.string(schema["name"]).map(VideoMarkup.decode)
            ?? VideoMarkup.first("<meta\\b[^>]*property=\"og:title\"[^>]*content=\"([^\"]*)\"", html).map(VideoMarkup.decode) ?? ""
        item.thumbnailURL = VideoMarkup.link(calls["ThumbUrl169"] ?? (schema["thumbnailUrl"] as? [String])?.first ?? calls["ThumbUrl"], base: base)
        item.duration = VideoMarkup.first("<meta\\b[^>]*property=\"og:duration\"[^>]*content=\"([0-9]+)\"", html).flatMap { Int($0) }
            ?? VideoMarkup.string(schema["duration"]).flatMap(VideoMarkup.isoDuration) ?? 0
        let marks = VideoMarkup.first("<h2\\b[^>]*class=\"page-title\"[^>]*>(.*?)</h2>", html) ?? ""
        item.isHD = marks.contains("video-hd-mark")
        item.views = VideoMarkup.first("<div\\b[^>]*id=\"v-views\"[^>]*>.*?<strong\\b[^>]*class=\"mobile-hide\"[^>]*>([^<]*)", html).flatMap { VideoFormat.count($0) }
            ?? ((schema["interactionStatistic"] as? [String: Any]).flatMap { VideoMarkup.int($0["userInteractionCount"]) })
        detail.likes = VideoMarkup.first("<span\\b[^>]*class=\"rating-good-nbr\"[^>]*>([^<]*)", html).flatMap { VideoFormat.count($0) }
        detail.dislikes = VideoMarkup.first("<span\\b[^>]*class=\"rating-bad-nbr\"[^>]*>([^<]*)", html).flatMap { VideoFormat.count($0) }
        if let likes = detail.likes, let dislikes = detail.dislikes, likes + dislikes > 0 {
            item.rating = Int((Double(likes) * 100 / Double(likes + dislikes)).rounded())
        }
        detail.uploaded = VideoMarkup.string(schema["uploadDate"]).flatMap(VideoMarkup.date)
        item.added = detail.uploaded.map { VideoMarkup.ago($0) }

        let tagsList = VideoMarkup.block(html, opening: "<div\\b[^>]*class=\"[^\"]*\\bvideo-metadata\\b[^\"]*\"[^>]*>", until: ["</ul>"], limit: 30_000) ?? ""
        if let m = VideoMarkup.matches("<li\\b[^>]*class=\"main-uploader\"[^>]*>\\s*<a\\b([^>]*)>(.*?)</a>", tagsList).first {
            let link = VideoMarkup.attributes(m[1])
            let name = VideoMarkup.first("<span\\b[^>]*class=\"name\"[^>]*>(.*?)</span>", m[2]).map(VideoMarkup.plainText) ?? ""
            if var person = person(href: link["href"], name: name, channel: m[2].contains("icf-device-tv")) {
                person.subscribers = VideoMarkup.first("<span\\b[^>]*class=\"count\"[^>]*>([^<]*)", m[2])
                item.uploader = person
            }
        } else if let name = calls["UploaderName"], !name.isEmpty {
            item.uploader = VideoPerson(kind: .user, slug: name, name: name)
        }
        for m in VideoMarkup.matches("<a\\b([^>]*\\bis-pornstar\\b[^>]*)>(.*?)</a>", tagsList) {
            let name = VideoMarkup.first("<span\\b[^>]*class=\"name\"[^>]*>(.*?)</span>", m[2]).map(VideoMarkup.plainText) ?? ""
            if let person = person(href: VideoMarkup.attributes(m[1])["href"], name: name, channel: false),
               !detail.performers.contains(where: { $0.id == person.id }) { detail.performers.append(person) }
        }
        for m in VideoMarkup.matches("<a\\b([^>]*\\bis-keyword\\b[^>]*)>(.*?)</a>", tagsList) {
            let tag = VideoMarkup.plainText(m[2])
            if !tag.isEmpty, !detail.tags.contains(tag) { detail.tags.append(tag) }
        }
        detail.item = item
        if let related = VideoMarkup.json(after: "\\bvar\\s+video_related\\s*=", in: html) as? [[String: Any]] {
            detail.related = unique(related.compactMap { row(from: $0) }).filter { $0.key != key }
        }
        return detail
    }

    /// The categories the website lists in its menu.
    func categories(_ html: String) throws -> [VideoCategory] {
        var seen = Set<String>(), result: [VideoCategory] = []
        for m in VideoMarkup.matches("<a\\b[^>]*href=\"/c/([^\"/?#]+)\"[^>]*>(.*?)</a>", html) {
            let id = m[1].removingPercentEncoding ?? m[1]
            let name = VideoMarkup.plainText(m[2])
            guard !name.isEmpty, seen.insert(id.lowercased()).inserted else { continue }
            result.append(VideoCategory(id: id, name: name))
        }
        if result.isEmpty { throw VideoError.unreadable }
        return result
    }

    func suggestions(_ json: Data) throws -> VideoSuggestions {
        guard let object = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else { throw VideoError.unreadable }
        let data = object["data"] as? [String: Any] ?? object
        let words = (data["keywords"] as? [[String: Any]] ?? []).compactMap { VideoMarkup.string($0["N"]) }
        return VideoSuggestions(queries: Array(words.prefix(10)))
    }

    /// A person's page top: picture and counts.
    func profile(_ html: String, person: VideoPerson) -> VideoPerson {
        var person = person
        if let box = VideoMarkup.block(html, opening: "<div\\b[^>]*class=\"profile-pic\"[^>]*>", until: ["</picture>", "</div>"]) {
            let picture = VideoMarkup.first("<img\\b[^>]*\\bsrc=\"([^\"]+)\"", box) ?? VideoMarkup.first("srcset=\"([^\"\\s]+\\.jpg[^\"\\s]*)", box)
            person.avatarURL = VideoMarkup.link(picture, base: base) ?? person.avatarURL
        }
        if let count = VideoMarkup.first("id=\"pinfo-subscribers\"[^>]*>.*?<span>([^<]*)</span>", html) {
            person.subscribers = VideoFormat.count(count).map(VideoMarkup.short) ?? count
        }
        if let name = VideoMarkup.first("<h2\\b[^>]*>\\s*<strong\\b[^>]*class=\"text-danger\"[^>]*>(.*?)</strong>", html).map(VideoMarkup.plainText), !name.isEmpty {
            person.name = name
        }
        return person
    }

    // MARK: The signed-in account

    var signInURL: URL { VideoMarkup.address(base, "/account") }
    var playlistsURL: URL { VideoMarkup.address(base, "/account/playlists") }
    var favoriteActivityURL: URL { VideoMarkup.address(base, "/account/activities/favorite") }
    func subscriptionsURL(page: Int) -> URL { VideoMarkup.address(base, "/account/subscriptions/\(max(0, page - 1))") }

    /// The account's favorite lists, from its playlists page (links to `/favorite/<id>/<name>`).
    func favoriteLists(_ html: String) -> [VideoFavoriteList] {
        var seen = Set<String>(), lists: [VideoFavoriteList] = []
        for m in VideoMarkup.matches("<a\\b[^>]*href=\"(?:https?://[^\"/]+)?/favorite/([0-9]+)(?:/([^\"/?#]*))?[^\"]*\"[^>]*>(.*?)</a>", html) {
            guard seen.insert(m[1]).inserted else { continue }
            let shown = VideoMarkup.plainText(m[3])
            let name = shown.isEmpty || shown.count > 80 ? (m[2].removingPercentEncoding ?? m[2]).replacingOccurrences(of: "_", with: " ") : shown
            lists.append(VideoFavoriteList(id: m[1], name: name.isEmpty ? m[1] : name, path: "/favorite/\(m[1])/" + (m[2].isEmpty ? "_" : m[2])))
        }
        return lists
    }

    /// One page of a favorite list (`page` 1-based; the website counts from 0).
    func favoritesURL(_ list: VideoFavoriteList, page: Int) -> URL {
        VideoMarkup.address(base, page > 1 ? list.path + "/\(page - 1)" : list.path)
    }

    /// Everyone a subscriptions page links to, each once.
    func subscriptions(_ html: String) -> [VideoPerson] {
        var seen = Set<String>(), people: [VideoPerson] = []
        for m in VideoMarkup.matches("<a\\b[^>]*href=\"(?:https?://[^\"/]+)?/(pornstars|models|channels|profiles)/([^\"/?#]+)\"[^>]*>(.*?)</a>", html) {
            guard let person = person(href: "/\(m[1])/\(m[2])", name: VideoMarkup.plainText(m[3]), channel: false),
                  seen.insert(person.id).inserted else { continue }
            people.append(person)
        }
        return people
    }

    func isSignedOut(_ html: String) -> Bool {
        html.range(of: "signin-form\\[password\\]", options: .regularExpression) != nil && !html.contains("/account/signout")
    }

    // MARK: Small readers

    private func segment(_ kind: VideoPerson.Kind) -> String {
        switch kind {
        case .pornstar: return "pornstars"
        case .model: return "models"
        case .channel: return "channels"
        case .user: return "profiles"
        }
    }

    /// "/pornstars/name", "/channels/name", "/profiles/name", or a bare "/name" (an uploader's own page).
    private func person(href: String?, name: String, channel: Bool) -> VideoPerson? {
        guard let href, let m = VideoMarkup.matches("^(?:https?://[^/]+)?/(?:(pornstars|models|channels|profiles|amateurs)/)?([A-Za-z0-9_.-]+)/?$", href).first else { return nil }
        let reserved: Set<String> = ["c", "tags", "video", "new", "best", "account", "lang", "history", "watch-later", "favorite", "search-suggest"]
        guard !reserved.contains(m[2].lowercased()), !m[2].hasPrefix("video") || !m[1].isEmpty else { return nil }
        let kind: VideoPerson.Kind
        switch m[1].lowercased() {
        case "pornstars": kind = .pornstar
        case "models", "amateurs": kind = .model
        case "channels": kind = .channel
        case "profiles": kind = .user
        default: kind = channel ? .channel : .user
        }
        return VideoPerson(kind: kind, slug: m[2], name: name.isEmpty ? m[2] : name)
    }

    /// "10 min" → 600; "1 h 5 min" → 3900; "45 sec" → 45; "12:34" → 754.
    static func minutes(_ text: String) -> Int {
        let text = VideoMarkup.plainText(text).lowercased()
        if text.contains(":") { return VideoFormat.seconds(text) }
        var total = 0
        for m in VideoMarkup.matches("([0-9]+)\\s*(h|min|sec|s)\\b", text) {
            let value = Int(m[1]) ?? 0
            switch m[2] {
            case "h": total += value * 3600
            case "min": total += value * 60
            default: total += value
            }
        }
        return total
    }

    private static func height(in url: URL) -> Int? {
        VideoMarkup.first("_([0-9]{3,4})p\\.mp4", url.path).flatMap { Int($0) }
    }

    /// The text of a script call's quoted argument: `\'` and `\\` back to themselves.
    private static func unescape(_ text: String) -> String {
        VideoMarkup.decode(text.replacingOccurrences(of: "\\'", with: "'").replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\"))
    }

    private func looksLikeSite(_ html: String) -> Bool {
        html.contains("html5player") || html.contains("class=\"mozaique") || html.contains("id=\"content\"") || html.contains("xv.conf")
    }

    private func unique(_ items: [VideoItem]) -> [VideoItem] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.key).inserted }
    }

    // MARK: Recognizing

    /// Marks of this kind of website's pages.
    static func isPage(_ html: String) -> Bool {
        let marks = ["html5player.setVideo", "thumb-block", "data-eid=", "class=\"mozaique", "xv.conf", "xv.thumbs"]
        return marks.filter(html.contains).count >= 2
    }
}
