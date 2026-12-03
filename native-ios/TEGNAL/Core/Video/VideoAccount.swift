import Foundation
import Security

/// The website account video mode is signed in with: the cookies the website's own sign-in page set,
/// kept in the keychain and sent with every page request. The app never sees the password; it is
/// typed into the website's page.
enum VideoAccount {
    static let didChange = Notification.Name("videoAccountDidChange")
    private static let service = "work.nextline.tegnal.video-account"
    /// One sign-in for each connected website, kept under its address; the chosen website's unless named.
    private static var account: String { VideoSources.currentDomain }
    private static let lock = NSLock()
    private nonisolated(unsafe) static var cached: [String: [String: String]] = [:]
    /// Tests keep their sign-in in memory.
    nonisolated(unsafe) static var usesKeychain = true

    private static func query(_ site: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: site]
    }

    /// What every request to the chosen website carries.
    static var cookies: [String: String] { cookies(forDomain: account) }
    /// What every request to one website carries.
    static func cookies(forDomain domain: String) -> [String: String] { stored(domain).filter { !$0.key.hasPrefix("@") } }

    private static var stored: [String: String] { stored(account) }

    private static func stored(_ site: String) -> [String: String] {
        lock.lock(); defer { lock.unlock() }
        if let known = cached[site] { return known }
        var value: [String: String] = [:]
        if usesKeychain, !ContentPreferences.isIsolated {
            var read = query(site)
            read[kSecReturnData as String] = true
            var result: CFTypeRef?
            if SecItemCopyMatching(read as CFDictionary, &result) == errSecSuccess, let data = result as? Data {
                value = (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
            }
        }
        cached[site] = value
        return value
    }

    static var isSignedIn: Bool { !cookies.isEmpty }
    /// Kept beside the cookies, under a key no cookie can have.
    private static let nameKey = "@account"
    /// The account's name in its page address, when the sign-in page showed it.
    static var name: String? { stored[nameKey] }
    static func setName(_ name: String) {
        var value = stored
        guard !value.isEmpty, value[nameKey] != name else { return }
        value[nameKey] = name
        store(value)
    }

    /// The website's cookies among everything a browser holds: its own domain only, nothing that has run out.
    static func usable(_ all: [HTTPCookie], now: Date = Date()) -> [String: String] {
        var result: [String: String] = [:]
        for cookie in all {
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard VideoSite.owns(domain, domain: account), !cookie.value.isEmpty, cookie.value != "deleted",
                  cookie.name.count <= 100, cookie.value.count <= 4096, cookie.expiresDate.map({ $0 > now }) ?? true else { continue }
            result[cookie.name] = cookie.value
        }
        return result
    }

    /// Keeps a sign-in; false when the browser held nothing of the website's.
    @discardableResult static func signIn(_ all: [HTTPCookie], name: String? = nil) -> Bool {
        var value = usable(all)
        guard !value.isEmpty else { return false }
        if let name, !name.isEmpty { value[nameKey] = name }
        store(value)
        return true
    }

    static func signOut() { store([:]) }

    private static func store(_ value: [String: String]) {
        let site = account
        let query = query(site)
        lock.lock()
        cached[site] = value
        if usesKeychain, !ContentPreferences.isIsolated {
            if value.isEmpty { SecItemDelete(query as CFDictionary) }
            else if let data = try? JSONEncoder().encode(value),
                    SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecItemNotFound {
                var item = query
                item[kSecValueData as String] = data
                item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                SecItemAdd(item as CFDictionary, nil)
            }
        }
        lock.unlock()
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}

/// Brings the account's favorites and subscriptions into the library. Pages are read one after
/// another with a pause between them, and no more than a set number in one go, so the website
/// is never read in bulk.
@MainActor enum VideoAccountImport {
    struct Result: Equatable { var videos = 0; var people = 0 }
    /// Pages of favorites read in one import; each holds a few dozen videos.
    static let pageLimit = 15

    /// The import under way for each website (by its id). One asked for while another runs waits for
    /// it and then runs, so a request is never dropped and the website is never read twice at once.
    private static var running: [String: Task<Result, Error>] = [:]

    /// `newOnly` (pull to refresh): reads each list from its first page only until a page brings
    /// nothing new, and leaves subscriptions alone. Each of the account's favorite lists fills a folder
    /// of its own, the same one on every import (the default list's is named `folderName`).
    static func run(site: String? = nil, newOnly: Bool = false, client: (any VideoSiteClient)? = nil, store: VideoStore = .shared, folderName: String,
                    pause: Duration = .milliseconds(1500), favorites: ((Int) async throws -> VideoPage)? = nil,
                    subscriptions: (() async throws -> [VideoPerson])? = nil, defaults: UserDefaults = ContentPreferences.defaults) async throws -> Result {
        let key = site ?? store.selectedSite?.id ?? ""
        let reader = client ?? store.selectedSite.map(VideoSources.client(for:)) ?? VideoSources.current
        let previous = running[key]
        let task = Task { @MainActor in
            _ = try? await previous?.value
            return try await importOnce(site: key, newOnly: newOnly, client: reader, store: store, folderName: folderName, pause: pause,
                                        favorites: favorites, subscriptions: subscriptions, defaults: defaults)
        }
        running[key] = task
        defer { if running[key] == task { running[key] = nil } }
        return try await task.value
    }

    /// A pause between two pages, a little different each time, as a person's would be.
    private static func rest(_ pause: Duration) async throws {
        guard pause > .zero else { return }
        let jitter = Double.random(in: 1...2)
        try await Task.sleep(for: pause * jitter)
    }

    private static func importOnce(site: String, newOnly: Bool, client: any VideoSiteClient, store: VideoStore, folderName: String, pause: Duration,
                                   favorites: ((Int) async throws -> VideoPage)?, subscriptions: (() async throws -> [VideoPerson])?,
                                   defaults: UserDefaults) async throws -> Result {
        var result = Result()
        let lists: [VideoFavoriteList]
        if favorites != nil { lists = [VideoFavoriteList(id: "favorites", name: "", path: "", isDefault: true)] }
        else { lists = try await client.favoriteLists() }
        var folders = defaults.dictionary(forKey: "video.import.folders") as? [String: String] ?? [:]
        for (number, list) in lists.enumerated() {
            if number > 0 { try await rest(pause) }
            let place = site + "|" + list.id
            var folder = folders[place].flatMap { id in store.folders.first { $0.id == id } }
            for page in 1...pageLimit {
                let listed: VideoPage
                if let favorites { listed = try await favorites(page) } else { listed = try await client.favorites(list, page: page) }
                var added = 0
                // A favorite kept only in Downloads is not saved yet: it moves to the favorites' folder.
                for item in listed.items where !store.isSaved(item) {
                    if folder == nil {
                        let name = list.isDefault || list.name.isEmpty ? folderName : list.name
                        folder = store.folders.first { $0.name == name } ?? store.addFolder(name)
                        if let folder { folders[place] = folder.id; defaults.set(folders, forKey: "video.import.folders") }
                    }
                    store.save(item, folderID: folder?.id ?? "", readsPage: false)
                    result.videos += 1; added += 1
                }
                guard listed.hasMore, !listed.items.isEmpty, !newOnly || added > 0 else { break }
                try await rest(pause)
            }
        }
        if newOnly { return result }
        try await rest(pause)
        let people: [VideoPerson]
        if let subscriptions { people = try await subscriptions() } else { people = try await client.subscriptions() }
        for person in people where !store.isFollowing(person) {
            store.toggleFollow(person)
            result.people += 1
        }
        return result
    }
}

/// Pull to refresh in video mode's Saved: the signed-in website's favorites read again for what is
/// new, and the library on iCloud. A website read in the last half minute is not read again, so
/// pulling repeatedly does not hammer it.
@MainActor final class VideoLibraryRefresh {
    static let shared = VideoLibraryRefresh()
    static let interval: TimeInterval = 30
    private var readAt: [String: Date] = [:]

    /// Whether a website's favorites may be read now; true notes the read.
    func mayRead(_ site: String, now: Date = Date()) -> Bool {
        if let last = readAt[site], now.timeIntervalSince(last) < Self.interval { return false }
        readAt[site] = now
        return true
    }

    func refresh(env: AppEnvironment, store: VideoStore = .shared) async {
        async let favorites: Void = refreshFavorites(store: store)
        if env.sync.enabled { await env.sync.synchronize(env: env) }
        await favorites
    }

    private func refreshFavorites(store: VideoStore) async {
        guard let site = store.selectedSite, VideoAccount.isSignedIn, mayRead(site.id) else { return }
        _ = try? await VideoAccountImport.run(site: site.id, newOnly: true, store: store, folderName: L10n.text("video.account.favoritesFolder"))
    }
}
