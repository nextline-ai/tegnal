import XCTest
import CryptoKit
@testable import TEGNAL

/// Google Drive sync on iOS: the sign-in checks and the library pass shared with the Android,
/// Windows and Linux apps. Nothing here contacts Google.
final class GoogleDriveSyncTests: XCTestCase {
    private static let clientID = "1234-test.apps.googleusercontent.com"

    override func tearDown() {
        GoogleDriveStubProtocol.handler = nil
        super.tearDown()
    }

    @MainActor func testSignInPageUsesPKCEAndTheIOSClientRedirect() throws {
        let auth = GoogleDriveAuth(clientID: Self.clientID, keychain: Self.keychain())
        XCTAssertTrue(auth.isConfigured)
        XCTAssertEqual(auth.redirectURI, "com.googleusercontent.apps.1234-test:/oauth2redirect")
        XCTAssertFalse(GoogleDriveAuth(clientID: "", keychain: Self.keychain()).isConfigured)

        let verifier = GoogleDriveAuth.randomString()
        let challenge = GoogleDriveAuth.challenge(for: verifier)
        let expected = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        XCTAssertEqual(challenge, expected)
        let items = try XCTUnwrap(URLComponents(url: auth.authorizationURL(state: "s", challenge: challenge), resolvingAgainstBaseURL: false)?.queryItems)
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        XCTAssertEqual(value("code_challenge_method"), "S256")
        XCTAssertEqual(value("code_challenge"), challenge)
        XCTAssertEqual(value("access_type"), "offline")
        XCTAssertEqual(value("redirect_uri"), auth.redirectURI)
        XCTAssertTrue(value("scope")?.contains(GoogleDriveAuth.scope) == true)
    }

    @MainActor func testSignInKeepsTheRefreshTokenOnlyInTheKeychainAndRenewsAccess() async throws {
        let keychain = Self.keychain()
        defer { keychain.delete() }
        var posts: [[String: String]] = []
        GoogleDriveStubProtocol.handler = { request in
            if request.url?.path == "/token" {
                let body = Self.form(request)
                posts.append(body)
                if body["grant_type"] == "refresh_token" { return (200, ["access_token": "renewed", "expires_in": 3600]) }
                return (200, ["access_token": "first", "refresh_token": "refresh-1", "expires_in": 3600, "scope": "openid email \(GoogleDriveAuth.scope)"])
            }
            if request.url?.path == "/v1/userinfo" { return (200, ["sub": "user-1", "email": "person@example.com"]) }
            return (404, [:])
        }
        var now = Date(timeIntervalSince1970: 1_000_000)
        let auth = GoogleDriveAuth(clientID: Self.clientID, session: Self.session(), keychain: keychain, now: { now })
        let callback = URL(string: "\(auth.redirectURI)?state=the-state&code=the-code")!

        let account = try await auth.finishSignIn(callback: callback, state: "the-state", verifier: "verifier")
        XCTAssertEqual(account, GoogleDriveAccount(id: "user-1", email: "person@example.com"))
        XCTAssertEqual(posts.first?["code_verifier"], "verifier")
        XCTAssertEqual(posts.first?["redirect_uri"], auth.redirectURI)
        XCTAssertNil(posts.first?["client_secret"], "An iOS client has no secret")
        XCTAssertEqual(keychain.read()?.refreshToken, "refresh-1")
        let token = try await auth.token()
        XCTAssertEqual(token, "first")

        now = now.addingTimeInterval(3600 - 59)
        let renewed = try await auth.token()
        XCTAssertEqual(renewed, "renewed")
        XCTAssertEqual(posts.last?["grant_type"], "refresh_token")

        // A later launch finds the account without a sign-in sheet.
        XCTAssertEqual(GoogleDriveAuth(clientID: Self.clientID, keychain: keychain).restore(), account)
        // Another client's sign-in is not reused.
        XCTAssertNil(GoogleDriveAuth(clientID: "other.apps.googleusercontent.com", keychain: keychain).restore())
    }

    @MainActor func testAForgedOrDeclinedRedirectSignsNothingIn() async throws {
        let keychain = Self.keychain()
        defer { keychain.delete() }
        let auth = GoogleDriveAuth(clientID: Self.clientID, session: Self.session(), keychain: keychain)
        do {
            _ = try await auth.finishSignIn(callback: URL(string: "\(auth.redirectURI)?state=forged&code=c")!, state: "real", verifier: "v")
            XCTFail("A forged state must be turned down")
        } catch GoogleDriveAuthError.failed(let reason) { XCTAssertEqual(reason, "state_mismatch") }
        do {
            _ = try await auth.finishSignIn(callback: URL(string: "\(auth.redirectURI)?error=access_denied&state=real")!, state: "real", verifier: "v")
            XCTFail("Declining is a cancel")
        } catch GoogleDriveAuthError.cancelled {}
        XCTAssertNil(keychain.read())
    }

    @MainActor func testRevokedAccessForgetsTheSavedSignIn() async throws {
        let keychain = Self.keychain()
        defer { keychain.delete() }
        XCTAssertTrue(keychain.save(.init(clientID: Self.clientID, account: .init(id: "u", email: "e"), refreshToken: "old")))
        GoogleDriveStubProtocol.handler = { _ in (400, ["error": "invalid_grant"]) }
        let auth = GoogleDriveAuth(clientID: Self.clientID, session: Self.session(), keychain: keychain)
        XCTAssertNotNil(auth.restore())
        do { _ = try await auth.token(); XCTFail("Revoked access must sign out") } catch GoogleDriveAuthError.signedOut {}
        XCTAssertNil(keychain.read())
    }

    /// Two devices on one Google account: what one saves reaches the other through their Drive documents,
    /// in the same `library-<device>.json` format the Android, Windows and Linux apps read.
    @MainActor func testTwoDevicesShareTheirLibraryThroughDrive() async throws {
        let keychain = Self.keychain()
        defer { keychain.delete() }
        XCTAssertTrue(keychain.save(.init(clientID: Self.clientID, account: .init(id: "user-1", email: "person@example.com"), refreshToken: "r")))
        let drive = FakeDrive()

        let (phone, phoneDrive, phoneAdapter) = try device(drive, keychain: keychain, account: "user-1")
        let (tablet, _, tabletAdapter) = try device(drive, keychain: keychain, account: "user-1")
        _ = try phoneAdapter.manga.upsertWork(galleryId: 4321, title: "Saved on the phone", bookmarkedAt: "2026-12-07T00:00:00Z")

        await phone.synchronize(adapter: phoneAdapter)
        XCTAssertEqual(drive.files.count, 1)
        XCTAssertTrue(try XCTUnwrap(drive.files.values.first?.name).hasPrefix("library-"))
        XCTAssertEqual(phoneDrive.status, L10n.text("Google Drive Sync On"))

        await tablet.synchronize(adapter: tabletAdapter)
        XCTAssertEqual(try tabletAdapter.manga.getWork(galleryId: 4321)?.title, "Saved on the phone")
        XCTAssertEqual(drive.files.count, 2, "Each device writes only its own document")

        // A second pass with nothing new uploads nothing again.
        let uploads = drive.uploads
        await tablet.synchronize(adapter: tabletAdapter)
        XCTAssertEqual(drive.uploads, uploads)

        // This device's document deleted from Drive (Erase on another device): it is written anew.
        drive.files = drive.files.filter { !$0.value.name.contains(phone.device) }
        _ = try phoneAdapter.manga.upsertWork(galleryId: 99, title: "After the erase")
        await phone.synchronize(adapter: phoneAdapter)
        XCTAssertEqual(phoneDrive.status, L10n.text("Google Drive Sync On"))
        XCTAssertTrue(drive.files.values.contains { $0.name.contains(phone.device) })
    }

    @MainActor func testWithoutASavedSignInThePassAsksToSignIn() async throws {
        let drive = FakeDrive()
        let (engine, carrier, adapter) = try device(drive, keychain: Self.keychain(), account: "user-1")
        await engine.synchronize(adapter: adapter)
        XCTAssertEqual(carrier.status, L10n.text("Sign in to Google to sync."))
        XCTAssertEqual(drive.uploads, 0)
    }

    /// A remembered account that is not the one signed in (a restored setting, say) never receives this library.
    @MainActor func testARememberedAccountOtherThanTheSignedInOneNeverSyncs() async throws {
        let keychain = Self.keychain()
        defer { keychain.delete() }
        XCTAssertTrue(keychain.save(.init(clientID: Self.clientID, account: .init(id: "user-1", email: "one@example.com"), refreshToken: "r")))
        let drive = FakeDrive()
        let (engine, carrier, adapter) = try device(drive, keychain: keychain, account: "user-2")
        await engine.synchronize(adapter: adapter)
        XCTAssertEqual(carrier.status, L10n.text("Sign in to Google to sync."))
        XCTAssertEqual(drive.uploads, 0)
    }

    @MainActor private func device(_ drive: FakeDrive, keychain: GoogleDriveKeychain, account: String) throws -> (LibrarySyncEngine, LibraryDriveSync, LibrarySyncAdapter) {
        let name = "drive-sync-test-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { defaults.removePersistentDomain(forName: name); try? FileManager.default.removeItem(at: directory) }
        defaults.set(try JSONEncoder().encode(GoogleDriveAccount(id: account, email: "person@example.com")), forKey: LibraryDriveSync.accountKey)
        defaults.set(true, forKey: LibraryDriveSync.enabledKey)
        let carrier = LibraryDriveSync(defaults: defaults, auth: GoogleDriveAuth(clientID: Self.clientID, keychain: keychain), files: drive, ledgerDirectory: directory)
        let engine = LibrarySyncEngine(defaults: defaults, directory: directory, device: String(UUID().uuidString.prefix(8)), carriers: [carrier])
        let adapter = LibrarySyncAdapter(manga: try .inMemory(), booru: try BooruStore(), mangaDefaults: defaults, booruDefaults: defaults)
        return (engine, carrier, adapter)
    }

    private static func keychain() -> GoogleDriveKeychain { GoogleDriveKeychain(service: "work.nextline.tegnal.drive.tests." + UUID().uuidString) }

    private static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GoogleDriveStubProtocol.self]
        return URLSession(configuration: configuration)
    }

    private static func form(_ request: URLRequest) -> [String: String] {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let read = stream.read(&buffer, maxLength: buffer.count); if read <= 0 { break }; data.append(buffer, count: read) }
        }
        var result: [String: String] = [:]
        for pair in String(decoding: data, as: UTF8.self).split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? String($0) }
            if parts.count == 2 { result[parts[0]] = parts[1] }
        }
        return result
    }
}

/// Google's endpoints for the sign-in tests.
final class GoogleDriveStubProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, [String: Any]))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (status, body) = Self.handler?(request) ?? (500, [:])
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// A `TEGNAL` Drive folder in memory.
@MainActor
private final class FakeDrive: GoogleDriveFiles {
    var files: [String: (name: String, data: Data, modified: Int)] = [:]
    var uploads = 0
    private var clock = 0

    func folder() async throws -> String { "folder" }
    func documents(in folder: String) async throws -> [GoogleDriveFile] {
        files.map { .init(id: $0.key, name: $0.value.name, size: $0.value.data.count, modified: String($0.value.modified)) }
    }
    func download(_ id: String) async throws -> Data { try XCTUnwrap(files[id]?.data) }
    func upload(_ data: Data, name: String, in folder: String, replacing id: String?) async throws -> String {
        if let id, files[id] == nil { throw GoogleDriveError.request(404) }
        uploads += 1; clock += 1
        let key = id ?? UUID().uuidString
        files[key] = (name, data, clock)
        return key
    }
}
