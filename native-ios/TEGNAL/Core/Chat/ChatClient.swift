import Foundation
import Security

// MARK: - Where the server is

enum ChatEndpoint {
    static let production = URL(string: "https://chat.nextline.work")!

    /// The server this app talks to. Debug builds can point at `wrangler dev` with `--chat-base=http://127.0.0.1:8787`
    /// or the environment value `TEGNAL_CHAT_BASE`; a release build always uses the real server.
    static var base: URL {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        let value = arguments.first(where: { $0.hasPrefix("--chat-base=") }).map { String($0.dropFirst(12)) }
            ?? ProcessInfo.processInfo.environment["TEGNAL_CHAT_BASE"]
        if let value, let url = URL(string: value), ["http", "https"].contains(url.scheme ?? "") { return url }
        #endif
        return production
    }
}

// MARK: - Transport

/// The network seam: URLSession in the app, canned answers in tests and fixtures.
protocol ChatTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
    /// The response head, then its body in pieces as they arrive.
    func stream(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, Error>)
}

struct URLSessionChatTransport: ChatTransport {
    var session: URLSession = .shared

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ChatError.server(0) }
        return (data, http)
    }

    func stream(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, Error>) {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw ChatError.server(0) }
        // `AsyncBytes.lines` drops blank lines, which end SSE events: hand over raw bytes, a line at a time.
        let body = AsyncThrowingStream<Data, Error> { continuation in
            let task = Task {
                do {
                    var piece = Data()
                    for try await byte in bytes {
                        piece.append(byte)
                        if byte == 0x0A { continuation.yield(piece); piece.removeAll(keepingCapacity: true) }
                    }
                    if !piece.isEmpty { continuation.yield(piece) }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return (http, body)
    }
}

// MARK: - Client (§3)

struct ChatClient: Sendable {
    var base: URL
    var transport: any ChatTransport

    init(base: URL = ChatEndpoint.base, transport: any ChatTransport = URLSessionChatTransport()) {
        self.base = base; self.transport = transport
    }

    /// `POST /v1/redeem` (§9.2). `kind` says what the code was: `tier` (the device's tier changed to `tier`) or `coupon`
    /// (`granted` bonus credits). Without a code both are nil.
    struct Registration: Equatable, Sendable {
        enum Kind: String, Decodable, Sendable { case tier, coupon }
        var token: String
        var unlocked: Bool
        var tier: String = ""
        var kind: Kind?
        var granted: Int?
        var credits: ChatCredits?
        /// A coupon's bonus: when this grant runs out (§10.2).
        var expiresAt: Date?
        /// Event translation pages the code added (2026-12-06 (e)); nil or 0 when none.
        var pages: Int?
    }

    /// `POST /v1/redeem`. Without a code it registers this device (safe bots); with one it is a tier code (switches the
    /// device's tier, opening the tester bots) or a coupon (bonus credits, once). Calling it again without a code gives
    /// the same answer.
    func redeem(device: String, code: String?) async throws -> Registration {
        struct Body: Encodable { var device: String; var code: String? }
        struct Answer: Decodable {
            var token: String; var unlocked: Bool?; var tier: String?; var kind: String?; var granted: Int?; var credits: ChatCredits?; var expiresAt: String?
            var pages: Int?
        }
        var request = post("v1/redeem")
        request.httpBody = try JSONEncoder().encode(Body(device: device, code: code))
        let data = try await send(request)
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data), !answer.token.isEmpty else { throw ChatError.server(200) }
        return Registration(token: answer.token, unlocked: answer.unlocked ?? false, tier: answer.tier ?? "",
                            kind: answer.kind.flatMap(Registration.Kind.init(rawValue:)), granted: answer.granted, credits: answer.credits,
                            expiresAt: answer.expiresAt.flatMap(ChatDate.parse), pages: answer.pages)
    }

    /// `GET /v1/bots`.
    func bots(token: String) async throws -> ChatBotList {
        var request = URLRequest(url: base.appending(path: "v1/bots"))
        request.setValue(Self.clientTag, forHTTPHeaderField: "X-Tegnal-Client")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 20
        let data = try await send(request)
        guard let list = try? JSONDecoder().decode(ChatBotList.self, from: data) else { throw ChatError.server(200) }
        return list
    }

    /// `POST /v1/chat`: the answer's events as they arrive. HTTP errors and `error` events end it with a `ChatError`.
    func chat(token: String, request body: ChatWireRequest) -> AsyncThrowingStream<ChatEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var request = post("v1/chat")
                    request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    request.timeoutInterval = 90
                    request.httpBody = try JSONEncoder().encode(body)
                    let (response, pieces) = try await mapped { try await transport.stream(for: request) }
                    if response.statusCode != 200 {
                        var data = Data()
                        for try await piece in pieces { data.append(piece); if data.count > 16 * 1024 { break } }
                        let error = Self.error(data, status: response.statusCode)
                        throw error == .badCode ? ChatError.needsCode : error
                    }
                    var parser = ChatSSEParser()
                    for try await piece in pieces {
                        for raw in parser.feed(piece) {
                            guard let event = ChatEvent(raw) else { continue }
                            if case .error(let code) = event { throw ChatError.from(code: code, status: 200) }
                            continuation.yield(event)
                            if case .done = event { continuation.finish(); return }
                        }
                    }
                    // The body ended without `done`: the reply was cut off.
                    throw ChatError.upstream
                } catch let error as URLError {
                    continuation.finish(throwing: error.code == .cancelled ? CancellationError() : ChatError.offline)
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// `POST /v1/compact` (§12): the new summary and the credits left after it. Any failure throws; the caller stays quiet.
    func compact(token: String, request body: ChatCompactRequest) async throws -> (text: String, credits: ChatCredits?) {
        struct Answer: Decodable {
            struct Summary: Decodable { var text: String }
            var summary: Summary; var credits: ChatCredits?
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                summary = try c.decode(Summary.self, forKey: .summary)
                credits = try? c.decodeIfPresent(ChatCredits.self, forKey: .credits)
            }
            enum CodingKeys: String, CodingKey { case summary, credits }
        }
        var request = post("v1/compact")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 90
        request.httpBody = try JSONEncoder().encode(body)
        let data = try await send(request)
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else { throw ChatError.server(200) }
        let text = answer.summary.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ChatError.server(200) }
        return (String(text.prefix(ChatSummary.maximumText)), answer.credits)
    }

    /// `POST /v1/assist` (§15): the Settings Assistant's answer — its words, the tools it calls and the credits left.
    func assist(token: String, request body: ChatAssistRequest) async throws -> ChatAssistAnswer {
        var request = post("v1/assist")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 60
        request.httpBody = try JSONEncoder().encode(body)
        let data = try await send(request)
        guard let answer = try? JSONDecoder().decode(ChatAssistAnswer.self, from: data) else { throw ChatError.server(200) }
        return answer
    }

    /// `X-Tegnal-Client` on every request (§10.3): the platform and build, for the dashboard.
    static var clientTag: String { "ios/\(AppNotice.build)" }

    private func post(_ path: String) -> URLRequest {
        var request = URLRequest(url: base.appending(path: path))
        request.httpMethod = "POST"
        request.setValue(Self.clientTag, forHTTPHeaderField: "X-Tegnal-Client")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 20
        return request
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await mapped { try await transport.data(for: request) }
        guard response.statusCode == 200 else { throw Self.error(data, status: response.statusCode) }
        return data
    }

    private func mapped<T>(_ run: () async throws -> T) async throws -> T {
        do { return try await run() } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw ChatError.offline
        }
    }

    /// `{"error": "<code>"}` with its HTTP status.
    static func error(_ data: Data, status: Int) -> ChatError {
        struct Body: Decodable { var error: String }
        return .from(code: (try? JSONDecoder().decode(Body.self, from: data))?.error, status: status)
    }
}

// MARK: - Settings Assistant (§15)

/// A tool the Settings Assistant calls: `change_settings` (`changes`) or `open_page` (`page`). On the wire `{name, input}`.
struct ChatAssistTool: Codable, Equatable, Sendable {
    struct Change: Codable, Equatable, Sendable { var id: String; var value: String }
    static let change = "change_settings", open = "open_page"
    var name: String
    var changes: [Change] = []
    var page: String?

    static func changing(_ changes: [Change]) -> Self { .init(name: change, changes: changes) }
    static func opening(_ page: String) -> Self { .init(name: open, page: page) }

    private enum Keys: String, CodingKey { case name, input }
    private struct Input: Codable { var changes: [Change]?; var page: String? }

    init(name: String, changes: [Change] = [], page: String? = nil) { self.name = name; self.changes = changes; self.page = page }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        name = try c.decode(String.self, forKey: .name)
        let input = try? c.decodeIfPresent(Input.self, forKey: .input)
        changes = input?.changes ?? []
        page = input?.page
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(name, forKey: .name)
        try c.encode(name == Self.change ? Input(changes: changes) : Input(page: page), forKey: .input)
    }
}

/// `POST /v1/assist`: the app's settings list and values now (data only: the prompt stays on the server) and the turns so far.
struct ChatAssistRequest: Encodable, Equatable, Sendable {
    struct Message: Encodable, Equatable, Sendable {
        var role: String
        var text: String
        var tools: [ChatAssistTool]?
        var results: [String]?
    }
    var locale: String
    var catalog: String
    var values: String
    var messages: [Message]
}

struct ChatAssistAnswer: Decodable, Equatable, Sendable {
    var text: String
    var tools: [ChatAssistTool]
    var stop: String?
    var cost: Int?
    var credits: ChatCredits?

    init(text: String, tools: [ChatAssistTool] = [], stop: String? = "end_turn", cost: Int? = nil, credits: ChatCredits? = nil) {
        self.text = text; self.tools = tools; self.stop = stop; self.cost = cost; self.credits = credits
    }

    private enum Keys: String, CodingKey { case text, tools, stop, cost, credits }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        text = (try? c.decodeIfPresent(String.self, forKey: .text)) ?? ""
        // A tool this build does not know is left out, not a failure.
        let raw = (try? c.decodeIfPresent([ChatJSON].self, forKey: .tools)) ?? []
        tools = raw.compactMap { $0.decoded(ChatAssistTool.self) }.filter { [ChatAssistTool.change, ChatAssistTool.open].contains($0.name) }
        stop = (try? c.decodeIfPresent(String.self, forKey: .stop)) ?? nil
        cost = (try? c.decodeIfPresent(Int.self, forKey: .cost)) ?? nil
        credits = (try? c.decodeIfPresent(ChatCredits.self, forKey: .credits)) ?? nil
    }

    var refused: Bool { stop == "refusal" }
}

// MARK: - Device id and token

/// The device id (a UUID made once) and the token the server gave it. In the keychain on iOS: never in preferences,
/// backups, sync or logs.
protocol ChatCredentials: AnyObject, Sendable {
    var device: String { get }
    var token: String? { get set }
}

final class ChatKeychain: ChatCredentials, @unchecked Sendable {
    static let shared = ChatKeychain()
    private static let service = "work.nextline.tegnal.chat"

    var device: String {
        if let value = Self.read("device"), UUID(uuidString: value) != nil { return value }
        let value = UUID().uuidString.lowercased()
        Self.write("device", value)
        return value
    }
    var token: String? {
        get { Self.read("token") }
        set { Self.write("token", newValue) }
    }

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }
    private static func read(_ account: String) -> String? {
        var item = query(account); item[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        let value = String(decoding: data, as: UTF8.self)
        return value.isEmpty ? nil : value
    }
    private static func write(_ account: String, _ value: String?) {
        guard let value, !value.isEmpty else { SecItemDelete(query(account) as CFDictionary); return }
        let data = Data(value.utf8)
        let status = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard status == errSecItemNotFound else { return }
        var item = query(account)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
}

/// For tests and fixtures.
final class ChatMemoryCredentials: ChatCredentials, @unchecked Sendable {
    let device: String
    var token: String?
    init(device: String = UUID().uuidString.lowercased(), token: String? = nil) { self.device = device; self.token = token }
}
