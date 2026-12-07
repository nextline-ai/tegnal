import Foundation

/// One file (or folder) in the `TEGNAL` Drive folder.
struct GoogleDriveFile: Equatable, Sendable {
    let id: String
    let name: String
    let size: Int
    let modified: String
}

enum GoogleDriveError: Error, Equatable {
    /// Signed out, or the account no longer grants Drive file access.
    case unauthorized
    /// A Drive request failed; only its HTTP status is kept, never a body or header.
    case request(Int)
}

/// What library sync needs from Google Drive, so tests never contact Google.
@MainActor
protocol GoogleDriveFiles: AnyObject {
    func folder() async throws -> String
    func documents(in folder: String) async throws -> [GoogleDriveFile]
    func download(_ id: String) async throws -> Data
    func upload(_ data: Data, name: String, in folder: String, replacing id: String?) async throws -> String
}

/// The Drive REST API with the `drive.file` scope, the same calls the Android, Windows and Linux
/// apps make: a visible `TEGNAL` folder at the top of My Drive holding one `library-<device>.json`
/// per device.
@MainActor
final class GoogleDriveClient: GoogleDriveFiles {
    private static let api = "https://www.googleapis.com/drive/v3/files"
    private static let uploadAPI = "https://www.googleapis.com/upload/drive/v3/files"
    private static let folderType = "application/vnd.google-apps.folder"

    let auth: GoogleDriveAuth
    private let session: URLSession
    private var cachedFolder: String?

    init(auth: GoogleDriveAuth, session: URLSession = .shared) {
        self.auth = auth
        self.session = session
    }

    /// Forget the folder (another account, or it was deleted).
    func reset() { cachedFolder = nil }

    func folder() async throws -> String {
        if let cachedFolder { return cachedFolder }
        // The oldest one: two devices connecting at the same moment may each make a folder, and both then
        // settle on the same one (docs/features/library-data-safety.md, rule 6).
        let found = try await object(get(Self.api, ["q": "name = 'TEGNAL' and mimeType = '\(Self.folderType)' and trashed = false",
                                                    "fields": "files(id)", "spaces": "drive", "orderBy": "createdTime"]))
        if let first = (found["files"] as? [[String: Any]])?.first?["id"] as? String { cachedFolder = first; return first }
        let body = try JSONSerialization.data(withJSONObject: ["name": "TEGNAL", "mimeType": Self.folderType])
        let created = try await object(send(url(Self.api, ["fields": "id"]), method: "POST", body: body, type: "application/json"))
        guard let id = created["id"] as? String else { throw GoogleDriveError.request(0) }
        cachedFolder = id
        return id
    }

    func documents(in folder: String) async throws -> [GoogleDriveFile] {
        var files: [GoogleDriveFile] = []
        var page: String?
        repeat {
            var query = ["q": "'\(Self.quoted(folder))' in parents and trashed = false and mimeType != '\(Self.folderType)'",
                         "fields": "nextPageToken,files(id,name,size,modifiedTime)", "pageSize": "100"]
            if let page { query["pageToken"] = page }
            let body = try await object(get(Self.api, query))
            for file in body["files"] as? [[String: Any]] ?? [] {
                guard let id = file["id"] as? String, let name = file["name"] as? String,
                      name.hasPrefix("library-"), name.hasSuffix(".json") else { continue }
                files.append(.init(id: id, name: name, size: Int(file["size"] as? String ?? "") ?? 0, modified: file["modifiedTime"] as? String ?? ""))
            }
            page = body["nextPageToken"] as? String
        } while page != nil
        return files
    }

    func download(_ id: String) async throws -> Data {
        try await get(Self.api + "/" + Self.pathComponent(id), ["alt": "media"])
    }

    func upload(_ data: Data, name: String, in folder: String, replacing id: String?) async throws -> String {
        if let id {
            let result = try await object(send(url(Self.uploadAPI + "/" + Self.pathComponent(id), ["uploadType": "media", "fields": "id"]),
                                               method: "PATCH", body: data, type: "application/json"))
            return result["id"] as? String ?? id
        }
        let boundary = "tegnal-library-sync"
        let metadata = try JSONSerialization.data(withJSONObject: ["name": name, "parents": [folder], "mimeType": "application/json"])
        var body = Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8)
        body.append(metadata)
        body.append(Data("\r\n--\(boundary)\r\nContent-Type: application/json\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--".utf8))
        let created = try await object(send(url(Self.uploadAPI, ["uploadType": "multipart", "fields": "id"]),
                                            method: "POST", body: body, type: "multipart/related; boundary=\(boundary)"))
        guard let newID = created["id"] as? String else { throw GoogleDriveError.request(0) }
        return newID
    }

    private func get(_ base: String, _ query: [String: String]) async throws -> Data {
        try await send(url(base, query), method: "GET", body: nil, type: nil)
    }

    private func url(_ base: String, _ query: [String: String]) -> URL {
        var components = URLComponents(string: base)!
        components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        // `+` in a Drive query is literal; URLComponents leaves it as is.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url!
    }

    /// Sends a request with a fresh token; a 401 drops the token and tries once more.
    private func send(_ url: URL, method: String, body: Data?, type: String?) async throws -> Data {
        func attempt() async throws -> (Data, Int, String) {
            let token: String
            do { token = try await auth.token() } catch GoogleDriveAuthError.signedOut { throw GoogleDriveError.unauthorized }
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.httpBody = body
            request.timeoutInterval = 60
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            if let type { request.setValue(type, forHTTPHeaderField: "Content-Type") }
            let (data, response) = try await session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0, token)
        }
        var (data, status, token) = try await attempt()
        if status == 401 {
            auth.invalidate(token)
            (data, status, token) = try await attempt()
        }
        if status == 401 || status == 403 { throw GoogleDriveError.unauthorized }
        guard (200..<300).contains(status) else { throw GoogleDriveError.request(status) }
        return data
    }

    private func object(_ data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw GoogleDriveError.request(0) }
        return object
    }

    private static func quoted(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
    }

    private static func pathComponent(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? value
    }
}
