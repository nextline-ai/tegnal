import Foundation

/// Reads a tube website's pages and answers into the app's video models, and writes the addresses to ask for.
/// Only inert text is taken out; no remote markup or JavaScript is run. The one script that is "followed"
/// is the arithmetic of the website's are-you-a-browser page, worked out here by hand.
enum TubeParser {
    /// The connected website's home address, set when a site is chosen. No address is built in.
    nonisolated(unsafe) static var base = URL(string: "https://video.invalid")!
    /// What the website's pages and cookies share: its address without "www.".
    static var domain: String { VideoSite.domain(of: base) }
    static func isOwn(host: String?) -> Bool {
        guard let host = host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")), !domain.isEmpty else { return false }
        return host == domain || host.hasSuffix("." + domain)
    }
    /// What the media hosts want to be told about who is asking.
    static var playbackHeaders: [String: String] {
        let origin = base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return ["Referer": origin + "/", "Origin": origin]
    }

    // MARK: Addresses

    /// The address of a list. `page` is 1-based.
    /// Whether a list is the website's own main feed: its front page, or browsing in its default order
    /// with no filters, which is what the front page continues into.
    static func isFrontPage(_ request: VideoFeedRequest) -> Bool {
        switch request.scope {
        case .home: return true
        case .browse: return request.sort == .featured && request.length == .any && request.production == .any && !request.hdOnly
        default: return false
        }
    }

    static func feedURL(_ request: VideoFeedRequest, page: Int) -> URL {
        // The front page is one mixed page (hot and most viewed where the visitor is, recently featured,
        // channels); its own "more" link goes on to the featured list's page 2, and so does the app.
        if isFrontPage(request) { return page > 1 ? address("/video", [("page", String(page))]) : base }
        var path = "/video"
        var query: [(String, String)] = []
        // Sort names differ by the kind of list: search calls newest "mr", browsing calls it "cm", and
        // channels have their own two. A sort a list does not offer is left out, which gives its default order.
        var sorts: [VideoSort: String] = [.hot: "ht", .mostViewed: "mv", .topRated: "tr", .newest: "cm", .longest: "lg"]
        var filtered = true
        switch request.scope {
        case .home, .browse:
            break
        case .category(let category):
            if !category.id.isEmpty, category.id.allSatisfy(\.isNumber) { query.append(("c", category.id)) }
            else { path = "/categories/" + escaped(category.id, path: true) }
        case .search(let text):
            path = "/video/search"
            query.append(("search", text.trimmingCharacters(in: .whitespacesAndNewlines)))
            sorts = [.mostViewed: "mv", .topRated: "tr", .newest: "mr", .longest: "lg"]
        case .person(let person):
            path = "/\(segment(person.kind))/\(escaped(person.slug, path: true))/videos"
            // A person's page opens on the newest videos, so newest needs no name.
            sorts = person.kind == .channel ? [.mostViewed: "vi", .topRated: "ra"] : [.mostViewed: "mv", .topRated: "tr", .longest: "lg"]
            filtered = false
        }
        if filtered, request.production != .any { query.append(("p", request.production.rawValue)) }
        if let sort = sorts[request.sort] { query.append(("o", sort)) }
        if filtered {
            if request.sort == .mostViewed || request.sort == .topRated {
                let period: String
                switch request.period {
                case .day: period = "t"
                case .week: period = "w"
                case .month: period = "m"
                case .year: period = "y"
                case .all: period = "a"
                }
                query.append(("t", period))
            }
            switch request.length {
            case .any: break
            case .short: query.append(("max_duration", "10"))
            case .medium: query.append(("min_duration", "10")); query.append(("max_duration", "30"))
            case .long: query.append(("min_duration", "30"))
            }
            if request.hdOnly { query.append(("hd", "1")) }
        }
        if page > 1 { query.append(("page", String(page))) }
        return address(path, query)
    }

    static func videoURL(key: String) -> URL { address("/view_video.php", [("viewkey", key)]) }

    static func suggestionsURL(_ text: String, token: String) -> URL {
        address("/api/v1/video/search_autocomplete",
                [("pornstars", "true"), ("token", token), ("orientation", "straight"), ("q", text), ("alt", "0")])
    }

    static var categoriesURL: URL { address("/categories", []) }

    // MARK: Lists

    /// The videos of a listing, search, front or profile page.
    static func page(_ html: String, scope: VideoFeedRequest.Scope) throws -> VideoPage {
        if isChallenge(html) { throw VideoError.blocked }
        // Every page also carries small video lists in its header menus and side strips; only the page's
        // own list counts. Search never falls back to "any list", because a search with no results shows
        // suggestions that must not pass for results.
        let names: [String]
        var fallback = true
        switch scope {
        case .home: names = ["singleFeedSection"]
        case .browse, .category: names = ["videoCategory"]
        case .search: names = ["videoSearchResult"]; fallback = false
        case .person: names = ["mostRecentVideosSection", "showAllChanelVideos", "moreData", "videoCategory"]
        }
        var found: (start: String.Index, inner: String)?
        for name in names {
            if let list = list(html, id: name) { found = list; break }
        }
        var items: [VideoItem]
        if let found {
            items = cards(found.inner)
        } else if fallback {
            items = unique(namedLists(html).flatMap { cards($0) })
        } else {
            items = []
        }
        if items.isEmpty, found == nil, !looksLikeSite(html) { throw VideoError.unreadable }
        if case .person(let person) = scope {
            // A channel's own list does not repeat the channel under each video.
            items = items.map { item in
                var item = item
                if item.uploader == nil { item.uploader = person }
                return item
            }
        }
        var hasMore = false
        if case .home = scope {
            // The front page's only way on is its link to the featured list's second page.
            hasMore = !items.isEmpty && html.contains("/video?page=2")
        } else {
            hasMore = !items.isEmpty && matches("<li\\b[^>]*class=\"([^\"]*\\bpage_next\\b[^\"]*)\"[^>]*>\\s*<a\\b([^>]*)>", html).contains { m in
                let href = attributes(m[2])["href"] ?? ""
                return !m[1].contains("disabled") && !href.isEmpty && !href.hasPrefix("javascript")
            }
        }
        var total = first("VIDEOS_FILTER\\s*=\\s*\\{[^\\n]*?\"resultsCount\"\\s*:\\s*\"?([0-9]+)", html).flatMap { Int($0) }
        if total == nil, let found {
            // Profile pages write "Showing 1-40 of 775" above the list instead.
            let before = String(html[..<found.start].suffix(8000))
            total = matches("class=\"showingInfo\"[^>]*>(.*?)</div>", before).last
                .flatMap { first("\\bof\\s+([0-9][0-9,]*)", plainText($0[1])) }
                .flatMap { VideoFormat.count($0) }
        }
        return VideoPage(items: unique(items), hasMore: hasMore, total: total)
    }

    // MARK: One video

    /// Everything the video's own page tells, with the related videos listed on that page.
    static func detail(_ html: String, key: String) throws -> VideoDetail {
        if isChallenge(html) { throw VideoError.blocked }
        let found = flashvars(html)
        if flag(found?["video_unavailable_country"]) || html.contains("geoBlocked")
            || html.contains("unavailable in your country") || html.contains("Unavailable in your country") {
            throw VideoError.regionBlocked
        }

        var detail = VideoDetail(item: VideoItem(key: key, title: ""))
        for entry in found?["mediaDefinitions"] as? [[String: Any]] ?? [] {
            guard let text = entry["videoUrl"] as? String, !text.isEmpty, let url = URL(string: text) else { continue }
            let format = (entry["format"] as? String ?? "").lowercased()
            if format == "hls" {
                detail.streams.append(VideoStream(kind: .hls, height: height(entry), width: int(entry["width"]) ?? 0, url: url))
            } else if format == "mp4" {
                // The mp4 entry is usually not a file but an address that answers with the list of files.
                if flag(entry["remote"]) || url.path.hasSuffix("get_media") { detail.filesURL = url }
                else { detail.streams.append(VideoStream(kind: .mp4, height: height(entry), width: int(entry["width"]) ?? 0, url: url)) }
            }
        }
        detail.streams.sort { ($0.kind == .hls ? 1 : 0, $0.height) > ($1.kind == .hls ? 1 : 0, $1.height) }

        if detail.streams.isEmpty && detail.filesURL == nil {
            // Nothing to play: the page says why in one of several ways, depending on its age and layout.
            if flag(found?["video_unavailable"])
                || !matches("<(?:div|section)\\b[^>]*class=\"[^\"]*\\b(?:removed|noVideo)\\b", html).isEmpty
                || html.contains("This video has been disabled") || html.contains("has been removed")
                || html.contains("Page Not Found") {
                throw VideoError.removed
            }
            if html.contains("id=\"lockedPlayer\"") || html.range(of: "Upgrade to [A-Za-z]+ Premium", options: .regularExpression) != nil
                || !matches("VIDEO_SHOW\\s*=\\s*\\{[^\\n]*?\"isPremium\"\\s*:\\s*(?:1|true)\\b", html).isEmpty
                || !matches("\"saleVideo\"\\s*:\\s*true", html).isEmpty {
                throw VideoError.membersOnly
            }
            // A page of the website with no player at all is how a video that is gone looks.
            if found == nil && looksLikeSite(html) { throw VideoError.removed }
            throw VideoError.unreadable
        }
        if flag(found?["video_unavailable"]) { throw VideoError.removed }
        let vars = found ?? [:]

        let likes = first("\"currentUp\"\\s*:\\s*\"?([0-9]+)", html).flatMap { Int($0) }
        let dislikes = first("\"currentDown\"\\s*:\\s*\"?([0-9]+)", html).flatMap { Int($0) }
        detail.likes = likes
        detail.dislikes = dislikes

        var item = VideoItem(key: key, title: (vars["video_title"] as? String).map(decode) ?? "")
        if item.title.isEmpty {
            item.title = first("<h1\\b[^>]*class=\"[^\"]*\\btitle\\b[^\"]*\"[^>]*>(.*?)</h1>", html).map(plainText) ?? ""
        }
        item.thumbnailURL = (vars["image_url"] as? String).flatMap(link)
        item.duration = int(vars["video_duration"]) ?? 0
        item.isHD = flag(vars["isHD"])
        item.views = first("<div\\b[^>]*class=\"views\"[^>]*>\\s*<span\\b[^>]*class=\"count\"[^>]*>([^<]*)", html).flatMap { VideoFormat.count($0) }
        item.added = first("<div\\b[^>]*class=\"videoInfo\"[^>]*>([^<]*)", html).map { plainText($0) }.flatMap { $0.isEmpty ? nil : $0 }
        if let likes, let dislikes, likes + dislikes > 0 {
            item.rating = Int((Double(likes) * 100 / Double(likes + dislikes)).rounded())
        }
        item.uploader = pageUploader(html)
        detail.item = item

        detail.isVertical = flag(vars["isVertical"])
        detail.relatedURL = (vars["related_url"] as? String).flatMap(link)
        detail.uploaded = first("\"uploadDate\"\\s*:\\s*\"([^\"]+)\"", html).flatMap { date($0) }
        detail.storyboard = storyboard(vars["thumbs"])
        detail.heat = heat(vars["hotspots"])
        detail.chapters = chapters(vars["actionTags"] as? String ?? "")

        if let block = block(html, opening: "<div\\b[^>]*class=\"[^\"]*\\bpornstarsWrapper\\b[^\"]*\"[^>]*>", until: ["</div>", "<div"]) {
            for m in matches("<a\\b([^>]*)>(.*?)</a>", block) {
                let attrs = attributes(m[1])
                guard attrs["class"]?.contains("pstar-list-btn") == true, var person = person(href: attrs["href"], name: plainText(m[2])) else { continue }
                person.avatarURL = first("<img\\b([^>]*)>", m[2]).flatMap { picture(attributes($0)) }
                if !detail.performers.contains(where: { $0.id == person.id }) { detail.performers.append(person) }
            }
        }
        if let block = block(html, opening: "<div\\b[^>]*class=\"categoriesWrapper\"[^>]*>", until: ["</div>"]) {
            for m in matches("<a\\b([^>]*)>(.*?)</a>", block) {
                // Some entries in this row are searches or special pages, not categories; those have no id to list by.
                guard let id = categoryID(attributes(m[1])["href"]), !detail.categories.contains(where: { $0.id == id }) else { continue }
                detail.categories.append(VideoCategory(id: id, name: plainText(m[2])))
            }
        }
        if let block = block(html, opening: "<div\\b[^>]*class=\"tagsWrapper\"[^>]*>", until: ["</div>"]) {
            for m in matches("<a\\b([^>]*)>(.*?)</a>", block) where attributes(m[1])["data-label"] == "tag" {
                let tag = plainText(m[2])
                if !tag.isEmpty, !detail.tags.contains(tag) { detail.tags.append(tag) }
            }
        }
        let lists = ["relatedVideosListing", "recommendedVideosListing"].compactMap { list(html, id: $0)?.inner }
        detail.related = unique(lists.flatMap { cards($0) }).filter { $0.key != key }
        return detail
    }

    /// More videos like one: the answer of the address in `VideoDetail.relatedURL`.
    static func related(_ json: Data) throws -> [VideoItem] {
        guard let groups = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else { throw VideoError.unreadable }
        let order = ["related", "more", "mostViewed", "topRated"]
        let names = order.filter { groups[$0] != nil } + groups.keys.filter { !order.contains($0) }.sorted()
        var items: [VideoItem] = []
        for name in names {
            for case let row as [Any] in groups[name] as? [Any] ?? [] {
                // Each video is a bare list of values whose places are fixed.
                guard row.count > 4, let page = row[4] as? String, let key = viewKey(page) else { continue }
                let extra = row.count > 10 ? row[10] as? [String: Any] ?? [:] : [:]
                var item = VideoItem(key: key, title: decode(row[1] as? String ?? ""))
                item.thumbnailURL = (extra["highResThumb"] as? String).flatMap(link) ?? (row[0] as? String).flatMap(link)
                item.duration = VideoFormat.seconds(row[2] as? String ?? "")
                item.rating = int(row[3])
                if row.count > 5 { item.views = int(row[5]) ?? (row[5] as? String).flatMap { VideoFormat.count($0) } }
                if row.count > 6 { item.previewURL = (row[6] as? String).flatMap(clip) }
                if row.count > 8, var person = person(href: row[8] as? String, name: decode(row[7] as? String ?? "")) {
                    person.verified = flag(extra["hasCheckmark"])
                    item.uploader = person
                }
                items.append(item)
            }
        }
        return unique(items)
    }

    /// The plain files of a video, largest first: the answer of the address in `VideoDetail.filesURL`.
    static func files(_ json: Data) throws -> [VideoStream] {
        guard let rows = (try? JSONSerialization.jsonObject(with: json)) as? [[String: Any]] else { throw VideoError.unreadable }
        let streams = rows.compactMap { row -> VideoStream? in
            guard let text = row["videoUrl"] as? String, !text.isEmpty, let url = URL(string: text) else { return nil }
            let kind: VideoStream.Kind = (row["format"] as? String)?.lowercased() == "hls" ? .hls : .mp4
            return VideoStream(kind: kind, height: height(row), width: int(row["width"]) ?? 0, url: url)
        }
        // An answer with rows but no file in any of them is the website's way of saying no (an error list).
        if streams.isEmpty && !rows.isEmpty { throw VideoError.unreadable }
        return streams.sorted { $0.height > $1.height }
    }

    // MARK: Categories, search help

    static func categories(_ html: String) throws -> [VideoCategory] {
        if isChallenge(html) { throw VideoError.blocked }
        var result: [VideoCategory] = []
        var seen = Set<String>()
        for card in pieces(html, opening: "<li\\b[^>]*class=\"[^\"]*\\bcatPic\\b[^\"]*\"[^>]*>") {
            let number = attributes(card.tag)["data-category"]
            let title = first("class=\"[^\"]*\\bcategoryTitleWrapper\\b[^\"]*\"[^>]*>(.*?)</span>\\s*</a>", card.body) ?? card.body
            let href = first("<a\\b([^>]*)>", title).flatMap { attributes($0)["href"] }
            let name = first("<strong\\b[^>]*>(.*?)</strong>", title).map(plainText)
                ?? first("<a\\b[^>]*\\balt=\"([^\"]*)\"", card.body).map(decode) ?? ""
            guard let id = categoryID(href) ?? number, !id.isEmpty, !name.isEmpty, seen.insert(id).inserted else { continue }
            var category = VideoCategory(id: id, name: name)
            category.imageURL = matches("<img\\b([^>]*)>", card.body).lazy.compactMap { picture(attributes($0[1])) }.first
            category.count = first("class=\"[^\"]*\\bvideoCount\\b[^\"]*\"[^>]*>.*?<var\\b[^>]*>([^<]*)</var>", card.body).flatMap { VideoFormat.count($0) }
            result.append(category)
        }
        if result.isEmpty { throw VideoError.unreadable }
        return result
    }

    /// What the search field offers for a few typed letters. A refused token throws `.blocked`:
    /// the token and the cookies of the page it came from have to be fetched again.
    static func suggestions(_ json: Data) throws -> VideoSuggestions {
        let object = try? JSONSerialization.jsonObject(with: json)
        if let errors = object as? [[String: Any]] {
            if errors.contains(where: { ($0["field"] as? String) == "token" || ($0["message"] as? String)?.lowercased().contains("token") == true }) {
                throw VideoError.blocked
            }
            throw VideoError.unreadable
        }
        guard let body = object as? [String: Any] else { throw VideoError.unreadable }
        var result = VideoSuggestions()
        for case let text as String in body["queries"] as? [Any] ?? [] where !result.queries.contains(text) {
            result.queries.append(text)
        }
        for (name, kind) in [("pornstars", VideoPerson.Kind.pornstar), ("models", .model), ("channels", .channel)] {
            for case let row as [String: Any] in body[name] as? [Any] ?? [] {
                guard let slug = row["slug"] as? String, !slug.isEmpty else { continue }
                let person = VideoPerson(kind: kind, slug: slug, name: row["name"] as? String ?? slug)
                if !result.people.contains(where: { $0.id == person.id }) { result.people.append(person) }
            }
        }
        return result
    }

    /// The token the search field of any page carries; suggestions are refused without it.
    static func searchToken(_ html: String) -> String? {
        for m in matches("<input\\b([^>]*\\bid=\"searchInput\"[^>]*)>", html) {
            if let token = attributes(m[1])["data-token"], !token.isEmpty { return token }
        }
        return nil
    }

    /// What is searched for most right now; every page carries the list for its search field.
    static func trending(_ html: String) -> [String] {
        for m in matches("<search-list\\b([^>]*)>", html) {
            let attrs = attributes(m[1])
            guard attrs["type"] == "trending", let text = attrs["search-list"],
                  let rows = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [[String: Any]] else { continue }
            var result: [String] = []
            for row in rows {
                guard let value = (row["value"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !value.isEmpty, !result.contains(value) else { continue }
                result.append(value)
            }
            if !result.isEmpty { return result }
        }
        return []
    }

    /// Fills the picture, counts and the verified mark from the header of a person's page.
    static func profile(_ html: String, person: VideoPerson) -> VideoPerson {
        var person = person
        if let avatar = first("<img\\b([^>]*\\bid=\"getAvatar\"[^>]*)>", html).flatMap({ picture(attributes($0)) }) {
            person.avatarURL = avatar
        }
        // Only the header says who the page is about; the video cards below carry other people's marks.
        if let header = block(html, opening: "<section\\b[^>]*(?:class|id)=\"(?:topProfileHeader|channelsProfile)\"[^>]*>",
                              until: ["id=\"mainMenuProfile\"", "id=\"channelsBody\""]) {
            if !matches("verified-icon|verifiedIcon|verifiedPornstar", header).isEmpty { person.verified = true }
            if person.name.isEmpty, let name = first("<h1\\b[^>]*>(.*?)</h1>", header).map(plainText), !name.isEmpty { person.name = name }
            if let text = first("data-title=\"Subscribers:[^\"]*\"[^>]*>\\s*<span\\b[^>]*class=\"big\"[^>]*>([^<]*)", header)
                ?? first("([0-9][0-9.,]*[KMB]?)\\s*<br\\s*/?>\\s*<span>\\s*SUBSCRIBERS", header) {
                person.subscribers = text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let text = first("([0-9][0-9.,]*[KMB]?)\\s*<br\\s*/?>\\s*<span>\\s*VIDEOS\\s*<", header) {
                person.videoCount = text
            }
        }
        if person.videoCount == nil, let found = list(html, id: "mostRecentVideosSection") {
            let before = String(html[..<found.start].suffix(8000))
            person.videoCount = matches("class=\"showingInfo\"[^>]*>(.*?)</div>", before).last
                .flatMap { first("\\bof\\s+([0-9][0-9,]*)", plainText($0[1])) }
        }
        return person
    }

    // MARK: The signed-in account

    /// The account's name from a link to its own page ("/users/name", with or without the website's address).
    static func accountName(link: String) -> String? {
        guard let name = first("/users/([^/?#\"']+)", link)?.removingPercentEncoding, !name.isEmpty, name.count <= 100 else { return nil }
        return name
    }

    /// The account's name from a page read while signed in: the first link to a user's own page in the page's top menu.
    static func accountName(_ html: String) -> String? {
        let head = String(html.prefix(200_000))
        return first("href=\"((?:https?://[^\"/]+)?/users/[^\"/?#]+)\"", head).flatMap { accountName(link: $0) }
    }

    static func favoritesURL(account: String, page: Int) -> URL {
        var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        parts.percentEncodedPath = "/users/" + escaped(account, path: true) + "/videos/favorites"
        if page > 1 { parts.queryItems = [URLQueryItem(name: "page", value: String(page))] }
        return parts.url!
    }

    static func subscriptionsURL(account: String) -> URL {
        var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        parts.percentEncodedPath = "/users/" + escaped(account, path: true) + "/subscriptions"
        return parts.url!
    }

    /// Everyone a subscriptions page links to: performers, models and channels, each once, in page order.
    static func subscriptions(_ html: String, account: String) -> [VideoPerson] {
        var seen = Set<String>(), people: [VideoPerson] = []
        let pattern = "<a\\b[^>]*href=\"(?:https?://[^\"/]+)?/(model|pornstar|channels)/([^\"/?#]+)\"[^>]*>(.*?)</a>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators, .caseInsensitive]) else { return [] }
        let text = html as NSString
        for match in regex.matches(in: html, range: NSRange(location: 0, length: text.length)) {
            let kind: VideoPerson.Kind = switch text.substring(with: match.range(at: 1)).lowercased() {
            case "model": .model
            case "pornstar": .pornstar
            default: .channel
            }
            let slug = text.substring(with: match.range(at: 2))
            guard slug.count <= 100, slug.lowercased() != account.lowercased(), seen.insert(kind.rawValue + "/" + slug.lowercased()).inserted else { continue }
            let shown = plainText(text.substring(with: match.range(at: 3))).trimmingCharacters(in: .whitespacesAndNewlines)
            let name = shown.isEmpty || shown.count > 80 ? slug.replacingOccurrences(of: "-", with: " ").capitalized : shown
            people.append(VideoPerson(kind: kind, slug: slug.removingPercentEncoding ?? slug, name: name))
        }
        return people
    }

    // MARK: The are-you-a-browser page

    static func isChallenge(_ html: String) -> Bool {
        html.contains("leastFactor") && !matches("document\\.cookie\\s*=\\s*\"[A-Za-z0-9_]+=", html).isEmpty
    }

    /// The cookie (name, value) a challenge page asks for, or nil when the page is not a challenge.
    /// The page's script starts from two numbers, adds or subtracts products depending on the bits of one of
    /// them, and wants the result back split into its smallest factor and the rest.
    static func challengeCookie(_ html: String) -> (name: String, value: String)? {
        guard isChallenge(html) else { return nil }
        // The script hides decoy numbers inside comments, so those go first.
        let script = html.replacingOccurrences(of: "/\\*[\\s\\S]*?\\*/", with: "", options: .regularExpression)
        guard let name = first("document\\.cookie\\s*=\\s*\"([A-Za-z0-9_]+)=", script),
              let token = first("\\+\\s*s\\s*\\+\\s*\":([0-9]+):", script),
              var p = first("\\bvar\\s+p\\s*=\\s*(-?[0-9]+)\\s*;", script).flatMap({ Int64($0) }),
              let s = first("\\bvar\\s+s\\s*=\\s*(-?[0-9]+)\\s*;", script).flatMap({ Int64($0) }) else { return nil }
        let steps = "if\\s*\\(\\s*\\(\\s*s\\s*>>\\s*([0-9]+)\\s*\\)\\s*&\\s*1\\s*\\)\\s*p\\s*\\+=\\s*([0-9]+)\\s*\\*\\s*([0-9]+)\\s*;\\s*else\\s*p\\s*-=\\s*([0-9]+)\\s*\\*\\s*([0-9]+)\\s*;"
            + "|\\bp\\s*([+-])=\\s*([0-9]+)\\s*;"
        for m in matches(steps, script) {
            if let shift = Int64(m[1]), let a = Int64(m[2]), let b = Int64(m[3]), let c = Int64(m[4]), let d = Int64(m[5]) {
                let bit = shift < 63 ? (s >> shift) & 1 : 0
                p = bit == 1 ? p &+ a &* b : p &- c &* d
            } else if let amount = Int64(m[7]) {
                p = m[6] == "+" ? p &+ amount : p &- amount
            }
        }
        let n = leastFactor(p)
        guard n != 0 else { return nil }
        return (name, "\(n)*\(p / n):\(s):\(token):1")
    }

    /// The smallest factor above 1, the way the page's own function answers for odd cases
    /// (0 for 0, 1 for ±1, the number itself when it is prime or negative).
    private static func leastFactor(_ n: Int64) -> Int64 {
        if n == 0 { return 0 }
        if n == 1 || n == -1 { return 1 }
        for small in [2, 3, 5] as [Int64] where n % small == 0 { return small }
        if n < 0 { return n }
        var i: Int64 = 7
        while i <= n / i {
            if n % i == 0 { return i }
            i += 2
        }
        return n
    }

    // MARK: Video cards

    /// The inside of the list with this id, and where it starts in the page.
    private static func list(_ html: String, id: String) -> (start: String.Index, inner: String)? {
        guard let opening = ranges("<ul\\b[^>]*\\bid\\s*=\\s*[\"']\(id)[\"'][^>]*>", html).first else { return nil }
        let end = html.range(of: "</ul>", range: opening.upperBound..<html.endIndex)?.lowerBound ?? html.endIndex
        return (opening.lowerBound, String(html[opening.upperBound..<end]))
    }

    /// Every named list of the page except the ones that sit on all pages (header menus, the strip under the results).
    /// Lists with no name are carousels and adverts.
    private static func namedLists(_ html: String) -> [String] {
        let skipped: Set<String> = ["hottestMenuSection", "recommMenuSection", "playListHeaderSection", "bottomVideos", "headerMainMenu"]
        let openings = ranges("<ul\\b[^>]*>", html)
        return openings.compactMap { opening in
            guard let id = attributes(String(html[opening]))["id"], !skipped.contains(id) else { return nil }
            let end = html.range(of: "</ul>", range: opening.upperBound..<html.endIndex)?.lowerBound ?? html.endIndex
            let inner = html[opening.upperBound..<end]
            return inner.contains("pcVideoListItem") ? String(inner) : nil
        }
    }

    private static func cards(_ list: String) -> [VideoItem] {
        pieces(list, opening: "<li\\b[^>]*class=\"[^\"]*\\bpcVideoListItem\\b[^\"]*\"[^>]*>").compactMap { piece in
            // Adverts sit between the cards as list entries of their own; a card ends where the next entry starts.
            let end = piece.body.range(of: "<li", options: .caseInsensitive)?.lowerBound ?? piece.body.endIndex
            return card(piece.tag, String(piece.body[..<end]))
        }
    }

    private static func card(_ tag: String, _ body: String) -> VideoItem? {
        // Paid, private and advert cards look like videos but open nothing a guest can play.
        for mark in ["premiumIcon", "tjListItem", "sniperModeEngaged", "privateOverlay", "phpFreeBlock"] where tag.contains(mark) || body.contains(mark) { return nil }
        let links = matches("<a\\b([^>]*)>", body).map { attributes($0[1]) }
        let video = links.first { $0["href"]?.contains("viewkey=") == true }
        if video == nil, links.contains(where: { $0["href"]?.hasPrefix("javascript") == true }) { return nil }
        guard let key = attributes(tag)["data-video-vkey"].flatMap({ $0.isEmpty ? nil : $0 }) ?? video?["href"].flatMap(viewKey) else { return nil }
        var title = links.first { $0["href"]?.contains("viewkey=") == true && !($0["title"] ?? "").isEmpty }?["title"] ?? ""
        if title.isEmpty {
            title = first("<span\\b[^>]*class=\"[^\"]*\\btitle\\b[^\"]*\"[^>]*>\\s*<a\\b[^>]*>(.*?)</a>", body).map(plainText) ?? ""
        }
        guard !title.isEmpty else { return nil }
        var item = VideoItem(key: key, title: title.trimmingCharacters(in: .whitespacesAndNewlines))
        if let image = first("<img\\b([^>]*)>", body).map(attributes) {
            item.thumbnailURL = picture(image)
            item.previewURL = image["data-mediabook"].flatMap(clip)
        }
        item.duration = first("<var\\b[^>]*class=\"[^\"]*\\bduration\\b[^\"]*\"[^>]*>([^<]*)", body).map { VideoFormat.seconds($0) } ?? 0
        item.views = first("<span\\b[^>]*class=\"views\"[^>]*>.*?<var\\b[^>]*>([^<]*)</var>", body).flatMap { VideoFormat.count($0) }
        item.added = first("<var\\b[^>]*class=\"[^\"]*\\badded\\b[^\"]*\"[^>]*>([^<]*)", body).map(plainText).flatMap { $0.isEmpty ? nil : $0 }
        item.isHD = body.contains("hd-thumbnail")
        if let wrap = body.range(of: "class=\"usernameWrap") {
            let rest = String(body[wrap.upperBound...])
            if let m = matches("<a\\b([^>]*)>(.*?)</a>", rest).first, var person = person(href: attributes(m[1])["href"], name: plainText(m[2])) {
                // The mark sits beside the name; in one layout just outside the name's own box.
                person.verified = rest.prefix(700).contains("verified-icon")
                item.uploader = person
            }
        }
        return item
    }

    /// Keeps the first of each video, in order.
    private static func unique(_ items: [VideoItem]) -> [VideoItem] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.key).inserted }
    }

    // MARK: Parts of a video page

    /// The player's settings, written into the page as one JSON object.
    private static func flashvars(_ html: String) -> [String: Any]? {
        for opening in ranges("\\bflashvars_[0-9]+\\s*=\\s*\\{", html) {
            let start = html.index(before: opening.upperBound)
            if let text = balanced(html, from: start),
               let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] { return object }
        }
        return nil
    }

    /// The text from an opening brace to the brace that closes it, minding braces inside quoted text.
    private static func balanced(_ text: String, from start: String.Index) -> String? {
        let bytes = text.utf8
        var depth = 0
        var quoted = false
        var escaping = false
        var index = start
        while index < bytes.endIndex {
            let byte = bytes[index]
            if quoted {
                if escaping { escaping = false }
                else if byte == UInt8(ascii: "\\") { escaping = true }
                else if byte == UInt8(ascii: "\"") { quoted = false }
            } else if byte == UInt8(ascii: "\"") {
                quoted = true
            } else if byte == UInt8(ascii: "{") {
                depth += 1
            } else if byte == UInt8(ascii: "}") {
                depth -= 1
                if depth == 0 { return String(text[start...index]) }
            }
            index = bytes.index(after: index)
        }
        return nil
    }

    private static func pageUploader(_ html: String) -> VideoPerson? {
        guard let info = block(html, opening: "<div\\b[^>]*class=\"userInfo\"[^>]*>", until: ["class=\"userActions\"", "class=\"video-info-row"]) else { return nil }
        let links = matches("<a\\b([^>]*)>(.*?)</a>", info)
        guard let m = links.first(where: { attributes($0[1])["class"]?.contains("bolded") == true }) ?? links.first,
              var person = person(href: attributes(m[1])["href"], name: plainText(m[2])) else { return nil }
        person.verified = info.contains("verified-icon")
        person.videoCount = first("<span>\\s*([0-9][0-9.,]*[KMB]?)\\s+Videos?\\s*</span>", info)
        person.subscribers = first("<span>\\s*([0-9][0-9.,]*[KMB]?)\\s+Subscribers?\\s*</span>", info)
        // The picture sits in the box just before the name.
        if let start = html.range(of: "class=\"userInfo\"") {
            let before = String(html[..<start.lowerBound].suffix(1200))
            if let box = before.range(of: "class=\"userAvatar\"", options: .backwards) {
                person.avatarURL = first("<img\\b([^>]*)>", String(before[box.upperBound...])).flatMap { picture(attributes($0)) }
            }
        }
        return person
    }

    private static func storyboard(_ value: Any?) -> VideoStoryboard? {
        // `urlPattern` ends in "S{6}.jpg": the number is the last sheet, and every sheet from 0 has that address
        // with its own number. It is `false` when the video has no sheets.
        guard let thumbs = value as? [String: Any], let pattern = thumbs["urlPattern"] as? String,
              let m = matches("\\{([0-9]+)\\}", pattern).last, let last = Int(m[1]), last < 2000 else { return nil }
        let sheets = (0...last).compactMap { URL(string: pattern.replacingOccurrences(of: m[0], with: String($0))) }
        guard sheets.count == last + 1, let interval = int(thumbs["samplingFrequency"]), interval > 0,
              let width = int(thumbs["thumbWidth"]), let height = int(thumbs["thumbHeight"]), width > 0, height > 0 else { return nil }
        var board = VideoStoryboard(sheets: sheets, interval: interval, tileWidth: width, tileHeight: height)
        let grid = (thumbs["format"] as? String ?? "").lowercased().split(separator: "x").compactMap { Int($0) }
        if grid.count == 2, grid[0] > 0, grid[1] > 0 { (board.columns, board.rows) = (grid[0], grid[1]) }
        return board
    }

    private static func heat(_ value: Any?) -> [Double] {
        let counts = (value as? [Any] ?? []).map { Double(int($0) ?? 0) }
        // Everyone watches the first seconds, so the first value dwarfs the rest; measuring against it would
        // flatten the whole line. The tallest of the others is the top, and the first is cut down to it.
        guard let top = (counts.count > 1 ? counts.dropFirst().max() : counts.max()), top > 0 else { return [] }
        return counts.map { min(1, max(0, $0 / top)) }
    }

    private static func chapters(_ text: String) -> [VideoChapter] {
        var result: [VideoChapter] = []
        for part in text.split(separator: ",") {
            guard let colon = part.lastIndex(of: ":"), let start = Int(part[part.index(after: colon)...].trimmingCharacters(in: .whitespaces)) else { continue }
            let title = decode(String(part[..<colon])).trimmingCharacters(in: .whitespaces)
            if !title.isEmpty, !result.contains(where: { $0.start == start }) { result.append(VideoChapter(title: title, start: start)) }
        }
        return result.sorted { $0.start < $1.start }
    }

    // MARK: Small readers

    private static func segment(_ kind: VideoPerson.Kind) -> String {
        switch kind {
        case .model: return "model"
        case .pornstar: return "pornstar"
        case .channel: return "channels"
        case .user: return "users"
        }
    }

    private static func person(href: String?, name: String) -> VideoPerson? {
        guard let href, let m = matches("^(?:https?://[^/]+)?/(model|pornstar|channels|users)/([^/?#]+)", href).first else { return nil }
        let kind: VideoPerson.Kind
        switch m[1].lowercased() {
        case "model": kind = .model
        case "pornstar": kind = .pornstar
        case "channels": kind = .channel
        default: kind = .user
        }
        let slug = m[2].removingPercentEncoding ?? m[2]
        return VideoPerson(kind: kind, slug: slug, name: name.isEmpty ? slug : name)
    }

    /// "/video?c=3" → "3"; "/categories/teen" → "teen"; anything else is not a category.
    private static func categoryID(_ href: String?) -> String? {
        guard let href else { return nil }
        if let id = first("^(?:https?://[^/]+)?/video\\?(?:[^#]*&)?c=([0-9]+)(?:&|#|$)", href) { return id }
        return first("^(?:https?://[^/]+)?/categories/([^/?#]+)", href).map { $0.removingPercentEncoding ?? $0 }
    }

    private static func viewKey(_ href: String) -> String? {
        first("[?&]viewkey=([A-Za-z0-9_-]+)", href)
    }

    /// The picture address of an image tag: the lazy-loading attributes first, never an inline placeholder.
    private static func picture(_ attrs: [String: String]) -> URL? {
        for name in ["data-mediumthumb", "data-thumb_url", "data-image", "data-src", "src"] {
            if let text = attrs[name], !text.isEmpty, !text.hasPrefix("data:"), let url = link(text) { return url }
        }
        return nil
    }

    /// A preview clip, kept only when it is a kind the system player plays (some are webm).
    private static func clip(_ text: String) -> URL? {
        guard let url = link(text), ["mp4", "m4v"].contains(url.pathExtension.lowercased()) else { return nil }
        return url
    }

    private static func link(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("//") { return URL(string: "https:" + text) }
        if text.hasPrefix("/") { return URL(string: text, relativeTo: base)?.absoluteURL }
        guard let url = URL(string: text), url.scheme?.hasPrefix("http") == true else { return nil }
        return url
    }

    private static func looksLikeSite(_ html: String) -> Bool {
        html.contains("id=\"searchInput\"") || html.contains("pcVideoListItem") || html.contains("id=\"headerMainMenu\"")
    }

    private static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withFullDate]
        return formatter.date(from: String(text.prefix(10)))
    }

    /// The website writes the same yes/no as "true", true or 1 in different places.
    private static func flag(_ value: Any?) -> Bool {
        if let text = value as? String { return ["true", "1", "yes"].contains(text.lowercased()) }
        if let number = value as? NSNumber { return number.boolValue }
        return false
    }

    private static func int(_ value: Any?) -> Int? {
        if let text = value as? String { return Int(text.trimmingCharacters(in: .whitespaces)) ?? Double(text).map { Int($0) } }
        if let number = value as? NSNumber { return number.intValue }
        return nil
    }

    /// A stream's height: its own field, or the quality name ("720") when the field is missing.
    private static func height(_ entry: [String: Any]) -> Int {
        if let height = int(entry["height"]), height > 0 { return height }
        if let quality = int(entry["quality"]) { return quality }
        return (entry["quality"] as? [Any] ?? []).compactMap { int($0) }.max() ?? 0
    }

    private static func address(_ path: String, _ query: [(String, String)]) -> URL {
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false) ?? URLComponents()
        components.percentEncodedPath = path
        if !query.isEmpty {
            components.percentEncodedQuery = query.map { "\(escaped($0.0, path: false))=\(escaped($0.1, path: false))" }.joined(separator: "&")
        }
        return components.url ?? base
    }

    /// Percent-escapes one piece of an address. In a query the website wants spaces as "+",
    /// so a real "+" has to be escaped or it would be read back as a space.
    private static func escaped(_ text: String, path: Bool) -> String {
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        if !path { allowed.insert(" ") }
        let escaped = text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
        return path ? escaped : escaped.replacingOccurrences(of: " ", with: "+")
    }

    // MARK: Text tools

    private static func expression(_ pattern: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators])
    }

    /// Every match with its groups; a group that took no part is "".
    private static func matches(_ pattern: String, _ string: String) -> [[String]] {
        guard let regex = expression(pattern) else { return [] }
        return regex.matches(in: string, range: NSRange(string.startIndex..., in: string)).map { match in
            (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: string).map { String(string[$0]) } ?? "" }
        }
    }

    /// The first group of the first match.
    private static func first(_ pattern: String, _ string: String) -> String? {
        guard let regex = expression(pattern),
              let match = regex.firstMatch(in: string, range: NSRange(string.startIndex..., in: string)),
              match.numberOfRanges > 1, let range = Range(match.range(at: 1), in: string) else { return nil }
        return String(string[range])
    }

    private static func ranges(_ pattern: String, _ string: String) -> [Range<String.Index>] {
        guard let regex = expression(pattern) else { return [] }
        return regex.matches(in: string, range: NSRange(string.startIndex..., in: string)).compactMap { Range($0.range, in: string) }
    }

    /// Cuts the text at every opening tag that matches: each piece is the tag and what follows up to the next one.
    private static func pieces(_ string: String, opening pattern: String) -> [(tag: String, body: String)] {
        let starts = ranges(pattern, string)
        return starts.enumerated().map { index, range in
            let end = index + 1 < starts.count ? starts[index + 1].lowerBound : string.endIndex
            return (String(string[range]), String(string[range.upperBound..<end]))
        }
    }

    /// What follows the first opening tag that matches, up to the nearest of the end marks.
    private static func block(_ html: String, opening pattern: String, until marks: [String]) -> String? {
        guard let opening = ranges(pattern, html).first else { return nil }
        let rest = html[opening.upperBound...]
        let end = marks.compactMap { rest.range(of: $0)?.lowerBound }.min()
            ?? rest.index(rest.startIndex, offsetBy: 4000, limitedBy: rest.endIndex) ?? rest.endIndex
        return String(rest[..<end])
    }

    private static func attributes(_ tag: String) -> [String: String] {
        var result: [String: String] = [:]
        for m in matches("([a-z0-9_:-]+)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)')", tag) {
            let name = m[1].lowercased()
            // A tag that repeats an attribute means its first one, as browsers read it.
            if result[name] == nil { result[name] = decode(m[2].isEmpty ? m[3] : m[2]) }
        }
        return result
    }

    private static let entities: [String: String] = [
        "amp": "&", "quot": "\"", "apos": "'", "lt": "<", "gt": ">", "nbsp": " ", "rsquo": "’", "lsquo": "‘",
        "rdquo": "”", "ldquo": "“", "hellip": "…", "ndash": "–", "mdash": "—", "copy": "©", "reg": "®", "trade": "™"
    ]

    /// Turns "&amp;", "&#39;" and "&#x27;" back into their characters, each once.
    private static func decode(_ value: String) -> String {
        guard value.contains("&"), let regex = expression("&(#x[0-9a-f]+|#[0-9]+|[a-z]+);") else { return value }
        var result = ""
        var position = value.startIndex
        for match in regex.matches(in: value, range: NSRange(value.startIndex..., in: value)) {
            guard let whole = Range(match.range, in: value), let inner = Range(match.range(at: 1), in: value) else { continue }
            let name = value[inner].lowercased()
            let replacement: String?
            if name.hasPrefix("#x") { replacement = UInt32(name.dropFirst(2), radix: 16).flatMap(UnicodeScalar.init).map { String($0) } }
            else if name.hasPrefix("#") { replacement = UInt32(name.dropFirst()).flatMap(UnicodeScalar.init).map { String($0) } }
            else { replacement = entities[name] }
            result += value[position..<whole.lowerBound]
            result += replacement ?? String(value[whole])
            position = whole.upperBound
        }
        return result + value[position...]
    }

    /// The words of a piece of markup: tags out, entities decoded, runs of blanks made one.
    private static func plainText(_ text: String) -> String {
        decode(text.replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression))
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
