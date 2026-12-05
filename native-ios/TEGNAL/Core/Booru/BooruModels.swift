import Foundation

enum AppMode: String, CaseIterable, Identifiable {
    case manga, booru, video
    var icon: String {
        switch self {
        case .manga: return "book"
        case .booru: return "photo"
        case .video: return "play.rectangle"
        }
    }
    var id: String { rawValue }
    var title: String {
        switch self {
        case .manga: return L10n.text("Comics Mode")
        case .booru: return L10n.text("Image Mode")
        case .video: return L10n.text("Video Mode")
        }
    }
    /// Where the mode sits in the switch, left to right; a change slides the library the same way.
    var order: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

enum BooruEngine: String, Codable, CaseIterable, Identifiable, Sendable {
    case danbooru, gelbooru, oldGelbooru, moebooru
    var id: String { rawValue }
    var title: String { self == .oldGelbooru ? "Old Gelbooru (v0.1.11)" : rawValue.capitalized }
    /// The short name the connection sheet's type list uses.
    var shortTitle: String {
        switch self {
        case .danbooru: return "Dan"
        case .gelbooru: return "Gel"
        case .oldGelbooru: return "old Gel"
        case .moebooru: return "Moe"
        }
    }
    var usesGelbooruPages: Bool { self == .gelbooru || self == .oldGelbooru }
    /// Recognition only: never registers or contacts a site on the user's behalf.
    static func suggested(for url: URL) -> BooruEngine? {
        let host = url.host?.lowercased() ?? ""
        if host.hasSuffix(".booru.org") { return .oldGelbooru }
        switch BooruServer.bareHost(host) {
        case "safebooru.org", "gelbooru.com": return .gelbooru
        case "danbooru.donmai.us": return .danbooru
        case "yande.re", "konachan.com", "konachan.net": return .moebooru
        default: return nil
        }
    }

    /// The engine a home page was made with: its signature, or the page links each engine
    /// keeps even when an install renames itself.
    static func recognizing(_ html: String) -> BooruEngine? {
        if html.range(of: #"Danbooru\.|content=["']Danbooru"#, options: .regularExpression) != nil { return .danbooru }
        if html.range(of: #"Gelbooru\s+Beta\s+0\.1\.11"#, options: [.regularExpression, .caseInsensitive]) != nil { return .oldGelbooru }
        if html.range(of: "Moebooru", options: .caseInsensitive) != nil { return .moebooru }
        if html.range(of: "Gelbooru", options: .caseInsensitive) != nil { return .gelbooru }
        if html.range(of: #"index\.php\?page=(?:post|dapi)&(?:amp;)?s="#, options: .regularExpression) != nil { return .gelbooru }
        if html.range(of: #"["'](?:https?://[^"'/\s]+)?/post(?:/show/[0-9]|\?tags=)"#, options: .regularExpression) != nil { return .moebooru }
        if html.range(of: #"["'](?:https?://[^"'/\s]+)?/posts\?tags="#, options: .regularExpression) != nil { return .danbooru }
        return nil
    }
}

struct BooruServer: Codable, Identifiable, Hashable, Sendable {
    var id: String = UUID().uuidString
    var name: String
    var baseURL: URL
    var engine: BooruEngine
    /// Where images saved without a folder land: one of this server's folders or a global one.
    /// Absent, or gone, it is the server's Uncategorized.
    var saveFolder: String? = nil
    var isGelbooruWebsite: Bool { engine == .gelbooru && Self.bareHost(baseURL) == "gelbooru.com" }
    /// A host without its leading `www.`: every site is the same site with or without it.
    static func bareHost(_ url: URL) -> String { bareHost(url.host ?? "") }
    static func bareHost(_ host: String) -> String {
        let lowered = host.lowercased()
        return lowered.hasPrefix("www.") ? String(lowered.dropFirst(4)) : lowered
    }
    /// Safebooru carries only all-ages images, so Safe Mode browses it without a rating tag.
    static let safebooruHost = "safebooru.org"
    var isSafebooru: Bool { Self.bareHost(baseURL) == Self.safebooruHost }
    static func safebooru() -> BooruServer {
        BooruServer(name: "Safebooru", baseURL: URL(string: "https://" + safebooruHost)!, engine: .gelbooru)
    }
    var displayName: String { Self.displayName(name) }
    static func displayName(_ name: String) -> String {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://", "http://"] where value.lowercased().hasPrefix(prefix) {
            return String(value.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        return value
    }
    var canonicalAddress: String { Self.canonicalAddress(baseURL) }
    static func canonicalAddress(_ url: URL) -> String {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        parts.scheme = "https"
        parts.host = bareHost(parts.host ?? "")
        if parts.port == 443 { parts.port = nil }
        parts.query = nil; parts.fragment = nil
        if parts.path.hasSuffix("/index.php") { parts.path.removeLast(10) }
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        return parts.string ?? url.absoluteString
    }

    // Decoding legacy server metadata; never generates search tags.
    var usesModernRatings: Bool { engine == .danbooru || isGelbooruWebsite }

    #if DEBUG
    static let presets: [BooruServer] = [
        .init(id: "danbooru", name: "Danbooru", baseURL: URL(string: "https://danbooru.donmai.us")!, engine: .danbooru),
        .init(id: "gelbooru", name: "Gelbooru", baseURL: URL(string: "https://gelbooru.com")!, engine: .gelbooru),
        .init(id: "safebooru", name: "Safebooru", baseURL: URL(string: "https://safebooru.org")!, engine: .gelbooru)
    ]

    #endif

    static func validatedURL(_ input: String) throws -> URL {
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: raw.contains("://") ? raw : "https://" + raw),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else {
            throw BooruError.invalidServer
        }
        parts.scheme = "https"
        parts.host = host.lowercased()
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        if parts.path.hasSuffix("/index.php") { parts.path = String(parts.path.dropLast(10)) }
        guard let url = parts.url else { throw BooruError.invalidServer }
        return url
    }

    func pageURL(postID: Int64) -> URL {
        switch engine {
        case .danbooru: return baseURL.appendingPathComponent("posts/\(postID)")
        case .moebooru: return baseURL.appendingPathComponent("post/show/\(postID)")
        case .gelbooru, .oldGelbooru:
            var c = URLComponents(url: baseURL.appendingPathComponent("index.php"), resolvingAgainstBaseURL: false)!
            c.queryItems = [URLQueryItem(name: "page", value: "post"), .init(name: "s", value: "view"), .init(name: "id", value: String(postID))]
            return c.url!
        }
    }

    /// The post's web page. Some self-hosted servers answer `/posts/{id}` with JSON only;
    /// their page is `/media/{id}`, recognized by an `/api/media/{id}/file` media URL.
    func pageURL(post: BooruPost) -> URL {
        if engine == .danbooru, let file = post.fileURL,
           file.host?.lowercased() == baseURL.host?.lowercased(),
           file.path.hasSuffix("/api/media/\(post.postID)/file") {
            return baseURL.appendingPathComponent("media/\(post.postID)")
        }
        return pageURL(postID: post.postID)
    }

    func browsingURL(query: String, poolID: Int64? = nil) -> URL {
        var parts = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        switch engine {
        case .danbooru:
            parts.path += poolID.map { "/pools/\($0)" } ?? "/posts"
            if poolID == nil { parts.queryItems = [.init(name: "tags", value: query)] }
        case .moebooru:
            parts.path += poolID.map { "/pool/show/\($0)" } ?? "/post"
            if poolID == nil { parts.queryItems = [.init(name: "tags", value: query)] }
        case .gelbooru, .oldGelbooru:
            parts.path += "/index.php"
            parts.queryItems = [.init(name: "page", value: poolID == nil ? "post" : "pool"),
                                .init(name: "s", value: poolID == nil ? "list" : "show")]
            if let poolID { parts.queryItems?.append(.init(name: "id", value: String(poolID))) }
            else if !query.isEmpty { parts.queryItems?.append(.init(name: "tags", value: query)) }
        }
        return parts.url!
    }
}

enum BooruSort: String, Codable, CaseIterable, Identifiable, Sendable {
    case latest, popular, trending, mostFavorited, mostUpvoted, mostDiscussed, popularWeek, popularMonth
    var id: String { rawValue }
    var title: String {
        switch self {
        case .latest: L10n.text("Latest")
        case .popular: L10n.text("Popular · Score")
        case .trending: L10n.text("Popular · Trending")
        case .mostFavorited: L10n.text("Popular · Favorites")
        case .mostUpvoted: L10n.text("Popular · Upvotes")
        case .mostDiscussed: L10n.text("Popular · Comments")
        case .popularWeek: L10n.text("Popular · Past 7 Days")
        case .popularMonth: L10n.text("Popular · Past 30 Days")
        }
    }
    static func options(for engine: BooruEngine) -> [Self] {
        switch engine {
        case .danbooru: allCases
        case .moebooru: [.latest, .popular, .popularWeek, .popularMonth]
        case .gelbooru, .oldGelbooru: [.latest, .popular]
        }
    }
    static func options(for servers: [BooruServer], local: Bool = false) -> [Self] {
        guard !local, !servers.isEmpty else { return [.latest, .popular] }
        return allCases.filter { option in servers.allSatisfy { options(for: $0.engine).contains(option) } }
    }
    var restrictsPeriod: Bool { self == .trending || self == .popularWeek || self == .popularMonth }
    func metric(_ post: BooruPost) -> Int? {
        switch self {
        case .popular, .popularWeek, .popularMonth: post.score
        case .mostFavorited: post.favoriteCount
        case .mostUpvoted: post.upvoteCount
        case .mostDiscussed: post.commentCount
        default: nil
        }
    }
    func query(_ query: String, engine: BooruEngine, now: Date = .now) -> String {
        guard self != .latest, Self.options(for: engine).contains(self) else { return query }
        var terms = query.split(whereSeparator: \.isWhitespace).filter { !$0.lowercased().hasPrefix("order:") && !$0.lowercased().hasPrefix("sort:") }.map(String.init)
        if self == .popularWeek || self == .popularMonth {
            // This restriction is explicit in the selected menu label. Preserve
            // user date constraints instead of silently widening their query.
            if !terms.contains(where: { $0.hasPrefix("date:") || $0.hasPrefix("age:") }) {
                let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = TimeZone(secondsFromGMT: 0); formatter.dateFormat = "yyyy-MM-dd"
                let days = self == .popularWeek ? 7 : 30
                terms.append("date:>=" + formatter.string(from: now.addingTimeInterval(-Double(days) * 86400)))
            }
        }
        let order: String
        switch self {
        case .trending: order = "rank"
        case .mostFavorited: order = "favcount"
        case .mostUpvoted: order = "upvotes"
        case .mostDiscussed: order = "comment_count"
        default: order = "score"
        }
        terms.append(engine == .gelbooru ? "sort:score:desc" : "order:" + order)
        return terms.joined(separator: " ")
    }
}

struct BooruCredentials: Codable, Equatable, Sendable {
    var account = ""
    var apiKey = ""
    var isEmpty: Bool { account.isEmpty && apiKey.isEmpty }

    /// Gelbooru's account options show API access as one line, `&api_key=…&user_id=…`. Pasted
    /// into either field, it fills both.
    var normalized: BooruCredentials {
        for text in [account, apiKey] { if let pasted = Self.pastedAPIAccess(text) { return pasted } }
        return BooruCredentials(account: account.trimmingCharacters(in: .whitespacesAndNewlines),
                                apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func pastedAPIAccess(_ text: String) -> BooruCredentials? {
        let line = text.replacingOccurrences(of: "&amp;", with: "&")
        guard let key = line.firstMatch(of: /api_key=([^&\s]+)/)?.1, let user = line.firstMatch(of: /user_id=([0-9]+)/)?.1 else { return nil }
        return BooruCredentials(account: String(user), apiKey: String(key))
    }
}

struct BooruPost: Codable, Identifiable, Hashable, Sendable {
    let serverID: String
    let postID: Int64
    var previewURL: URL?
    var sampleURL: URL?
    var fileURL: URL?
    var width: Int
    var height: Int
    var tags: [String]
    var artists: [String]
    var rating: String
    var score: Int
    var fileExtension: String
    var poolIDs: [Int64] = []
    var metadataTags: [String]? = nil
    var favoriteCount: Int? = nil
    var upvoteCount: Int? = nil
    var commentCount: Int? = nil
    var reducedDataURL: URL? = nil
    var tagCategories: [String: Int]? = nil
    var animated: Bool? = nil
    var animationVideoURL: URL? = nil
    var isDeleted: Bool? = nil
    var isBanned: Bool? = nil
    var isRemoved: Bool { isDeleted == true || isBanned == true }
    var id: String { "\(serverID):\(postID)" }
    static let videoExtensions = ["mp4", "webm", "mov", "m4v"]
    var isUgoira: Bool { fileExtension.lowercased() == "zip" }
    var animationPlaybackURL: URL? {
        animationVideoURL ?? [sampleURL, reducedDataURL].compactMap { $0 }.first { Self.videoExtensions.contains($0.pathExtension.lowercased()) }
    }
    var isVideo: Bool { Self.videoExtensions.contains(fileExtension.lowercased()) || isUgoira && animationPlaybackURL != nil }
    var isAnimated: Bool { isUgoira || tags.contains("animated") || (animated ?? ["gif", "webp", "apng"].contains(fileExtension.lowercased())) }
    var displayURL: URL? { sampleURL ?? fileURL ?? previewURL }
    /// The sizes a site offers between the thumbnail and the original, by name: Danbooru's
    /// `180x180`, `360x360` and `720x720` previews, and `full`, a full-size JPEG or WebP copy of a
    /// file in a heavier format (Danbooru's `full` variant, Moebooru's `jpeg_url`). Images saved
    /// before Image Quality have none and fall back to the fields above.
    var imageVariants: [String: URL]? = nil
    func variant(_ name: String) -> URL? { imageVariants?[name] }

    /// The picture the viewer shows at a quality level (Settings → Viewer → Image Quality).
    /// A preview-only post must resolve its details before entering the viewer.
    func viewerURL(_ quality: BooruImageQuality) -> URL? {
        // A ZIP contains animation frames, not a browser-decodable image. Keep
        // the original for downloads and use the site's video conversion to view.
        if isUgoira { return animationPlaybackURL }
        if isVideo || isAnimated || quality == .original { return fileURL ?? sampleURL }
        switch quality {
        // Danbooru's 720 px preview, otherwise the sample, as "Reduce Image Data Further" did.
        case .low: return reducedDataURL ?? sampleURL ?? fileURL
        // The sample, the site's own viewing size, as Boorusama shows by default.
        case .automatic: return sampleURL ?? fileURL
        // A full-size copy where the site keeps a lighter one than the original, otherwise the sample.
        case .high: return variant("full") ?? sampleURL ?? fileURL
        // Full size: the lighter copy where there is one, otherwise the original.
        case .highest, .original: return variant("full") ?? fileURL ?? sampleURL
        }
    }
    func viewerURL(original: Bool) -> URL? { viewerURL(original ? .original : .automatic) }

    /// The picture a grid cell shows at a quality level (Settings → Appearance → Thumbnail Quality),
    /// mapped as Boorusama's grid maps its own levels for a normal-size grid. Videos and animations
    /// keep a still preview; anything missing falls back to the site's thumbnail.
    func thumbnailURL(_ quality: BooruImageQuality) -> URL? {
        let still = !isVideo && !isAnimated
        let chosen: URL?
        if let large = variant("720x720") {
            // Danbooru's sized previews.
            switch quality {
            case .low: chosen = variant("360x360")
            case .automatic, .high: chosen = large
            case .highest: chosen = still ? sampleURL ?? large : large
            case .original: chosen = still ? fileURL ?? sampleURL : large
            }
        } else {
            switch quality {
            case .low, .automatic: chosen = nil
            // The sample, or the file where the site made none (it is small then).
            case .high: chosen = still ? sampleURL ?? fileURL : nil
            case .highest, .original: chosen = still ? variant("full") ?? fileURL ?? sampleURL : nil
            }
        }
        return chosen ?? previewURL ?? sampleURL
    }
    /// The picture a grid cell shows now.
    var gridThumbnailURL: URL? { thumbnailURL(BooruImageQuality.thumbnail) }
}

/// How large a picture image mode fetches, with Boorusama's levels and default (its
/// `ImageQuality`: Automatic, Low, High, Highest, Original). One setting for the viewer, one for
/// the grid; each maps per site to the sizes it offers (`BooruPost.viewerURL`, `thumbnailURL`).
/// Saving and downloading always keep the original.
enum BooruImageQuality: String, CaseIterable, Identifiable, Sendable {
    case automatic, low, high, highest, original
    var id: String { rawValue }
    static let viewerKey = "booru.imageQuality"
    static let thumbnailKey = "booru.thumbnailQuality"
    /// The two switches this setting replaced, read once to carry their choice over.
    static let legacyOriginalKey = "booru.original", legacyReducedDataKey = "booru.reducedData"
    /// The grid offers every level but Original, as Boorusama's grid setting does.
    static let thumbnailLevels: [Self] = [.automatic, .low, .high, .highest]

    var titleKey: String {
        switch self {
        case .automatic: "Automatic"
        case .low: "quality.low"
        case .high: "quality.high"
        case .highest: "quality.highest"
        case .original: "quality.original"
        }
    }
    var title: String { L10n.text(titleKey) }

    static func stored(_ key: String, in defaults: UserDefaults) -> Self {
        defaults.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .automatic
    }
    static var viewer: Self { stored(viewerKey, in: ReaderPreferences.booruDefaults) }
    static var thumbnail: Self { stored(thumbnailKey, in: ReaderPreferences.booruDefaults) }

    /// Moves "Load Original Images" and "Reduce Image Data Further" to Image Quality: Original
    /// when the first was on, Low when only the second was, and the default otherwise. Runs
    /// whenever either old key is present, so a restored older backup is carried over too.
    static func migrate(_ defaults: UserDefaults) {
        let original = defaults.object(forKey: legacyOriginalKey), reduced = defaults.object(forKey: legacyReducedDataKey)
        guard original != nil || reduced != nil else { return }
        if defaults.string(forKey: viewerKey) == nil {
            if original as? Bool == true { defaults.set(Self.original.rawValue, forKey: viewerKey) }
            else if reduced as? Bool == true { defaults.set(Self.low.rawValue, forKey: viewerKey) }
        }
        defaults.removeObject(forKey: legacyOriginalKey)
        defaults.removeObject(forKey: legacyReducedDataKey)
    }
}

struct BooruTag: Identifiable, Hashable, Sendable {
    let name: String
    let count: Int
    let category: Int
    var isMetadata = false
    var id: String { name }
    var isArtist: Bool { category == 1 }
}

struct BooruPool: Identifiable, Hashable, Sendable {
    let id: Int64
    var name: String
    var count: Int
    var description: String = ""
    var hasKnownCount = false
}

struct BooruNote: Identifiable, Equatable, Sendable {
    let id: Int64
    let x: Double
    let y: Double
    let width: Double
    let height: Double
    let body: String
}

struct BooruBatch: Sendable {
    let posts: [BooruPost]
    let hasMore: Bool
    var goldRestrictedIDs: [Int64] = []
    var sourcePostCount: Int { posts.count + goldRestrictedIDs.count }
}

/// Missing media or a generic 403 never prove an account restriction or removal.
enum BooruPostAccessError: Error, Equatable, Sendable {
    case goldRequired, removed

    static func detect(_ data: Data, server: BooruServer) -> Self? {
        guard server.engine == .danbooru, data.count <= 12_000_000 else { return nil }
        let prefix = String(decoding: data.prefix(128), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard prefix.hasPrefix("{") || prefix.hasPrefix("<") || prefix.hasPrefix("you ") || prefix.hasPrefix("this ") else { return nil }
        if prefix.hasPrefix("{"), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return detect(object, server: server)
        }
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        for match in BooruHTML.matches("<meta\\b([^>]*)>", text) {
            let attributes = BooruHTML.attributes(match[1])
            if ["post-is-deleted", "post-is-banned"].contains(attributes["name"] ?? ""), attributes["content"] == "true" { return .removed }
        }
        // Danbooru renders the gate in its image container. A comment, tag,
        // navigation link or upgrade advertisement must not hide a usable post.
        for match in BooruHTML.matches("<(section|div)\\b([^>]*\\bclass\\s*=\\s*[\"'][^\"']*\\bimage-container\\b[^\"']*[\"'][^>]*)>(.*?)</\\1\\s*>", text) {
            let attributes = BooruHTML.attributes(match[2])
            let classes = (attributes["class"] ?? "").split(whereSeparator: \.isWhitespace)
            if classes.contains("image-container"), BooruHTML.matches("<(?:img|video|picture)\\b", match[3]).isEmpty,
               isGoldNotice(BooruHTML.plainText(match[3])) { return .goldRequired }
        }
        // Some image endpoints return a bare text error instead of JSON/HTML.
        if !text.contains("<"), isGoldNotice(text) { return .goldRequired }
        return nil
    }

    static func detect(_ row: [String: Any], server: BooruServer) -> Self? {
        guard server.engine == .danbooru else { return nil }
        if row["is_deleted"] as? Bool == true || row["is_banned"] as? Bool == true { return .removed }
        for key in ["message", "error", "reason"] {
            if let message = row[key] as? String, isGoldNotice(message) { return .goldRequired }
        }
        return nil
    }

    private static func isGoldNotice(_ text: String) -> Bool {
        let text = text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return text.range(of: #"\b(?:you (?:need|must have) (?:a )?gold account to (?:see|view) this (?:image|post)|this (?:image|post) requires (?:a )?gold account)\b"#, options: .regularExpression) != nil
    }
}

struct BooruCompletion: Equatable {
    let prefix: String
    let token: String
    let negative: Bool
    init?(_ text: String) {
        guard let last = text.last, !last.isWhitespace else { return nil }
        let start = text.lastIndex(where: \.isWhitespace).map { text.index(after: $0) } ?? text.startIndex
        prefix = String(text[..<start])
        let word = String(text[start...])
        negative = word.hasPrefix("-")
        token = String(negative ? word.dropFirst() : Substring(word)).lowercased()
        guard !token.isEmpty, !token.contains(":") else { return nil }
    }
    func inserting(_ name: String) -> String { prefix + (negative ? "-" : "") + name + " " }
}

/// Each line is an OR rule; space-separated terms within a line are ANDed.
/// A leading minus negates a term. Wildcards and rating: terms work offline too.
struct BooruBlacklist {
    let rules: [[String]]
    init(_ text: String) {
        rules = text.components(separatedBy: .newlines).map {
            $0.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        }.filter { !$0.isEmpty && !$0[0].hasPrefix("#") }
    }
    func contains(_ post: BooruPost) -> Bool {
        guard !rules.isEmpty else { return false }
        let tags = Set(post.tags.map { $0.lowercased() })
        return rules.contains { rule in
            rule.allSatisfy { term in
                let negative = term.hasPrefix("-")
                let value = negative ? String(term.dropFirst()) : term
                let matches: Bool
                if value.hasPrefix("rating:") {
                    matches = BooruRating.normalized(String(value.dropFirst(7))) == BooruRating.normalized(post.rating)
                } else if value.hasPrefix("artist:") {
                    matches = post.artists.contains { $0.lowercased() == String(value.dropFirst(7)) }
                } else if value.hasPrefix("id:") {
                    matches = String(post.postID) == String(value.dropFirst(3))
                } else if value.contains("*") {
                    let pattern = "^" + value.components(separatedBy: "*").map(NSRegularExpression.escapedPattern(for:)).joined(separator: ".*") + "$"
                    matches = tags.contains { $0.range(of: pattern, options: .regularExpression) != nil }
                } else { matches = tags.contains(value) }
                return negative ? !matches : matches
            }
        }
    }
}

enum BooruError: LocalizedError {
    case validationRequired, invalidServer, invalidResponse, authentication, rateLimited, unavailable(Int), unsupported, duplicateServer, storage
    var errorDescription: String? {
        switch self {
        case .validationRequired: return L10n.text("The server requested browser verification. Use Validate Client and complete the check, then retry.")
        case .invalidServer: return L10n.text("Enter an HTTPS server address without a query or credentials.")
        case .invalidResponse: return L10n.text("The server returned an unsupported response. Check the server type and address.")
        case .authentication: return L10n.text("This server requires access. Check your account and API key in Servers.")
        case .rateLimited: return L10n.text("The server is busy. Wait a moment before trying again.")
        case .unavailable(let status): return L10n.text("Server error (%@). Please try again.", String(status))
        case .unsupported: return L10n.text("This server does not expose this feature.")
        case .duplicateServer: return L10n.text("This server address is already configured.")
        case .storage: return L10n.text("Unable to save. Please try again.")
        }
    }
}

/// A folder belongs to one server, and holds only that server's images, or is global: shown
/// whichever servers are chosen, holding images of any of them.
struct BooruFolder: Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    var color: Int64
    var isSmart = false
    /// The server it belongs to; nil for a global folder.
    var serverID: String? = nil
    var isGlobal: Bool { serverID == nil }
    /// Each server's own Uncategorized, where its images land unless another folder is chosen.
    var isUncategorized: Bool { Self.isUncategorized(id) }
    static func isUncategorized(_ id: String) -> Bool { id == "unsorted" || id.hasPrefix(uncategorizedPrefix) }
    /// Kept from when each server had a folder of its own name, which is now its Uncategorized.
    static let uncategorizedPrefix = "site:"
    var plainName: String { isUncategorized ? L10n.text("Uncategorized") : isDownloads ? L10n.text("Downloads") : BooruServer.displayName(name) }
    /// Where downloaded images saved in no other folder are kept; global, so any server's fit.
    static let downloadsID = "downloads"
    var isDownloads: Bool { id == Self.downloadsID }
    var displayName: String { FolderRule.markedName(plainName, isSmart: isSmart) }
    /// Whether an image of a server may sit here.
    func holds(serverID: String) -> Bool { isGlobal || self.serverID == serverID }
}


extension BooruPost {
    func onServer(_ id: String) -> Self {
        Self(serverID: id, postID: postID, previewURL: previewURL, sampleURL: sampleURL, fileURL: fileURL, width: width, height: height, tags: tags, artists: artists, rating: rating, score: score, fileExtension: fileExtension, poolIDs: poolIDs, metadataTags: metadataTags, favoriteCount: favoriteCount, upvoteCount: upvoteCount, commentCount: commentCount, isDeleted: isDeleted, isBanned: isBanned)
    }
}

struct UnsupportedBooruSort: Error {}
extension PageJump {
    /// Image servers number their pages (`page`, or `pid` on Gelbooru's kinds; an offset on their
    /// public pages), so any page is one request a server, the one their own pager makes. Danbooru
    /// stops ordinary accounts at page 1,000. A pool's later pages start where the page before
    /// says, so a pool has no jump.
    static func booru(engines: [BooruEngine], pool: Bool) -> PageJump {
        guard !pool, !engines.isEmpty else { return .unavailable }
        return .numbered(lastPage: engines.contains(.danbooru) ? BooruClient.danbooruLastPage : nil)
    }
}

enum BooruSortValidation {
    private static func isSortRejection(_ error: Error) -> Bool {
        guard let error = error as? BooruError else { return false }
        switch error { case .unsupported, .unavailable(400), .unavailable(422): return true; default: return false }
    }
    static func posts(source: any BooruProviding, server: BooruServer, query: String, page: Int, sort: BooruSort) async throws -> BooruBatch {
        guard BooruSort.options(for: server.engine).contains(sort) else { throw UnsupportedBooruSort() }
        guard sort != .latest else { return try await source.posts(server: server, query: query, page: page) }
        let sorted: BooruBatch
        do { sorted = try await source.posts(server: server, query: sort.query(query, engine: server.engine), page: page) }
        catch {
            try Task.checkCancellation()
            guard isSortRejection(error) else { throw error }
            // A successful identical query without the sort operator establishes
            // that the rejected condition was the sort, not an offline server.
            if let baseline = try? await source.posts(server: server, query: query, page: page), baseline.sourcePostCount > 0 { throw UnsupportedBooruSort() }
            throw error
        }
        if sorted.sourcePostCount == 0 && page == 0 && !sort.restrictsPeriod {
            let baseline = try await source.posts(server: server, query: query, page: page)
            if baseline.sourcePostCount > 0 { throw UnsupportedBooruSort() }
        }
        let scores = sorted.posts.compactMap { sort.metric($0) }
        if scores.count == sorted.posts.count && Set(scores).count > 1 && zip(scores, scores.dropFirst()).contains(where: { $0 < $1 }) { throw UnsupportedBooruSort() }
        return sorted
    }
}

enum BooruRating {
    /// Each server names ratings its own way; this is the one-letter form the rating tag uses.
    static func normalized(_ value: String) -> String {
        switch value.lowercased() {
        case "g", "general", "safe": return "g"
        case "s", "sensitive": return "s"
        case "q", "questionable": return "q"
        case "e", "explicit": return "e"
        default: return value.lowercased()
        }
    }
}
