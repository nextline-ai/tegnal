import Foundation

enum ContentError: LocalizedError, Equatable {
    case invalidResponse, unsupportedFormat, tooLarge, unavailable(Int), invalidQuery, galleryNotFound, tooManySearchTerms(Int), signInRequired, imageLimit
    /// The website's bot check stopped the request; a browser has to pass it once.
    case verificationRequired
    /// The website stopped answering this network for a while.
    case temporarilyBlocked
    /// The website signed the account in but hasn't opened to it, as members-only catalogs do.
    case accessDenied

    var errorDescription: String? {
        switch self {
        case .invalidResponse: return L10n.text("Unable to read the response. Please try again shortly.")
        case .unsupportedFormat: return L10n.text("The service format has changed or this image is unsupported.")
        case .tooLarge: return L10n.text("The requested data is too large. Narrow your search.")
        case .galleryNotFound, .unavailable(404): return L10n.text("This work was removed or could not be found.")
        case .unavailable(403): return L10n.text("The image server declined the request. Try again shortly.")
        case .unavailable: return L10n.text("Unable to connect to the server. Try again shortly.")
        case .invalidQuery: return L10n.text("Check your search. Separate terms with spaces and join words within a tag with underscores.")
        case .tooManySearchTerms(let limit): return L10n.text("Use up to %@ search terms, including default and excluded tags.", String(limit))
        case .signInRequired: return L10n.text("This website shows works only to signed-in accounts. Sign in, then try again.")
        case .imageLimit: return L10n.text("This website’s image allowance for you has run out. Try again later.")
        case .verificationRequired: return L10n.text("This website asks to check that you’re not a bot. Open Validate Client, finish the check, then try again.")
        case .temporarilyBlocked: return L10n.text("This website has paused access from your network for a while. Try again later, or change networks.")
        case .accessDenied: return L10n.text("You’re signed in, but this website hasn’t opened to your account yet. It decides which accounts it lets in, and a new account may be let in about a week after it’s made. Check again later, or open works on another connected website.")
        }
    }

    /// The website says the work isn't there, as for one it deleted.
    static func isMissingWork(_ error: Error) -> Bool {
        switch error as? ContentError {
        case .galleryNotFound: return true
        case .unavailable(let status): return status == 404 || status == 410
        default: return false
        }
    }

    /// The website has stopped answering this device for now.
    static func refusesDevice(_ error: Error) -> Bool {
        guard let error = error as? ContentError else { return false }
        return [.temporarilyBlocked, .imageLimit, .accessDenied].contains(error)
    }

    /// Errors after which the same work may still open on another connected website.
    static func allowsOtherSite(_ error: Error) -> Bool {
        if let error = error as? ContentError {
            switch error {
            case .galleryNotFound, .signInRequired, .accessDenied, .imageLimit, .verificationRequired, .temporarilyBlocked, .unsupportedFormat, .invalidResponse: return true
            case .unavailable(let status): return [401, 403, 404, 410, 429, 451, 500, 502, 503, 504].contains(status)
            case .tooLarge, .invalidQuery, .tooManySearchTerms: return false
            }
        }
        if error is CancellationError { return false }
        if let error = error as? URLError {
            return [.cannotFindHost, .dnsLookupFailed, .cannotConnectToHost, .secureConnectionFailed, .networkConnectionLost,
                    .timedOut, .badServerResponse, .unsupportedURL].contains(error.code)
        }
        return false
    }

    static var initialConnectionHelp: String {
        L10n.text("Depending on the website and network, a VPN or HTTPS bypass may help or block connections. If it’s on, turn it off; if it’s off, turn it on, then try again.")
    }

    static func withConnectionHelp(_ message: String, for error: Error) -> String {
        guard let error = error as? URLError else { return message }
        switch error.code {
        case .secureConnectionFailed, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return message + "\n\n" + initialConnectionHelp
        default: return message
        }
    }

    static func message(_ error: Error) -> String {
        if let error = error as? ContentError { return error.localizedDescription }
        if let error = error as? URLError, error.code == .notConnectedToInternet {
            return L10n.text("Check your internet connection.")
        }
        return withConnectionHelp(L10n.text("Unable to load. Check your connection and try again."), for: error)
    }
}

struct GalleryPage: Codable, Sendable, Hashable {
    let hash: String
    let name: String
    let width: Int
    let height: Int
    let hasAVIF: Bool
    var imageURL: URL? = nil
    var thumbnailURL: URL? = nil
    var index: Int? = nil
    var sourceSite: String? = nil
}

/// One language of a work. Each language is a gallery with its own number.
struct GalleryVersion: Codable, Sendable, Hashable, Identifiable {
    let id: Int64
    let language: String
    let localName: String?
    var displayName: String { localName?.isEmpty == false ? localName! : language.capitalized }
}

struct NativeGallery: Codable, Identifiable, Sendable {
    let id: Int64
    let title: String
    let artists: [String]
    let language: String
    let type: String
    let tags: [String]
    let pages: [GalleryPage]
    /// Optional so works downloaded before these were read still decode.
    var versions: [GalleryVersion]? = nil
    var relatedIDs: [Int64]? = nil
    /// How many pages the work has, when a list knows it apart from `pages`: lists carry only a
    /// cover. Zero means a list row that did not say.
    var pageCount: Int? = nil
    /// The account that put the work up, on websites that say so.
    var uploader: String? = nil

    /// The page count worth showing on a card, if known.
    var displayedPageCount: Int? {
        if let pageCount { return pageCount > 0 ? pageCount : nil }
        return pages.isEmpty ? nil : pages.count
    }

    /// The other languages of this work, with the given language first.
    func otherVersions(preferring language: String) -> [GalleryVersion] {
        let others = (versions ?? []).filter { $0.id != id }
        return others.filter { $0.language == language } + others.filter { $0.language != language }
    }

    /// The version to offer someone who wants this language, unless this already is it.
    /// The work's language name ("korean") for a translation target code ("ko").
    static func workLanguage(forCode code: String) -> String {
        let base = Locale.Language(identifier: code).languageCode?.identifier ?? code
        switch base {
        case "ko": return "korean"
        case "ja": return "japanese"
        case "en": return "english"
        case "zh": return "chinese"
        default: return Locale(identifier: "en").localizedString(forLanguageCode: base)?.lowercased() ?? base
        }
    }

    /// An edition of this work in the translation target's language, where the website lists one. Such a work is read
    /// in that edition, not translated (cloud-translation.md).
    func edition(forTranslationTarget code: String) -> GalleryVersion? {
        let name = Self.workLanguage(forCode: code)
        guard language.lowercased() != name else { return nil }
        return (versions ?? []).first { $0.language.lowercased() == name }
    }

    func suggestedVersion(for language: String) -> GalleryVersion? {
        guard self.language.lowercased() != language.lowercased() else { return nil }
        return otherVersions(preferring: language).first { $0.language.lowercased() == language.lowercased() }
    }

    /// Default exclusions only reach searches, so works reached another way check them here.
    func isExcluded(by terms: String) -> Bool {
        func normal(_ text: String) -> String { text.lowercased().replacingOccurrences(of: "_", with: " ") }
        let labels = Set((tags + artists.map { "artist:" + $0 } + ["language:" + language, "type:" + type]).map(normal))
        let names = Set(labels.compactMap { $0.split(separator: ":", maxSplits: 1).last.map(String.init) })
        return terms.split { $0.isWhitespace || $0 == "," }.contains { token in
            let term = normal(String(token.drop { $0 == "-" }))
            guard !term.isEmpty else { return false }
            return term.contains(":") ? labels.contains(term) : names.contains(term) || normal(title).contains(term)
        }
    }

    static func parse(_ data: Data, id: Int64) throws -> NativeGallery {
        try Task.checkCancellation()
        guard id > 0, data.count <= 4_000_000, var text = String(data: data, encoding: .utf8) else {
            throw ContentError.invalidResponse
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = #"^var\s+galleryinfo\s*=\s*"#
        guard let match = text.range(of: prefix, options: .regularExpression) else { throw ContentError.unsupportedFormat }
        text.removeSubrange(match)
        if text.hasSuffix(";") { text.removeLast() }
        guard let jsonData = text.data(using: .utf8),
              let json = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            throw ContentError.invalidResponse
        }
        // A blocked work's own page shows its not-found page, but its reader and files still work, so it opens here.
        guard let files = json["files"] as? [[String: Any]], !files.isEmpty, files.count <= 10_000 else {
            throw ContentError.invalidResponse
        }
        let pages = try files.enumerated().map { index, file -> GalleryPage in
            if index % 32 == 0 { try Task.checkCancellation() }
            guard let hash = file["hash"] as? String,
                  validPageHash(hash),
                  let name = file["name"] as? String, !name.isEmpty else { throw ContentError.unsupportedFormat }
            return GalleryPage(hash: hash, name: name,
                               width: (file["width"] as? NSNumber)?.intValue ?? 0,
                               height: (file["height"] as? NSNumber)?.intValue ?? 0,
                               hasAVIF: (file["hasavif"] as? NSNumber)?.boolValue ?? false, index: index, sourceSite: MangaUrls.home)
        }
        try Task.checkCancellation()
        let japanese = (json["japanese_title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = japanese?.isEmpty == false ? japanese! : (json["title"] as? String ?? L10n.text("Work %@", String(describing: id)))
        return NativeGallery(id: id, title: decodeEntities(title),
                             artists: (json["artists"] as? [[String: Any]] ?? []).compactMap { $0["artist"] as? String },
                             language: json["language"] as? String ?? "", type: json["type"] as? String ?? "",
                             tags: Self.parseCredits(json) + Self.parseTags(json["tags"]), pages: pages,
                             versions: Self.parseVersions(json["languages"]), relatedIDs: Self.parseRelatedIDs(json["related"]))
    }

    static func parseVersions(_ value: Any?) -> [GalleryVersion] {
        var seen = Set<Int64>()
        return (value as? [[String: Any]] ?? []).compactMap { item in
            guard let id = galleryID(item["galleryid"]), let language = item["name"] as? String, !language.isEmpty,
                  seen.insert(id).inserted else { return nil }
            return GalleryVersion(id: id, language: language, localName: item["language_localname"] as? String)
        }
    }

    static func parseRelatedIDs(_ value: Any?) -> [Int64] {
        var seen = Set<Int64>()
        return Array((value as? [Any] ?? []).compactMap { galleryID($0) }.filter { seen.insert($0).inserted }.prefix(12))
    }

    private static func galleryID(_ value: Any?) -> Int64? {
        let id = (value as? NSNumber)?.int64Value ?? (value as? String).flatMap { Int64($0) }
        return id.flatMap { $0 > 0 ? $0 : nil }
    }

    private static func validPageHash(_ hash: String) -> Bool {
        let bytes = hash.utf8
        return bytes.count == 64 && bytes.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func parseTags(_ value: Any?) -> [String] {
        (value as? [[String: Any]] ?? []).flatMap { item -> [String] in
            guard let tag = item["tag"] as? String else { return [] }
            let namespaces = ["female", "male"].filter { flag(item[$0]) }
            return (namespaces.isEmpty ? ["tag"] : namespaces).map { $0 + ":" + tag }
        }
    }

    /// Groups, series and characters come in their own lists, so they read as namespaced tags.
    static func parseCredits(_ json: [String: Any]) -> [String] {
        [("groups", "group", "group"), ("parodys", "parody", "series"), ("characters", "character", "character")].flatMap { list, key, namespace in
            (json[list] as? [[String: Any]] ?? []).compactMap { $0[key] as? String }.filter { !$0.isEmpty }.map { namespace + ":" + $0 }
        }
    }

    private static func flag(_ value: Any?) -> Bool {
        if let number = value as? NSNumber { return number.boolValue }
        return ["1", "true"].contains((value as? String ?? "").lowercased())
    }

    private static let namedEntities = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " "]
    private static let entityRegex = try! NSRegularExpression(pattern: #"&(#x[0-9a-fA-F]+|#[0-9]+|[a-z]+);"#)

    static func decodeEntities(_ input: String) -> String {
        guard input.contains("&") else { return input }
        let source = input as NSString
        var result = input
        for match in entityRegex.matches(in: input, range: NSRange(location: 0, length: source.length)).reversed() {
            let token = source.substring(with: match.range(at: 1))
            var replacement = namedEntities[token]
            if token.hasPrefix("#") {
                let hex = token.hasPrefix("#x")
                if let code = UInt32(token.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10), let scalar = UnicodeScalar(code) {
                    replacement = String(scalar)
                }
            }
            if let replacement, let range = Range(match.range, in: result) { result.replaceSubrange(range, with: replacement) }
        }
        return result
    }
}

struct GalleryQuery: Hashable, Sendable {
    static let maximumSearchTerms = 64
    var language = "korean"
    var artist: String? = nil
    var text = ""
    var sort = GallerySort.latest
    var allowsLanguageExceptions = false
    /// What the person typed, once default and excluded tags join the text; nil while the text is all theirs.
    var typed: String? = nil

    func applyingDefaults(tags: String, excluded: String) -> Self {
        var result = self
        result.typed = typed ?? text
        let explicit = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let includes = tags.split(whereSeparator: \.isWhitespace).map(String.init)
        let excludes = excluded.split(whereSeparator: \.isWhitespace).map { "-" + $0.drop(while: { $0 == "-" }) }
        var seen = Set<String>()
        result.text = (explicit + includes + excludes).filter { seen.insert($0).inserted }.joined(separator: " ")
        return result
    }
}

extension GalleryQuery {
    /// Explore's default language: the reader's own language and Japanese together. Japanese works are the ones AI
    /// translation reads, so readers landing on the same list share each other's translations.
    static let recommended = "recommended"
    /// The languages `recommended` stands for, the reader's first.
    static var recommendedLanguages: [String] {
        L10n.contentLanguage == "japanese" ? ["japanese"] : [L10n.contentLanguage, "japanese"]
    }

    func inLanguage(_ language: String) -> Self {
        var copy = self
        copy.language = language
        return copy
    }

    /// One list page of `recommended`: an equal share of a page from each language at the same page number, taken in
    /// turn. Explore asks page by page, so each language is read in order.
    static func recommendedPage(_ query: GalleryQuery, offset: Int, count: Int, together: Bool = false,
                                list: @escaping @Sendable (GalleryQuery, Int, Int) async throws -> GalleryBatch) async throws -> GalleryBatch {
        let languages = recommendedLanguages
        guard languages.count > 1 else { return try await list(query.inLanguage(languages[0]), offset, count) }
        let share = (count + languages.count - 1) / languages.count
        let laneOffset = offset % count == 0 ? offset / count * share : offset / languages.count
        var batches: [GalleryBatch] = []
        if together {
            // Read side by side: the page takes as long as its slowest language, not all of them.
            batches = try await withThrowingTaskGroup(of: (Int, GalleryBatch).self) { group in
                for (index, language) in languages.enumerated() {
                    group.addTask { (index, try await list(query.inLanguage(language), laneOffset, share)) }
                }
                var read: [(Int, GalleryBatch)] = []
                for try await batch in group { read.append(batch) }
                return read.sorted { $0.0 < $1.0 }.map(\.1)
            }
        } else {
            for language in languages { batches.append(try await list(query.inLanguage(language), laneOffset, share)) }
        }
        var seen = Set<Int64>(), ids: [Int64] = []
        for index in 0..<(batches.map(\.ids.count).max() ?? 0) {
            for batch in batches where index < batch.ids.count && seen.insert(batch.ids[index]).inserted { ids.append(batch.ids[index]) }
        }
        return GalleryBatch(ids: ids, hasMore: batches.contains(where: \.hasMore))
    }

    /// Narrows to one category unless the search already names one or the site lacks it.
    func filtered(to category: String) -> Self {
        let terms = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard GalleryCategory.available.contains(category), !terms.contains(where: { $0.hasPrefix("type:") }) else { return self }
        var result = self
        result.text = (terms + ["type:" + category]).joined(separator: " ")
        return result
    }
}

extension GalleryQuery {
    /// The search in the connected kind of website's own words (see `SiteTerms`).
    func adapted(to backend: MangaUrls.Backend) -> Self {
        var result = self
        result.text = SiteTerms.adapt(text, for: backend, typed: Set((typed ?? text).split(whereSeparator: \.isWhitespace).map(String.init)))
        return result
    }
}

/// Each kind of comics website names tag fields and categories in its own words, while default and
/// excluded tags are kept for every website. A term is put in the connected kind's words, and one
/// it has no field or category for is left out, so a tag kept from one website never stops another
/// from loading. What the person typed is only put in the website's words: a field it lacks stays,
/// so the search says what to fix instead of quietly showing more. The app writes tags as series
/// and plain tags; the catalog kinds turn those into their parody and other on the way out.
enum SiteTerms {
    private static let shared: Set<String> = ["artist", "group", "series", "character", "tag", "type", "female", "male", "language"]
    /// Fields only the catalog kinds (keyed and document) sort by.
    private static let catalogOnly: Set<String> = ["cosplayer", "mixed", "reclass", "temp", "location"]
    private static let common: Set<String> = ["doujinshi", "manga", "artistcg", "gamecg", "imageset"]

    static func categories(_ backend: MangaUrls.Backend) -> Set<String> {
        switch backend {
        case .indexed: return common.union(["anime"])
        case .keyed: return common.union(["western", "non-h", "cosplay", "photo", "misc"])
        case .document, .paged: return common.union(["western", "non-h", "cosplay", "photo", "misc", "private"])
        }
    }

    /// The field a term names, in the app's words for that kind of website; nil when it has no such field.
    static func field(_ field: String, for backend: MangaUrls.Backend) -> String? {
        let name = field.lowercased()
        switch name {
        case "parody": return "series"
        case "other": return "tag"
        default: break
        }
        if shared.contains(name) { return name }
        guard catalogOnly.contains(name) else { return nil }
        // The indexed kind keeps what the catalogs call mixed among its plain tags.
        if backend == .indexed { return name == "mixed" ? "tag" : nil }
        return name
    }

    static func adapt(_ text: String, for backend: MangaUrls.Backend, typed: Set<String> = []) -> String {
        let terms = text.split(whereSeparator: \.isWhitespace).compactMap { token -> String? in
            let token = String(token)
            let isTyped = typed.contains(token)
            let excluded = token.hasPrefix("-")
            let body = excluded ? token.dropFirst() : token[...]
            guard let colon = body.firstIndex(of: ":") else { return token }
            let value = body[body.index(after: colon)...]
            // An empty value is the search's own mistake to report.
            guard !value.isEmpty else { return token }
            guard let name = field(String(body[..<colon]), for: backend) else { return isTyped ? token : nil }
            if name == "type", !isTyped, !categories(backend).contains(GalleryCategory.key(String(value))) { return nil }
            return (excluded ? "-" : "") + name + ":" + value
        }
        var seen = Set<String>()
        return terms.filter { seen.insert($0).inserted }.joined(separator: " ")
    }
}

/// Work categories as the comics protocols name them.
enum GalleryCategory {
    private static let common = ["doujinshi", "manga", "artistcg", "gamecg", "imageset"]
    /// What the connected site can filter by. Until its protocol is known, only categories every protocol has.
    static var available: [String] {
        guard MangaUrls.hasResolvedBackend else { return common }
        switch MangaUrls.backend {
        case .indexed: return common + ["anime"]
        case .paged: return common + ["western", "non-h", "cosplay", "photo", "misc", "private"]
        case .keyed, .document: return common + ["western", "non-h", "cosplay", "photo", "misc"]
        }
    }

    /// One spelling per category, whichever way a site or an imported catalog wrote it.
    static func key(_ type: String) -> String {
        type.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" }
    }

    static func title(_ type: String) -> String {
        switch key(type) {
        case "doujinshi": return L10n.text("Doujinshi")
        case "manga": return L10n.text("Manga")
        case "artistcg": return L10n.text("Artist CG")
        case "gamecg": return L10n.text("Game CG")
        case "imageset": return L10n.text("Image Set")
        case "anime": return L10n.text("Anime")
        case "western": return L10n.text("Western")
        case "non-h": return L10n.text("Non-H")
        case "cosplay": return L10n.text("Cosplay")
        case "photo": return L10n.text("Photo")
        case "misc": return L10n.text("Misc")
        case "private": return L10n.text("Private")
        default: return type.capitalized
        }
    }
}

/// Turns a work's related numbers into what is worth showing beside it.
enum RelatedWorks {
    static func load(for gallery: NativeGallery, source: any ContentProviding, hidden: Set<Int64>, excluded: String) async -> [Int64] {
        let related = gallery.relatedIDs ?? []
        let loaded = await withTaskGroup(of: (Int, NativeGallery?).self) { group in
            for (index, id) in related.enumerated() { group.addTask { (index, try? await source.gallery(id)) } }
            var results: [(Int, NativeGallery)] = []
            for await (index, work) in group { if let work { results.append((index, work)) } }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
        return select(loaded, for: gallery, hidden: hidden, excluded: excluded)
    }

    /// Keeps the site's order, drops other languages of works already shown,
    /// and prefers the language of the work being read.
    static func select(_ works: [NativeGallery], for gallery: NativeGallery, hidden: Set<Int64>, excluded: String) -> [Int64] {
        var seen = Set([gallery.id] + (gallery.versions ?? []).map(\.id))
        return works.compactMap { work in
            let family = Set([work.id] + (work.versions ?? []).map(\.id))
            guard seen.isDisjoint(with: family), !work.isExcluded(by: excluded) else { return nil }
            seen.formUnion(family)
            let shown = work.suggestedVersion(for: gallery.language)?.id ?? work.id
            return hidden.contains(work.id) || hidden.contains(shown) ? nil : shown
        }
    }
}

enum GallerySort: String, CaseIterable, Identifiable, Sendable {
    case latest, today, week, month, year
    /// Keyed catalogs rank all time too, in their toplists.
    case allTime
    /// What a signed-in account follows by its watched tags, newest first.
    case watched
    /// Keyed catalogs: the newest works readers rated four stars or more (the site's own minimum-rating
    /// search). Their rankings mix every language, so in one language this is the order nearest to popular.
    case rated
    /// Each website's own best popular list, full and pageable, worked out per website and language
    /// (`popularOrder`). Explore opens on it while Claude AI Translation is on. An older version reads
    /// the stored "popular" as an unknown value and opens on its default.
    case popular
    var id: String { rawValue }

    /// The orders the connected website lists in `language` (Explore's sort menu).
    static func available(language: String) -> [GallerySort] {
        guard MangaUrls.hasResolvedBackend else { return available(for: .indexed, language: language, features: [], signedIn: false) }
        return available(for: MangaUrls.backend, language: language, features: MangaUrls.keyedFeatures, signedIn: SiteAccount.isSignedIn)
    }
    /// The orders in every language.
    static var available: [GallerySort] { available(language: "all") }

    /// What each kind of website ranks itself (cloud-translation.md, Explore opening):
    /// - indexed catalogs keep a list file per ranking and language;
    /// - document catalogs rank by views among the works posted since a date, or of all time;
    /// - paged catalogs list newest first only;
    /// - keyed catalogs rank only across every language: today is the past day's toplist (the popular
    ///   page while the site links no toplists), plus the toplists it links to. In one language those
    ///   hold a work or two a page, so there the minimum-rating search stands in for them.
    /// Popular comes first on every website.
    static func available(for backend: MangaUrls.Backend, language: String, features: Set<MangaUrls.KeyedFeature>, signedIn: Bool) -> [GallerySort] {
        switch backend {
        case .paged: return [.popular, .latest]
        case .indexed: return [.popular, .latest, .today, .week, .month, .year]
        case .document: return [.popular, .latest, .today, .week, .month, .year, .allTime]
        case .keyed:
            var sorts: [GallerySort] = [.popular, .latest]
            if language == "all" {
                sorts += [.today, .rated]
                if features.contains(.toplist) { sorts += [.month, .year, .allTime] }
            } else {
                sorts.append(.rated)
            }
            if features.contains(.watched), signedIn { sorts.append(.watched) }
            return sorts
        }
    }

    /// A ranking by how much works are read or liked, rather than by when they came.
    var ranksPopularity: Bool { self != .latest && self != .watched }

    /// This order where the website has it; else, for a ranking, the website's nearest one (popular today, then the
    /// highly rated works), else the latest works. The sort menu shows what this gives, so it never names another order.
    func resolved(in available: [GallerySort]) -> GallerySort {
        let candidates: [GallerySort] = [self] + (ranksPopularity ? [.today, .rated] : []) + [.latest]
        return candidates.first(where: available.contains) ?? .latest
    }
    func resolved(language: String) -> GallerySort { resolved(in: Self.available(language: language)) }

    /// What Popular reads on a kind of website, in a language (cloud-translation.md, Popular):
    /// - indexed catalogs: their popular-today list files;
    /// - keyed catalogs: in every language the past day's toplist (`today`); in one language, or the
    ///   recommended pair, the highly rated search, since their rankings mix every language;
    /// - document catalogs: `popular` itself, which the catalog reads as today's views ranking, then the
    ///   week's, month's, year's and all time's, each without the works already shown, so a language
    ///   with few works posted today still fills a whole list;
    /// - paged catalogs: the latest works, their only order.
    static func popularOrder(for backend: MangaUrls.Backend, language: String) -> GallerySort {
        switch backend {
        case .indexed: return .today
        case .keyed: return language == "all" ? .today : .rated
        case .document: return .popular
        case .paged: return .latest
        }
    }

    /// The order a website is asked for: an order it lacks becomes its nearest one, and Popular what it
    /// means there.
    static func order(_ sort: GallerySort, for backend: MangaUrls.Backend, language: String) -> GallerySort {
        let resolved = sort.resolved(in: available(for: backend, language: language, features: MangaUrls.keyedFeatures, signedIn: SiteAccount.isSignedIn))
        return resolved == .popular ? popularOrder(for: backend, language: language) : resolved
    }

    /// A keyed catalog's toplist of the past day, which pages on where its popular page stops.
    static let yesterdayToplist = 15
    /// The toplist a keyed catalog keeps for this ranking.
    var toplist: Int? {
        switch self {
        case .month: return 13
        case .year: return 12
        case .allTime: return 11
        default: return nil
        }
    }
    var title: String {
        switch self {
        case .latest: return L10n.text("Latest")
        case .today: return L10n.text("Popular Today")
        case .week: return L10n.text("Popular This Week")
        case .month: return L10n.text("Popular This Month")
        case .year: return L10n.text("Popular This Year")
        case .allTime: return L10n.text("Popular of All Time")
        case .watched: return L10n.text("Watched Tags")
        case .rated: return L10n.text("Highly Rated, Newest")
        case .popular: return L10n.text("Popular")
        }
    }
}

/// Artists open in every language until a person picks one, and that choice stays.
enum ArtistBrowsing {
    static let preferenceKey = "manga.artistLanguage"
    static var language: String {
        get { ReaderPreferences.defaults.string(forKey: preferenceKey) ?? "all" }
        set { ReaderPreferences.defaults.set(newValue, forKey: preferenceKey) }
    }
    static func matches(_ query: String) -> Bool {
        let terms = query.split(whereSeparator: \.isWhitespace)
        return terms.count == 1 && terms[0].lowercased().hasPrefix("artist:")
    }
}

/// Opening a single tag, as from a work's tags, starts in the language chosen for tags, the way
/// an artist's works start in the language chosen for artists.
enum TagBrowsing {
    static let preferenceKey = "manga.tagLanguage"
    static var language: String {
        get { ReaderPreferences.defaults.string(forKey: preferenceKey) ?? "all" }
        set { ReaderPreferences.defaults.set(newValue, forKey: preferenceKey) }
    }
    /// One namespaced term that names a tag, not an artist, a language or a free word.
    static func matches(_ query: String) -> Bool {
        let terms = query.split(whereSeparator: \.isWhitespace)
        guard terms.count == 1, let colon = terms[0].firstIndex(of: ":") else { return false }
        let namespace = terms[0][..<colon].lowercased()
        return !namespace.isEmpty && !["artist", "language"].contains(namespace) && terms[0].index(after: colon) != terms[0].endIndex
    }
}

struct GalleryBatch: Sendable {
    let ids: [Int64]
    let hasMore: Bool
    /// How many works the whole list holds, when the website says.
    var total: Int? = nil
}

/// Whether Explore can go straight to a page of a list, decided by how the website itself pages it.
/// A jump costs at most the one request the website's own "page N" link makes, and never reads the
/// pages before it; a website that pages by a cursor offers nothing beyond scrolling on.
enum PageJump: Equatable, Sendable {
    /// The website numbers this list's pages. `lastPage` is set when it says how many there are or
    /// how far it lets anyone go.
    case numbered(lastPage: Int?)
    /// Paged by a cursor, merged from several lists, or one page only.
    case unavailable

    var isAvailable: Bool { self != .unavailable }
    var lastPage: Int? { if case .numbered(let last) = self { return last }; return nil }

    /// The page to go to for one asked for: within the list's pages, or nil when it has none to jump to.
    func page(_ requested: Int) -> Int? {
        guard isAvailable else { return nil }
        let page = max(1, requested)
        return lastPage.map { min(page, $0) } ?? page
    }

    /// The same list with what is known of its length: the lower of the two limits.
    func limited(toTotal total: Int?, pageSize: Int) -> PageJump {
        guard isAvailable, let total else { return self }
        let last = Self.lastPage(total: total, pageSize: pageSize)
        return .numbered(lastPage: lastPage.map { min($0, last) } ?? last)
    }

    /// Where page `page` starts in a list of `pageSize` a page.
    static func offset(page: Int, pageSize: Int) -> Int { max(0, page - 1) * max(1, pageSize) }
    /// The page the item at `offset` is on.
    static func page(offset: Int, pageSize: Int) -> Int { max(0, offset) / max(1, pageSize) + 1 }
    static func lastPage(total: Int, pageSize: Int) -> Int { max(1, (total + max(1, pageSize) - 1) / max(1, pageSize)) }

    /// Comics, by the kind of website (known from its structure, never its name):
    /// - indexed catalogs read a byte range of their list file, one request for any page, as their
    ///   pager does; a search is worked out once and its pages are slices of it. Their merge of a
    ///   language with visual collections in every language reads several lists from the start, so
    ///   it has no jump.
    /// - document catalogs take a starting offset in their list request, up to 5,000; the merge of
    ///   two lanes, as above, has none.
    /// - paged catalogs number their list pages and say how long a list is, so any page is one
    ///   request; rows they leave to the app to filter make pages uneven, so then there is no jump.
    /// - keyed catalogs page by a cursor (the last work shown), so a page number cannot be reached
    ///   without reading every page before it: no jump.
    static func comics(backend: MangaUrls.Backend, query: GalleryQuery, pageSize: Int) -> PageJump {
        let merges = query.language != "all" && query.allowsLanguageExceptions
        switch backend {
        case .keyed: return .unavailable
        case .paged:
            let filters = (try? PagedCatalogSource.request(query))?.filters ?? true
            return filters ? .unavailable : .numbered(lastPage: nil)
        case .document: return merges ? .unavailable : .numbered(lastPage: page(offset: DocumentCatalogSource.maximumOffset, pageSize: pageSize))
        case .indexed:
            let mergesIndex = merges && query.sort == .latest && query.artist == nil && query.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return mergesIndex ? .unavailable : .numbered(lastPage: nil)
        }
    }
}

protocol ContentProviding: Sendable {
    func suggestions(for token: String) async throws -> [TagSuggestion]
    func gallery(_ id: Int64) async throws -> NativeGallery
    func preview(_ id: Int64) async throws -> NativeGallery
    func list(_ query: GalleryQuery, offset: Int, count: Int) async throws -> GalleryBatch
    func image(_ page: GalleryPage, galleryID: Int64, thumbnail: Bool) async throws -> Data
    func cachedGallery(_ id: Int64) -> NativeGallery?
    func cachedPreview(_ id: Int64) -> NativeGallery?
    /// Whether this list can go straight to a page; see `PageJump`.
    func pageJump(for query: GalleryQuery, pageSize: Int) async -> PageJump
}

extension ContentProviding {
    func pageJump(for query: GalleryQuery, pageSize: Int) async -> PageJump { .unavailable }
    func cachedGallery(_ id: Int64) -> NativeGallery? { nil }
    func cachedPreview(_ id: Int64) -> NativeGallery? { cachedGallery(id) }
    /// What a list card shows: title, tags, cover and page count. Sources whose works are costly to
    /// open answer it more cheaply than `gallery`.
    func preview(_ id: Int64) async throws -> NativeGallery { try await gallery(id) }
}

enum ContentRoute: Hashable {
    case discoveredGallery(Int64, DiscoveryContext)
    case discoveredReader(Int64, Int, DiscoveryContext)
    case gallery(Int64)
    case reader(Int64, Int)
    case artist(String)
    case query(String)

    /// Rebuild saved native links after the configured server's protocol is known.
    static func configuredURL(_ url: URL) -> URL {
        let address: String
        switch initial(url.absoluteString) {
        case .reader(let id, let page): address = MangaUrls.readerUrl(for: id, page: page)
        case .gallery(let id): address = MangaUrls.galleryUrl(for: id)
        case .artist(let name): address = MangaUrls.artistAllUrl(for: name)
        default: return url
        }
        return URL(string: address) ?? url
    }

    static func initial(_ raw: String) -> ContentRoute? {
        guard let url = URL(string: raw), url.scheme == "https",
              !MangaUrls.configuredHost.isEmpty, url.host?.lowercased() == MangaUrls.configuredHost else { return nil }
        if url.path.hasPrefix("/g/"), let link = KeyedCatalogSource.links(in: url.path).first {
            GalleryKeys.shared.remember(link.id, key: link.key)
            return .gallery(link.id)
        }
        if url.path.hasPrefix("/mpv/"), let link = KeyedCatalogSource.viewerLinks(in: url.path).first {
            GalleryKeys.shared.remember(link.id, key: link.key)
            return .gallery(link.id)
        }
        if url.path.hasPrefix("/s/"), let link = KeyedCatalogSource.pageLinks(in: url.path).first {
            return .reader(link.id, link.page)
        }
        // The site's own search form writes spaces as plus signs.
        if let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQueryItems?.first(where: { $0.name == "f_search" })?.value,
           let search = raw.replacingOccurrences(of: "+", with: "%20").removingPercentEncoding {
            return keyedSearch(search)
        }
        // A paged catalog's links search by path, with the words spaced as tags read.
        if url.path.hasPrefix("/search/") {
            var path = String(url.path(percentEncoded: true).dropFirst("/search/".count))
            // Shared links may come encoded twice.
            for _ in 0..<2 { path = path.removingPercentEncoding ?? path }
            let search = path.split(separator: "|").map { $0.replacingOccurrences(of: " ", with: "_") }.joined(separator: " ")
            if !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .query(search) }
        }
        if let id = GalleryIDParser.parse(raw).first {
            if url.path.hasPrefix("/reader/") || (url.path.hasPrefix("/r/") && url.fragment != nil) {
                return .reader(id, max(1, Int(url.fragment ?? "1") ?? 1))
            }
            return .gallery(id)
        }
        if let search = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "search" })?.value,
           !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .query(search)
        }
        if url.path.hasPrefix("/artist/"), url.lastPathComponent.hasSuffix("-all.html") {
            return .artist(String(url.lastPathComponent.dropLast("-all.html".count)))
        }
        return nil
    }

    /// Reads a keyed catalog's own search back into the app's tag spelling.
    private static func keyedSearch(_ search: String) -> ContentRoute? {
        let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("gid:"), let id = Int64(text.dropFirst(4)), id > 0 { return .gallery(id) }
        let words = tokens(text).map { token -> String in
            var word = token.hasSuffix("$") ? String(token.dropLast()) : token
            let excluded = word.hasPrefix("-")
            if excluded { word.removeFirst() }
            if word.hasPrefix("parody:") { word = "series:" + word.dropFirst(7) }
            if word.hasPrefix("other:") { word = "tag:" + word.dropFirst(6) }
            return (excluded ? "-" : "") + word.replacingOccurrences(of: " ", with: "_")
        }.filter { !$0.isEmpty }
        return words.isEmpty ? nil : .query(words.joined(separator: " "))
    }

    /// Splits on spaces outside quotes, dropping the quotes.
    private static func tokens(_ text: String) -> [String] {
        var result: [String] = [], current = "", quoted = false
        for character in text {
            if character == "\"" { quoted.toggle(); continue }
            if character == " " && !quoted {
                if !current.isEmpty { result.append(current) }
                current = ""
            } else { current.append(character) }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}


extension ContentProviding {
    func suggestions(for token: String) async throws -> [TagSuggestion] { [] }
}

struct TagSuggestion: Identifiable, Equatable, Sendable {
    let namespace: String
    let name: String
    let count: Int?
    /// The words a translation add-on shows for the tag.
    var words: String? = nil
    var id: String { token }
    var token: String { namespace + ":" + name.replacingOccurrences(of: " ", with: "_") }
    static let namespaces: Set<String> = ["female", "male", "tag", "artist", "group", "series", "character", "language", "type"]
    static func parse(_ data: Data) throws -> [Self] {
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[Any]], rows.count <= 100 else { throw ContentError.invalidResponse }
        var seen = Set<String>()
        return rows.compactMap { row in
            guard row.count == 3, let name = row[0] as? String, !name.isEmpty, name.count <= 120,
                  name.rangeOfCharacter(from: .newlines) == nil,
                  let count = row[1] as? Int, count >= 0, let namespace = row[2] as? String,
                  namespaces.contains(namespace) else { return nil }
            let item = Self(namespace: namespace, name: name, count: count)
            return seen.insert(item.id).inserted ? item : nil
        }
    }
}

struct TagCompletionContext: Equatable {
    let prefix: String
    let excluded: Bool
    let token: String
    init?(_ input: String) {
        guard !input.isEmpty, input.last?.isWhitespace == false,
              let tail = input.split(whereSeparator: \.isWhitespace).last else { return nil }
        prefix = String(input.dropLast(tail.count))
        excluded = tail.hasPrefix("-")
        token = String(excluded ? tail.dropFirst() : tail[...]).lowercased()
        let pieces = token.split(separator: ":", omittingEmptySubsequences: false)
        guard pieces.count <= 2, token.count <= 120,
              pieces.count == 1 || TagSuggestion.namespaces.contains(String(pieces[0])),
              let term = pieces.last, term.count >= 2, term.count <= 64,
              !term.allSatisfy({ $0.isNumber }), !term.contains("/"), !term.contains("\"") else { return nil }
    }
    func inserting(_ suggestion: TagSuggestion) -> String { prefix + (excluded ? "-" : "") + suggestion.token + " " }
}
