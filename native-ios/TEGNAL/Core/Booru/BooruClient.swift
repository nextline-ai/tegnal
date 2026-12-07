import Foundation

protocol BooruProviding: Sendable {
    func posts(server: BooruServer, query: String, page: Int) async throws -> BooruBatch
    func suggestions(server: BooruServer, token: String) async throws -> [BooruTag]
    func pools(server: BooruServer, query: String, page: Int) async throws -> [BooruPool]
    func poolPosts(server: BooruServer, poolID: Int64, page: Int) async throws -> BooruBatch
    func notes(server: BooruServer, postID: Int64) async throws -> [BooruNote]
    func details(server: BooruServer, post: BooruPost) async throws -> BooruPost
    /// Post counts and kinds for tags named exactly; names the server does not know are left out.
    func tags(server: BooruServer, names: [String]) async throws -> [BooruTag]
    /// The server's own page about a tag, or nil when it has none.
    func wiki(server: BooruServer, tag: String) async throws -> StudyWiki?
    /// Tags that most often appear together with a tag.
    func relatedTags(server: BooruServer, tag: String) async throws -> [StudyRelatedTag]
}

extension BooruProviding {
    func details(server: BooruServer, post: BooruPost) async throws -> BooruPost { post }
    func tags(server: BooruServer, names: [String]) async throws -> [BooruTag] { throw BooruError.unsupported }
    func wiki(server: BooruServer, tag: String) async throws -> StudyWiki? { throw BooruError.unsupported }
    func relatedTags(server: BooruServer, tag: String) async throws -> [StudyRelatedTag] { throw BooruError.unsupported }
}

struct BooruTagSuggestionSearch: Sendable {
    struct Response: Sendable {
        let index: Int
        let server: BooruServer
        let tags: [BooruTag]
        let error: String?
    }
    let responses: [Response]
    var tags: [BooruTag] {
        var found: [BooruTag] = [], seen = Set<String>()
        // Preserve each site's alias/word-match ranking and give every selected
        // server a turn, regardless of which network request finished first.
        for rank in 0..<12 {
            for response in responses where response.tags.indices.contains(rank) {
                let tag = response.tags[rank]
                if seen.insert(tag.name).inserted { found.append(tag) }
                if found.count == 12 { return found }
            }
        }
        return found
    }
    var error: String? {
        let messages = responses.compactMap { response in response.error.map { response.server.displayName + ": " + $0 } }
        return messages.isEmpty ? nil : messages.joined(separator: "\n")
    }
    static func load(servers: [BooruServer], source: any BooruProviding, token: String) async -> Self {
        await withTaskGroup(of: Response.self) { group in
            for (index, server) in servers.enumerated() {
                group.addTask {
                    do { return Response(index: index, server: server, tags: try await source.suggestions(server: server, token: token), error: nil) }
                    catch { return Response(index: index, server: server, tags: [], error: error.localizedDescription) }
                }
            }
            var responses: [Response] = []
            for await response in group { responses.append(response) }
            return Self(responses: responses.sorted { $0.index < $1.index })
        }
    }
}

/// Reject API redirects across origins so credentials cannot follow a server redirect.
final class BooruRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let publicMedia: Bool
    init(publicMedia: Bool = false) { self.publicMedia = publicMedia }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        let original = task.originalRequest?.url
        let next = request.url
        guard next?.scheme == "https", next?.user == nil, next?.password == nil else { completionHandler(nil); return }
        if original?.host == next?.host && original?.port == next?.port { completionHandler(request) }
        else if publicMedia {
            var redirected = request
            redirected.setValue(nil, forHTTPHeaderField: "Cookie")
            redirected.setValue(nil, forHTTPHeaderField: "Authorization")
            redirected.httpShouldHandleCookies = false
            completionHandler(redirected)
        } else { completionHandler(nil) }
    }
}

actor BooruClient: BooruProviding {
    static let shared = BooruClient()
    static let pageSize = 40
    static let tagBatch = 100
    // Request only the fields consumed by BooruDecoder, including blocking and media metadata.
    static let postFields = "id,file_url,large_file_url,preview_file_url,media_asset[variants],tag_string_copyright,tag_string_character,image_width,image_height,tag_string,tag_string_artist,tag_string_meta,rating,score,file_ext,pool_ids,fav_count,up_score,comment_count,is_banned,is_deleted"
    private struct PostPage { let data: Data; let date: Date }
    private var postPages: [String: PostPage] = [:]
    private var pendingPostPages: [String: Task<Data, Error>] = [:]
    private struct AccessResult: Sendable { let goldRequired: Bool; let date: Date }
    private struct AccessFlight {
        let token: UUID
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<Bool, Error>]
    }
    private var accessResults: [String: AccessResult] = [:]
    private var accessFlights: [String: AccessFlight] = [:]
    private let session: URLSession?
    private let sessions: RoutedSessions
    private let browserFallback: Bool
    private var autocompleteFallbackUntil: [String: Date] = [:]
    private var wholePools: [String: [Int64]] = [:]
    private var poolOffsets: [String: [Int: Int]] = [:]
    private var publicOffsets: [String: [Int: Int]] = [:]
    private var publicPages: [String: [Int: URL]] = [:]
    init(session: URLSession? = nil) {
        browserFallback = session == nil
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 30
        config.httpMaximumConnectionsPerHost = 4
        self.session = session
        sessions = RoutedSessions(configuration: config, delegate: BooruRedirectPolicy(), mode: .image)
    }

    /// Credentials are only attached to API calls on the configured server.
    nonisolated static func request(server: BooruServer, path: String, items: [URLQueryItem], credentials: BooruCredentials = .init()) throws -> URLRequest {
        var components = URLComponents(url: server.baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        var query = items
        if !credentials.isEmpty {
            switch server.engine {
            case .danbooru, .oldGelbooru: break // Old Gelbooru uses browser login; Danbooru uses HTTP Basic below.
            case .gelbooru:
                query += [.init(name: "user_id", value: credentials.account), .init(name: "api_key", value: credentials.apiKey)]
            case .moebooru:
                query += [.init(name: "login", value: credentials.account), .init(name: "password_hash", value: credentials.apiKey)]
            }
        }
        components.queryItems = query
        guard let url = components.url else { throw BooruError.invalidServer }
        var request = URLRequest(url: url)
        request.setValue(BooruBrowserSession.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json, application/xml;q=0.9, text/html;q=0.8", forHTTPHeaderField: "Accept")
        if server.engine == .danbooru && !credentials.isEmpty {
            let basic = Data((credentials.account + ":" + credentials.apiKey).utf8).base64EncodedString()
            request.setValue("Basic " + basic, forHTTPHeaderField: "Authorization")
        }
        return request
    }

    /// A request that couldn't connect resets the server's website routes and is sent once more before
    /// the error shows (and with it Validate Client). Injected sessions are tests: they get one try.
    private func data(_ server: BooruServer, _ path: String, _ values: [(String, String)], authenticated: Bool = true, publicURL: URL? = nil) async throws -> Data {
        guard browserFallback else { return try await fetch(server, path, values, authenticated: authenticated, publicURL: publicURL) }
        return try await RouteReset.retryingOnce(host: (publicURL ?? server.baseURL).host) {
            try await fetch(server, path, values, authenticated: authenticated, publicURL: publicURL)
        }
    }

    private func fetch(_ server: BooruServer, _ path: String, _ values: [(String, String)], authenticated: Bool = true, publicURL: URL? = nil) async throws -> Data {
        let credentials = authenticated ? try BooruKeychain.read(serverID: server.id) : BooruCredentials()
        var request = try Self.request(server: server, path: path, items: values.map { .init(name: $0.0, value: $0.1) }, credentials: credentials)
        if server.engine == .danbooru, path.hasPrefix("posts/"), !path.hasSuffix(".json") {
            request.setValue("text/html", forHTTPHeaderField: "Accept")
        }
        if let publicURL {
            guard !authenticated, BooruWebTransport.sameOrigin(publicURL, server.baseURL) else { throw BooruError.invalidServer }
            request.url = publicURL
        }
        let prepared = await BooruBrowserSession.prepare(request, server: server)
        let data: Data
        let response: URLResponse
        let isDocument = (server.engine == .danbooru && path == "pools" && !authenticated)
            || values.contains { $0.0 == "page" && ["post", "pool"].contains($0.1) }
        if browserFallback && isDocument {
            (data, response) = try await BooruWebTransport.document(for: request, server: server)
        } else if browserFallback, await BooruWebTransport.hasSession(for: server) {
            (data, response) = try await BooruWebTransport.data(for: request, server: server)
        } else {
            do {
                let native = if let session { try await session.data(for: prepared) } else { try await sessions.data(for: prepared) }
                if Self.needsBrowser(native.0, response: native.1), let error = BooruPostAccessError.detect(native.0, server: server) { throw error }
                if browserFallback, Self.needsBrowser(native.0, response: native.1) {
                    (data, response) = try await BooruWebTransport.data(for: request, server: server)
                } else { (data, response) = native }
            } catch {
                guard browserFallback, let network = error as? URLError,
                      [.secureConnectionFailed, .networkConnectionLost].contains(network.code) else { throw error }
                (data, response) = try await BooruWebTransport.data(for: request, server: server)
            }
        }
        await BooruBrowserSession.receive(response, server: server)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw BooruError.invalidResponse }
        if server.engine == .danbooru, path.hasPrefix("posts/"), http.statusCode == 451 { throw BooruPostAccessError.removed }
        if let error = BooruPostAccessError.detect(data, server: server) { throw error }
        if isDocument && Self.needsBrowser(data, response: response), let url = request.url {
            await BooruBrowserSession.recordChallenge(url, server: server)
        }
        switch http.statusCode {
        case 200..<300: break
        case 401: throw BooruError.authentication
        case 403: throw BooruError.validationRequired
        case 429: throw BooruError.rateLimited
        default: throw BooruError.unavailable(http.statusCode)
        }
        if Self.needsBrowser(data, response: response) { throw BooruError.validationRequired }
        if path.hasSuffix(".json") || values.contains(where: { $0.0 == "page" && $0.1 == "dapi" }) {
            let prefix = String(decoding: data.prefix(256), as: UTF8.self).lowercased()
            if prefix.contains("<html") || prefix.contains("<!doctype html") { throw BooruError.validationRequired }
        }
        guard data.count < 12_000_000 else { throw BooruError.invalidResponse }
        return data
    }

    nonisolated static func needsBrowser(_ data: Data, response: URLResponse) -> Bool {
        if (response as? HTTPURLResponse)?.statusCode == 403 { return true }
        let prefix = String(decoding: data.prefix(4096), as: UTF8.self).lowercased()
        return prefix.contains("cf-chl-") || prefix.contains("just a moment") || prefix.contains("checking your browser")
    }

    /// The furthest page Danbooru lists for an account without an upgrade.
    nonisolated static let danbooruLastPage = 1000

    /// What a list request asks for: the same page parameter the server's own pager sends. `page`
    /// counts from 0; Danbooru and Moebooru number pages from 1, Gelbooru's interface from 0.
    nonisolated static func postsParameters(engine: BooruEngine, query: String, page: Int) -> (path: String, values: [(String, String)]) {
        switch engine {
        case .danbooru: return ("posts.json", [("tags", query), ("limit", "40"), ("page", String(page + 1))])
        case .moebooru: return ("post.json", [("tags", query), ("limit", "40"), ("page", String(page + 1))])
        case .gelbooru, .oldGelbooru:
            return ("index.php", [("page", "dapi"), ("s", "post"), ("q", "index"), ("json", "1"), ("tags", query), ("limit", "40"), ("pid", String(page))])
        }
    }

    /// Where a public listing page starts, as its pager's `pid` counts: works, not pages.
    nonisolated static func publicOffset(engine: BooruEngine, page: Int) -> Int { page * (engine == .oldGelbooru ? 20 : 42) }

    func posts(server: BooruServer, query: String, page: Int) async throws -> BooruBatch {
        // A folder on this device is read from the device, never asked over the network.
        if server.isLocalFolder { return try await LocalFolderImages.shared.posts(server: server, query: query, page: page) }
        let raw: Data
        switch server.engine {
        case .oldGelbooru:
            return try await publicPosts(server: server, query: query, page: page)
        case .danbooru:
            let values = Self.postsParameters(engine: .danbooru, query: query, page: page).values
            do {
                raw = try await data(server, "posts.json", values + [("only", Self.postFields)])
            } catch BooruError.unavailable(500) {
                // Some installations fail to serialize a projected response. Retry once
                // with standard fields, preserving the exact tags, rating, sort and page.
                raw = try await data(server, "posts.json", values)
            }
        case .gelbooru:
            if browserFallback && server.isGelbooruWebsite, try BooruKeychain.read(serverID: server.id).isEmpty {
                return try await publicPosts(server: server, query: query, page: page)
            }
            do {
                raw = try await data(server, "index.php", Self.postsParameters(engine: .gelbooru, query: query, page: page).values)
            } catch BooruError.authentication {
                // Gelbooru can require an API key while its public gallery remains available.
                // Read that gallery through the verified browser instead of repeating validation.
                return try await publicPosts(server: server, query: query, page: page)
            }
        case .moebooru:
            raw = try await data(server, "post.json", Self.postsParameters(engine: .moebooru, query: query, page: page).values)
        }
        let rows = try BooruDecoder.rows(raw, key: "post")
        var posts: [BooruPost] = [], restricted: [Int64] = [], candidates: [BooruPost] = []
        for row in rows {
            if BooruPostAccessError.detect(row, server: server) == .goldRequired, BooruDecoder.integer(row["id"]) > 0 {
                restricted.append(Int64(BooruDecoder.integer(row["id"]))); continue
            }
            let post = try BooruDecoder.post(row, server: server)
            posts.append(post)
            // Missing URLs alone never prove a Gold restriction. The public
            // document distinguishes Gold from removals, safe mode and failures.
            if server.engine == .danbooru, post.viewerURL(original: false) == nil,
               !post.isRemoved { candidates.append(post) }
        }
        let checked = try await withThrowingTaskGroup(of: Int64?.self) { group in
            var iterator = candidates.makeIterator(), found: [Int64] = []
            let check: @Sendable (BooruPost) async throws -> Int64? = { post in
                do { try await self.checkDanbooruAccess(server: server, postID: post.postID); return nil }
                catch BooruPostAccessError.goldRequired { return post.postID }
                catch { try Task.checkCancellation(); return nil }
            }
            for _ in 0..<2 { if let post = iterator.next() { group.addTask { try await check(post) } } }
            while let result = try await group.next() {
                try Task.checkCancellation()
                if let result { found.append(result) }
                if let post = iterator.next() { group.addTask { try await check(post) } }
            }
            return Set(found)
        }
        restricted += posts.filter { checked.contains($0.postID) }.map(\.postID)
        posts.removeAll { checked.contains($0.postID) }
        return BooruBatch(posts: posts, hasMore: rows.count >= Self.pageSize, goldRestrictedIDs: restricted)
    }

    func suggestions(server: BooruServer, token: String) async throws -> [BooruTag] {
        // A folder on this device is read from the device, never asked over the network.
        if server.isLocalFolder { return try await LocalFolderImages.shared.suggestions(server: server, token: token) }
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !token.isEmpty else { return [] }
        let key = server.canonicalAddress + ":" + server.engine.rawValue
        if (autocompleteFallbackUntil[key] ?? .distantPast) < Date() {
            do {
                let raw: Data
                switch server.engine {
                case .danbooru:
                    raw = try await data(server, "autocomplete.json", [("search[type]", "tag_query"), ("search[query]", token), ("limit", "12")])
                case .moebooru:
                    raw = try await data(server, "tag/autocomplete_name.json", [("term", token)])
                case .gelbooru, .oldGelbooru:
                    if server.isGelbooruWebsite {
                        raw = try await data(server, "index.php", [("page", "autocomplete2"), ("type", "tag_query"), ("term", token), ("limit", "12")], authenticated: false)
                    } else {
                        raw = try await data(server, "autocomplete.php", [("q", token)], authenticated: false)
                    }
                }
                return try BooruDecoder.suggestions(raw, server: server)
            } catch {
                try Task.checkCancellation()
                // Older forks may lack the website's autocomplete route. Never
                // turn authentication, validation or rate-limit errors into [].
                switch error {
                case BooruError.unavailable(404), BooruError.unavailable(405), BooruError.invalidResponse:
                    autocompleteFallbackUntil[key] = Date().addingTimeInterval(300)
                default: throw error
                }
            }
        }
        let raw: Data
        switch server.engine {
        case .danbooru:
            raw = try await data(server, "tags.json", [("search[name_matches]", "*" + token + "*"), ("search[order]", "count"), ("limit", "12")])
        case .moebooru:
            raw = try await data(server, "tag.json", [("name", "*" + token + "*"), ("order", "count"), ("limit", "12")])
        case .gelbooru:
            raw = try await data(server, "index.php", [("page", "dapi"), ("s", "tag"), ("q", "index"), ("json", "1"), ("name_pattern", "%" + token + "%"), ("orderby", "count"), ("order", "DESC"), ("limit", "12")])
        case .oldGelbooru:
            // Query the site's tag directory, not tags attached to one post page.
            raw = try await data(server, "index.php", [("page", "tags"), ("s", "list"), ("tags", "*" + token + "*")], authenticated: false)
            return try BooruLegacyHTML.autocompleteTags(raw, matching: token)
        }
        return try BooruDecoder.suggestions(raw, server: server)
    }

    func pools(server: BooruServer, query: String, page: Int) async throws -> [BooruPool] {
        // A folder on this device is read from the device, never asked over the network.
        if server.isLocalFolder { return try await LocalFolderImages.shared.pools(server: server, query: query, page: page) }
        if server.engine.usesGelbooruPages {
            if let id = Int64(query), id > 0 {
                let raw = try await data(server, "index.php", [("page", "pool"), ("s", "show"), ("id", String(id))], authenticated: false)
                let ids = try BooruHTML.postIDs(raw)
                guard !ids.isEmpty else { return [] }
                return [.init(id: id, name: "Pool #\(id)", count: ids.count, hasKnownCount: false)]
            }
            let raw = try await data(server, "index.php", [("page", "pool"), ("s", "list"), ("pid", String(page * 25))], authenticated: false)
            return try BooruHTML.pools(raw)
        }
        let path = server.engine == .danbooru ? "pools.json" : "pool.json"
        let key = server.engine == .danbooru ? "search[name_matches]" : "query"
        let value = server.engine == .danbooru && !query.isEmpty ? "*\(query)*" : query
        var parameters = [("page", String(page + 1)), ("limit", "20")]
        if !value.isEmpty { parameters.append((key, value)) }
        if server.engine == .danbooru {
            // A pool can contain thousands of post IDs. The list needs only its summary.
            parameters.append(("only", "id,name,post_count,description"))
        }
        let raw: Data
        do { raw = try await data(server, path, parameters) }
        catch {
            try Task.checkCancellation()
            let domain = (error as NSError).domain
            guard browserFallback, server.engine == .danbooru,
                  domain == "WKErrorDomain" || domain == NSURLErrorDomain else { throw error }
            // Some protection layers allow navigation but reject browser fetch.
            // Read the public list in the same validated browser, without API credentials.
            let publicParameters = parameters.filter { $0.0 != "only" }
            let html = try await data(server, "pools", publicParameters, authenticated: false)
            return try BooruHTML.danbooruPools(html)
        }
        return try BooruDecoder.rows(raw, key: "pool").compactMap { row in
            guard let name = row["name"] as? String else { return nil }
            return BooruPool(id: Int64(BooruDecoder.integer(row["id"])), name: name, count: BooruDecoder.integer(row["post_count"]), description: row["description"] as? String ?? "", hasKnownCount: row["post_count"] != nil)
        }
    }

    func poolPosts(server: BooruServer, poolID: Int64, page: Int) async throws -> BooruBatch {
        // A folder on this device is read from the device, never asked over the network.
        if server.isLocalFolder { return try await LocalFolderImages.shared.poolPosts(server: server, poolID: poolID, page: page) }
        if server.engine.usesGelbooruPages {
            let key = server.id + ":" + String(poolID)
            let ids: [Int64]
            let hasMore: Bool
            if page > 0, let all = wholePools[key] {
                ids = Array(all.dropFirst(page * Self.pageSize).prefix(Self.pageSize))
                hasMore = (page + 1) * Self.pageSize < all.count
            } else {
                let offset = page == 0 ? 0 : poolOffsets[key]?[page] ?? page * 45
                let raw = try await data(server, "index.php", [("page", "pool"), ("s", "show"), ("id", String(poolID)), ("pid", String(offset))], authenticated: false)
                let all = try BooruHTML.postIDs(raw)
                let next = try BooruHTML.nextPoolOffset(raw, after: offset)
                if page == 0 {
                    wholePools.removeValue(forKey: key)
                    poolOffsets[key] = [:]
                }
                if page == 0 && next == nil {
                    // Legacy Gelbooru returns the entire pool regardless of pid.
                    // Page this ID list locally instead of repeatedly loading the same pool.
                    if wholePools.count >= 16 { wholePools.removeAll() }
                    wholePools[key] = all
                    ids = Array(all.prefix(Self.pageSize))
                    hasMore = all.count > Self.pageSize
                } else {
                    ids = all
                    hasMore = next != nil
                    if let next { poolOffsets[key, default: [:]][page + 1] = next }
                }
            }
            // Preserve the pool's order; individual requests are serialized to respect rate limits.
            var posts: [BooruPost] = []
            for id in ids {
                try Task.checkCancellation()
                if server.engine == .oldGelbooru {
                    let response = try await data(server, "index.php", [("page", "post"), ("s", "view"), ("id", String(id))], authenticated: false)
                    posts.append(try BooruLegacyHTML.post(response, server: server, id: id))
                    continue
                }
                do {
                    let response = try await data(server, "index.php", [("page", "dapi"), ("s", "post"), ("q", "index"), ("json", "1"), ("id", String(id))])
                    let decoded = try BooruDecoder.rows(response, key: "post").map { try BooruDecoder.post($0, server: server) }
                    if decoded.isEmpty {
                        let html = try await data(server, "index.php", [("page", "post"), ("s", "view"), ("id", String(id))], authenticated: false)
                        posts.append(try BooruLegacyHTML.post(html, server: server, id: id))
                    } else { posts += decoded }
                } catch BooruError.authentication {
                    let response = try await data(server, "index.php", [("page", "post"), ("s", "view"), ("id", String(id))], authenticated: false)
                    posts.append(try BooruLegacyHTML.post(response, server: server, id: id))
                }
                if id != ids.last { try await Task.sleep(for: .milliseconds(150)) }
            }
            return .init(posts: posts, hasMore: hasMore)
        }
        // Danbooru needs ordpool to preserve the authored sequence.
        let term = server.engine == .danbooru ? "ordpool" : "pool"
        return try await posts(server: server, query: "\(term):\(poolID)", page: page)
    }

    func notes(server: BooruServer, postID: Int64) async throws -> [BooruNote] {
        // A folder on this device is read from the device, never asked over the network.
        if server.isLocalFolder { return try await LocalFolderImages.shared.notes(server: server, postID: postID) }
        let raw: Data
        switch server.engine {
        case .oldGelbooru:
            raw = try await postPage(server: server, id: postID, reuse: true)
            return try BooruLegacyHTML.notes(raw)
        case .danbooru:
            // Notes may exceed the default page size. Fetch every active page.
            var result: [BooruNote] = []
            var page = 1
            while true {
                let pageData = try await data(server, "notes.json", [("search[post_id]", String(postID)), ("search[is_active]", "true"), ("limit", "200"), ("page", String(page))])
                let rows = try BooruDecoder.rows(pageData, key: "note")
                result += rows.compactMap(BooruDecoder.note)
                if rows.count < 200 { return result }
                page += 1
                try Task.checkCancellation()
            }
        case .moebooru:
            raw = try await data(server, "note.json", [("post_id", String(postID))])
        case .gelbooru:
            // Gelbooru's current public notes live in data-* attributes on the post page.
            // Legacy DAPI instances still expose XML notes.
            if BooruServer.bareHost(server.baseURL) == "gelbooru.com" {
                raw = try await postPage(server: server, id: postID, reuse: true)
                return try BooruHTML.notes(raw)
            }
            raw = try await data(server, "index.php", [("page", "dapi"), ("s", "note"), ("q", "index"), ("json", "1"), ("post_id", String(postID))])
        }
        return try BooruDecoder.rows(raw, key: "note").compactMap(BooruDecoder.note)
    }

    func details(server: BooruServer, post: BooruPost) async throws -> BooruPost {
        // A folder on this device is read from the device, never asked over the network.
        if server.isLocalFolder { return try await LocalFolderImages.shared.details(server: server, post: post) }
        if post.isRemoved { throw BooruPostAccessError.removed }
        // Refresh metadata when resolving missing media or checking a failed URL.
        // Saved posts may predate removal flags or animation conversion metadata.
        if server.engine == .danbooru {
            let raw = try await data(server, "posts/\(post.postID).json", [("only", Self.postFields)])
            guard let row = try JSONSerialization.jsonObject(with: raw) as? [String: Any] else { throw BooruError.invalidResponse }
            let resolved = try BooruDecoder.post(row, server: server)
            guard resolved.postID == post.postID else { throw BooruError.invalidResponse }
            if resolved.viewerURL(original: false) == nil { try await checkDanbooruAccess(server: server, postID: post.postID) }
            return resolved
        }
        guard server.engine.usesGelbooruPages else { return post }
        let raw = try await postPage(server: server, id: post.postID, reuse: false)
        return try BooruLegacyHTML.post(raw, server: server, id: post.postID, preview: post.previewURL)
    }

    func tags(server: BooruServer, names: [String]) async throws -> [BooruTag] {
        // A folder on this device is read from the device, never asked over the network.
        if server.isLocalFolder { return try await LocalFolderImages.shared.tags(server: server, names: names) }
        let names = Array(Set(names.filter { !$0.isEmpty && !$0.contains(",") && !$0.contains(" ") })).sorted()
        var found: [BooruTag] = []
        // A long list is asked in parts so that no address grows past what servers accept.
        for start in stride(from: 0, to: names.count, by: Self.tagBatch) {
            try Task.checkCancellation()
            let part = Array(names[start..<min(start + Self.tagBatch, names.count)])
            let raw: Data
            switch server.engine {
            case .danbooru:
                raw = try await data(server, "tags.json", [("search[name_comma]", part.joined(separator: ",")), ("only", "name,post_count,category"), ("limit", String(part.count))])
            case .gelbooru:
                // Only the Gelbooru website looks several names up at once. Servers on the older
                // engine ignore that field and answer with unrelated tags, so they are asked one name at a time.
                if server.isGelbooruWebsite {
                    raw = try await data(server, "index.php", [("page", "dapi"), ("s", "tag"), ("q", "index"), ("json", "1"), ("names", part.joined(separator: " ")), ("limit", String(part.count))])
                } else if names.count == 1 {
                    raw = try await data(server, "index.php", [("page", "dapi"), ("s", "tag"), ("q", "index"), ("name", part[0])])
                } else { throw BooruError.unsupported }
            case .moebooru, .oldGelbooru:
                throw BooruError.unsupported
            }
            let asked = Set(part)
            // Filter before counting: a server may answer with rows that were not asked for.
            found += try BooruDecoder.suggestions(raw, server: server, limit: .max).filter { asked.contains($0.name) }
        }
        return found
    }

    func wiki(server: BooruServer, tag: String) async throws -> StudyWiki? {
        // A folder on this device is read from the device, never asked over the network.
        if server.isLocalFolder { return try await LocalFolderImages.shared.wiki(server: server, tag: tag) }
        guard server.engine == .danbooru else { throw BooruError.unsupported }
        // Searching by title answers an empty list for a tag without a page, where the page's own address answers 404.
        let raw = try await data(server, "wiki_pages.json", [("search[title]", tag), ("only", "title,body,other_names,is_deleted"), ("limit", "1")])
        return try BooruDecoder.wiki(raw)
    }

    func relatedTags(server: BooruServer, tag: String) async throws -> [StudyRelatedTag] {
        // A folder on this device is read from the device, never asked over the network.
        if server.isLocalFolder { return try await LocalFolderImages.shared.relatedTags(server: server, tag: tag) }
        guard server.engine == .danbooru else { throw BooruError.unsupported }
        let raw = try await data(server, "related_tag.json", [("query", tag), ("limit", "24")])
        return try BooruDecoder.relatedTags(raw, excluding: tag)
    }

    private func checkDanbooruAccess(server: BooruServer, postID: Int64) async throws {
        try Task.checkCancellation()
        let credentials = try BooruKeychain.read(serverID: server.id)
        let cookies = await BooruBrowserSession.cookies(for: server)
        let revision = await BooruBrowserSession.accessRevision(for: server)
        try Task.checkCancellation()
        // Keep only a process-local hash in cache keys. Credential/cookie changes
        // and a completed browser validation immediately permit a fresh check.
        var scope = Hasher()
        scope.combine(credentials.account); scope.combine(credentials.apiKey); scope.combine(revision)
        for cookie in cookies.sorted(by: { ($0.domain, $0.path, $0.name) < ($1.domain, $1.path, $1.name) }) {
            scope.combine(cookie.domain); scope.combine(cookie.path); scope.combine(cookie.name); scope.combine(cookie.value)
        }
        let key = server.id + ":" + server.canonicalAddress + ":" + String(postID) + ":" + String(scope.finalize())
        let waiter = UUID()
        let restricted = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Bool, Error>) in
                guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
                if let result = accessResults[key], Date().timeIntervalSince(result.date) < 60 {
                    continuation.resume(returning: result.goldRequired); return
                }
                if var flight = accessFlights[key] {
                    flight.waiters[waiter] = continuation; accessFlights[key] = flight; return
                }
                let token = UUID()
                let task = Task {
                    let result: Result<Bool, Error>
                    do {
                        _ = try await self.data(server, "posts/\(postID)", [])
                        try Task.checkCancellation()
                        result = .success(false)
                    } catch BooruPostAccessError.goldRequired { result = .success(true) }
                    catch { result = .failure(error) }
                    self.finishAccess(key, token: token, result: result)
                }
                accessFlights[key] = AccessFlight(token: token, task: task, waiters: [waiter: continuation])
            }
        } onCancel: { Task { await self.cancelAccess(key, waiter: waiter) } }
        try Task.checkCancellation()
        if restricted { throw BooruPostAccessError.goldRequired }
    }

    private func finishAccess(_ key: String, token: UUID, result: Result<Bool, Error>) {
        guard let flight = accessFlights[key], flight.token == token else { return }
        accessFlights.removeValue(forKey: key)
        if case .success(let restricted) = result {
            if accessResults.count >= 128, let oldest = accessResults.min(by: { $0.value.date < $1.value.date })?.key {
                accessResults.removeValue(forKey: oldest)
            }
            accessResults[key] = AccessResult(goldRequired: restricted, date: Date())
        }
        for waiter in flight.waiters.values { waiter.resume(with: result) }
    }

    private func cancelAccess(_ key: String, waiter: UUID) {
        guard var flight = accessFlights[key], let continuation = flight.waiters.removeValue(forKey: waiter) else { return }
        continuation.resume(throwing: CancellationError())
        if flight.waiters.isEmpty { accessFlights.removeValue(forKey: key); flight.task.cancel() }
        else { accessFlights[key] = flight }
    }

    /// The public post document contains both media URLs and notes. Share concurrent
    /// requests and let the following notes request reuse it, without caching failed responses.
    private func postPage(server: BooruServer, id: Int64, reuse: Bool) async throws -> Data {
        let key = server.id + ":" + server.canonicalAddress + ":" + String(id)
        if reuse, let cached = postPages[key], Date().timeIntervalSince(cached.date) < 60 { return cached.data }
        if let pending = pendingPostPages[key] {
            let result = try await pending.value
            try Task.checkCancellation()
            return result
        }
        let task = Task {
            try await self.data(server, "index.php", [("page", "post"), ("s", "view"), ("id", String(id))], authenticated: false)
        }
        pendingPostPages[key] = task
        defer { pendingPostPages[key] = nil }
        let result = try await task.value
        if postPages.count >= 16 { postPages.removeAll() }
        // Bound retained HTML to 8 MB (16 documents), separate from image caches.
        if result.count <= 512 * 1024 { postPages[key] = .init(data: result, date: Date()) }
        else { postPages[key] = nil }
        try Task.checkCancellation()
        return result
    }

    private func publicPosts(server: BooruServer, query: String, page: Int) async throws -> BooruBatch {
        let key = server.id + ":" + query
        // A page reached by scrolling starts where the page before said; one jumped to, where its pager's link does.
        let offset = page == 0 ? 0 : publicOffsets[key]?[page] ?? Self.publicOffset(engine: server.engine, page: page)
        var parameters = [("page", "post"), ("s", "list")]
        if !query.isEmpty { parameters.append(("tags", query)) }
        if offset > 0 { parameters.append(("pid", String(offset))) }
        let html = try await data(server, "index.php", parameters, authenticated: false, publicURL: page == 0 ? nil : publicPages[key]?[page])
        let posts = try BooruLegacyHTML.posts(html, server: server)
        let next = try BooruLegacyHTML.nextOffset(html, after: offset)
        let nextPage = try BooruLegacyHTML.nextPageURL(html, server: server, after: offset)
        if page == 0 {
            if publicOffsets.count > 32 { publicOffsets.removeAll(); publicPages.removeAll() }
            publicOffsets[key] = [:]
            publicPages[key] = [:]
        }
        if let next, let nextPage {
            publicOffsets[key, default: [:]][page + 1] = next
            publicPages[key, default: [:]][page + 1] = nextPage
        }
        return .init(posts: posts, hasMore: nextPage != nil)
    }
}

enum BooruDecoder {
    static func integer(_ value: Any?) -> Int {
        if let n = value as? NSNumber { return n.intValue }
        return Int(value as? String ?? "") ?? 0
    }
    static func rows(_ data: Data, key: String) throws -> [[String: Any]] {
        if let json = try? JSONSerialization.jsonObject(with: data) {
            if let rows = json as? [[String: Any]] { return rows }
            if let object = json as? [String: Any] {
                if object["success"] as? Bool == false || object["error"] != nil { throw BooruError.invalidResponse }
                if let rows = object[key] as? [[String: Any]] { return rows }
                if let row = object[key] as? [String: Any] { return [row] }
                if let attributes = object["@attributes"] as? [String: Any], integer(attributes["count"]) == 0 { return [] }
            }
            throw BooruError.invalidResponse
        }
        let parser = XMLParser(data: data)
        let delegate = BooruXMLRows(element: key)
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), delegate.validRoot else { throw BooruError.invalidResponse }
        return delegate.rows
    }
    static func safeURL(_ value: Any?, base: URL) -> URL? {
        guard let string = value as? String, !string.isEmpty,
              var url = URL(string: string, relativeTo: base.appendingPathComponent("/"))?.absoluteURL,
              url.host != nil, url.user == nil, url.password == nil else { return nil }
        // A self-hosted server behind an HTTPS reverse proxy can report its own media as
        // http:// (some build URLs from the request they see). The app reached that
        // host over HTTPS, so upgrade it; plain HTTP on any other host stays rejected.
        if url.scheme?.lowercased() == "http", url.port == nil || url.port == 80,
           url.host?.lowercased() == base.host?.lowercased(),
           var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.scheme = "https"; parts.port = base.port
            guard let upgraded = parts.url else { return nil }
            url = upgraded
        }
        guard url.scheme == "https" else { return nil }
        return url
    }
    /// The first candidate that is a usable URL, so a null, empty or unsafe field
    /// falls through to the next one instead of hiding it.
    static func firstURL(_ values: [Any?], base: URL) -> URL? {
        for value in values { if let url = safeURL(value, base: base) { return url } }
        return nil
    }
    static func post(_ row: [String: Any], server: BooruServer) throws -> BooruPost {
        let id = integer(row["id"])
        guard id > 0 else { throw BooruError.invalidResponse }
        let variants = (row["media_asset"] as? [String: Any])?["variants"] as? [[String: Any]] ?? []
        func variant(_ type: String) -> Any? { variants.first { $0["type"] as? String == type }?["url"] }
        let file = firstURL([row["file_url"], variant("original")], base: server.baseURL)
        let preview = firstURL([row["preview_file_url"], row["preview_url"], variant("180x180"), variant("360x360"), variant("720x720")], base: server.baseURL)
        let tags = (row["tag_string"] as? String ?? row["tags"] as? String ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
        let artists = (row["tag_string_artist"] as? String ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
        var categories: [String: Int] = [:]
        for (field, category) in [("tag_string_artist", 1), ("tag_string_copyright", 3), ("tag_string_character", 4), ("tag_string_meta", 5)] {
            for tag in (row[field] as? String ?? "").split(whereSeparator: \.isWhitespace) { categories[String(tag)] = category }
        }
        // The viewing-size sample, as Boorusama reads it: Danbooru's sample variant or `large_file_url`,
        // Moebooru's and Gelbooru's `sample_url`; never a grid thumbnail. Full-size copies are variants.
        let sample = firstURL([variant("sample"), row["sample_url"], row["large_file_url"], row["jpeg_url"], variant("full")], base: server.baseURL)
        var sizes: [String: URL] = [:]
        for name in ["180x180", "360x360", "720x720"] { sizes[name] = safeURL(variant(name), base: server.baseURL) }
        sizes["full"] = firstURL([variant("full"), row["jpeg_url"]], base: server.baseURL)
        let small = variants.first { $0["type"] as? String == "720x720" }
            ?? variants.first { $0["type"] as? String == "sample" }
        let reduced = small.flatMap { safeURL($0["url"], base: server.baseURL) }

        let fileExtension = (row["file_ext"] as? String ?? file?.pathExtension ?? "").lowercased()
        let videoVariants = variants.filter { variant in
            let ext = (variant["file_ext"] as? String ?? safeURL(variant["url"], base: server.baseURL)?.pathExtension ?? "").lowercased()
            return BooruPost.videoExtensions.contains(ext)
        }
        let animationVariant = videoVariants.first { $0["type"] as? String == "sample" } ?? videoVariants.first
        let legacyVideo = [row["large_file_url"], row["sample_url"]].compactMap { safeURL($0, base: server.baseURL) }
            .first { BooruPost.videoExtensions.contains($0.pathExtension.lowercased()) }
        let animationVideo = fileExtension == "zip" ? (animationVariant.flatMap { safeURL($0["url"], base: server.baseURL) } ?? legacyVideo) : nil
        var rating = row["rating"] as? String ?? ""
        if !server.usesModernRatings && rating == "s" { rating = "g" } // Legacy s means safe, not sensitive.
        return .init(serverID: server.id, postID: Int64(id), previewURL: preview, sampleURL: sample, fileURL: file,
                     width: integer(row["image_width"] ?? row["width"]), height: integer(row["image_height"] ?? row["height"]),
                     tags: tags, artists: artists, rating: rating, score: integer(row["score"]),
                     fileExtension: fileExtension,
                     poolIDs: (row["pool_ids"] as? [Any] ?? []).map { Int64(integer($0)) }.filter { $0 > 0 },
                     metadataTags: (row["tag_string_meta"] as? String).map { $0.split(whereSeparator: \.isWhitespace).map(String.init) },
                     favoriteCount: row["fav_count"].map(integer), upvoteCount: row["up_score"].map(integer), commentCount: row["comment_count"].map(integer), reducedDataURL: reduced,
                     tagCategories: categories.isEmpty ? nil : categories,
                     animated: variants.contains { $0["type"] as? String == "full" } ? false : nil, animationVideoURL: animationVideo,
                     isDeleted: row["is_deleted"] as? Bool, isBanned: row["is_banned"] as? Bool, imageVariants: sizes.isEmpty ? nil : sizes)
    }
    static func suggestions(_ data: Data, server: BooruServer, limit: Int = 12) throws -> [BooruTag] {
        if let names = try? JSONSerialization.jsonObject(with: data) as? [String] {
            return Array(names.filter { !$0.isEmpty }.prefix(limit)).map { BooruTag(name: $0, count: 0, category: 0) }
        }
        var seen = Set<String>()
        return Array(try rows(data, key: "tag").compactMap { row -> BooruTag? in
            // value is the canonical tag; label may contain spaces, an alias or a count.
            guard let name = (row["value"] ?? row["name"]) as? String, !name.isEmpty, seen.insert(name).inserted else { return nil }
            let count: Int
            if let value = row["post_count"] ?? row["count"] { count = integer(value) }
            else if let label = row["label"] as? String,
                    let match = BooruHTML.matches(#"\(([0-9,]+)\)\s*$"#, label).first {
                count = Int(match[1].replacingOccurrences(of: ",", with: "")) ?? 0
            } else { count = 0 }
            let category = integer(row["category"] ?? row["type"])
            return BooruTag(name: name, count: count, category: category, isMetadata: server.engine == .danbooru && category == 5)
        }.prefix(limit))
    }

    static func wiki(_ data: Data) throws -> StudyWiki? {
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { throw BooruError.invalidResponse }
        guard let row = rows.first(where: { $0["is_deleted"] as? Bool != true }), let title = row["title"] as? String else { return nil }
        let body = (row["body"] as? String ?? "").replacingOccurrences(of: "\r\n", with: "\n")
        let names = (row["other_names"] as? [String] ?? []).filter { !$0.isEmpty }
        guard !body.isEmpty || !names.isEmpty else { return nil }
        return StudyWiki(title: title, body: String(body.prefix(40_000)), otherNames: Array(names.prefix(24)))
    }

    static func relatedTags(_ data: Data, excluding asked: String) throws -> [StudyRelatedTag] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["related_tags"] as? [[String: Any]] else { throw BooruError.invalidResponse }
        return rows.compactMap { row in
            guard let tag = row["tag"] as? [String: Any], let name = tag["name"] as? String, !name.isEmpty, name != asked else { return nil }
            return StudyRelatedTag(name: name, category: integer(tag["category"]), count: integer(tag["post_count"]),
                                   frequency: (row["frequency"] as? NSNumber)?.doubleValue ?? 0)
        }
    }

    static func note(_ row: [String: Any]) -> BooruNote? {
        if let active = row["is_active"], ["false", "0"].contains(String(describing: active).lowercased()) { return nil }
        guard let body = row["body"] as? String else { return nil }
        return .init(id: Int64(integer(row["id"])), x: Double(integer(row["x"])), y: Double(integer(row["y"])),
                     width: Double(integer(row["width"])), height: Double(integer(row["height"])), body: BooruHTML.plainText(body))
    }
}

private final class BooruXMLRows: NSObject, XMLParserDelegate {
    let element: String
    var rows: [[String: Any]] = []
    var validRoot = false
    private var current: [String: Any]?
    private var field: String?
    private var text = ""
    init(element: String) { self.element = element }
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        if name == element + "s" { validRoot = true }
        if name == element { current = attributes }
        else if current != nil { field = name; text = "" }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if name == element, let row = current { rows.append(row); current = nil; field = nil }
        else if name == field { current?[name] = text; field = nil }
    }
}

/// Only extracts inert metadata; no remote markup or JavaScript is executed.
enum BooruHTML {
    static func matches(_ pattern: String, _ string: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return [] }
        return regex.matches(in: string, range: NSRange(string.startIndex..., in: string)).map { match in
            (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: string).map { String(string[$0]) } ?? "" }
        }
    }
    static func decode(_ value: String) -> String {
        var value = value
        for match in matches("&#(x[0-9a-f]+|[0-9]+);", value).reversed() {
            let token = match[1]
            let number = token.lowercased().hasPrefix("x") ? UInt32(token.dropFirst(), radix: 16) : UInt32(token)
            if let number, let scalar = UnicodeScalar(number) { value = value.replacingOccurrences(of: match[0], with: String(scalar)) }
        }
        for (key, replacement) in [("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&rsquo;", "’"), ("&lsquo;", "‘"), ("&rdquo;", "”"), ("&ldquo;", "“"), ("&amp;", "&")] {
            value = value.replacingOccurrences(of: key, with: replacement)
        }
        return value
    }
    static func plainText(_ text: String) -> String {
        decode(text.replacingOccurrences(of: "(?i)<br\\s*/?>|</p>", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func attributes(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for m in matches("([a-z0-9_-]+)\\s*=\\s*([\"'])(.*?)\\2", text) { result[m[1].lowercased()] = decode(m[3]) }
        return result
    }
    static func html(_ data: Data) throws -> String {
        guard let html = String(data: data, encoding: .utf8), html.contains("<html"),
              !html.contains("Just a moment..."), !html.contains("cf-chl-") else { throw BooruError.invalidResponse }
        return html
    }
    static func pools(_ data: Data) throws -> [BooruPool] {
        let document = try html(data)
        var counts: [Int64: Int] = [:]
        for row in matches("<tr\\b[^>]*>(.*?)</tr>", document) {
            let cells = matches("<td\\b[^>]*>(.*?)</td>", row[1])
            guard cells.count >= 3, let link = matches("<a\\b([^>]*)>", cells[0][1]).first,
                  let id = poolID(attributes(link[1])["href"]),
                  let count = Int(plainText(cells[2][1]).replacingOccurrences(of: ",", with: "")) else { continue }
            counts[id] = count
        }
        var seen = Set<Int64>()
        return matches("<a\\b([^>]*)>(.*?)</a>", document).compactMap { m in
            guard let id = poolID(attributes(m[1])["href"]), seen.insert(id).inserted else { return nil }
            return BooruPool(id: id, name: plainText(m[2]), count: counts[id] ?? 0, hasKnownCount: counts[id] != nil)
        }
    }
    private static func poolID(_ href: String?) -> Int64? {
        guard let href, let c = URLComponents(string: href),
              c.queryItems?.contains(where: { $0.name == "page" && $0.value == "pool" }) == true,
              c.queryItems?.contains(where: { $0.name == "s" && $0.value == "show" }) == true,
              let raw = c.queryItems?.first(where: { $0.name == "id" })?.value else { return nil }
        return Int64(raw)
    }
    static func danbooruPools(_ data: Data) throws -> [BooruPool] {
        let document = try html(data)
        guard matches("\\bid=[\"']c-pools[\"']", document).isEmpty == false else { throw BooruError.invalidResponse }
        var seen = Set<Int64>()
        return matches("<tr\\b[^>]*>(.*?)</tr>", document).compactMap { row in
            let cells = matches("<td\\b[^>]*>(.*?)</td>", row[1])
            guard let nameCell = cells.first else { return nil }
            for link in matches("<a\\b([^>]*)>(.*?)</a>", nameCell[1]) {
                guard let href = attributes(link[1])["href"],
                      let raw = matches("(?:^|/)pools/([0-9]+)$", href).first?[1],
                      let id = Int64(raw), seen.insert(id).inserted else { continue }
                let count = cells.count > 1 ? Int(plainText(cells[1][1]).replacingOccurrences(of: ",", with: "")) ?? 0 : 0
                return BooruPool(id: id, name: plainText(link[2]), count: count, hasKnownCount: cells.count > 1)
            }
            return nil
        }
    }

    static func postIDs(_ data: Data) throws -> [Int64] {
        var seen = Set<Int64>()
        return matches("<(?:a|span|article)\\b([^>]*)>", try html(data)).compactMap { match in
            let attrs = attributes(match[1])
            let markedID = attrs["id"].flatMap { matches("^p([0-9]+)$", $0).first?[1] }.flatMap(Int64.init)
            let components = attrs["href"].flatMap(URLComponents.init(string:))
            let isPost = components?.queryItems?.contains { $0.name == "page" && $0.value == "post" } == true
                && components?.queryItems?.contains { $0.name == "s" && $0.value == "view" } == true
            let linkedID = isPost ? components?.queryItems?.first { $0.name == "id" }?.value.flatMap(Int64.init) : nil
            guard let id = markedID ?? linkedID, seen.insert(id).inserted else { return nil }
            return id
        }
    }
    static func nextPoolOffset(_ data: Data, after offset: Int) throws -> Int? {
        try matches("<a\\b([^>]*)>", html(data)).compactMap { match -> Int? in
            guard let href = attributes(match[1])["href"], let components = URLComponents(string: href),
                  components.queryItems?.contains(where: { $0.name == "page" && $0.value == "pool" }) == true,
                  let value = components.queryItems?.first(where: { $0.name == "pid" })?.value,
                  let number = Int(value), number > offset else { return nil }
            return number
        }.min()
    }
    static func notes(_ data: Data) throws -> [BooruNote] {
        let html = try html(data)
        return matches("<article\\b([^>]*)>", html).enumerated().compactMap { index, match in
            let attrs = attributes(match[1])
            guard let body = attrs["data-body"], let x = Double(attrs["data-x"] ?? ""), let y = Double(attrs["data-y"] ?? ""),
                  let w = Double(attrs["data-width"] ?? ""), let h = Double(attrs["data-height"] ?? "") else { return nil }
            return .init(id: Int64(index + 1), x: x, y: y, width: w, height: h, body: plainText(body))
        }
    }
}
