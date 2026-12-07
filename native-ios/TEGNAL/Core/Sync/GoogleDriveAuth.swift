import AuthenticationServices
import CryptoKit
import Foundation
import UIKit

/// The Google account Drive sync uses.
struct GoogleDriveAccount: Codable, Equatable, Sendable {
    let id: String
    let email: String
}

enum GoogleDriveAuthError: Error, Equatable {
    /// The person closed the sign-in sheet. Nothing changed.
    case cancelled
    /// The saved access was revoked or expired (`invalid_grant`), or there is none: sign in again.
    case signedOut
    /// Google refused or the answer was unusable. Carries Google's error code only, never a token.
    case failed(String)
}

/// Google sign-in for Drive without Google's SDK: the system's web sign-in sheet
/// (`ASWebAuthenticationSession`) with the iOS OAuth client, PKCE (S256) and a random state, the
/// same installed-app flow the Windows and Linux builds use through the browser. The refresh token
/// and the account's id and email stay in this device's keychain (never synced, backed up or
/// exported); access tokens stay in memory and are renewed a minute before they run out. Only the
/// `drive.file` scope is asked for, so TEGNAL sees only the files it creates.
@MainActor
final class GoogleDriveAuth: NSObject {
    nonisolated static let scope = "https://www.googleapis.com/auth/drive.file"
    /// `GoogleDriveClientID` in Info.plist, from the `GOOGLE_IOS_CLIENT_ID` build setting. Empty
    /// keeps Google Drive switched off.
    nonisolated static var bundledClientID: String { (Bundle.main.object(forInfoDictionaryKey: "GoogleDriveClientID") as? String ?? "").trimmingCharacters(in: .whitespaces) }

    let clientID: String
    private let session: URLSession
    private let keychain: GoogleDriveKeychain
    private let now: () -> Date
    private var refreshToken: String?
    private var accessToken: String?
    private var expiry: Date?
    private var refreshing: Task<String, Error>?
    private var webSession: ASWebAuthenticationSession?

    init(clientID: String = GoogleDriveAuth.bundledClientID, session: URLSession = .shared,
         keychain: GoogleDriveKeychain = GoogleDriveKeychain(), now: @escaping () -> Date = Date.init) {
        self.clientID = clientID
        self.session = session
        self.keychain = keychain
        self.now = now
    }

    var isConfigured: Bool { clientID.hasSuffix(".apps.googleusercontent.com") }

    /// `com.googleusercontent.apps.<id>`, the scheme Google sends an iOS client's answer to.
    var redirectScheme: String { "com.googleusercontent.apps." + clientID.replacingOccurrences(of: ".apps.googleusercontent.com", with: "") }
    var redirectURI: String { redirectScheme + ":/oauth2redirect" }

    /// The account signed in before, from the keychain, without showing anything.
    func restore() -> GoogleDriveAccount? {
        guard isConfigured, let saved = keychain.read(), saved.clientID == clientID else { return nil }
        refreshToken = saved.refreshToken
        return saved.account
    }

    /// Google's consent page for a sign-in with these values (separate so tests can check it).
    func authorizationURL(state: String, challenge: String) -> URL {
        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        components.queryItems = [
            .init(name: "client_id", value: clientID),
            .init(name: "redirect_uri", value: redirectURI),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: "openid email " + Self.scope),
            .init(name: "state", value: state),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "access_type", value: "offline"),
            .init(name: "prompt", value: "consent select_account"),
        ]
        return components.url!
    }

    /// Shows Google's sign-in sheet and keeps the account it returns.
    func signIn() async throws -> GoogleDriveAccount {
        guard isConfigured else { throw GoogleDriveAuthError.failed("not_configured") }
        let state = Self.randomString(), verifier = Self.randomString()
        let page = authorizationURL(state: state, challenge: Self.challenge(for: verifier))
        let callback: URL = try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: page, callbackURLScheme: redirectScheme) { url, error in
                if let url { continuation.resume(returning: url) }
                else if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin { continuation.resume(throwing: GoogleDriveAuthError.cancelled) }
                else { continuation.resume(throwing: GoogleDriveAuthError.failed("web_session")) }
            }
            session.presentationContextProvider = self
            webSession = session
            if !session.start() { webSession = nil; continuation.resume(throwing: GoogleDriveAuthError.failed("web_session")) }
        }
        webSession = nil
        return try await finishSignIn(callback: callback, state: state, verifier: verifier)
    }

    /// Checks Google's redirect and trades its code for tokens. Internal for tests.
    func finishSignIn(callback: URL, state: String, verifier: String) async throws -> GoogleDriveAccount {
        let query = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        if value("error") == "access_denied" { throw GoogleDriveAuthError.cancelled }
        if let error = value("error") { throw GoogleDriveAuthError.failed(error) }
        guard let returned = value("state"), Self.constantTimeEqual(returned, state),
              let code = value("code"), !code.isEmpty else { throw GoogleDriveAuthError.failed("state_mismatch") }
        let tokens = try await post(["client_id": clientID, "code": code, "code_verifier": verifier,
                                     "redirect_uri": redirectURI, "grant_type": "authorization_code"])
        guard let refresh = tokens["refresh_token"] as? String, !refresh.isEmpty else { throw GoogleDriveAuthError.failed("no_refresh_token") }
        if let granted = tokens["scope"] as? String, !granted.split(separator: " ").contains(Substring(Self.scope)) {
            throw GoogleDriveAuthError.failed("scope_not_granted")
        }
        let access = try accept(tokens)
        var request = URLRequest(url: URL(string: "https://openidconnect.googleapis.com/v1/userinfo")!)
        request.setValue("Bearer " + access, forHTTPHeaderField: "Authorization")
        let profile = try await json(for: request)
        guard let id = profile["sub"] as? String, !id.isEmpty, let email = profile["email"] as? String else { throw GoogleDriveAuthError.failed("no_account") }
        let account = GoogleDriveAccount(id: id, email: email)
        guard keychain.save(.init(clientID: clientID, account: account, refreshToken: refresh)) else { throw GoogleDriveAuthError.failed("keychain") }
        refreshToken = refresh
        return account
    }

    /// An access token for Drive, renewed when less than a minute is left.
    func token() async throws -> String {
        if let accessToken, let expiry, now() < expiry.addingTimeInterval(-60) { return accessToken }
        if let refreshing { return try await refreshing.value }
        let task = Task { try await self.refresh() }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }

    /// Drops a token Drive turned down, so the next `token()` asks Google again.
    func invalidate(_ token: String) {
        guard accessToken == token else { return }
        accessToken = nil; expiry = nil
    }

    /// Signs out here and asks Google to revoke the access; an offline device only signs out.
    func signOut() async {
        webSession?.cancel(); webSession = nil
        let refresh = refreshToken
        forget()
        guard let refresh else { return }
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/revoke")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.form(["token": refresh])
        request.timeoutInterval = 10
        _ = try? await session.data(for: request)
    }

    private func refresh() async throws -> String {
        guard let refresh = refreshToken else { throw GoogleDriveAuthError.signedOut }
        do {
            return try accept(try await post(["client_id": clientID, "refresh_token": refresh, "grant_type": "refresh_token"]))
        } catch GoogleDriveAuthError.failed("invalid_grant") {
            forget()
            throw GoogleDriveAuthError.signedOut
        }
    }

    private func forget() {
        refreshToken = nil; accessToken = nil; expiry = nil
        keychain.delete()
    }

    private func accept(_ tokens: [String: Any]) throws -> String {
        guard let token = tokens["access_token"] as? String, !token.isEmpty else { throw GoogleDriveAuthError.failed("no_access_token") }
        let seconds = (tokens["expires_in"] as? NSNumber)?.doubleValue ?? 3600
        accessToken = token
        expiry = now().addingTimeInterval(seconds > 0 ? seconds : 3600)
        return token
    }

    private func post(_ body: [String: String]) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.form(body)
        return try await json(for: request)
    }

    /// Google's answer as JSON; on failure only its `error` code is kept.
    private func json(for request: URLRequest) async throws -> [String: Any] {
        var request = request
        request.timeoutInterval = 25
        let (data, response) = try await session.data(for: request)
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (200..<300).contains(status), let object { return object }
        throw GoogleDriveAuthError.failed(object?["error"] as? String ?? "http_\(status)")
    }

    nonisolated static func form(_ values: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-._~")
        return Data(values.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&").utf8)
    }

    nonisolated static func randomString() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URL(Data(bytes))
    }

    nonisolated static func challenge(for verifier: String) -> String { base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))) }

    nonisolated private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    nonisolated private static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let left = Array(a.utf8), right = Array(b.utf8)
        guard left.count == right.count else { return false }
        return zip(left, right).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

extension GoogleDriveAuth: ASWebAuthenticationPresentationContextProviding {
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.first.map { UIWindow(windowScene: $0) } ?? ASPresentationAnchor()
        }
    }
}

/// The saved sign-in: one keychain item, this device only.
struct GoogleDriveKeychain: Sendable {
    struct Saved: Codable {
        let clientID: String
        let account: GoogleDriveAccount
        let refreshToken: String
    }
    var service = "work.nextline.tegnal.drive"
    private var query: [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "google"] }

    func read() -> Saved? {
        var item = query; item[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(Saved.self, from: data)
    }

    func save(_ saved: Saved) -> Bool {
        guard let data = try? JSONEncoder().encode(saved) else { return false }
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    func delete() { SecItemDelete(query as CFDictionary) }
}
