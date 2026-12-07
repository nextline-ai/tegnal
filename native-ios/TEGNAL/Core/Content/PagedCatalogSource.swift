import Foundation
import CryptoKit

/// A numbered catalog behind a script-built website: its interface lists works a page at a time
/// (`list/N`), takes a search as a posted list of terms, and describes one work (`gallery/N`); a
/// second endpoint the website's bundle names gives a work's page images. Only endpoint shapes and
/// response fields identify this protocol.
actor PagedCatalogSource {
    /// Works on one page of the website's lists.
    nonisolated static let pageSize = 15
    private let transport: ContentTransport
    private var site = ""
    private struct Feed {
        var ids: [Int64] = []
        var nextPage: Int
        var skip: Int
        var more = true
        var total: Int?
        let offset: Int
        let created = Date()
    }
    private var feeds: [GalleryQuery: Feed] = [:]
    private var documents: [Int64: (NativeGallery, Date)] = [:]
    private final class Preview {
        let gallery: NativeGallery
        init(_ gallery: NativeGallery) { self.gallery = gallery }
    }
    private nonisolated(unsafe) let previews = NSCache<NSString, Preview>()

    init(transport: ContentTransport) {
        self.transport = transport
        previews.countLimit = 512
    }

    nonisolated func cachedPreview(_ id: Int64) -> NativeGallery? {
        previews.object(forKey: "\(MangaUrls.home)#\(id)" as NSString)?.gallery
    }

    private func prepare(_ requestedSite: String) throws {
        guard requestedSite == MangaUrls.home else { throw CancellationError() }
        if site != requestedSite {
            site = requestedSite
            feeds.removeAll(); documents.removeAll(); previews.removeAllObjects()
        }
    }

    private nonisolated static var interface: URL? {
        let host = MangaUrls.dataHost
        return host.isEmpty ? nil : URL(string: "https://\(host)/")
    }

    // MARK: Lists

    func list(_ query: GalleryQuery, offset: Int, count: Int, site: String) async throws -> GalleryBatch {
        try prepare(site)
        let request = try Self.request(query)
        var feed = feeds[query] ?? Self.feed(at: offset)
        if offset < feed.offset || offset > feed.offset + feed.ids.count || Date().timeIntervalSince(feed.created) > 300 {
            feed = Self.feed(at: offset)
        }
        let target = offset - feed.offset + count
        var requests = 0
        while feed.ids.count < target && feed.more {
            try Task.checkCancellation()
            // Heavy local filters show what was found rather than reading on and on.
            guard requests < 8 else { break }
            let (rows, total) = try await page(request.terms, page: feed.nextPage)
            try prepare(site)
            if !request.filters { feed.total = total }
            var seen = Set(feed.ids)
            for (index, row) in rows.enumerated() {
                guard let id = (row["id"] as? NSNumber)?.int64Value, id > 0 else { throw ContentError.invalidResponse }
                if index < feed.skip { continue }
                if let preview = Self.preview(row, site: site) {
                    previews.setObject(Preview(preview), forKey: "\(site)#\(id)" as NSString)
                    if request.excludes(preview, row: row) { continue }
                }
                if seen.insert(id).inserted { feed.ids.append(id) }
            }
            feed.skip = 0
            feed.nextPage += 1
            feed.more = !rows.isEmpty && (feed.nextPage - 1) * Self.pageSize < (total ?? Int.max)
            requests += 1
        }
        try prepare(site)
        if feeds.count >= 16, feeds[query] == nil, let oldest = feeds.min(by: { $0.value.created < $1.value.created })?.key { feeds[oldest] = nil }
        feeds[query] = feed
        let start = offset - feed.offset
        return GalleryBatch(ids: Array(feed.ids.dropFirst(start).prefix(count)), hasMore: feed.more || feed.ids.count > start + count, total: feed.total)
    }

    private static func feed(at offset: Int) -> Feed {
        Feed(nextPage: offset / pageSize + 1, skip: offset % pageSize, offset: offset)
    }

    /// One page of the website's list, or of a search when there are terms.
    private func page(_ terms: [String], page: Int) async throws -> ([[String: Any]], Int?) {
        guard let base = Self.interface else { throw ContentError.invalidResponse }
        let data: Data
        if terms.isEmpty {
            guard let url = URL(string: "list/\(page)", relativeTo: base)?.absoluteURL else { throw ContentError.invalidQuery }
            (data, _) = try await transport.get(url, limit: 2_000_000)
        } else {
            guard let url = URL(string: "search", relativeTo: base)?.absoluteURL else { throw ContentError.invalidQuery }
            let body = try JSONSerialization.data(withJSONObject: ["search": terms, "paging": page] as [String: Any])
            (data, _) = try await transport.post(url, body: body, contentType: "application/json", limit: 2_000_000)
        }
        return try Self.parseList(data)
    }

    nonisolated static func parseList(_ data: Data) throws -> ([[String: Any]], Int?) {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["list"] as? [[String: Any]], rows.count <= 100 else { throw ContentError.invalidResponse }
        return (rows, (object["count"] as? NSNumber)?.intValue)
    }

    /// What is asked of the website, and what is checked on the rows it returns: the website reads
    /// every term as required, so exclusions, several categories at once and languages stay here.
    struct Request {
        var terms: [String] = []
        var excluded = ""
        var types: Set<String>?
        var language: String?
        var allowsVisualLanguages = false
        /// Whether rows are left out here, so the website's count and page numbers no longer hold.
        /// A language is not counted: these catalogs carry one, and checking it rarely leaves a row out.
        var filters: Bool { !excluded.isEmpty || types != nil }

        func excludes(_ work: NativeGallery, row: [String: Any]) -> Bool {
            if !excluded.isEmpty, work.isExcluded(by: excluded) { return true }
            if let types, !types.contains(work.type) { return true }
            if let language, !work.language.isEmpty, work.language != language {
                return !(allowsVisualLanguages && PagedCatalogSource.visualTypes.contains(work.type))
            }
            return false
        }
    }

    nonisolated static let visualTypes: Set<String> = ["artistcg", "gamecg", "imageset"]

    nonisolated static func request(_ query: GalleryQuery) throws -> Request {
        var request = Request()
        let tokens = query.text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard tokens.count <= GalleryQuery.maximumSearchTerms else { throw ContentError.tooManySearchTerms(GalleryQuery.maximumSearchTerms) }
        var included: [String] = [], removed: Set<String> = []
        var excluded: [String] = []
        for token in tokens {
            if token.hasPrefix("-type:") { removed.insert(remoteType(String(token.dropFirst(6)))); continue }
            if token.hasPrefix("-") { excluded.append(token); continue }
            if token.hasPrefix("type:") { included.append(remoteType(String(token.dropFirst(5)))); continue }
            request.terms.append(remoteTerm(token))
        }
        if let artist = query.artist { request.terms.append("artist:" + artist.replacingOccurrences(of: "_", with: " ")) }
        request.excluded = excluded.joined(separator: " ")
        // One category is asked of the website; several, or some left out, are checked on the rows.
        if included.count == 1, removed.isEmpty {
            request.terms.append("type:" + included[0])
        } else if !included.isEmpty || !removed.isEmpty {
            let base = included.isEmpty ? Set(categoryNames.values) : Set(included)
            request.types = Set(base.subtracting(removed).map(localType))
        }
        // Recommended reads the whole list: these catalogs carry one language, so it is the one worth reading here, and
        // asking for another would leave the list empty.
        if query.language != "all", query.language != GalleryQuery.recommended {
            request.language = query.language
            request.allowsVisualLanguages = query.allowsLanguageExceptions
        }
        return request
    }

    /// The website writes values with spaces, as tags read; searches in the app join words with `_`.
    nonisolated static func remoteTerm(_ term: String) -> String {
        let value = term.replacingOccurrences(of: "_", with: " ")
        if value.hasPrefix("parody:") { return "series:" + value.dropFirst(7) }
        if value.hasPrefix("other:") { return "tag:" + value.dropFirst(6) }
        return value
    }

    nonisolated static let categoryNames = [1: "doujinshi", 2: "manga", 3: "artistcg", 4: "gamecg", 5: "western",
                                           6: "imageset", 7: "nonh", 8: "cosplay", 9: "asianporn", 10: "misc", 11: "private"]
    private nonisolated static func remoteType(_ name: String) -> String {
        switch GalleryCategory.key(name) {
        case "non-h", "nonh": return "nonh"
        case "photo": return "asianporn"
        case let key: return key
        }
    }
    private nonisolated static func localType(_ name: String) -> String {
        name == "nonh" ? "non-h" : name == "asianporn" ? "photo" : name
    }

    // MARK: Works

    func gallery(_ id: Int64, site: String, force: Bool = false) async throws -> NativeGallery {
        try prepare(site)
        if !force, let cached = documents[id], Date().timeIntervalSince(cached.1) < 180 { return cached.0 }
        guard id > 0, let base = Self.interface, let info = URL(string: "gallery/\(id)", relativeTo: base)?.absoluteURL,
              let pagesURL = Self.pagesURL(id) else { throw ContentError.invalidQuery }
        async let details = transport.get(info, limit: 400_000)
        async let files = transport.get(pagesURL, limit: 4_000_000, galleryID: id)
        let (infoData, _) = try await details
        let (filesData, _) = try await files
        try Task.checkCancellation()
        try prepare(site)
        let gallery = try Self.parseGallery(info: infoData, files: filesData, id: id, site: site)
        MangaUrls.registerMedia(gallery.pages.flatMap { [$0.imageURL, $0.thumbnailURL].compactMap { $0 } }, site: site)
        if documents.count >= 128, let oldest = documents.min(by: { $0.value.1 < $1.value.1 })?.key { documents[oldest] = nil }
        documents[id] = (gallery, Date())
        return gallery
    }

    /// The address of a work's page list: what the website's bundle names, followed by the number.
    nonisolated static func pagesURL(_ id: Int64) -> URL? {
        guard let prefix = MangaUrls.preferences.string(forKey: "manga.resolved_api"), !prefix.isEmpty else { return nil }
        return URL(string: prefix + String(id))
    }

    nonisolated static func parseGallery(info: Data, files: Data, id: Int64, site: String, previewBase: String? = previewBase) throws -> NativeGallery {
        guard let object = try JSONSerialization.jsonObject(with: info) as? [String: Any] else { throw ContentError.invalidResponse }
        // A number the website lacks comes back as an empty work numbered 0.
        guard (object["id"] as? NSNumber)?.int64Value == id else { throw ContentError.unavailable(404) }
        guard let rows = try JSONSerialization.jsonObject(with: files) as? [[String: Any]], !rows.isEmpty, rows.count <= 10_000 else {
            throw ContentError.unavailable(404)
        }
        let cover = previewBase.flatMap { coverURL(id, base: $0) }
        let pages = try rows.enumerated().map { index, file -> GalleryPage in
            try Task.checkCancellation()
            guard let value = file["url"] as? String, let url = URL(string: value), DocumentCatalogSource.safeMediaURL(url) else { throw ContentError.unsupportedFormat }
            let name = file["name"] as? String ?? "\(index + 1)"
            let hash = SHA256.hash(data: Data((site + "#\(id):\(index):\(name)").utf8)).map { String(format: "%02x", $0) }.joined()
            // The website keeps a small picture of the cover only; other pages show at reading size.
            return GalleryPage(hash: hash, name: name, width: (file["width"] as? NSNumber)?.intValue ?? 0,
                               height: (file["height"] as? NSNumber)?.intValue ?? 0, hasAVIF: false,
                               imageURL: url, thumbnailURL: index == 0 ? (cover ?? url) : url, index: index, sourceSite: site)
        }
        return metadata(object, id: id, pages: pages)
    }

    func image(_ page: GalleryPage, galleryID: Int64, thumbnail: Bool, site: String) async throws -> Data {
        try prepare(site)
        var current = page
        if let cached = documents[galleryID]?.0, let index = page.index, cached.pages.indices.contains(index) {
            current = cached.pages[index]
        }
        for attempt in 0..<2 {
            let candidate = thumbnail ? current.thumbnailURL : current.imageURL
            // A list's cover needs no work page; a page whose signed address ran out is asked for again.
            let isCover = current.name == "preview"
            if !isCover, attempt > 0 || current.sourceSite != site || candidate.map(DocumentCatalogSource.expired) != false {
                let document = try await gallery(galleryID, site: site, force: true)
                guard let index = page.index, document.pages.indices.contains(index) else { throw ContentError.invalidResponse }
                current = document.pages[index]
            }
            guard let url = thumbnail ? current.thumbnailURL : current.imageURL else { throw ContentError.invalidResponse }
            do {
                let (data, response) = try await transport.get(url, limit: thumbnail ? 4_000_000 : 24_000_000, galleryID: galleryID)
                try prepare(site)
                guard response.mimeType?.hasPrefix("image/") == true, data.count > 32 else { throw ContentError.unsupportedFormat }
                return data
            } catch ContentError.unavailable(let status) where attempt == 0 && !isCover && [403, 404, 410].contains(status) {
                continue
            }
        }
        throw ContentError.invalidResponse
    }

    // MARK: Account

    /// The cookie the website's pages keep the signed-in account's token in.
    nonisolated static let tokenCookie = "token"

    /// The token to send to a paged catalog's interface, for the account signed in on its pages.
    nonisolated static func accountToken(for url: URL) -> String? {
        guard MangaUrls.hasResolvedBackend, MangaUrls.backend == .paged, let host = url.host?.lowercased(),
              host == MangaUrls.dataHost.lowercased() else { return nil }
        let token = SiteAccount.cookies(forSite: MangaUrls.configuredHost)[tokenCookie]?.removingPercentEncoding ?? ""
        return token.isEmpty ? nil : token
    }

    /// One saved entry of the account: a work, or a search the website keeps for it.
    struct Bookmark: Equatable, Sendable {
        let id: Int64
        let work: Int64?
        let search: String?
    }

    /// The account's bookmarks by work, to take one out again by its own number.
    private var bookmarkIDs: [Int64: Int64] = [:]

    /// Every bookmark of the signed-in account, page by page as the website lists them.
    func bookmarks(site: String) async throws -> [Bookmark] { try await readBookmarks(site: site).bookmarks }

    /// The bookmarks, and whether every page was read: an empty page before the website's count, or
    /// the page limit, leaves the rest unread.
    private func readBookmarks(site: String) async throws -> (bookmarks: [Bookmark], complete: Bool) {
        try prepare(site)
        guard let base = Self.interface, Self.accountToken(for: base) != nil else { throw ContentError.signInRequired }
        var all: [Bookmark] = [], page = 1, total = Int.max, complete = true
        while (page - 1) * Self.pageSize < total {
            guard page <= 2000 else { complete = false; break }
            try Task.checkCancellation()
            guard let url = URL(string: "bookmark/\(page)", relativeTo: base)?.absoluteURL else { throw ContentError.invalidQuery }
            let body = try JSONSerialization.data(withJSONObject: ["paging": page])
            let (data, _) = try await transport.post(url, body: body, contentType: "application/json", limit: 2_000_000)
            try prepare(site)
            let (rows, count) = try Self.parseBookmarks(data)
            all += rows
            total = count ?? (rows.isEmpty ? 0 : Int.max)
            if rows.isEmpty {
                // An empty page before the count the website gave stops the read short of it.
                if let count, (page - 1) * Self.pageSize < count { complete = false }
                break
            }
            page += 1
        }
        bookmarkIDs = Dictionary(all.compactMap { bookmark in bookmark.work.map { ($0, bookmark.id) } }, uniquingKeysWith: { first, _ in first })
        return (all, complete)
    }

    /// A page of bookmarks. A reply with only a message means the website no longer knows the account.
    nonisolated static func parseBookmarks(_ data: Data) throws -> ([Bookmark], Int?) {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ContentError.invalidResponse }
        guard let rows = object["list"] as? [[String: Any]] else {
            if object["errorMsg"] != nil { throw ContentError.signInRequired }
            throw ContentError.invalidResponse
        }
        let bookmarks = rows.compactMap { row -> Bookmark? in
            guard let id = (row["id"] as? NSNumber)?.int64Value else { return nil }
            let work = (row["galleryid"] as? NSNumber)?.int64Value ?? (row["galleryid"] as? String).flatMap { Int64($0) }
            let search = (row["search"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let work, work > 0 { return Bookmark(id: id, work: work, search: nil) }
            guard let search, !search.isEmpty else { return nil }
            return Bookmark(id: id, work: nil, search: search)
        }
        return (bookmarks, (object["count"] as? NSNumber)?.intValue)
    }

    /// A bookmarked search in the app's spelling: terms joined by spaces, words inside a term by `_`.
    nonisolated static func localSearch(_ search: String) -> String {
        search.split(separator: "|").map { term in
            var value = term.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "_")
            if value.hasPrefix("parody:") { value = "series:" + value.dropFirst(7) }
            return value
        }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// The account's bookmarks as one list of favorites.
    func favoriteLists(site: String) async throws -> AccountFavorites {
        let (bookmarks, complete) = try await readBookmarks(site: site)
        var favorites = Self.favorites(bookmarks.compactMap(\.work))
        favorites.complete = complete
        var seen = Set<String>()
        favorites.searches = bookmarks.compactMap { $0.search.map(Self.localSearch) }.filter { !$0.isEmpty && seen.insert($0).inserted }
        return favorites
    }

    /// The single list a paged catalog keeps; its number names it in the app's folders.
    nonisolated static let bookmarkList = 1

    nonisolated static func favorites(_ works: [Int64]) -> AccountFavorites {
        AccountFavorites(categories: [FavoriteCategory(id: bookmarkList, name: L10n.text("Bookmarks"), count: Set(works).count)],
                         members: Dictionary(works.map { ($0, Set([bookmarkList])) }, uniquingKeysWith: { first, _ in first }),
                         exclusive: false)
    }

    /// Bookmarks a work, or takes its bookmark out, as the website's own buttons do.
    func setFavorite(_ id: Int64, adds: Bool, site: String) async throws {
        try prepare(site)
        guard id > 0, let base = Self.interface else { throw ContentError.invalidQuery }
        guard Self.accountToken(for: base) != nil else { throw ContentError.signInRequired }
        let url: URL, body: Data, method: String
        if adds {
            guard let add = URL(string: "bookmark/add", relativeTo: base)?.absoluteURL else { throw ContentError.invalidQuery }
            url = add; body = try JSONSerialization.data(withJSONObject: ["galleryid": id]); method = "POST"
        } else {
            if bookmarkIDs[id] == nil { _ = try await bookmarks(site: site) }
            // Nothing to take out: the website no longer has it bookmarked.
            guard let bookmark = bookmarkIDs[id], let remove = URL(string: "bookmark/\(bookmark)", relativeTo: base)?.absoluteURL else { return }
            url = remove; body = Data("{}".utf8); method = "DELETE"
        }
        let (data, _) = try await transport.post(url, body: body, contentType: "application/json", limit: 200_000, method: method)
        try prepare(site)
        guard let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ContentError.invalidResponse }
        if answer["result"] as? String == "ok" {
            if !adds { bookmarkIDs[id] = nil }
            return
        }
        // Adding a work already bookmarked is refused with a message; the work is bookmarked either way.
        if adds, answer["errorMsg"] != nil, Self.accountToken(for: base) != nil, (try? await bookmarks(site: site))?.contains(where: { $0.work == id }) == true { return }
        throw answer["errorMsg"] != nil && !adds ? ContentError.unavailable(422) : ContentError.signInRequired
    }

    // MARK: Notice

    /// The notice a paged catalog pins above its pages, where it points visitors to another website.
    struct Notice: Equatable, Sendable {
        let title: String
        let text: String
        /// The website the notice points to: its first link, as an address the app can connect.
        let link: URL
        var host: String { link.host ?? link.absoluteString }
    }

    private var notices: [String: Notice?] = [:]

    /// The pinned notice, read once per website. Nothing when it can't be read as one, so a
    /// changed notice simply shows nothing.
    func notice(site: String) async -> Notice? {
        if let known = notices[site] { return known }
        guard (try? prepare(site)) != nil, let base = Self.interface,
              let url = URL(string: "notice", relativeTo: base)?.absoluteURL else { return nil }
        guard let (data, _) = try? await transport.get(url, limit: 500_000) else { return nil }
        let notice = Self.parseNotice(data, besides: URL(string: site)?.host)
        notices[site] = notice
        return notice
    }

    /// A notice reply: `result` "ok" and `data` with a `title` and an HTML `memo` that links,
    /// over https, to a website other than [besides].
    nonisolated static func parseNotice(_ data: Data, besides host: String?) -> Notice? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], object["result"] as? String == "ok",
              let body = object["data"] as? [String: Any],
              let title = (body["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
              let memo = body["memo"] as? String else { return nil }
        let text = plainText(memo)
        guard !text.isEmpty, let link = firstLink(in: memo, besides: host) else { return nil }
        return Notice(title: title, text: text, link: link)
    }

    /// The first https link of an HTML fragment, as the website's home address.
    nonisolated static func firstLink(in html: String, besides other: String?) -> URL? {
        let pattern = #"<a\b[^>]*\bhref\s*=\s*["']([^"']+)["']"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let own = other.map { SiteClearance.domain(of: $0.lowercased()) }
        for match in regex.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let range = Range(match.range(at: 1), in: html) else { continue }
            let value = decodeEntities(String(html[range])).trimmingCharacters(in: .whitespaces)
            guard let url = URL(string: value), url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
                  host.contains("."), !host.allSatisfy({ $0.isNumber || $0 == "." }),
                  own == nil || SiteClearance.domain(of: host) != own else { continue }
            return URL(string: "https://\(host)/")
        }
        return nil
    }

    /// An HTML fragment as text: paragraphs and line breaks kept, tags dropped.
    nonisolated static func plainText(_ html: String) -> String {
        var text = html.replacingOccurrences(of: #"(?i)<br\s*/?>"#, with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?i)</(p|div|li|h[1-6])>"#, with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        text = decodeEntities(text)
        let lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        var kept: [String] = []
        for line in lines where !(line.isEmpty && (kept.last?.isEmpty ?? true)) { kept.append(line) }
        return kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func decodeEntities(_ text: String) -> String {
        var value = text
        for (entity, character) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'")] {
            value = value.replacingOccurrences(of: entity, with: character)
        }
        if let regex = try? NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]+);") {
            for match in regex.matches(in: value, range: NSRange(value.startIndex..., in: value)).reversed() {
                guard let whole = Range(match.range, in: value), let digits = Range(match.range(at: 2), in: value) else { continue }
                let hex = match.range(at: 1).length > 0
                if let code = UInt32(value[digits], radix: hex ? 16 : 10), let scalar = Unicode.Scalar(code) {
                    value.replaceSubrange(whole, with: String(Character(scalar)))
                }
            }
        }
        return value.replacingOccurrences(of: "&amp;", with: "&")
    }

    // MARK: Rows

    nonisolated static var previewBase: String? { MangaUrls.preferences.string(forKey: "manga.resolved_preview_base") }

    /// A cover lives at the number split in thousands: 4374246 is 4/374/246.
    nonisolated static func coverURL(_ id: Int64, base: String) -> URL? {
        guard id > 0, let url = URL(string: "\(base)/\(id / 1_000_000)/\((id % 1_000_000) / 1000)/\(id % 1000)"),
              DocumentCatalogSource.safeMediaURL(url) else { return nil }
        return url
    }

    nonisolated static func preview(_ object: [String: Any], site: String, base: String? = previewBase) -> NativeGallery? {
        guard let id = (object["id"] as? NSNumber)?.int64Value, id > 0 else { return nil }
        var pages: [GalleryPage] = []
        if let base, let url = coverURL(id, base: base) {
            let hash = SHA256.hash(data: Data((site + "#preview:\(id)").utf8)).map { String(format: "%02x", $0) }.joined()
            pages = [GalleryPage(hash: hash, name: "preview", width: 0, height: 0, hasAVIF: false,
                                 imageURL: url, thumbnailURL: url, index: 0, sourceSite: site)]
        }
        var preview = metadata(object, id: id, pages: pages)
        preview.pageCount = max(0, min(10_000, (object["filecount"] as? NSNumber)?.intValue ?? 0))
        return preview
    }

    nonisolated static func metadata(_ object: [String: Any], id: Int64, pages: [GalleryPage]) -> NativeGallery {
        func values(_ key: String) -> [String] {
            (object[key] as? [[String: Any]] ?? []).compactMap { ($0["value"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        let credits = values("groups").map { "group:" + $0 } + values("parodys").map { "series:" + $0 } + values("characters").map { "character:" + $0 }
        let tags = values("tags").map { value -> String in
            let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2, ["female", "male", "tag", "other"].contains(parts[0]) else { return "tag:" + value }
            return (parts[0] == "other" ? "tag" : parts[0]) + ":" + parts[1]
        }
        let title = (object["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let type = categoryNames[(object["type"] as? NSNumber)?.intValue ?? 0].map(localType) ?? ""
        var work = NativeGallery(id: id, title: NativeGallery.decodeEntities(title.isEmpty ? "\(id)" : title), artists: values("artists"),
                                 language: (object["language"] as? String)?.lowercased() ?? "", type: type, tags: credits + tags, pages: pages)
        work.uploader = (object["uploadername"] as? String).map(NativeGallery.decodeEntities).flatMap { $0.isEmpty ? nil : $0 }
        return work
    }
}
