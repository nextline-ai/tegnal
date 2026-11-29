import Foundation
import Security

/// The website account video mode is signed in with: the cookies the website's own sign-in page set,
/// kept in the keychain and sent with every page request. The app never sees the password; it is
/// typed into the website's page.
enum VideoAccount {
    static let didChange = Notification.Name("videoAccountDidChange")
    private static let service = "work.nextline.tegnal.video-account"
    private static let account = "tubesite"
    private static let lock = NSLock()
    private nonisolated(unsafe) static var cached: [String: String]?
    /// Tests keep their sign-in in memory.
    nonisolated(unsafe) static var usesKeychain = true

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    static var cookies: [String: String] {
        lock.lock(); defer { lock.unlock() }
        if let cached { return cached }
        var value: [String: String] = [:]
        if usesKeychain, !ContentPreferences.isIsolated {
            var read = query
            read[kSecReturnData as String] = true
            var result: CFTypeRef?
            if SecItemCopyMatching(read as CFDictionary, &result) == errSecSuccess, let data = result as? Data {
                value = (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
            }
        }
        cached = value
        return value
    }

    static var isSignedIn: Bool { !cookies.isEmpty }

    /// The website's cookies among everything a browser holds: its own domain only, nothing that has run out.
    static func usable(_ all: [HTTPCookie], now: Date = Date()) -> [String: String] {
        var result: [String: String] = [:]
        for cookie in all {
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard domain == "tubesite.com" || domain.hasSuffix(".tubesite.com"), !cookie.value.isEmpty, cookie.value != "deleted",
                  cookie.name.count <= 100, cookie.value.count <= 4096, cookie.expiresDate.map({ $0 > now }) ?? true else { continue }
            result[cookie.name] = cookie.value
        }
        return result
    }

    /// Keeps a sign-in; false when the browser held nothing of the website's.
    @discardableResult static func signIn(_ all: [HTTPCookie]) -> Bool {
        let value = usable(all)
        guard !value.isEmpty else { return false }
        store(value)
        return true
    }

    static func signOut() { store([:]) }

    private static func store(_ value: [String: String]) {
        lock.lock()
        cached = value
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
