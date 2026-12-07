import Foundation
import CryptoKit

/// Preserve one-at-a-time metadata decoding without blocking the source actor's
/// cancellation and consumer registration while a large gallery is parsed.
private actor GalleryMetadataParser {
    static let shared = GalleryMetadataParser()
    func parse(_ data: Data, id: Int64) throws -> NativeGallery {
        try Task.checkCancellation()
        let gallery = try NativeGallery.parse(data, id: id)
        try Task.checkCancellation()
        return gallery
    }
}

actor MangaContentSource: ContentProviding, WorkExtrasProviding {
    static let shared = MangaContentSource()
    private let transport: ContentTransport
    private let documents: DocumentCatalogSource
    private let keyed: KeyedCatalogSource
    private let paged: PagedCatalogSource
    private var activeSite = ""
    private var routing: (CDNRouting, Date)?
    private var routingTask: Task<CDNRouting, Error>?
    private var suggestionCache: [String: ([TagSuggestion], Date)] = [:]
    /// The works of the last few searches, in their order: a recommended list reads one search for each language, and
    /// every page of it would run both again if only the last were kept.
    private var searchCache: [(query: GalleryQuery, ids: [Int64], date: Date)] = []
    private static let keptSearches = 4
    private struct IndexPrefix { var ids: [Int64] = []; var more = true; let created = Date() }
    private var indexPrefixes: [String: IndexPrefix] = [:]
    private static let visualTypes = ["artistcg", "gamecg", "imageset"]

    private struct GalleryFlight {
        let id: UUID
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<NativeGallery, Error>]
    }
    private var galleryFlights: [Int64: GalleryFlight] = [:]

    private final class NativeGalleryBox {
        let gallery: NativeGallery
        let site: String
        init(_ gallery: NativeGallery, site: String) { self.gallery = gallery; self.site = site }
    }
    // NSCache synchronizes its storage; boxes are immutable after insertion.
    private nonisolated(unsafe) let galleryCache = NSCache<NSNumber, NativeGalleryBox>()

    init(transport: ContentTransport = .shared) {
        self.transport = transport
        self.documents = DocumentCatalogSource(transport: transport)
        self.keyed = KeyedCatalogSource(transport: transport)
        self.paged = PagedCatalogSource(transport: transport)
        galleryCache.countLimit = 512
        galleryCache.totalCostLimit = 32 * 1024 * 1024
    }

    nonisolated func cachedGallery(_ id: Int64) -> NativeGallery? {
        if let cached = galleryCache.object(forKey: id as NSNumber), cached.site == MangaUrls.home { return cached.gallery }
        return nil
    }

    nonisolated func cachedPreview(_ id: Int64) -> NativeGallery? {
        if let cached = cachedGallery(id) { return cached }
        switch MangaUrls.backend {
        case .document: return documents.cachedPreview(id)
        case .keyed: return keyed.cachedPreview(id)
        case .paged: return paged.cachedPreview(id)
        case .indexed: return nil
        }
    }

    private func prepareSite() throws -> String {
        try Task.checkCancellation()
        let site = MangaUrls.home
        guard !site.isEmpty else { throw URLError(.unsupportedURL) }
        if activeSite != site {
            activeSite = site
            for flight in galleryFlights.values {
                flight.task.cancel()
                for waiter in flight.waiters.values { waiter.resume(throwing: CancellationError()) }
            }
            galleryFlights.removeAll(); galleryCache.removeAllObjects()
            routingTask?.cancel(); routingTask = nil; routing = nil
            suggestionCache.removeAll(); searchCache.removeAll(); indexPrefixes.removeAll()
        }
        return site
    }

    private func resolve(_ site: String) async throws -> MangaUrls.Backend {
        await MangaUrls.resolveBackend(transport: transport)
        guard MangaUrls.home == site else { throw CancellationError() }
        if MangaUrls.requiresSignIn {
            throw SiteAccount.refusesAccess(host: MangaUrls.configuredHost) ? ContentError.accessDenied : ContentError.signInRequired
        }
        // A bot check that stopped the first look at the site has to be passed before anything else.
        if !MangaUrls.hasResolvedBackend, let host = URL(string: site)?.host, ContentTransport.challengedPage(forHost: host) != nil {
            throw ContentError.verificationRequired
        }
        return MangaUrls.backend
    }

    func suggestions(for token: String) async throws -> [TagSuggestion] {
        guard let context = TagCompletionContext(token) else { return [] }
        let site = try prepareSite()
        switch try await resolve(site) {
        case .document: return try await documents.suggestions(token, site: site)
        case .keyed: return try await keyed.suggestions(token, site: site)
        // The website suggests tags from a file its own pages keep; none to ask here.
        case .paged: return []
        case .indexed: break
        }
        let key = context.token
        if let cached = suggestionCache[key], Date().timeIntervalSince(cached.1) < 900 { return cached.0 }
        let target = try Self.suggestionURL(key)
        let items: [TagSuggestion]
        do {
            let (data, response) = try await transport.get(target, limit: 64_000)
            guard response.statusCode == 200 else { throw ContentError.invalidResponse }
            items = try TagSuggestion.parse(data)
        } catch ContentError.unavailable(404) { items = [] }
        try Task.checkCancellation()
        guard MangaUrls.home == site else { throw CancellationError() }
        if suggestionCache.count >= 64, let oldest = suggestionCache.min(by: { $0.value.1 < $1.value.1 })?.key {
            suggestionCache.removeValue(forKey: oldest)
        }
        suggestionCache[key] = (items, Date())
        return items
    }

    static func suggestionURL(_ token: String) throws -> URL {
        guard let context = TagCompletionContext(token) else { throw ContentError.invalidQuery }
        let parts = context.token.split(separator: ":", maxSplits: 1).map(String.init)
        let field = parts.count == 2 ? parts[0] : "global"
        let term = parts.last!.replacingOccurrences(of: "_", with: " ")
        let chars = term.map { character -> String in
            let value = character == " " ? "_" : character == "." ? "dot" : String(character)
            return value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        }.joined(separator: "/")
        guard !MangaUrls.configuredHost.isEmpty,
              let url = URL(string: "https://tagindex." + MangaUrls.configuredHost + "/" + field + "/" + chars + ".json") else { throw ContentError.invalidQuery }
        return url
    }

    func gallery(_ id: Int64) async throws -> NativeGallery {
        try Task.checkCancellation()
        guard id > 0 else { throw ContentError.invalidQuery }
        let site = try prepareSite()
        let backend = try await resolve(site)
        if let cached = galleryCache.object(forKey: id as NSNumber)?.gallery { return cached }
        let waiter = UUID()
        return try await withTaskCancellationHandler {
            let document: NativeGallery = try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
                if var flight = galleryFlights[id] {
                    flight.waiters[waiter] = continuation
                    galleryFlights[id] = flight
                    return
                }
                let token = UUID(), transport = transport, documents = documents, keyed = keyed, paged = paged, scope = SiteScope.site
                let task = Task.detached(priority: Task.currentPriority) { await SiteScope.$site.withValue(scope) {
                    do {
                        if backend != .indexed {
                            let document = switch backend {
                            case .keyed: try await keyed.gallery(id, site: site)
                            case .paged: try await paged.gallery(id, site: site)
                            default: try await documents.gallery(id, site: site)
                            }
                            try Task.checkCancellation()
                            guard MangaUrls.home == site else { throw CancellationError() }
                            await self.finishGallery(id, token: token, result: .success(document), cost: max(1024, document.pages.count * 512))
                            return
                        }
                        let (data, _) = try await transport.getData("galleries/\(id).js", limit: 4_000_000, galleryID: id)
                        try Task.checkCancellation()
                        let document = try await GalleryMetadataParser.shared.parse(data, id: id)
                        try Task.checkCancellation()
                        guard MangaUrls.home == site else { throw CancellationError() }
                        let cost = max(1024, max(data.count * 2, document.pages.count * 192))
                        await self.finishGallery(id, token: token, result: .success(document), cost: cost)
                    } catch { await self.finishGallery(id, token: token, result: .failure(error)) }
                } }
                galleryFlights[id] = GalleryFlight(id: token, task: task, waiters: [waiter: continuation])
            }
            try Task.checkCancellation()
            return document
        } onCancel: { Task { await self.cancelGallery(id, waiter: waiter) } }
    }

    /// A card's work. A keyed catalog answers it from its details endpoint, a request per 25 works,
    /// instead of loading each work's page.
    func preview(_ id: Int64) async throws -> NativeGallery {
        try Task.checkCancellation()
        guard id > 0 else { throw ContentError.invalidQuery }
        let site = try prepareSite()
        if let cached = cachedPreview(id) { return cached }
        guard try await resolve(site) == .keyed else { return try await gallery(id) }
        let preview = try await keyed.preview(id, site: site)
        guard MangaUrls.home == site else { throw CancellationError() }
        return preview
    }

    /// The signed-in account's favorites, a page at a time, on catalogs that keep them.
    func accountFavorites(after next: String?, category: Int? = nil) async throws -> (ids: [Int64], next: String?) {
        let site = try prepareSite()
        guard try await resolve(site) == .keyed else { throw ContentError.unsupportedFormat }
        return try await keyed.favorites(after: next, category: category, site: site)
    }

    func imageAllowance() async throws -> (used: Int, limit: Int)? {
        let site = try prepareSite()
        guard try await resolve(site) == .keyed else { return nil }
        return try await keyed.imageAllowance(site: site)
    }

    func favoriteCategories() async throws -> [FavoriteCategory] {
        let site = try prepareSite()
        switch try await resolve(site) {
        case .keyed: return try await keyed.favoriteCategories(site: site)
        case .document: return try await documents.favoriteLists(site: site).categories
        case .paged: return try await paged.favoriteLists(site: site).categories
        default: throw ContentError.unsupportedFormat
        }
    }

    /// Every favorite the signed-in account keeps, with the categories or lists holding it.
    func accountFavoriteLists() async throws -> AccountFavorites {
        let site = try prepareSite()
        switch try await resolve(site) {
        case .keyed:
            var categories = try await keyed.favoriteCategories(site: site)
            var members: [Int64: Set<Int>] = [:], complete = true
            // A category whose count wasn't readable is read too, and then counted.
            for category in categories where category.count != 0 {
                var next: String?, pages = 0
                repeat {
                    let page = try await keyed.favorites(after: next, category: category.id, site: site)
                    try Task.checkCancellation()
                    for id in page.ids { members[id, default: []].insert(category.id) }
                    next = page.next
                    pages += 1
                } while next != nil && pages < 500
                // Stopped at the page limit: the rest of the category wasn't read.
                if next != nil { complete = false }
            }
            categories = categories.map { category in
                guard category.count == FavoriteCategory.unknownCount else { return category }
                return FavoriteCategory(id: category.id, name: category.name, count: members.values.filter { $0.contains(category.id) }.count)
            }
            var favorites = AccountFavorites(categories: categories, members: members, exclusive: true)
            favorites.complete = complete
            return favorites
        case .document:
            return try await documents.favoriteLists(site: site)
        case .paged:
            return try await paged.favoriteLists(site: site)
        default:
            throw ContentError.unsupportedFormat
        }
    }

    /// Adds a work to one of the account's categories or lists, or takes it out. Where a favorite
    /// sits in one category, adding moves it there and taking it out removes the favorite.
    func changeAccountFavorite(_ id: Int64, category: Int, adds: Bool) async throws {
        let site = try prepareSite()
        switch try await resolve(site) {
        case .keyed: try await keyed.setFavorite(id, saved: adds, category: category, site: site)
        case .document: try await documents.setFavorite(id, list: category, adds: adds, site: site)
        case .paged: try await paged.setFavorite(id, adds: adds, site: site)
        default: throw ContentError.unsupportedFormat
        }
    }

    /// The notice the connected website pins above its pages, where its kind keeps one.
    func siteNotice() async -> PagedCatalogSource.Notice? {
        guard let site = try? prepareSite(), (try? await resolve(site)) == .paged else { return nil }
        return await paged.notice(site: site)
    }

    func setAccountFavorite(_ id: Int64, saved: Bool, category: Int = 0) async throws {
        let site = try prepareSite()
        guard try await resolve(site) == .keyed else { return }
        try await keyed.setFavorite(id, saved: saved, category: category, site: site)
    }

    // MARK: Ratings and comments

    func extras(_ id: Int64) async throws -> WorkExtras? {
        let site = try prepareSite()
        guard try await resolve(site) == .keyed else { return nil }
        return try await keyed.extras(id, site: site)
    }

    func allComments(_ id: Int64) async throws -> [WorkComment] {
        let site = try prepareSite()
        guard try await resolve(site) == .keyed else { return [] }
        return try await keyed.allComments(id, site: site)
    }

    func rate(_ id: Int64, halfStars: Int) async throws -> (average: Double, count: Int) {
        let site = try prepareSite()
        guard try await resolve(site) == .keyed else { throw ContentError.unsupportedFormat }
        return try await keyed.rate(id, halfStars: halfStars, site: site)
    }

    func voteTag(_ id: Int64, tag: String, vote: Int) async throws -> [WorkTagVote] {
        let site = try prepareSite()
        guard try await resolve(site) == .keyed else { throw ContentError.unsupportedFormat }
        return try await keyed.voteTag(id, tag: tag, vote: vote, site: site)
    }

    func postComment(_ id: Int64, text: String) async throws -> [WorkComment] {
        let site = try prepareSite()
        guard try await resolve(site) == .keyed else { throw ContentError.unsupportedFormat }
        return try await keyed.postComment(id, text: text, site: site)
    }

    func archiveOffer(_ id: Int64) async throws -> WorkArchiveOffer {
        let site = try prepareSite()
        guard try await resolve(site) == .keyed else { throw ContentError.unsupportedFormat }
        return try await keyed.archiveOffer(id, site: site)
    }

    func archiveDownloadURL(_ id: Int64, option: WorkArchiveOffer.Option) async throws -> URL {
        let site = try prepareSite()
        guard try await resolve(site) == .keyed else { throw ContentError.unsupportedFormat }
        return try await keyed.archiveDownloadURL(id, option: option, site: site)
    }

    /// The account's settings profiles on the checked website, when it keeps several.
    func settingsProfiles() async throws -> [SiteSettingsProfile] {
        let site = try prepareSite()
        guard try await resolve(site) == .keyed else { return [] }
        return try await keyed.settingsProfiles(site: site)
    }

    func useSettingsProfile(_ profile: Int) async throws {
        let site = try prepareSite()
        guard try await resolve(site) == .keyed else { return }
        try await keyed.useSettingsProfile(profile, site: site)
        galleryCache.removeAllObjects()
    }

    /// Used by performance regression tests to wait for consumers, not wall-clock delays.
    func galleryConsumerCount(_ id: Int64) -> Int { galleryFlights[id]?.waiters.count ?? 0 }

    private func cancelGallery(_ id: Int64, waiter: UUID) {
        guard var flight = galleryFlights[id], let continuation = flight.waiters.removeValue(forKey: waiter) else { return }
        if flight.waiters.isEmpty {
            galleryFlights.removeValue(forKey: id)
            flight.task.cancel()
        } else { galleryFlights[id] = flight }
        continuation.resume(throwing: CancellationError())
    }

    private func finishGallery(_ id: Int64, token: UUID, result: Result<NativeGallery, Error>, cost: Int = 0) {
        guard let flight = galleryFlights[id], flight.id == token else { return }
        galleryFlights.removeValue(forKey: id)
        if case .success(let document) = result {
            galleryCache.setObject(NativeGalleryBox(document, site: activeSite), forKey: id as NSNumber, cost: cost)
        }
        for continuation in flight.waiters.values { continuation.resume(with: result) }
    }

    func list(_ query: GalleryQuery, offset: Int, count: Int) async throws -> GalleryBatch {
        guard query.language.range(of: #"^[a-z]{2,24}$"#, options: .regularExpression) != nil,
              offset >= 0, offset < 10_000_000, (1...100).contains(count) else { throw ContentError.invalidQuery }
        let site = try prepareSite()
        let backend = try await resolve(site)
        // A paged catalog carries one language, so recommended is its one list (`PagedCatalogSource.request`); elsewhere
        // each recommended language is a list of its own. They are read side by side, except from a website that blocks
        // a device asking it for much at once.
        if query.language == GalleryQuery.recommended, backend != .paged {
            return try await GalleryQuery.recommendedPage(query, offset: offset, count: count, together: backend != .keyed) {
                try await self.list($0, offset: $1, count: $2)
            }
        }
        // Default and excluded tags are kept for every website; this one gets them in its own words, and an order it
        // lacks in this language (a combined list, a taste row) becomes its nearest one, as the sort menu shows, and
        // Popular what it means on this website, in each call, so every website of a combined list gives its own best.
        var query = query.adapted(to: backend)
        query.sort = GallerySort.order(query.sort, for: backend, language: query.language)
        switch backend {
        case .document: return try await documents.list(query, offset: offset, count: count, site: site)
        case .keyed: return try await keyed.list(query, offset: offset, count: count, site: site)
        case .paged: return try await paged.list(query, offset: offset, count: count, site: site)
        case .indexed: break
        }
        if query.language != "all", query.allowsLanguageExceptions, query.sort == .latest, query.artist == nil, query.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let target = ((offset + count + 128) / 128) * 128
            var ids = Set(try await indexPrefix("index-\(query.language).nozomi", count: target))
            var more = indexPrefixes["index-\(query.language).nozomi"]?.more ?? false
            for type in Self.visualTypes {
                let path = "type/\(type)-all.nozomi"
                ids.formUnion(try await indexPrefix(path, count: target, optional: true))
                more = more || (indexPrefixes[path]?.more ?? false)
            }
            guard MangaUrls.home == site else { throw CancellationError() }
            let sorted = ids.sorted(by: >)
            return .init(ids: Array(sorted.dropFirst(offset).prefix(count)), hasMore: sorted.count > offset + count || more)
        }
        // A language's ranking is a list file of its own, so a page of it is one small read. Only a search, an artist or
        // the other categories shown beside the language need the whole lists put together.
        let ranksLanguage = query.language != "all" && query.sort != .latest
        if query.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, query.artist == nil, !(ranksLanguage && query.allowsLanguageExceptions) {
            do {
                return try await listPage(query, offset: offset, count: count, site: site)
            } catch ContentError.unavailable(404) where ranksLanguage {
                // A language without a ranking of its own is ranked from the whole lists below.
            }
        }
        let ids: [Int64]
        if let index = searchCache.firstIndex(where: { $0.query == query }), Date().timeIntervalSince(searchCache[index].date) < 300 {
            let cached = searchCache.remove(at: index)
            ids = cached.ids
            searchCache.append(cached)
        } else {
            var ranked = try await search(query)
            if query.sort != .latest {
                let matches = Set(ranked)
                ranked = try await fullList("popular/\(query.sort.rawValue)-all.nozomi").filter { matches.contains($0) }
            }
            ids = ranked
            try Task.checkCancellation()
            guard MangaUrls.home == site else { throw CancellationError() }
            searchCache.removeAll { $0.query == query }
            searchCache.append((query, ids, Date()))
            if searchCache.count > Self.keptSearches { searchCache.removeFirst(searchCache.count - Self.keptSearches) }
        }
        return GalleryBatch(ids: Array(ids.dropFirst(offset).prefix(count)), hasMore: ids.count > offset + count, total: ids.count)
    }

    /// One page of a list file, read by its own range.
    private func listPage(_ query: GalleryQuery, offset: Int, count: Int, site: String) async throws -> GalleryBatch {
        let path = query.sort != .latest ? "popular/\(query.sort.rawValue)-\(query.language).nozomi" : "index-\(query.language).nozomi"
        let range = Self.indexRange(offset: offset, count: count)
        let (data, response) = try await transport.getData(path, limit: count * 4, range: range)
        guard MangaUrls.home == site else { throw CancellationError() }
        if response.statusCode == 416 { return GalleryBatch(ids: [], hasMore: false) }
        let total = try Self.validateRange(response, start: range.lowerBound, received: data.count)
        return GalleryBatch(ids: try BinaryCursor.ids(data), hasMore: range.lowerBound + data.count < total, total: total / 4)
    }

    /// The bytes of a list file that hold `count` works from `offset`: four bytes a work, so any page
    /// is one request for its own range, as the website's own pager asks for it.
    nonisolated static func indexRange(offset: Int, count: Int) -> Range<Int> { (offset * 4)..<((offset + count) * 4) }

    func pageJump(for query: GalleryQuery, pageSize: Int) async -> PageJump {
        guard let site = try? prepareSite(), let backend = try? await resolve(site) else { return .unavailable }
        // Two languages read side by side have no shared page count to jump by.
        // A paged catalog reads one list for them, so its pages still go by number.
        guard query.language != GalleryQuery.recommended || backend == .paged else { return .unavailable }
        // Popular jumps as the order it reads here does; a document catalog's runs several rankings one after another.
        var query = query
        query.sort = GallerySort.order(query.sort, for: backend, language: query.language)
        guard query.sort != .popular else { return .unavailable }
        return PageJump.comics(backend: backend, query: query, pageSize: pageSize)
    }

    func image(_ page: GalleryPage, galleryID: Int64, thumbnail: Bool) async throws -> Data {
        let site = try prepareSite()
        let backend = try await resolve(site)
        if let previousSite = page.sourceSite, previousSite != site, let index = page.index {
            let updated = try await gallery(galleryID)
            guard updated.pages.indices.contains(index) else { throw ContentError.invalidResponse }
            return try await image(updated.pages[index], galleryID: galleryID, thumbnail: thumbnail)
        }
        if backend == .document { return try await documents.image(page, galleryID: galleryID, thumbnail: thumbnail, site: site) }
        if backend == .keyed { return try await keyed.image(page, galleryID: galleryID, thumbnail: thumbnail, site: site) }
        if backend == .paged { return try await paged.image(page, galleryID: galleryID, thumbnail: thumbnail, site: site) }
        let formats = page.hasAVIF ? ["webp", "avif"] : ["webp"]
        var lastError: Error = ContentError.unsupportedFormat
        for refresh in [false, true] {
            let configuration = try await currentRouting(force: refresh)
            for format in formats {
                do {
                    let imageURL = try configuration.url(hash: page.hash, format: format, thumbnail: thumbnail)
                    let (data, response) = try await transport.get(imageURL, limit: thumbnail ? 2_000_000 : 24_000_000, galleryID: galleryID)
                    guard MangaUrls.home == site else { throw CancellationError() }
                    guard response.statusCode == 200,
                          response.mimeType == "image/\(format)", data.count > 32 else { throw ContentError.unsupportedFormat }
                    return data
                } catch {
                    try Task.checkCancellation()
                    lastError = error
                    if ContentTransport.backendConnectionFailed(error), !refresh {
                        // A cached CDN may move independently of its data server.
                        await MangaUrls.resolveBackend(transport: transport, force: true)
                        try Task.checkCancellation()
                        break
                    }
                    // Only stale routing / missing representation merits a format or routing retry.
                    guard case ContentError.unavailable(let status) = error, [403, 404].contains(status) else { throw error }
                }
            }
        }
        throw lastError
    }

    private func currentRouting(force: Bool) async throws -> CDNRouting {
        if !force, let (value, date) = routing, Date().timeIntervalSince(date) < 300 { return value }
        if let task = routingTask { return try await task.value }
        let transport = transport
        let task = Task {
            let (data, _) = try await transport.getData("gg.js", limit: 100_000)
            guard let text = String(data: data, encoding: .utf8) else { throw ContentError.invalidResponse }
            return try CDNRouting(text)
        }
        routingTask = task
        do {
            let value = try await task.value
            routing = (value, Date())
            routingTask = nil
            return value
        } catch { routingTask = nil; throw error }
    }

    private func search(_ query: GalleryQuery) async throws -> [Int64] {
        let tokens = query.text.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard tokens.count <= GalleryQuery.maximumSearchTerms else { throw ContentError.tooManySearchTerms(GalleryQuery.maximumSearchTerms) }
        guard (!tokens.isEmpty || query.artist != nil || query.language != "all"), tokens.allSatisfy({ $0.count <= 120 && !$0.contains("\"") }) else {
            throw ContentError.invalidQuery
        }
        let (versionData, _) = try await transport.getData("galleriesindex/version", limit: 64)
        let version = String(decoding: versionData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard version.range(of: #"^[0-9]{1,20}$"#, options: .regularExpression) != nil else { throw ContentError.unsupportedFormat }
        var included: Set<Int64>?
        var excluded = Set<Int64>()
        for token in tokens {
            try Task.checkCancellation()
            let isExcluded = token.hasPrefix("-")
            let term = String(isExcluded ? token.dropFirst() : token[...]).replacingOccurrences(of: "_", with: " ")
            guard !term.isEmpty else { throw ContentError.invalidQuery }
            let ids: [Int64]
            if let colon = term.firstIndex(of: ":") {
                let value = String(term[term.index(after: colon)...])
                guard !value.isEmpty else { throw ContentError.invalidQuery }
                // `list` already put the terms in this website's words.
                guard let field = SiteTerms.field(String(term[..<colon]), for: .indexed) else { throw ContentError.invalidQuery }
                let path: String
                if field == "language" { path = "index-\(segment(value)).nozomi" }
                else if ["female", "male"].contains(field) { path = "tag/\(segment("\(field):\(value)"))-all.nozomi" }
                else { path = "\(field)/\(segment(value))-all.nozomi" }
                ids = try await fullList(path)
            } else { ids = try await keyword(term, version: version) }
            let matches = Set(ids)
            if isExcluded { excluded.formUnion(matches) }
            else { included = included.map { $0.intersection(matches) } ?? matches }
        }
        if let artist = query.artist {
            let matches = Set(try await fullList("artist/\(segment(artist))-all.nozomi"))
            included = included.map { $0.intersection(matches) } ?? matches
        }
        if query.language != "all" || included == nil {
            var matches = Set(try await fullList("index-\(query.language).nozomi"))
            if query.language != "all", query.allowsLanguageExceptions {
                for type in Self.visualTypes { matches.formUnion(try await fullList("type/\(type)-all.nozomi")) }
            }
            included = included.map { $0.intersection(matches) } ?? matches
        }
        return (included ?? []).subtracting(excluded).sorted(by: >)
    }

    private func indexPrefix(_ path: String, count: Int, optional: Bool = false) async throws -> [Int64] {
        let site = MangaUrls.home
        var prefix = indexPrefixes[path] ?? IndexPrefix()
        if Date().timeIntervalSince(prefix.created) > 300 { prefix = IndexPrefix() }
        guard prefix.more, prefix.ids.count < count else { return prefix.ids }
        let range = (prefix.ids.count * 4)..<(count * 4)
        do {
            let (data, response) = try await transport.getData(path, limit: range.count, range: range)
            if response.statusCode == 416 { prefix.more = false }
            else {
                let total = try Self.validateRange(response, start: range.lowerBound, received: data.count)
                prefix.ids += try BinaryCursor.ids(data)
                prefix.more = prefix.ids.count * 4 < total
            }
        } catch ContentError.unavailable(404) where optional { prefix.more = false }
        guard MangaUrls.home == site else { throw CancellationError() }
        storeIndex(prefix, path: path)
        return prefix.ids
    }

    private func storeIndex(_ prefix: IndexPrefix, path: String) {
        indexPrefixes[path] = prefix
        while indexPrefixes.count > 16 || indexPrefixes.values.reduce(0, { $0 + $1.ids.count }) > 2_000_000 {
            guard let key = indexPrefixes.filter({ $0.key != path }).min(by: { $0.value.created < $1.value.created })?.key else { break }
            indexPrefixes[key] = nil
        }
    }

    private func fullList(_ path: String) async throws -> [Int64] {
        let site = MangaUrls.home
        if let prefix = indexPrefixes[path], !prefix.more, Date().timeIntervalSince(prefix.created) < 300 { return prefix.ids }
        do {
            let (data, response) = try await transport.getData(path, limit: 8_000_000)
            guard MangaUrls.home == site else { throw CancellationError() }
            guard response.statusCode == 200 else { throw ContentError.invalidResponse }
            let ids = try BinaryCursor.ids(data)
            storeIndex(IndexPrefix(ids: ids, more: false), path: path)
            return ids
        } catch ContentError.unavailable(404) { return [] }
    }

    private func keyword(_ term: String, version: String) async throws -> [Int64] {
        let key = Array(SHA256.hash(data: Data(term.utf8)).prefix(4))
        var address = 0
        var visited = Set<Int>()
        for _ in 0..<32 {
            guard visited.insert(address).inserted, address <= Int.max - 464 else { throw ContentError.invalidResponse }
            let nodeData = try await readRange("galleriesindex/galleries.\(version).index", range: address..<(address + 464))
            let node = try SearchIndexNode(nodeData)
            if node.keys.isEmpty { return [] }
            var position = 0
            while position < node.keys.count && node.keys[position].lexicographicallyPrecedes(key) { position += 1 }
            if position < node.keys.count && node.keys[position] == key {
                let location = node.locations[position]
                guard location.length >= 4, location.length <= 8_000_000,
                      location.offset <= Int.max - location.length else { throw ContentError.tooLarge }
                let data = try await readRange("galleriesindex/galleries.\(version).data", range: location.offset..<(location.offset + location.length))
                var reader = BinaryCursor(data)
                let count = try reader.u32()
                guard count <= 2_000_000, data.count == 4 + count * 4 else { throw ContentError.invalidResponse }
                return try BinaryCursor.ids(Data(data.dropFirst(4)))
            }
            guard position < node.children.count else { throw ContentError.invalidResponse }
            address = node.children[position]
            if address == 0 { return [] }
        }
        throw ContentError.invalidResponse
    }

    private func readRange(_ path: String, range: Range<Int>) async throws -> Data {
        let (data, response) = try await transport.getData(path, limit: range.count, range: range)
        _ = try Self.validateRange(response, start: range.lowerBound, received: data.count)
        guard data.count == range.count else { throw ContentError.invalidResponse }
        return data
    }

    static func validateRange(_ response: HTTPURLResponse, start: Int, received: Int) throws -> Int {
        guard response.statusCode == 206, received > 0,
              let header = response.value(forHTTPHeaderField: "Content-Range"),
              let match = header.range(of: #"^bytes [0-9]+-[0-9]+/[0-9]+$"#, options: .regularExpression), match == header.startIndex..<header.endIndex else {
            throw ContentError.invalidResponse
        }
        let parts = header.dropFirst(6).split(whereSeparator: { $0 == "-" || $0 == "/" }).compactMap { Int($0) }
        guard parts.count == 3, parts[0] == start, parts[1] >= start, parts[1] < parts[2],
              parts[1] - start + 1 == received else { throw ContentError.invalidResponse }
        return parts[2]
    }

    private func segment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_"))) ?? ""
    }
}

struct BinaryCursor {
    let data: Data
    var offset = 0
    init(_ data: Data) { self.data = data }
    mutating func bytes(_ count: Int) throws -> [UInt8] {
        guard count >= 0, offset <= data.count, count <= data.count - offset else { throw ContentError.invalidResponse }
        defer { offset += count }
        return Array(data[offset..<(offset + count)])
    }
    mutating func u32() throws -> Int { try bytes(4).reduce(0) { ($0 << 8) | Int($1) } }
    mutating func u64() throws -> Int {
        let value = try bytes(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard value <= UInt64(Int.max) else { throw ContentError.invalidResponse }
        return Int(value)
    }
    static func ids(_ data: Data) throws -> [Int64] {
        guard data.count % 4 == 0 else { throw ContentError.invalidResponse }
        // Search indexes can contain millions of IDs. Read the bytes directly
        // instead of allocating a Data slice and an Array for every integer.
        return try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var result: [Int64] = []
            result.reserveCapacity(bytes.count / 4)
            for offset in stride(from: 0, to: bytes.count, by: 4) {
                if offset % 4096 == 0 { try Task.checkCancellation() }
                let value = UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16
                    | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
                guard value > 0 else { throw ContentError.invalidResponse }
                result.append(Int64(value))
            }
            return result
        }
    }
}

struct SearchIndexNode {
    let keys: [[UInt8]]
    let locations: [(offset: Int, length: Int)]
    let children: [Int]
    init(_ data: Data) throws {
        var reader = BinaryCursor(data)
        let count = try reader.u32()
        guard count <= 16 else { throw ContentError.invalidResponse }
        keys = try (0..<count).map { _ in
            let length = try reader.u32()
            guard length == 4 else { throw ContentError.unsupportedFormat }
            return try reader.bytes(length)
        }
        guard try reader.u32() == count else { throw ContentError.invalidResponse }
        locations = try (0..<count).map { _ in (try reader.u64(), try reader.u32()) }
        children = try (0..<17).map { _ in try reader.u64() }
    }
}
