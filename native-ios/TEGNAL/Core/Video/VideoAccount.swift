import Foundation
import Security

/// The website account video mode is signed in with: the cookies the website's own sign-in page set,
/// kept in the keychain and sent with every page request. The app never sees the password; it is
/// typed into the website's page.
enum VideoAccount {
    static let didChange = Notification.Name("videoAccountDidChange")
    private static let service = "work.nextline.tegnal.video-account"
    /// One sign-in for each connected website, kept under its address.
    private static var account: String { TubeParser.domain }
    private static let lock = NSLock()
    private nonisolated(unsafe) static var cached: [String: [String: String]] = [:]
    /// Tests keep their sign-in in memory.
    nonisolated(unsafe) static var usesKeychain = true

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    /// What every request carries.
    static var cookies: [String: String] { stored.filter { !$0.key.hasPrefix("@") } }

    private static var stored: [String: String] {
        lock.lock(); defer { lock.unlock() }
        let site = account
        if let known = cached[site] { return known }
        var value: [String: String] = [:]
        if usesKeychain, !ContentPreferences.isIsolated {
            var read = query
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
            guard TubeParser.isOwn(host: domain), !cookie.value.isEmpty, cookie.value != "deleted",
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
        lock.lock()
        cached[account] = value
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

    static func run(client: TubeClient = .shared, store: VideoStore = .shared, folderName: String, pause: Duration = .milliseconds(1500),
                    favorites: ((Int) async throws -> VideoPage)? = nil, subscriptions: (() async throws -> [VideoPerson])? = nil) async throws -> Result {
        var result = Result()
        var folder: VideoFolder?
        for page in 1...pageLimit {
            let listed: VideoPage
            if let favorites { listed = try await favorites(page) } else { listed = try await client.accountFavorites(page: page) }
            for item in listed.items where !store.isSaved(item) {
                if folder == nil { folder = store.addFolder(folderName) }
                store.save(item, folderID: folder?.id ?? "", readsPage: false)
                result.videos += 1
            }
            guard listed.hasMore, !listed.items.isEmpty else { break }
            try await Task.sleep(for: pause)
        }
        try await Task.sleep(for: pause)
        let people: [VideoPerson]
        if let subscriptions { people = try await subscriptions() } else { people = try await client.accountSubscriptions() }
        for person in people where !store.isFollowing(person) {
            store.toggleFollow(person)
            result.people += 1
        }
        return result
    }
}
