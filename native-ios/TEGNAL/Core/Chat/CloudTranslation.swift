import Foundation
import Security

// AI translation through the chat server (docs/features/cloud-translation.md). The page is read on the device; only the
// lines of text go to the server, which answers from the translations other readers already made or asks Claude, and
// counts pages a week. With the reader's own Anthropic API key the request goes from this device to Anthropic instead,
// and the key never leaves the keychain.

/// This device's translation pages for the week.
struct CloudTranslationPages: Equatable, Sendable, Decodable {
    var weekly: Int
    var weeklyLeft: Int
    /// When the week's pages come back (Monday 00:00 KST).
    var resetsAt: Date?
    /// Until then pages are not limited (a time-boxed offer); nil when there is none.
    var unlimitedUntil: Date?

    /// Not limited right now.
    func isUnlimited(at now: Date = Date()) -> Bool { unlimitedUntil.map { $0 > now } ?? false }

    enum CodingKeys: String, CodingKey { case weekly, weeklyLeft, resetsAt, unlimitedUntil }
    init(weekly: Int, weeklyLeft: Int, resetsAt: Date? = nil, unlimitedUntil: Date? = nil) {
        self.weekly = weekly; self.weeklyLeft = weeklyLeft; self.resetsAt = resetsAt; self.unlimitedUntil = unlimitedUntil
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        weekly = try c.decode(Int.self, forKey: .weekly)
        weeklyLeft = try c.decode(Int.self, forKey: .weeklyLeft)
        resetsAt = try c.decodeIfPresent(String.self, forKey: .resetsAt).flatMap(ChatDate.parse)
        unlimitedUntil = try c.decodeIfPresent(String.self, forKey: .unlimitedUntil).flatMap(ChatDate.parse)
    }
}

enum CloudTranslationError: LocalizedError, Equatable {
    /// This week's pages are used up; they come back at the date.
    case pagesUsedUp(Date?)
    /// The service's monthly budget is spent.
    case budget
    /// The model declined this page.
    case refused
    /// This work is not sent to the model.
    case blocked
    /// The server has translation turned off.
    case off
    case offline
    case server
    /// The reader's own API key was refused (wrong key, no credit, workspace needed…).
    case ownKey(String)
    /// Only a shared translation was asked for (translation turned on by itself) and this page has none.
    case miss

    var errorDescription: String? {
        switch self {
        case .pagesUsedUp(let date):
            guard let date else { return L10n.text("This week's AI translation pages are used up.") }
            return L10n.text("This week's AI translation pages are used up. They come back %@.", date.formatted(.dateTime.weekday(.wide).hour().minute()))
        case .budget: return L10n.text("AI translation has reached this month's limit. Standard translation still works.")
        case .refused: return L10n.text("AI translation declined this page.")
        case .blocked: return L10n.text("AI translation is not available for this work.")
        case .off: return L10n.text("AI translation is not available right now.")
        case .offline: return L10n.text("AI translation needs an internet connection.")
        case .server: return L10n.text("AI translation couldn’t translate this page. Tap Retry Translation to try again.")
        case .ownKey(let detail): return L10n.text("Your API key couldn’t be used: %@", detail)
        case .miss: return L10n.text("No one has translated this page yet.")
        }
    }

    /// Errors after which the on-device model may still translate the page.
    var allowsDeviceFallback: Bool {
        switch self {
        case .pagesUsedUp, .budget, .refused, .blocked, .off, .offline: true
        case .server, .ownKey, .miss: false
        }
    }

    /// Errors that do not change from page to page (the week, the month, the work, the service).
    var lasts: Bool {
        switch self {
        case .pagesUsedUp, .budget, .blocked, .off: true
        case .refused, .offline, .server, .ownKey, .miss: false
        }
    }
}

/// The reader's own Anthropic API key and, for an organization key, its workspace id. Keychain only, this device only.
enum CloudTranslationKey {
    private static let service = "work.nextline.tegnal.translation"

    static var apiKey: String? {
        get { read("apiKey") }
        set { write("apiKey", newValue?.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }
    static var workspace: String? {
        get { read("workspace") }
        set { write("workspace", newValue?.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }
    static var isSet: Bool { apiKey != nil }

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
        SecItemDelete(query(account) as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var item = query(account)
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
}

/// One page to translate.
struct CloudTranslationRequest: Sendable, Equatable {
    var lines: [String]
    /// Target language code, such as "ko".
    var target: String
    /// The work's language tag or code; nil when unknown.
    var source: String?
    /// Comics works share one numbering across sites, so a page translated for one reader serves the next.
    var work: Int64?
    var page: Int?
    var tags: [String] = []
    /// The previous pages' lines and translations, for names and tone.
    var context: [(source: String, translation: String)] = []
    /// The reader has sound effects translated too ("keep sound effects" off); otherwise the model leaves them as drawn.
    var effects = false
    /// Only a shared translation (translation turned on by itself): a page no one translated is left as it is.
    var cacheOnly = false

    static func == (a: Self, b: Self) -> Bool {
        a.lines == b.lines && a.target == b.target && a.source == b.source && a.work == b.work && a.page == b.page && a.tags == b.tags
            && a.effects == b.effects && a.cacheOnly == b.cacheOnly
            && a.context.map(\.source) == b.context.map(\.source) && a.context.map(\.translation) == b.context.map(\.translation)
    }
}

/// The wire calls: `GET /v1/translation`, `POST /v1/translate`, and Anthropic's Messages API for an own key.
struct CloudTranslationClient: Sendable {
    var base: URL = ChatEndpoint.base
    var transport: any ChatTransport = URLSessionChatTransport()
    var anthropic = URL(string: "https://api.anthropic.com/v1/messages")!

    struct Status: Equatable, Sendable { var enabled: Bool; var tier: String; var pages: CloudTranslationPages? }

    /// What `POST /v1/translate` answered: translations (from the cache or the model), or the request to send with an
    /// own key.
    enum Answer: Sendable { case translated([String], cached: Bool, id: String?, pages: CloudTranslationPages?); case send(Data, pages: CloudTranslationPages?) }

    struct Unauthorized: Error {}

    func status(token: String) async throws -> Status {
        struct Body: Decodable { var enabled: Bool; var tier: String?; var pages: CloudTranslationPages? }
        var request = URLRequest(url: base.appending(path: "v1/translation"))
        request.setValue(ChatClient.clientTag, forHTTPHeaderField: "X-Tegnal-Client")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 20
        let (data, response) = try await data(request)
        if response.statusCode == 401 { throw Unauthorized() }
        guard response.statusCode == 200, let body = try? JSONDecoder().decode(Body.self, from: data) else { throw CloudTranslationError.server }
        return Status(enabled: body.enabled, tier: body.tier ?? "", pages: body.pages)
    }

    func translate(_ page: CloudTranslationRequest, own: Bool, token: String) async throws -> Answer {
        var body: [String: Any] = ["lines": page.lines, "target": page.target, "own": own, "tags": Array(page.tags.prefix(300)),
                                   // Lines left as drawn (sound effects, empty) tell the model nothing about names or tone.
                                   "context": page.context.filter { !$0.translation.isEmpty && $0.translation != $0.source }.suffix(40)
                                       .map { ["source": String($0.source.prefix(600)), "translation": String($0.translation.prefix(1200))] }]
        if page.effects { body["effects"] = true }
        if page.cacheOnly { body["cacheOnly"] = true }
        if let source = page.source, source.range(of: #"^[A-Za-z][A-Za-z -]{1,40}$"#, options: .regularExpression) != nil { body["source"] = source }
        if let work = page.work, work > 0 { body["work"] = work }
        if let index = page.page, index >= 0 { body["page"] = index }
        var request = URLRequest(url: base.appending(path: "v1/translate"))
        request.httpMethod = "POST"
        request.setValue(ChatClient.clientTag, forHTTPHeaderField: "X-Tegnal-Client")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 60
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await data(request)
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let pages = (object["pages"]).flatMap { try? JSONSerialization.data(withJSONObject: $0) }.flatMap { try? JSONDecoder().decode(CloudTranslationPages.self, from: $0) }
        switch response.statusCode {
        case 200:
            if let list = object["translations"] as? [String] {
                return .translated(list, cached: object["cached"] as? Bool ?? false, id: object["id"] as? String, pages: pages)
            }
            if let send = object["request"], let data = try? JSONSerialization.data(withJSONObject: send) { return .send(data, pages: pages) }
            throw CloudTranslationError.server
        case 401: throw Unauthorized()
        default: throw Self.error(object["error"] as? String, status: response.statusCode, pages: pages)
        }
    }

    static func error(_ code: String?, status: Int, pages: CloudTranslationPages?) -> CloudTranslationError {
        switch code {
        case "pages": .pagesUsedUp(pages?.resetsAt)
        case "budget": .budget
        case "refused": .refused
        case "blocked": .blocked
        case "off", "closed": .off
        case "miss": .miss
        default: .server
        }
    }

    /// How many pages of a comics work have a shared translation for this target (0 when anything goes wrong).
    func sharedPages(work: Int64, target: String, source: String?, effects: Bool, token: String) async throws -> Int {
        var components = URLComponents(url: base.appending(path: "v1/translation/work"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "work", value: String(work)), URLQueryItem(name: "target", value: target)]
            + (source.flatMap { $0.range(of: #"^[A-Za-z][A-Za-z -]{1,40}$"#, options: .regularExpression) != nil ? $0 : nil }.map { [URLQueryItem(name: "source", value: $0)] } ?? [])
            + (effects ? [URLQueryItem(name: "effects", value: "1")] : [])
        var request = URLRequest(url: components.url!)
        request.setValue(ChatClient.clientTag, forHTTPHeaderField: "X-Tegnal-Client")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 15
        let (data, response) = try await data(request)
        if response.statusCode == 401 { throw Unauthorized() }
        guard response.statusCode == 200, let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return 0 }
        return object["cached"] as? Int ?? 0
    }

    /// What the server did with a report: the page's new shared translation when it translated it again (a few times a
    /// page with the usual model, on the reader's pages, then once with a better one), and the reader's pages.
    struct ReportAnswer: Sendable {
        var translations: [String]?
        var pagesUsedUp = false
        var pages: CloudTranslationPages?
    }

    /// Reports a shared page (`id` from its translate answer).
    func report(id: String, kind: CloudTranslationReport, token: String) async throws -> ReportAnswer {
        var request = URLRequest(url: base.appending(path: "v1/translate/report"))
        request.httpMethod = "POST"
        request.setValue(ChatClient.clientTag, forHTTPHeaderField: "X-Tegnal-Client")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 60
        request.httpBody = try JSONSerialization.data(withJSONObject: ["id": id, "kind": kind.rawValue])
        let (data, response) = try await data(request)
        if response.statusCode == 401 { throw Unauthorized() }
        guard response.statusCode == 200 else { throw CloudTranslationError.server }
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let pages = (object["pages"]).flatMap { try? JSONSerialization.data(withJSONObject: $0) }.flatMap { try? JSONDecoder().decode(CloudTranslationPages.self, from: $0) }
        return ReportAnswer(translations: object["translations"] as? [String], pagesUsedUp: object["error"] as? String == "pages", pages: pages)
    }

    /// Sends the server's request with the reader's own key and reads the translations from the answer.
    func send(_ body: Data, key: String, workspace: String?, target: String) async throws -> [String] {
        var request = URLRequest(url: anthropic)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        if let workspace, !workspace.isEmpty { request.setValue(workspace, forHTTPHeaderField: "anthropic-workspace-id") }
        request.timeoutInterval = 90
        request.httpBody = body
        let (data, response) = try await data(request)
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard response.statusCode == 200 else {
            let message = ((object["error"] as? [String: Any])?["message"] as? String) ?? "HTTP \(response.statusCode)"
            throw CloudTranslationError.ownKey(String(message.prefix(200)))
        }
        if object["stop_reason"] as? String == "refusal" { throw CloudTranslationError.refused }
        let text = (object["content"] as? [[String: Any]] ?? []).compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
        guard let list = Self.translations(in: text, target: target) else { throw CloudTranslationError.server }
        return list
    }

    /// `{"translations": [...]}`; leftover small っ/ッ next to punctuation or at a line's end are dropped unless the
    /// target is Japanese (as the server does).
    static func translations(in text: String, target: String) -> [String]? {
        guard let data = text.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let list = object["translations"] as? [String] else { return nil }
        guard !target.hasPrefix("ja") else { return list }
        return list.map { $0.replacingOccurrences(of: #"[っッ]+(?=[^\x{3040}-\x{30FF}\x{4E00}-\x{9FFF}]|$)"#, with: "", options: .regularExpression) }
    }

    private func data(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do { return try await transport.data(for: request) } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw CloudTranslationError.offline
        } catch let error as ChatError where error == .offline {
            throw CloudTranslationError.offline
        }
    }
}

/// The app's AI translation service: registers the device with the chat server when needed, keeps the week's pages, and
/// translates pages through the server or with the reader's own key.
@MainActor @Observable final class CloudTranslator {
    static let shared = CloudTranslator()

    private(set) var status: CloudTranslationClient.Status?
    @ObservationIgnored private let client: CloudTranslationClient
    @ObservationIgnored private let chat: ChatClient
    @ObservationIgnored private let credentials: any ChatCredentials
    @ObservationIgnored private let ownKey: () -> (key: String, workspace: String?)?

    init(client: CloudTranslationClient = CloudTranslationClient(), chat: ChatClient = ChatClient(),
         credentials: any ChatCredentials = ChatKeychain.shared,
         ownKey: @escaping () -> (key: String, workspace: String?)? = { CloudTranslationKey.apiKey.map { ($0, CloudTranslationKey.workspace) } }) {
        self.client = client; self.chat = chat; self.credentials = credentials; self.ownKey = ownKey
    }

    /// Whether the reader agreed to send page text to the server (asked once, before AI translation first runs).
    static let consentKey = "translation.cloudConsent"
    static var hasConsent: Bool {
        get { isTesting || UserDefaults.standard.bool(forKey: consentKey) }
        set { UserDefaults.standard.set(newValue, forKey: consentKey) }
    }

    /// UI tests and unit tests read pages with the on-device path only: no server calls, no consent sheet.
    static var isTesting: Bool {
        #if DEBUG
        ContentUITestSupport.enabled || ContentUITestSupport.unitTestsEnabled || BooruUITestSupport.enabled
        #else
        false
        #endif
    }

    var pages: CloudTranslationPages? { status?.pages }
    var usesOwnKey: Bool { ownKey() != nil }

    private func token() async throws -> String {
        if let token = credentials.token { return token }
        let answer: ChatClient.Registration
        do { answer = try await chat.redeem(device: credentials.device, code: nil) } catch ChatError.offline { throw CloudTranslationError.offline } catch { throw CloudTranslationError.off }
        credentials.token = answer.token
        return answer.token
    }

    /// Runs `call` with the device token; a token the server no longer knows is replaced once.
    private func authorized<T>(_ call: (String) async throws -> T) async throws -> T {
        do { return try await call(try await token()) } catch is CloudTranslationClient.Unauthorized {
            credentials.token = nil
            do { return try await call(try await token()) } catch is CloudTranslationClient.Unauthorized { throw CloudTranslationError.off }
        }
    }

    func refresh() async {
        if let fresh = try? await authorized({ try await client.status(token: $0) }) { status = fresh }
    }

    func translate(_ page: CloudTranslationRequest) async throws -> [String] { try await translated(page).lines }

    /// A page's translations and, when they are a shared translation, its id (a reader reports the page by it). A page
    /// translated with the reader's own key has none.
    func translated(_ page: CloudTranslationRequest) async throws -> (lines: [String], id: String?) {
        let own = ownKey()
        let answer = try await authorized { try await client.translate(page, own: own != nil, token: $0) }
        switch answer {
        case .translated(let list, _, let id, let pages):
            if let pages { status = .init(enabled: true, tier: status?.tier ?? "", pages: pages) }
            return (list, id)
        case .send(let body, _):
            guard let own else { throw CloudTranslationError.server }
            return (try await sendOwn(body, key: own, page: page), nil)
        }
    }

    /// Asks again with the reader's own key (up to `ownKeyRetries` more times) when the model refuses the page or leaves
    /// every line of a page with dialogue empty, as the server does.
    private func sendOwn(_ body: Data, key own: (key: String, workspace: String?), page: CloudTranslationRequest) async throws -> [String] {
        var attempt = 0
        while true {
            do {
                let lines = try await client.send(body, key: own.key, workspace: own.workspace, target: page.target)
                guard Self.silentRefusal(page.lines, lines), attempt < Self.ownKeyRetries else { return lines }
            } catch CloudTranslationError.refused where attempt < Self.ownKeyRetries {}
            attempt += 1
            try Task.checkCancellation()
        }
    }

    static let ownKeyRetries = 3

    /// Every line empty although the page has dialogue (a line of 6 letters or more): a refusal without saying so.
    nonisolated static func silentRefusal(_ lines: [String], _ translations: [String]) -> Bool {
        guard translations.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return false }
        return lines.contains { $0.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count >= 6 }
    }

    /// How many pages of a work others already translated for this reader (translation turns on by itself when some are).
    func sharedPages(work: Int64, target: String, source: String?, effects: Bool) async -> Int {
        (try? await authorized { try await client.sharedPages(work: work, target: target, source: source, effects: effects, token: $0) }) ?? 0
    }

    /// Reports a shared page. The server may translate it again at once: its new translation, else nil.
    func report(id: String, kind: CloudTranslationReport) async throws -> CloudTranslationClient.ReportAnswer {
        let answer = try await authorized { try await client.report(id: id, kind: kind, token: $0) }
        if let pages = answer.pages { status = .init(enabled: true, tier: status?.tier ?? "", pages: pages) }
        return answer
    }
}

/// What a reader reports about a translated page (the small button at the top). Each report has the server translate the
/// page again (a few times a page, on the reader's pages); enough reports have a better model translate it.
enum CloudTranslationReport: String, CaseIterable, Identifiable, Sendable {
    case inaccurate, misread, other
    var id: String { rawValue }
    var title: String {
        switch self {
        case .inaccurate: L10n.text("The Translation Is Wrong")
        case .misread: L10n.text("The Original Was Misread")
        case .other: L10n.text("Something Else")
        }
    }
}


