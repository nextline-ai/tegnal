import Foundation

/// Test hosts and previews must never rewrite an installed app’s connection.
enum ContentPreferences {
    /// Worked out once: the launch arguments and test host never change while the app runs, and
    /// every card on screen asks (through the connected websites) as it is drawn.
    static let isIsolated: Bool = {
        #if DEBUG
        let info = ProcessInfo.processInfo
        return info.environment["XCTestConfigurationFilePath"] != nil || NSClassFromString("XCTestCase") != nil
            || info.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
            || info.arguments.contains("--native-content-ui-test") || info.arguments.contains("--booru-ui-test") || info.arguments.contains("--video-ui-test")
            || info.arguments.contains("--booru-live-test")
        #else
        return false
        #endif
    }()
    private static let isolated = UserDefaults(suiteName: "work.nextline.tegnal.content-tests")!
    static var defaults: UserDefaults { isIsolated ? isolated : .standard }
}

/// The connected website a request is for. Lists that show every connected website at once
/// read the other websites inside their scope, so the checked website never has to change:
/// what was learned about a website that is not checked lives in its saved snapshot.
enum SiteScope {
    @TaskLocal static var site: String?

    /// The website a scope names when it is not the checked one.
    static var other: String? {
        guard let site, !site.isEmpty, site != (ContentPreferences.defaults.string(forKey: "manga.site_address") ?? "") else { return nil }
        return site
    }
}

/// Connection settings as a request sees them: those of the checked website, or inside a
/// `SiteScope` for another website, that website's saved snapshot.
final class ScopedPreferences: @unchecked Sendable {
    static let shared = ScopedPreferences()
    /// Snapshots change from several requests at once.
    static let lock = NSRecursiveLock()
    static let snapshotsKey = "manga.siteSnapshots"
    private static var scopedKeys: Set<String> { Set(MangaUrls.resolvedKeys + MangaUrls.accountKeys) }
    private var base: UserDefaults { ContentPreferences.defaults }

    private func snapshotValue(_ key: String, site: String) -> Any? {
        Self.lock.withLock { ((base.dictionary(forKey: Self.snapshotsKey) ?? [:])[site] as? [String: Any])?[key] }
    }
    private func updateSnapshot(site: String, _ change: (inout [String: Any]) -> Void) {
        Self.lock.withLock {
            var snapshots = base.dictionary(forKey: Self.snapshotsKey) ?? [:]
            var saved = snapshots[site] as? [String: Any] ?? [:]
            change(&saved)
            snapshots[site] = saved
            base.set(snapshots, forKey: Self.snapshotsKey)
        }
    }
    private func scoped(_ key: String) -> String? {
        guard let site = SiteScope.other, key == "manga.site_address" || Self.scopedKeys.contains(key) else { return nil }
        return site
    }

    func object(forKey key: String) -> Any? {
        guard let site = scoped(key) else { return base.object(forKey: key) }
        return key == "manga.site_address" ? site : snapshotValue(key, site: site)
    }
    func string(forKey key: String) -> String? { scoped(key) == nil ? base.string(forKey: key) : object(forKey: key) as? String }
    func stringArray(forKey key: String) -> [String]? { scoped(key) == nil ? base.stringArray(forKey: key) : object(forKey: key) as? [String] }
    func bool(forKey key: String) -> Bool { scoped(key) == nil ? base.bool(forKey: key) : object(forKey: key) as? Bool ?? false }
    func integer(forKey key: String) -> Int { scoped(key) == nil ? base.integer(forKey: key) : object(forKey: key) as? Int ?? 0 }
    func dictionary(forKey key: String) -> [String: Any]? { base.dictionary(forKey: key) }
    func set(_ value: Any?, forKey key: String) {
        guard let site = scoped(key), key != "manga.site_address" else { base.set(value, forKey: key); return }
        updateSnapshot(site: site) { $0[key] = value }
    }
    func removeObject(forKey key: String) {
        guard let site = scoped(key), key != "manga.site_address" else { base.removeObject(forKey: key); return }
        updateSnapshot(site: site) { $0.removeValue(forKey: key) }
    }
}

public enum MangaUrls {
    static var preferences: ScopedPreferences { .shared }
    enum Backend: String, CaseIterable, Sendable {
        case indexed, document, keyed, paged
        /// Catalogs whose accounts keep favorites the app can read and change.
        var keepsFavorites: Bool { self != .indexed }
        /// The short name the connection sheet shows for this kind of website.
        var title: String {
            switch self {
            case .indexed: return "Indexed"
            case .keyed: return "Keyed"
            case .document: return "Document"
            case .paged: return "Paged"
            }
        }
    }
    static var backend: Backend {
        guard preferences.string(forKey: "manga.resolved_backend_site") == home else { return .indexed }
        return Backend(rawValue: preferences.string(forKey: "manga.resolved_protocol") ?? "") ?? .indexed
    }
    public static var configuredHome: String {
        let saved = preferences.string(forKey: "manga.site_address")
        if let saved, !saved.isEmpty {
            let clean = saved.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.contains("://") {
                return clean.hasSuffix("/") ? clean : clean + "/"
            } else {
                return "https://\(clean)/"
            }
        }
        return ""
    }

    public static var home: String {
        configuredHome
    }

    public static var configuredHost: String {
        URL(string: home)?.host?.lowercased() ?? ""
    }

    public static var source: String { String(home.dropLast(home.hasSuffix("/") ? 1 : 0)) }

    public static func galleryUrl(for galleryId: Int64) -> String {
        guard !home.isEmpty else { return "" }
        switch backend {
        case .document: return "\(home)r/\(galleryId)"
        case .paged: return "\(home)reader/\(galleryId)"
        case .keyed: return keyedGalleryURL(galleryId)
        case .indexed: return "\(home)galleries/\(galleryId).html"
        }
    }

    public static func readerUrl(for galleryId: Int64, page: Int = 1) -> String {
        guard !home.isEmpty else { return "" }
        switch backend {
        case .document: return "\(home)r/\(galleryId)#\(max(1, page))"
        case .paged: return "\(home)reader/\(galleryId)#\(max(1, page))"
        case .keyed: return keyedGalleryURL(galleryId)
        case .indexed: return "\(home)reader/\(galleryId).html#\(max(1, page))"
        }
    }

    /// Without its key a work is still one search away.
    private static func keyedGalleryURL(_ galleryId: Int64) -> String {
        if let key = GalleryKeys.shared.key(for: galleryId) { return "\(home)g/\(galleryId)/\(key)/" }
        var url = URLComponents(string: home)!
        url.queryItems = [URLQueryItem(name: "f_search", value: "gid:\(galleryId)")]
        return url.url?.absoluteString ?? home
    }

    public static func artistAllUrl(for artist: String) -> String {
        guard !home.isEmpty else { return "" }
        let trimmed = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? trimmed
        if backend == .keyed {
            var url = URLComponents(string: home)!
            url.queryItems = [URLQueryItem(name: "f_search", value: KeyedCatalogSource.remoteTerm("artist:" + trimmed.replacingOccurrences(of: " ", with: "_")))]
            return url.url?.absoluteString ?? ""
        }
        if backend == .paged {
            return "\(home)search/artist:" + (trimmed.replacingOccurrences(of: "_", with: " ").addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "")
        }
        if backend == .document {
            var url = URLComponents(string: home)!
            url.queryItems = [URLQueryItem(name: "search", value: "artist:" + trimmed.replacingOccurrences(of: " ", with: "_"))]
            return url.url?.absoluteString ?? ""
        }
        return "\(home)artist/\(encoded)-all.html"
    }

    public static var dataHost: String {
        if hasResolvedBackend, let resolved = preferences.string(forKey: "manga.resolved_data_host"), !resolved.isEmpty {
            return resolved
        }
        guard !configuredHost.isEmpty else { return "" }
        return "ltn." + configuredHost
    }

    public static var dataBaseURL: String {
        dataHost.isEmpty ? "" : "https://\(dataHost)/"
    }

    public static var cdnHost: String {
        if hasResolvedBackend, let resolved = preferences.string(forKey: "manga.resolved_cdn_host"), !resolved.isEmpty {
            return resolved
        }
        return configuredHost
    }

    /// A discovered backend belongs to the exact address the user connected.
    /// Persist it across launches; only a connection failure or site change refreshes it.
    static var hasResolvedBackend: Bool {
        let defaults = preferences
        return !home.isEmpty && defaults.string(forKey: "manga.resolved_backend_site") == home
            && !(defaults.string(forKey: "manga.resolved_data_host") ?? "").isEmpty
            && !(defaults.string(forKey: "manga.resolved_cdn_host") ?? "").isEmpty
    }

    /// Read host declarations, never execute downloaded JavaScript. Frontend
    /// gallery HTML links are not data endpoints and must not become the backend.
    @discardableResult
    public static func extractBackend(from text: String) -> Bool {
        extractBackend(from: text, site: home)
    }

    @discardableResult
    static func extractBackend(from text: String, site: String) -> Bool {
        guard !site.isEmpty, home == site else { return false }
        guard let (dataHost, cdn) = indexedBackendHosts(in: text), home == site else { return false }
        let defaults = preferences
        if defaults.string(forKey: "manga.resolved_backend_site") != site {
            defaults.removeObject(forKey: "manga.resolved_media_hosts")
            defaults.removeObject(forKey: "manga.resolved_preview_base")
        }
        defaults.set(dataHost, forKey: "manga.resolved_data_host")
        defaults.set(cdn, forKey: "manga.resolved_cdn_host")
        defaults.set(site, forKey: "manga.resolved_backend_site")
        defaults.set(Backend.indexed.rawValue, forKey: "manga.resolved_protocol")
        return true
    }

    /// Protocol recognition without changing the user’s configured connection.
    static func indexedBackendHosts(in text: String) -> (dataHost: String, cdn: String)? {
        func capture(_ pattern: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[range]).lowercased()
        }
        let domainPattern = #"(?:var|let|const)\s+domain\s*=\s*['"]([a-z0-9-]+(?:\.[a-z0-9-]+)+)['"]"#
        // The current indexed frontend derives domain from a literal domain2.
        // Recognize that declaration without evaluating downloaded JavaScript.
        let derivedDomainPattern = #"(?:var|let|const)\s+domain\s*=\s*[^;\n]*['"]ltn\.['"]\s*\+\s*domain2\b"#
        let domain2Pattern = #"(?:var|let|const)\s+domain2\s*=\s*['"]([a-z0-9-]+(?:\.[a-z0-9-]+)+)['"]"#
        let endpointPattern = #"(?:(?:https?:)?//)([a-z0-9-]+(?:\.[a-z0-9-]+)+)/(?:gg\.js(?:[?"'\s>]|$)|galleries/[0-9]+\.js(?:[?"'\s>]|$))"#
        let scriptPattern = #"(?:(?:https?:)?//)(ltn\.[a-z0-9-]+(?:\.[a-z0-9-]+)+)/common\.js(?:[?"'\s>]|$)"#
        let dataHost: String, cdn: String
        let derivedDomain = text.range(of: derivedDomainPattern, options: [.regularExpression, .caseInsensitive]) != nil
            ? capture(domain2Pattern) : nil
        if let domain = capture(domainPattern) ?? derivedDomain {
            cdn = domain.hasPrefix("ltn.") ? String(domain.dropFirst(4)) : domain
            dataHost = "ltn." + cdn
        } else if let host = capture(endpointPattern) ?? capture(scriptPattern) {
            dataHost = host
            cdn = host.hasPrefix("ltn.") ? String(host.dropFirst(4)) : host
        } else { return nil }
        guard [dataHost, cdn].allSatisfy({ host in
            host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy {
                !$0.isEmpty && !$0.hasPrefix("-") && !$0.hasSuffix("-")
            }
        }) else { return nil }
        return (dataHost, cdn)
    }

    @discardableResult
    static func extractDocumentBackend(from text: String, site: String) -> Bool {
        guard home == site, let host = URL(string: site)?.host,
              isDocumentPage(text) else { return false }
        let defaults = preferences
        if defaults.string(forKey: "manga.resolved_backend_site") != site { defaults.removeObject(forKey: "manga.resolved_media_hosts") }
        defaults.set(host, forKey: "manga.resolved_data_host")
        defaults.set(host, forKey: "manga.resolved_cdn_host")
        defaults.set(Backend.document.rawValue, forKey: "manga.resolved_protocol")
        defaults.set(site, forKey: "manga.resolved_backend_site")
        defaults.removeObject(forKey: "manga.resolved_preview_base")
        if let regex = try? NSRegularExpression(pattern: #"thumbServer\s*:\s*(\{[^{}]+\})"#),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let range = Range(match.range(at: 1), in: text),
           let data = String(text[range]).data(using: .utf8),
           let item = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let value = item["url"] as? String, let url = URL(string: value), DocumentCatalogSource.safeMediaURL(url) {
            defaults.set(url.absoluteString, forKey: "manga.resolved_preview_base")
            registerMedia([url], site: site)
        }
        return true
    }

    static func isDocumentPage(_ text: String) -> Bool {
        if text.range(of: #"/js/index\.search\."#, options: .regularExpression) != nil { return true }
        if text.contains("/ajax/search"), text.contains("serverConfig"), text.contains("thumbServer") { return true }
        // A members-only host of the same catalog greets visitors with its sign-in page, which
        // carries the same configuration and posts to the same kind of endpoint.
        if text.contains("serverConfig"), text.contains("thumbServer"), text.range(of: #"action="/ajax/[a-z-]+""#, options: .regularExpression) != nil { return true }
        guard let data = text.data(using: .utf8),
              let gallery = try? DocumentCatalogSource.embeddedObject(data, named: "gallery"),
              (gallery["id"] as? NSNumber)?.int64Value ?? 0 > 0,
              gallery["files"] is [[String: Any]] else { return false }
        return true
    }

    /// A listing whose works link as number plus key, with its own search form.
    static func isKeyedPage(_ text: String) -> Bool {
        guard text.contains("f_search") || text.contains("searchnav") else { return false }
        return !KeyedCatalogSource.links(in: text).isEmpty
    }

    @discardableResult
    static func extractKeyedBackend(from text: String, site: String) -> Bool {
        guard home == site, let host = URL(string: site)?.host?.lowercased(), isKeyedPage(text) else { return false }
        let defaults = preferences
        if defaults.string(forKey: "manga.resolved_backend_site") != site {
            for key in ["manga.resolved_media_hosts", "manga.resolved_preview_base", "manga.resolved_api", "manga.resolved_login"] { defaults.removeObject(forKey: key) }
        }
        defaults.set(host, forKey: "manga.resolved_data_host")
        defaults.set(host, forKey: "manga.resolved_cdn_host")
        defaults.set(Backend.keyed.rawValue, forKey: "manga.resolved_protocol")
        defaults.set(site, forKey: "manga.resolved_backend_site")
        defaults.removeObject(forKey: "manga.account_required")
        return true
    }

    /// A work page names the data endpoint and the sign-in page; keep them when they stay on the site.
    static func extractKeyedEndpoints(from text: String, site: String) {
        guard home == site, let host = URL(string: site)?.host?.lowercased() else { return }
        func value(_ name: String) -> URL? {
            guard let range = text.range(of: #"\b"# + name + #"\s*=\s*"([^"]+)""#, options: .regularExpression) else { return nil }
            let declaration = String(text[range])
            guard let start = declaration.firstIndex(of: "\""), let url = URL(string: String(declaration[declaration.index(after: start)...].dropLast())),
                  url.scheme == "https", url.user == nil, url.password == nil, url.port == nil || url.port == 443,
                  let target = url.host?.lowercased(),
                  target == host || target.hasSuffix("." + SiteAccount.registrableDomain(host)) else { return nil }
            return url
        }
        if let api = value("api_url") { preferences.set(api.absoluteString, forKey: "manga.resolved_api") }
        if let login = value("login_url") { preferences.set(login.absoluteString, forKey: "manga.resolved_login") }
    }

    /// A front page that is only a shell for a script bundle served from the website's own
    /// `/static/js/`, with its interface on a host of the same domain.
    static func isPagedShell(_ text: String) -> Bool {
        text.range(of: #"<script\b[^>]*\bsrc\s*=\s*["']/static/js/main\.[0-9a-f]+\.chunk\.js["']"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// What the connection sheet can tell from the front page alone: a bundle shell that warms up a
    /// connection to an interface host under the website's own domain.
    static func isPagedPage(_ text: String) -> Bool {
        guard isPagedShell(text) else { return false }
        return text.range(of: #"<link\b[^>]*rel\s*=\s*["']preconnect["'][^>]*href\s*=\s*["']https://[a-z0-9-]+\."#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The bundle files a shell page loads or may load later, on its own host: the scripts it names,
    /// then the parts its loader names by number and digest.
    static func pagedBundles(in text: String, home: URL) -> [URL] {
        var urls: [URL] = []
        func add(_ path: String) {
            guard let url = URL(string: path, relativeTo: home)?.absoluteURL, url.host?.lowercased() == home.host?.lowercased(),
                  url.path.hasPrefix("/static/js/"), url.path.hasSuffix(".chunk.js"), !urls.contains(url) else { return }
            urls.append(url)
        }
        let scripts = (try? NSRegularExpression(pattern: #"<script\b[^>]*\bsrc\s*=\s*["']([^"']+)["']"#, options: .caseInsensitive))?
            .matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range(at: 1), in: text).map { String(text[$0]) } } ?? []
        // The main part names the interface; it goes first.
        for path in scripts.sorted(by: { $0.contains("/main.") && !$1.contains("/main.") }) { add(path) }
        if let map = text.range(of: #""static/js/"\+\(\{[^}]*\}\[e\]\|\|e\)\+"\."\+\{([^}]+)\}\[e\]\+"\.chunk\.js""#, options: .regularExpression) {
            let entries = String(text[map])
            let pairs = (try? NSRegularExpression(pattern: #"(\d+):"([0-9a-f]{6,20})""#))?.matches(in: entries, range: NSRange(entries.startIndex..., in: entries)) ?? []
            for pair in pairs {
                guard let number = Range(pair.range(at: 1), in: entries), let digest = Range(pair.range(at: 2), in: entries) else { continue }
                add("/static/js/\(entries[number]).\(entries[digest]).chunk.js")
            }
        }
        return Array(urls.prefix(40))
    }

    /// Bare `https://host` addresses a bundle declares as string values.
    static func pagedOrigins(in text: String) -> [String] {
        let matches = (try? NSRegularExpression(pattern: #"["'](https://[a-z0-9-]+(?:\.[a-z0-9-]+)+)["']"#))?
            .matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
        var seen = Set<String>()
        return matches.compactMap { Range($0.range(at: 1), in: text).map { String(text[$0]).lowercased() } }.filter { seen.insert($0).inserted }
    }

    /// The path a bundle asks a work's pages from, ending where the number goes (`/x/list?id=`).
    static func pagedPagesPath(in text: String) -> String? {
        guard let range = text.range(of: #""/[a-z0-9_-]+/list\?id=""#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        return String(text[range].dropFirst().dropLast())
    }

    /// Reads the bundle of a shell page for its interface, never running it: the interface host is
    /// the one on the website's domain that lists works by page; the pages endpoint is the bundle's
    /// path on a host of the same domain that answers it with images; covers come from the bundle's
    /// address on the images' own domain.
    static func discoverPagedBackend(from body: String, site: String, transport: ContentTransport) async -> Bool {
        guard home == site, isPagedShell(body), let homepage = URL(string: site), let host = homepage.host?.lowercased() else { return false }
        let domain = SiteAccount.registrableDomain(host)
        var origins: [String] = [], pagesPath: String?
        for url in pagedBundles(in: body, home: homepage) {
            guard home == site, !Task.isCancelled else { return false }
            guard let (data, _) = try? await transport.get(url, limit: 8_000_000, timeout: 12) else { continue }
            let text = String(decoding: data, as: UTF8.self)
            for origin in pagedOrigins(in: text) where !origins.contains(origin) { origins.append(origin) }
            pagesPath = pagesPath ?? pagedPagesPath(in: text)
            if pagesPath != nil, !origins.isEmpty { break }
        }
        guard let pagesPath else { return false }
        let own = origins.filter { URL(string: $0)?.host.map { SiteAccount.registrableDomain($0) == domain } == true }
        var interface: String?, firstID: Int64?
        for origin in own {
            guard let url = URL(string: origin + "/list/1"), let (data, _) = try? await transport.get(url, limit: 2_000_000, timeout: 10),
                  let (rows, _) = try? PagedCatalogSource.parseList(data),
                  let id = rows.lazy.compactMap({ ($0["id"] as? NSNumber)?.int64Value }).first(where: { $0 > 0 }) else { continue }
            interface = origin; firstID = id
            break
        }
        guard let interface, let firstID else { return false }
        var pagesPrefix: String?, imageDomain: String?
        for origin in own {
            guard let url = URL(string: origin + pagesPath + String(firstID)),
                  let (data, _) = try? await transport.get(url, limit: 4_000_000, timeout: 10),
                  let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]],
                  let image = rows.first?["url"] as? String, let imageHost = URL(string: image)?.host?.lowercased() else { continue }
            pagesPrefix = origin + pagesPath; imageDomain = SiteAccount.registrableDomain(imageHost)
            break
        }
        guard let pagesPrefix, let imageDomain, home == site,
              let interfaceHost = URL(string: interface)?.host, let pagesHost = URL(string: pagesPrefix)?.host else { return false }
        let cover = origins.first { URL(string: $0)?.host.map { SiteAccount.registrableDomain($0) == imageDomain } == true }
        let defaults = preferences
        if defaults.string(forKey: "manga.resolved_backend_site") != site {
            for key in ["manga.resolved_media_hosts", "manga.resolved_preview_base", "manga.resolved_api", "manga.resolved_login"] { defaults.removeObject(forKey: key) }
        }
        defaults.set(interfaceHost, forKey: "manga.resolved_data_host")
        defaults.set(pagesHost, forKey: "manga.resolved_cdn_host")
        defaults.set(pagesPrefix, forKey: "manga.resolved_api")
        if let cover { defaults.set(cover, forKey: "manga.resolved_preview_base") } else { defaults.removeObject(forKey: "manga.resolved_preview_base") }
        defaults.set([imageDomain], forKey: "manga.resolved_media_hosts")
        defaults.set(Backend.paged.rawValue, forKey: "manga.resolved_protocol")
        defaults.set(site, forKey: "manga.resolved_backend_site")
        return true
    }

    static var keyedAPI: URL? {
        guard hasResolvedBackend, backend == .keyed else { return nil }
        if let saved = preferences.string(forKey: "manga.resolved_api"), let url = URL(string: saved) { return url }
        return URL(string: home + "api.php")
    }

    /// Where the person signs in: what the site itself named, else the account host it sent visitors
    /// to. A members-only site that names neither shares the account of another connected site.
    static var signInURL: URL? {
        if let own = ownSignInURL { return own }
        guard SiteScope.other == nil else { return nil }
        for site in ComicSites.siblings(of: ComicSites.active) {
            let home = home(forSite: site)
            if let url = SiteScope.$site.withValue(site, operation: { MangaUrls.home == home ? ownSignInURL : nil }) { return url }
        }
        return nil
    }

    private static var ownSignInURL: URL? {
        guard !home.isEmpty else { return nil }
        if let page = accountSignInPage { return page }
        // A catalog of this kind keeps accounts even where works open without one.
        if backend == .document, hasResolvedBackend { return URL(string: home + "account/login") }
        // Its pages open the sign-in window from the account button; its bookmark page shows it.
        if backend == .paged, hasResolvedBackend { return URL(string: home + "bookmark") }
        if backend == .keyed, hasResolvedBackend, let saved = preferences.string(forKey: "manga.resolved_login"), let url = URL(string: saved) { return url }
        if let host = accountHost { return URL(string: "https://\(host)/index.php?act=Login&CODE=00") }
        return backend == .keyed && hasResolvedBackend ? URL(string: home + "favorites.php") : nil
    }

    /// The host a members-only site sends signed-out visitors to.
    static var accountHost: String? {
        guard preferences.string(forKey: "manga.account_site") == home else { return nil }
        return preferences.string(forKey: "manga.account_host")
    }

    /// The site showed nothing to this visitor and asks for an account first.
    static var requiresSignIn: Bool {
        !hasResolvedBackend && preferences.string(forKey: "manga.account_site") == home && preferences.bool(forKey: "manga.account_required")
    }

    static var usesAccount: Bool {
        (hasResolvedBackend && backend == .keyed) || preferences.string(forKey: "manga.account_site") == home
    }

    /// The person signed in for this site, so it gets the account's cookies before its protocol is known.
    static func markUsesAccount(site: String, signInPage: URL? = nil) {
        guard home == site else { return }
        if let signInPage { preferences.set(signInPage.absoluteString, forKey: "manga.account_login") }
        guard !(hasResolvedBackend && backend == .keyed) else { return }
        preferences.set(site, forKey: "manga.account_site")
    }

    /// What belongs to one site's account rather than to its protocol: kept with the site, and
    /// not forgotten when the protocol is looked up again.
    static let accountKeys = ["manga.account_site", "manga.account_host", "manga.account_login"]

    /// The site's own sign-in page, found where it sent a signed-out visitor.
    static var accountSignInPage: URL? {
        guard preferences.string(forKey: "manga.account_site") == home,
              let value = preferences.string(forKey: "manga.account_login"), let url = URL(string: value),
              url.scheme == "https", url.host?.lowercased() == configuredHost else { return nil }
        return url
    }

    /// A catalog whose account signs in on its own pages, not with forum cookies, whether or not
    /// its works need one.
    static var usesSiteSession: Bool { hasResolvedBackend && (backend == .document || backend == .paged) }

    /// The cookie whose arrival means the account signed in, where the site names one: a paged
    /// catalog signs in inside a window on any of its pages and keeps only a token.
    static var sessionCookie: String? { hasResolvedBackend && backend == .paged ? PagedCatalogSource.tokenCookie : nil }

    static func markRequiresSignIn(site: String, accountHost: String?) {
        guard home == site else { return }
        preferences.set(site, forKey: "manga.account_site")
        if let accountHost { preferences.set(accountHost, forKey: "manga.account_host") }
        preferences.set(true, forKey: "manga.account_required")
    }

    static func isIndexedPage(_ text: String) -> Bool {
        guard indexedBackendHosts(in: text) != nil else { return false }
        return text.contains(".nozomi") || text.range(of: #"/(?:common\.js|gg\.js|galleries/[0-9]+\.js)(?:[?"'\s>]|$)"#, options: .regularExpression) != nil
    }

    static func registerMedia(_ urls: [URL], site: String) {
        guard site == home else { return }
        // Keyed and paged catalogs spread images across many hosts under one domain.
        let keyed = backend == .keyed || backend == .paged
        var hosts = Set(preferences.stringArray(forKey: "manga.resolved_media_hosts") ?? [])
        let incoming = urls.filter { backend == .keyed ? KeyedCatalogSource.safeMediaURL($0) : DocumentCatalogSource.safeMediaURL($0) }
            .compactMap { $0.host?.lowercased() }.map { keyed ? SiteAccount.registrableDomain($0) : $0 }
        guard !hosts.isSuperset(of: incoming) else { return }
        hosts.formUnion(incoming)
        preferences.set(Array(hosts.prefix(64)), forKey: "manga.resolved_media_hosts")
    }

    static func allowsMedia(_ host: String) -> Bool {
        guard hasResolvedBackend, backend != .indexed else { return false }
        let hosts = preferences.stringArray(forKey: "manga.resolved_media_hosts") ?? []
        if backend == .keyed || backend == .paged { return hosts.contains { host == $0 || host.hasSuffix("." + $0) } }
        return hosts.contains(host)
    }

    /// Keep discovery anchored to the user's address, including its own common.js.
    static func resolveBackend(transport: ContentTransport = .shared, force: Bool = false) async {
        await MangaBackendResolver.shared.resolve(transport: transport, force: force)
    }

    static func discoverBackend(site: String, transport: ContentTransport, retried: Bool = false) async -> Bool {
        guard let homepage = URL(string: site), !site.isEmpty else { return false }
        let host = homepage.host?.lowercased() ?? ""
        let access = SiteAccount.siteCookie(SiteAccount.accessCookie, host: host)
        // A kind picked when connecting is the only one looked for.
        let expected = ComicSites.expectedKind(forSite: host)
        func looks(for kind: Backend) -> Bool { expected == nil || expected == kind }
        var scripts: [URL] = []
        do {
            let data: Data, response: HTTPURLResponse
            do { (data, response) = try await transport.get(homepage, limit: 1_000_000, timeout: 8) }
            catch {
                // A site that hands signed-out visitors to another host with a one-time
                // token is asking for an account; a plain move to a new address is not.
                if let target = transport.foreignRedirect(from: homepage), let host = target.host?.lowercased(), target.query?.isEmpty == false {
                    markRequiresSignIn(site: site, accountHost: host)
                    return false
                }
                throw error
            }
            guard home == site, !Task.isCancelled else { return false }
            let body = String(decoding: data, as: UTF8.self)
            if looks(for: .indexed), extractBackend(from: body, site: site) { return true }
            if looks(for: .document), extractDocumentBackend(from: body, site: site) {
                // Its works open only for a signed-in visitor; lists stay open to everyone.
                if KeyedCatalogSource.asksForSignIn(body), let page = response.url, page.host?.lowercased() == homepage.host?.lowercased() {
                    markUsesAccount(site: site, signInPage: page)
                }
                return true
            }
            if looks(for: .paged), await discoverPagedBackend(from: body, site: site, transport: transport) { return true }
            if looks(for: .keyed), extractKeyedBackend(from: body, site: site) {
                if let link = KeyedCatalogSource.links(in: body).first,
                   let page = URL(string: "\(site)g/\(link.id)/\(link.key)/"),
                   let (detail, _) = try? await transport.get(page, limit: 2_000_000, timeout: 8) {
                    extractKeyedEndpoints(from: String(decoding: detail, as: UTF8.self), site: site)
                }
                return true
            }
            // A members-only catalog shows signed-out visitors nothing, or only a picture; a short
            // reply of another kind, such as an interface's error, is not that.
            let mime = response.mimeType?.lowercased()
            let shown = body.trimmingCharacters(in: .whitespacesAndNewlines)
            let showsNothing = mime?.hasPrefix("image/") == true || shown.isEmpty
                || (shown.count < 64 && mime?.hasPrefix("text/html") == true)
            if showsNothing {
                let askedBefore = preferences.string(forKey: "manga.account_site") == site
                markRequiresSignIn(site: site, accountHost: nil)
                // The site's account is tried here once, now that the site asks for one; so is access
                // a members-only catalog handed out with this very answer.
                let handedOut = SiteAccount.siteCookie(SiteAccount.accessCookie, host: host)
                let newAccess = handedOut != nil && handedOut != access
                if !retried, SiteAccount.isSignedIn, home == site, !askedBefore || newAccess {
                    return await discoverBackend(site: site, transport: transport, retried: true)
                }
                return false
            }
            let pattern = #"<script\b[^>]*\bsrc\s*=\s*['"]([^'"]+)['"]"#
            let regex = try NSRegularExpression(pattern: pattern, options: .caseInsensitive)
            for match in regex.matches(in: body, range: NSRange(body.startIndex..., in: body)) {
                guard let range = Range(match.range(at: 1), in: body),
                      let url = URL(string: String(body[range]), relativeTo: homepage)?.absoluteURL,
                      url.host?.lowercased() == homepage.host?.lowercased(),
                      url.lastPathComponent == "common.js", !scripts.contains(url) else { continue }
                scripts.append(url)
                if scripts.count == 3 { break }
            }
        } catch { }
        guard looks(for: .indexed) else { return false }
        let common = homepage.appendingPathComponent("common.js")
        if !scripts.contains(common) { scripts.append(common) }
        for url in scripts {
            guard home == site, !Task.isCancelled else { return false }
            if let (data, _) = try? await transport.get(url, limit: 1_000_000, timeout: 8),
               extractBackend(from: String(decoding: data, as: UTF8.self), site: site) { return true }
        }
        return false
    }

    /// Changes whenever the resolved protocol is forgotten, so a failed lookup's cooldown does not outlive it.
    private static let resetLock = NSLock()
    private nonisolated(unsafe) static var resets = 0
    static var resetGeneration: Int { resetLock.withLock { resets } }

    static let resolvedKeys = ["manga.resolved_data_host", "manga.resolved_cdn_host", "manga.resolved_backend_site", "manga.resolved_protocol", "manga.resolved_media_hosts",
                               "manga.resolved_preview_base", "manga.resolved_api", "manga.resolved_login", "manga.account_required", "manga.resolved_features"]

    /// Pages a keyed catalog links to from its own navigation, on its own host.
    enum KeyedFeature: String, CaseIterable, Sendable { case toplist, watched }

    static var keyedFeatures: Set<KeyedFeature> {
        guard hasResolvedBackend, backend == .keyed else { return [] }
        return Set((preferences.stringArray(forKey: "manga.resolved_features") ?? []).compactMap(KeyedFeature.init))
    }

    /// Notes what a keyed catalog's navigation offers, from any of its listing pages.
    static func noteKeyedNavigation(_ text: String, site: String) {
        guard home == site, hasResolvedBackend, backend == .keyed, let host = URL(string: site)?.host?.lowercased() else { return }
        let escaped = NSRegularExpression.escapedPattern(for: host)
        var found = Set<KeyedFeature>()
        if text.range(of: #"href="(?:https://"# + escaped + #")?/toplist\.php"#, options: .regularExpression) != nil { found.insert(.toplist) }
        if text.range(of: #"href="(?:https://"# + escaped + #")?/watched""#, options: .regularExpression) != nil { found.insert(.watched) }
        let current = keyedFeatures
        guard !found.isEmpty, !found.isSubset(of: current) else { return }
        preferences.set(found.union(current).map(\.rawValue).sorted(), forKey: "manga.resolved_features")
    }

    public static func resetResolvedBackend() {
        resetLock.withLock { resets += 1 }
        for key in resolvedKeys { preferences.removeObject(forKey: key) }
    }

    /// The home address of a connected site, from the host the settings keep.
    static func home(forSite site: String) -> String { site.isEmpty ? "" : "https://\(site)/" }

}

/// The comics websites a person connected. One is active at a time; each keeps what was learned
/// about it, so switching back never repeats the check. Sites that number their works the same
/// way can open each other's saved works.
enum ComicSites {
    private static var preferences: UserDefaults { ContentPreferences.defaults }
    private static let listKey = "manga.sites"
    private static let snapshotsKey = "manga.siteSnapshots"
    /// Account details that belong to one site, kept with what was learned about it.
    private static var snapshotKeys: [String] { MangaUrls.resolvedKeys + MangaUrls.accountKeys }

    /// Connected sites by host, the active one included.
    static var all: [String] {
        var sites = preferences.stringArray(forKey: listKey) ?? []
        let active = active
        if !active.isEmpty, !sites.contains(active) { sites.append(active) }
        return sites
    }

    static var active: String { preferences.string(forKey: "manga.site_address") ?? "" }

    static func add(_ site: String) {
        guard !site.isEmpty else { return }
        var sites = all
        if !sites.contains(site) { sites.append(site) }
        preferences.set(sites, forKey: listKey)
    }

    /// Puts the connected sites in a new order of priority. Sites the order leaves out keep their place at the end.
    static func reorder(_ order: [String]) {
        let current = all
        preferences.set(order.filter(current.contains) + current.filter { !order.contains($0) }, forKey: listKey)
    }

    /// Forgets a site and what was learned about it.
    static func remove(_ site: String) {
        ScopedPreferences.lock.lock(); defer { ScopedPreferences.lock.unlock() }
        preferences.set(all.filter { $0 != site }, forKey: listKey)
        var snapshots = preferences.dictionary(forKey: snapshotsKey) ?? [:]
        snapshots.removeValue(forKey: site)
        preferences.set(snapshots, forKey: snapshotsKey)
    }

    /// Keeps what was learned about [old] and brings back what was learned about [new].
    static func switchSite(from old: String, to new: String) {
        guard old != new else { MangaUrls.resetResolvedBackend(); return }
        ScopedPreferences.lock.lock(); defer { ScopedPreferences.lock.unlock() }
        var snapshots = preferences.dictionary(forKey: snapshotsKey) ?? [:]
        if !old.isEmpty {
            let home = MangaUrls.home(forSite: old)
            let owns = preferences.string(forKey: "manga.resolved_backend_site") == home || preferences.string(forKey: "manga.account_site") == home
            if owns {
                var saved: [String: Any] = [:]
                for key in snapshotKeys { if let value = preferences.object(forKey: key) { saved[key] = value } }
                snapshots[old] = saved
            }
        }
        MangaUrls.resetResolvedBackend()
        for key in MangaUrls.accountKeys { preferences.removeObject(forKey: key) }
        if let saved = snapshots[new] as? [String: Any] {
            for (key, value) in saved where snapshotKeys.contains(key) { preferences.set(value, forKey: key) }
        }
        preferences.set(snapshots, forKey: snapshotsKey)
    }

    private static let expectedKindsKey = "manga.expectedKinds"

    /// The kind of website the person picked when connecting it, if they did. Only that kind is
    /// looked for there.
    static func expectedKind(forSite site: String) -> MangaUrls.Backend? {
        (preferences.dictionary(forKey: expectedKindsKey)?[site] as? String).flatMap(MangaUrls.Backend.init)
    }

    /// Keeps the picked kind, and forgets what was learned about the site when it was of another kind.
    static func setExpectedKind(_ kind: MangaUrls.Backend?, forSite site: String) {
        guard !site.isEmpty else { return }
        ScopedPreferences.lock.lock(); defer { ScopedPreferences.lock.unlock() }
        var kinds = preferences.dictionary(forKey: expectedKindsKey) ?? [:]
        kinds[site] = kind?.rawValue
        preferences.set(kinds, forKey: expectedKindsKey)
        guard let kind else { return }
        var snapshots = preferences.dictionary(forKey: snapshotsKey) ?? [:]
        if let saved = snapshots[site] as? [String: Any], let learned = saved["manga.resolved_protocol"] as? String, learned != kind.rawValue {
            snapshots.removeValue(forKey: site)
            preferences.set(snapshots, forKey: snapshotsKey)
        }
    }

    /// How a site's works are reached, once learned.
    static func backend(of site: String) -> MangaUrls.Backend? {
        let home = MangaUrls.home(forSite: site)
        if site == active { return SiteScope.$site.withValue(nil) { MangaUrls.hasResolvedBackend ? MangaUrls.backend : nil } }
        guard let saved = (preferences.dictionary(forKey: snapshotsKey) ?? [:])[site] as? [String: Any],
              saved["manga.resolved_backend_site"] as? String == home else { return nil }
        return MangaUrls.Backend(rawValue: saved["manga.resolved_protocol"] as? String ?? "")
    }

    /// Other connected sites. Every supported site numbers its works the same way, so a number
    /// names the same work on each; they differ only in which works they carry.
    static func siblings(of site: String) -> [String] { all.filter { $0 != site } }
}

/// Coalesce discovery for concurrent covers and lists. Failed discovery has a
/// short cooldown; successful discovery lives in UserDefaults without a timer.
private actor MangaBackendResolver {
    static let shared = MangaBackendResolver()
    private var flights: [String: Task<Bool, Never>] = [:]
    private var failedAt: [String: (Date, Int)] = [:]

    func resolve(transport: ContentTransport, force: Bool) async {
        let site = MangaUrls.home
        guard !site.isEmpty, !Task.isCancelled else { return }
        if let flight = flights[site] { _ = await flight.value; return }
        if !force && MangaUrls.hasResolvedBackend { return }
        if !force, let (date, generation) = failedAt[site], generation == MangaUrls.resetGeneration, Date().timeIntervalSince(date) < 10 { return }
        let task = Task { await MangaUrls.discoverBackend(site: site, transport: transport) }
        flights[site] = task
        let succeeded = await task.value
        flights[site] = nil
        if succeeded { failedAt[site] = nil }
        else { failedAt[site] = (Date(), MangaUrls.resetGeneration) }
    }
}

public enum GalleryIDParser {
    private static let mangaIdRegex: NSRegularExpression = {
        let pattern = #"(?:(?:[a-zA-Z0-9-]+\.)+[a-zA-Z]{2,}/)?(?:galleries|reader|r)/(\d{4,10})(?:\.html)?|(?:(?:[a-zA-Z0-9-]+\.)+[a-zA-Z]{2,}/)?[^/\s]+/[^/\s]*-(\d{4,10})\.html"#
        return try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
    }()

    private static let nestedUrlRegex: NSRegularExpression = {
        let pattern = #"[?&]u=([^&\s]+)"#
        return try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
    }()

    private static let tokenDigitsRegex: NSRegularExpression = {
        let pattern = #"^\d{4,10}$"#
        return try! NSRegularExpression(pattern: pattern, options: [])
    }()

    /// Extracts gallery IDs from text, URLs, or share payloads.
    public static func parse(_ raw: String) -> [Int64] {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }

        var ids: [Int64] = []
        var seen = Set<Int64>()

        func add(_ digits: String) {
            guard let id = Int64(digits), id >= 1000, id <= 9_999_999_999 else { return }
            if seen.insert(id).inserted {
                ids.append(id)
            }
        }

        func addFrom(_ value: String, depth: Int = 0) {
            guard depth <= 3 else { return }
            let keyed = KeyedCatalogSource.links(in: value) + KeyedCatalogSource.viewerLinks(in: value)
            GalleryKeys.shared.remember(keyed.map { ($0.id, $0.key) })
            for link in keyed where seen.insert(link.id).inserted { ids.append(link.id) }
            for link in KeyedCatalogSource.pageLinks(in: value) where seen.insert(link.id).inserted { ids.append(link.id) }
            let nsValue = value as NSString
            let matches = mangaIdRegex.matches(in: value, range: NSRange(location: 0, length: nsValue.length))
            for match in matches {
                if match.numberOfRanges > 1 && match.range(at: 1).location != NSNotFound {
                    add(nsValue.substring(with: match.range(at: 1)))
                } else if match.numberOfRanges > 2 && match.range(at: 2).location != NSNotFound {
                    add(nsValue.substring(with: match.range(at: 2)))
                }
            }

            let nestedMatches = nestedUrlRegex.matches(in: value, range: NSRange(location: 0, length: nsValue.length))
            for match in nestedMatches {
                if match.numberOfRanges > 1 && match.range(at: 1).location != NSNotFound {
                    let encoded = nsValue.substring(with: match.range(at: 1))
                    if let decoded = encoded.removingPercentEncoding {
                        addFrom(decoded, depth: depth + 1)
                    }
                }
            }
        }

        addFrom(text)
        if !ids.isEmpty {
            return ids
        }

        // Fallback: split by whitespace, comma, semicolons
        let tokens = text.components(separatedBy: CharacterSet(charactersIn: " \t\r\n,;"))
        for token in tokens {
            let nsToken = token as NSString
            let matches = tokenDigitsRegex.matches(in: token, range: NSRange(location: 0, length: nsToken.length))
            if !matches.isEmpty {
                add(token)
            }
        }

        return ids
    }
}
