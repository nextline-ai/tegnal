import Foundation

// AI 챗봇 (beta): the shapes the chat server sends and takes (`docs/features/chatbots.md` §2.1, §3, §4).
// Everything here is plain data so the Android port can follow it line by line.

// MARK: - Text in several languages

/// A text field: a plain string, or `{ko, en, ja, …}`. Shown in the device language, else English, else the authoring
/// language (Korean), else any other in a fixed order.
struct ChatText: Codable, Equatable, Hashable, Sendable {
    var values: [String: String]

    init(_ text: String) { values = ["": text] }
    init(values: [String: String]) { self.values = values }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) { values = ["": text]; return }
        values = try container.decode([String: String].self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        if values.count == 1, let plain = values[""] { try container.encode(plain) } else { try container.encode(values.filter { !$0.key.isEmpty }) }
    }

    /// Empty strings count as missing, so a notice of `{"ko": ""}` shows nothing.
    func resolved(_ language: String = L10n.language) -> String {
        let filled = values.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if let plain = filled[""] { return plain }
        let base = String(language.prefix(while: { $0 != "-" && $0 != "_" }))
        for key in [language, base, "en", "ko"] { if let value = filled[key] { return value } }
        return filled.keys.sorted().first.flatMap { filled[$0] } ?? ""
    }
    var text: String { resolved() }
    var isEmpty: Bool { resolved().isEmpty }
}

// MARK: - Any JSON

/// A tool's input exactly as the server sent it, so the same bytes go back in the history.
enum ChatJSON: Codable, Equatable, Hashable, Sendable {
    case string(String), number(Double), bool(Bool), null, array([ChatJSON]), object([String: ChatJSON])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([ChatJSON].self) { self = .array(value) }
        else { self = .object(try container.decode([String: ChatJSON].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value):
            // Whole numbers stay integers on the wire: the server checks `Number.isInteger`.
            if value.rounded() == value, abs(value) < 9e15 { try container.encode(Int64(value)) } else { try container.encode(value) }
        case .bool(let value): try container.encode(value)
        case .null: try container.encodeNil()
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    /// Reads the value as a typed shape, or nil when it is not that shape.
    func decoded<T: Decodable>(_ type: T.Type) -> T? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}

// MARK: - Bots (§2.1 public fields)

struct ChatBot: Codable, Equatable, Identifiable, Sendable {
    struct MinBuild: Codable, Equatable, Sendable { var ios: Int?; var android: Int? }

    var id: String
    var revision: Int
    /// Open to everyone. An unsafe bot (`false`, the default) is listed only on devices that entered the invite code.
    var safe: Bool
    var order: Double
    var name: ChatText
    var summary: ChatText?
    var greeting: ChatText?
    var avatar: String?
    /// Six hexadecimal digits.
    var color: String?
    /// The shop item (`kind: chatbot`) that opens this bot. Nil: free.
    var product: String?
    var minBuild: MinBuild?
    var capabilities: [String]
    // Character features (§7.1)
    /// Long introduction (Markdown), shown only on the bot's info screen.
    var description: ChatText?
    var hashtags: [String] = []
    /// Starting situations. When there are any, the chosen one's message opens the conversation instead of `greeting`.
    var starts: [ChatStart] = []
    /// Pictures the bot may show with `<img name="…">` in its text.
    var images: [ChatBotImage] = []
    /// What `{{user}}` becomes when the user has not set a name. Nil: `{{user}}` is left as written.
    var userName: String?

    init(id: String, revision: Int = 0, safe: Bool = true, order: Double = 0, name: ChatText, summary: ChatText? = nil, greeting: ChatText? = nil, avatar: String? = nil,
         color: String? = nil, product: String? = nil, minBuild: MinBuild? = nil, capabilities: [String] = [],
         description: ChatText? = nil, hashtags: [String] = [], starts: [ChatStart] = [], images: [ChatBotImage] = [], userName: String? = nil) {
        self.id = id; self.revision = revision; self.safe = safe; self.order = order; self.name = name; self.summary = summary; self.greeting = greeting
        self.avatar = avatar; self.color = color; self.product = product; self.minBuild = minBuild; self.capabilities = capabilities
        self.description = description; self.hashtags = hashtags; self.starts = starts; self.images = images; self.userName = userName
    }

    /// Lenient: optional fields that are malformed are dropped; `id` and `name` must be there.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        guard ChatBot.validID(id) else { throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "bot id") }
        name = try c.decode(ChatText.self, forKey: .name)
        revision = (try? c.decodeIfPresent(Int.self, forKey: .revision)) ?? 0
        safe = (try? c.decodeIfPresent(Bool.self, forKey: .safe)) ?? false
        order = (try? c.decodeIfPresent(Double.self, forKey: .order)) ?? 0
        summary = try? c.decodeIfPresent(ChatText.self, forKey: .summary)
        greeting = try? c.decodeIfPresent(ChatText.self, forKey: .greeting)
        avatar = try? c.decodeIfPresent(String.self, forKey: .avatar)
        color = (try? c.decodeIfPresent(String.self, forKey: .color)).flatMap { $0 }.flatMap { $0.count == 6 && $0.allSatisfy(\.isHexDigit) ? $0 : nil }
        product = (try? c.decodeIfPresent(String.self, forKey: .product)).flatMap { $0 }.flatMap { $0.isEmpty ? nil : $0 }
        minBuild = try? c.decodeIfPresent(MinBuild.self, forKey: .minBuild)
        capabilities = (try? c.decodeIfPresent([String].self, forKey: .capabilities)) ?? []
        description = try? c.decodeIfPresent(ChatText.self, forKey: .description)
        hashtags = Array(((try? c.decodeIfPresent([String].self, forKey: .hashtags)) ?? []).filter { !$0.isEmpty }.prefix(10))
        starts = ChatLossy.array(c, .starts)
        images = ChatLossy.array(c, .images)
        userName = (try? c.decodeIfPresent(String.self, forKey: .userName)).flatMap { $0 }.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
    }

    /// The start with this id, else the first (as the server picks).
    func start(_ id: String?) -> ChatStart? { starts.first { $0.id == id } ?? starts.first }
    func image(named name: String) -> ChatBotImage? { images.first { $0.name == name } }

    static func validID(_ id: String) -> Bool {
        (3...48).contains(id.count) && id.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
    }

    var avatarURL: URL? { avatar.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil } }
}

/// A starting situation (§7.1): narration shown above the conversation, the bot's first message, a play guide and replies to suggest.
struct ChatStart: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var title: String
    var situation: String
    var message: String
    var guide: String
    var suggestions: [String]

    init(id: String, title: String, situation: String = "", message: String, guide: String = "", suggestions: [String] = []) {
        self.id = id; self.title = title; self.situation = situation; self.message = message; self.guide = guide; self.suggestions = suggestions
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? id
        situation = (try? c.decodeIfPresent(String.self, forKey: .situation)) ?? ""
        message = (try? c.decodeIfPresent(String.self, forKey: .message)) ?? ""
        guide = (try? c.decodeIfPresent(String.self, forKey: .guide)) ?? ""
        suggestions = Array(((try? c.decodeIfPresent([String].self, forKey: .suggestions)) ?? []).filter { !$0.isEmpty }.prefix(3))
    }
}

struct ChatBotImage: Codable, Equatable, Sendable {
    var name: String
    var url: String
    var link: URL? {
        guard let url = URL(string: url) else { return nil }
        #if DEBUG
        if url.host == "fixture.invalid" { return url }
        #endif
        return url.scheme == "https" ? url : nil
    }
}

/// Decodes an array member by member, leaving out the ones that are not shaped right.
enum ChatLossy {
    private struct Item<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }
    static func array<T: Decodable, K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> [T] {
        ((try? c.decodeIfPresent([Item<T>].self, forKey: key)) ?? []).compactMap(\.value)
    }
}

/// `{{user}}` in what the bot's settings show (§7.1). Left as written when there is no name.
enum ChatUserName {
    static let token = "{{user}}"
    static let maximumLength = 40
    static func apply(_ text: String, name: String?) -> String {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return text }
        return text.replacingOccurrences(of: token, with: name)
    }
}

/// The capabilities this app has code for (§4). A bot that needs any other asks for an update.
enum ChatCapability: String, CaseIterable, Sendable {
    case exercise, images, choices
    static let known = Set(allCases.map(\.rawValue))
}

/// What a bot's card can do now.
enum ChatBotAvailability: Equatable, Sendable {
    case available
    /// A later app is needed: its `minBuild.ios` is above this build, or it uses a capability this app does not know.
    case needsUpdate
    /// Opens after its shop item is bought.
    case locked(product: String)

    static func of(_ bot: ChatBot, build: Int, owns: (String) -> Bool) -> Self {
        if (bot.minBuild?.ios ?? 0) > build || !Set(bot.capabilities).isSubset(of: ChatCapability.known) { return .needsUpdate }
        if let product = bot.product, !owns(product) { return .locked(product: product) }
        return .available
    }
}

/// `GET /v1/bots`.
struct ChatBotList: Codable, Equatable, Sendable {
    enum Access: String, Codable, Sendable { case code, open, closed }

    var access: Access
    /// This device entered the invite code: unsafe (tester) bots are listed.
    var unlocked: Bool
    var dailyLimit: Int
    var remaining: Int
    var notice: ChatText?
    var bots: [ChatBot]

    init(access: Access, unlocked: Bool = false, dailyLimit: Int, remaining: Int, notice: ChatText? = nil, bots: [ChatBot]) {
        self.access = access; self.unlocked = unlocked; self.dailyLimit = dailyLimit; self.remaining = remaining; self.notice = notice; self.bots = bots
    }

    /// A bot not shaped like one is left out rather than hiding the list; an unknown access reads as closed.
    init(from decoder: Decoder) throws {
        struct Lossy: Decodable {
            let bot: ChatBot?
            init(from decoder: Decoder) throws { bot = try? ChatBot(from: decoder) }
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        access = (try? c.decode(Access.self, forKey: .access)) ?? .closed
        unlocked = (try? c.decodeIfPresent(Bool.self, forKey: .unlocked)) ?? false
        dailyLimit = (try? c.decodeIfPresent(Int.self, forKey: .dailyLimit)) ?? 0
        remaining = (try? c.decodeIfPresent(Int.self, forKey: .remaining)) ?? 0
        notice = try? c.decodeIfPresent(ChatText.self, forKey: .notice)
        var seen = Set<String>()
        bots = ((try? c.decode([Lossy].self, forKey: .bots)) ?? []).compactMap(\.bot).filter { seen.insert($0.id).inserted }
    }
}

// MARK: - Conversation (kept on the device only)

/// One tool call in an assistant message. `result` is what happened on this device (§3.1): `completed`, `skipped`, a chosen
/// option, or nil for `shown`.
struct ChatToolCall: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var input: ChatJSON
    var result: String?
    /// `exercise` on this device: how it went (shown on the finished card). Never sent.
    var outcome: ChatExerciseOutcome?
}

/// A finished exercise: done or skipped, and the time spent or the drawings counted.
struct ChatExerciseOutcome: Codable, Equatable, Sendable {
    var completed: Bool
    /// `time`: seconds spent.
    var seconds: Int?
    /// `count`: drawings done.
    var count: Int?
    var goal: Int
}

struct ChatMessage: Codable, Equatable, Identifiable, Sendable {
    enum Role: String, Codable, Sendable { case user, assistant }
    var id = UUID()
    var role: Role
    var text: String
    /// Assistant only.
    var tools: [ChatToolCall] = []
    /// User only: the previous assistant message's tool results, in its order.
    var results: [String]?
    /// Assistant only: the server's `stop` (`end_turn`, `max_tokens`, `refusal`, …).
    var stop: String?
    var date = Date()
    /// Assistant only: this is the opening message of that start (§7.1), stored as the bot's settings wrote it.
    var start: String?
    /// User only: the line the app wrote when an exercise from an earlier answer finished (shown as a note, not a bubble).
    var note: Bool?

    var refused: Bool { stop == "refusal" }
}

// MARK: - The request (§3.1)

struct ChatWireRequest: Encodable, Equatable, Sendable {
    struct Tool: Encodable, Equatable, Sendable { var name: String; var input: ChatJSON }
    struct Message: Encodable, Equatable, Sendable {
        var role: ChatMessage.Role
        var text: String
        var tools: [Tool]?
        var results: [String]?
    }
    var bot: String
    var locale: String
    /// §7.2: the chosen start's id, for a bot with starts.
    var start: String?
    /// §7.2: the user's name (at most 40 characters), when there is one.
    var user: String?
    var messages: [Message]

    static let maximumBytes = 64 * 1024
    static let maximumUserText = 2000
    static let maximumResultText = 200

    /// The stored history as the server takes it. Oldest messages are dropped until the body fits, always starting on a
    /// user message with text (the server does the same with its own window); the start's opening message (§7.2) stays
    /// in front while nothing after it had to be dropped. Assistant text has `{{user}}` filled in. Nil when nothing can
    /// be sent.
    static func make(bot: String, locale: String, start: String? = nil, user: String? = nil, history: [ChatMessage]) -> ChatWireRequest? {
        let user = user.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(ChatUserName.maximumLength)) }.flatMap { $0.isEmpty ? nil : $0 }
        let all = history.map { message -> Message in
            switch message.role {
            case .assistant:
                return Message(role: .assistant, text: ChatUserName.apply(message.text, name: user),
                               tools: message.tools.isEmpty ? nil : message.tools.map { Tool(name: $0.name, input: $0.input) })
            case .user:
                return Message(role: .user, text: String(message.text.prefix(maximumUserText)), results: message.results.map { $0.map { String($0.prefix(maximumResultText)) } })
            }
        }
        guard all.last?.role == .user else { return nil }
        let opening = history.first.flatMap { $0.role == .assistant && $0.start != nil ? all[0] : nil }
        func fits(_ request: ChatWireRequest) -> Bool { ((try? JSONEncoder().encode(request))?.count ?? .max) <= maximumBytes }
        var first = 0
        while first < all.count {
            // Start on a user message with text; its results (if any) have nothing to pair with any more.
            while first < all.count && !(all[first].role == .user && !all[first].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) { first += 1 }
            guard first < all.count else { break }
            var messages = Array(all[first...])
            if first == 1, let opening {
                let request = ChatWireRequest(bot: bot, locale: locale, start: start, user: user, messages: [opening] + messages)
                if fits(request) { return request }
            }
            messages[0].results = nil
            let request = ChatWireRequest(bot: bot, locale: locale, start: start, user: user, messages: messages)
            if fits(request) { return request }
            first += 1
        }
        return nil
    }
}

// MARK: - The answer (§3.2)

enum ChatEvent: Equatable, Sendable {
    case text(String)
    case tool(name: String, input: ChatJSON)
    case done(remaining: Int?, stop: String?)
    case error(String)

    /// Nil for an event this app does not know, or one whose data is not shaped as expected: it is skipped.
    init?(_ event: ChatSSEEvent) {
        let data = Data(event.data.utf8)
        switch event.event {
        case "text":
            struct Body: Decodable { var delta: String }
            guard let body = try? JSONDecoder().decode(Body.self, from: data) else { return nil }
            self = .text(body.delta)
        case "tool":
            struct Body: Decodable { var name: String; var input: ChatJSON }
            guard let body = try? JSONDecoder().decode(Body.self, from: data) else { return nil }
            self = .tool(name: body.name, input: body.input)
        case "done":
            struct Body: Decodable { var remaining: Int?; var stop: String? }
            let body = try? JSONDecoder().decode(Body.self, from: data)
            self = .done(remaining: body?.remaining, stop: body?.stop)
        case "error":
            struct Body: Decodable { var error: String }
            self = .error((try? JSONDecoder().decode(Body.self, from: data))?.error ?? "upstream")
        default: return nil
        }
    }
}

// MARK: - Errors (§3)

enum ChatError: Error, Equatable, LocalizedError, Sendable {
    /// 403 `code` from `/v1/redeem`: the invite code is wrong.
    case badCode
    /// 403 `code` from `/v1/chat`: a tester bot, and this device has not entered the code (or it was withdrawn).
    case needsCode
    /// 403 `closed`: the beta is closed for now.
    case closed
    /// 403 `full`: no more devices can join.
    case full
    /// 429 `rate`: too many wrong codes.
    case rate
    /// 401 `token`: this device must join again.
    case token
    /// 429 `daily`: today's messages are used up.
    case daily
    /// 429 `budget`: this month's budget is used up.
    case budget
    /// 404 `bot`: the bot is gone.
    case bot
    /// 400 `request`: the conversation could not be read.
    case request
    /// 502 `upstream` or an `error` event: the reply could not be made.
    case upstream
    case offline
    case server(Int)

    static func from(code: String?, status: Int) -> ChatError {
        switch code {
        case "code": return .badCode
        case "closed": return .closed
        case "full": return .full
        case "rate": return .rate
        case "token": return .token
        case "daily": return .daily
        case "budget": return .budget
        case "bot": return .bot
        case "request": return .request
        case "upstream": return .upstream
        default: return status == 401 ? .token : .server(status)
        }
    }

    var errorDescription: String? {
        switch self {
        case .badCode: return L10n.text("chat.error.code")
        case .needsCode: return L10n.text("chat.error.needsCode")
        case .closed: return L10n.text("chat.error.closed")
        case .full: return L10n.text("chat.error.full")
        case .rate: return L10n.text("chat.error.rate")
        case .token: return L10n.text("chat.error.token")
        case .daily: return L10n.text("chat.error.daily")
        case .budget: return L10n.text("chat.error.budget")
        case .bot: return L10n.text("chat.error.bot")
        case .request: return L10n.text("chat.error.request")
        case .upstream: return L10n.text("chat.error.upstream")
        case .offline: return L10n.text("chat.error.offline")
        case .server(let status): return L10n.text("chat.error.server", String(status))
        }
    }

    /// Sending the same history again may work.
    var retryable: Bool {
        switch self {
        case .upstream, .offline, .server, .token: return true
        default: return false
        }
    }
}
