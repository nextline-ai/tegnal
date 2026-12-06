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
    /// Pictures the bot may show with `<img name="…">` in its text. A resident character's poses point at these by name.
    var images: [ChatBotImage] = []
    /// Which picture to show while she sits on the screen, in the order she prefers. Each `when` is a moment the app can see.
    var poses: [ChatPetPose] = []
    /// What `{{user}}` becomes when the user has not set a name. Nil: `{{user}}` is left as written.
    var userName: String?
    // §8 (dock, novel mode, model choice, continue)
    /// How answers are shown by default: `chat` (bubbles) or `novel` (full-width prose). The user may switch per bot.
    var view: ChatView = .chat
    /// What "이어서 쓰기" sends after an answer cut off by its length limit. Nil or empty: only the note shows.
    var continueText: String?
    /// The models and reasoning levels the user may pick from (§8.4). Empty when the server sent none.
    var models: [String] = []
    var efforts: [String] = []
    /// Estimated credits per message for each pick (§8.7, §9.1).
    var options: ChatBotOptions?

    init(id: String, revision: Int = 0, safe: Bool = true, order: Double = 0, name: ChatText, summary: ChatText? = nil, greeting: ChatText? = nil, avatar: String? = nil,
         color: String? = nil, product: String? = nil, minBuild: MinBuild? = nil, capabilities: [String] = [],
         description: ChatText? = nil, hashtags: [String] = [], starts: [ChatStart] = [], images: [ChatBotImage] = [], poses: [ChatPetPose] = [], userName: String? = nil,
         view: ChatView = .chat, continueText: String? = nil, models: [String] = [], efforts: [String] = [], options: ChatBotOptions? = nil) {
        self.id = id; self.revision = revision; self.safe = safe; self.order = order; self.name = name; self.summary = summary; self.greeting = greeting
        self.avatar = avatar; self.color = color; self.product = product; self.minBuild = minBuild; self.capabilities = capabilities
        self.description = description; self.hashtags = hashtags; self.starts = starts; self.images = images; self.poses = poses; self.userName = userName
        self.view = view; self.continueText = continueText; self.models = models; self.efforts = efforts; self.options = options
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
        poses = ChatLossy.array(c, .poses)
        userName = (try? c.decodeIfPresent(String.self, forKey: .userName)).flatMap { $0 }.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        view = (try? c.decodeIfPresent(ChatView.self, forKey: .view)).flatMap { $0 } ?? .chat
        continueText = (try? c.decodeIfPresent(String.self, forKey: .continueText)).flatMap { $0 }.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : String($0.prefix(200)) }
        models = ((try? c.decodeIfPresent([String].self, forKey: .models)) ?? nil)?.filter { !$0.isEmpty } ?? []
        efforts = ((try? c.decodeIfPresent([String].self, forKey: .efforts)) ?? nil)?.filter { !$0.isEmpty } ?? []
        options = try? c.decodeIfPresent(ChatBotOptions.self, forKey: .options)
    }

    /// The models to pick from: the priced list, else the plain list.
    var modelChoices: [String] { options.map { $0.models.map(\.id) }.flatMap { $0.isEmpty ? nil : $0 } ?? models }
    var effortChoices: [String] { options.map { $0.efforts.map(\.id) }.flatMap { $0.isEmpty ? nil : $0 } ?? efforts }
    /// Something to choose: the model and reasoning item shows (§8.7).
    var offersChoice: Bool { modelChoices.count > 1 || effortChoices.count > 1 }
    var defaultModel: String? { options?.defaultChoice?.model ?? modelChoices.first }
    var defaultEffort: String? { options?.defaultChoice?.effort ?? effortChoices.first }

    /// The start with this id, else the first (as the server picks).
    func start(_ id: String?) -> ChatStart? { starts.first { $0.id == id } ?? starts.first }
    func image(named name: String) -> ChatBotImage? { images.first { $0.name == name } }
    /// The picture for the first pose whose moment is happening, in the character's own order. Nil when she listed none.
    func poseImage(matching moments: Set<String>) -> URL? {
        guard let name = poses.first(where: { moments.contains($0.when) })?.image else { return nil }
        return image(named: name)?.link
    }
    /// Her round picture for whatever is happening: the pose's own face close-up when it names one that exists, else the
    /// full pose, which the app crops to her face (`ChatPetFace.crop`). Nil when she listed no pose for these moments.
    func poseFace(matching moments: Set<String>) -> (url: URL, closeUp: Bool)? {
        guard let pose = poses.first(where: { moments.contains($0.when) }) else { return nil }
        if let face = pose.face, let link = image(named: face)?.link { return (link, true) }
        return image(named: pose.image)?.link.map { ($0, false) }
    }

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

/// One picture a resident character shows for a moment (`when`) the app can see. The name is one of her `images`.
struct ChatPetPose: Codable, Equatable, Sendable {
    var when: String
    var image: String
    /// One of her `images` drawn as a close-up of her face, for the round picture. Optional: without it the full pose is
    /// cropped to the face.
    var face: String?

    init(when: String, image: String, face: String? = nil) {
        self.when = when
        self.image = image
        self.face = face
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        when = (try? c.decode(String.self, forKey: .when)) ?? ""
        image = (try? c.decode(String.self, forKey: .image)) ?? ""
        face = (try? c.decodeIfPresent(String.self, forKey: .face)).flatMap { $0 }.flatMap { $0.isEmpty ? nil : $0 }
        guard !when.isEmpty, !image.isEmpty else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "pose"))
        }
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

/// How a bot's answers are drawn (§8.3).
enum ChatView: String, Codable, Sendable, CaseIterable {
    case chat, novel
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ChatView(rawValue: raw) ?? .chat
    }
}

/// `options` of a bot in `/v1/bots` (§8.7, §9.1): each model and reasoning level with its estimated credits, the default
/// pair, and `costs[model][effort]` for every pair. A pair's value is read from `costs` only: it cannot be worked out from
/// the two lists.
struct ChatBotOptions: Codable, Equatable, Sendable {
    struct Choice: Codable, Equatable, Sendable { var id: String; var cost: Int? }
    struct Default: Codable, Equatable, Sendable { var model: String; var effort: String; var cost: Int? }
    var models: [Choice]
    var efforts: [Choice]
    var defaultChoice: Default?
    var costs: [String: [String: Int]]

    enum CodingKeys: String, CodingKey { case models, efforts, defaultChoice = "default", costs }

    init(models: [Choice] = [], efforts: [Choice] = [], defaultChoice: Default? = nil, costs: [String: [String: Int]] = [:]) {
        self.models = models; self.efforts = efforts; self.defaultChoice = defaultChoice; self.costs = costs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        models = ChatLossy.array(c, .models)
        efforts = ChatLossy.array(c, .efforts)
        defaultChoice = try? c.decodeIfPresent(Default.self, forKey: .defaultChoice)
        // A pair whose value is not a whole number is left out (unknown), not the whole table.
        var table: [String: [String: Int]] = [:]
        if let raw = try? c.decodeIfPresent([String: [String: ChatJSON]].self, forKey: .costs) {
            for (model, row) in raw {
                var values: [String: Int] = [:]
                for (effort, value) in row { if case .number(let n) = value, n >= 0, n.rounded() == n { values[effort] = Int(n) } }
                if !values.isEmpty { table[model] = values }
            }
        }
        costs = table
    }

    /// Estimated credits for one message with this pair. Nil when the table does not say (shown as unknown).
    func cost(model: String, effort: String) -> Int? {
        if let value = costs[model]?[effort] { return value }
        if let d = defaultChoice, d.model == model, d.effort == effort { return d.cost }
        return nil
    }
}

/// Credits (§9.1, §10.1): 1 credit = $0.0001. `weekly` is this week's allowance, `weeklyLeft` what is left of it (it does
/// not carry over), `bonus` what coupons gave (spent after the week's credits, earliest-expiring first). `resetsAt` is when
/// the week starts again; `bonusExpiresAt` when the earliest bonus runs out (nil without a bonus).
/// Reads the earlier daily shape too (`daily`, `dailyLeft`), so an older server still shows its numbers.
struct ChatCredits: Codable, Equatable, Sendable {
    var weekly: Int
    var weeklyLeft: Int
    var bonus: Int
    var resetsAt: Date?
    var bonusExpiresAt: Date?

    init(weekly: Int, weeklyLeft: Int, bonus: Int = 0, resetsAt: Date? = nil, bonusExpiresAt: Date? = nil) {
        self.weekly = weekly; self.weeklyLeft = weeklyLeft; self.bonus = bonus; self.resetsAt = resetsAt; self.bonusExpiresAt = bonusExpiresAt
    }

    enum CodingKeys: String, CodingKey { case weekly, weeklyLeft, bonus, resetsAt, bonusExpiresAt, daily, dailyLeft }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func int(_ key: CodingKeys) -> Int? { (try? c.decodeIfPresent(Int.self, forKey: key)).flatMap { $0 } }
        weekly = max(0, int(.weekly) ?? int(.daily) ?? 0)
        weeklyLeft = max(0, int(.weeklyLeft) ?? int(.dailyLeft) ?? 0)
        bonus = max(0, int(.bonus) ?? 0)
        resetsAt = (try? c.decodeIfPresent(String.self, forKey: .resetsAt)).flatMap { $0 }.flatMap(ChatDate.parse)
        bonusExpiresAt = (try? c.decodeIfPresent(String.self, forKey: .bonusExpiresAt)).flatMap { $0 }.flatMap(ChatDate.parse)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(weekly, forKey: .weekly); try c.encode(weeklyLeft, forKey: .weeklyLeft); try c.encode(bonus, forKey: .bonus)
        try c.encodeIfPresent(resetsAt.map(ChatDate.format), forKey: .resetsAt)
        try c.encodeIfPresent(bonusExpiresAt.map(ChatDate.format), forKey: .bonusExpiresAt)
    }

    /// What can be spent now: the week's credits first, then the bonus.
    var left: Int { weeklyLeft + bonus }
}

/// ISO 8601 times on the wire (`2026-12-06T15:00:00Z`, fractions allowed).
enum ChatDate {
    static func parse(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: text) { return date }
        let fractional = ISO8601DateFormatter(); fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }
    static func format(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
}

/// Model names as the app shows them (§8.4): `claude-sonnet-5-5` → "Sonnet 5.5" with a word for what it is good at.
/// An id that does not read that way is shown as it is.
enum ChatModelName {
    static func name(_ id: String) -> String {
        let parts = id.split(separator: "-").map(String.init)
        guard parts.count >= 3, parts[0] == "claude", let family = parts.dropFirst().first(where: { Int($0) == nil }),
              ["haiku", "sonnet", "opus"].contains(family) else { return id }
        let numbers = parts.filter { Int($0) != nil && $0.count <= 2 }
        guard !numbers.isEmpty else { return id }
        return family.prefix(1).uppercased() + family.dropFirst() + " " + numbers.prefix(2).joined(separator: ".")
    }
    /// 빠름 · 균형 · 정교, or nil for a model the app does not know.
    static func trait(_ id: String) -> String? {
        for family in ["haiku", "sonnet", "opus"] where id.contains(family) && name(id) != id { return L10n.text("chat.model.\(family)") }
        return nil
    }
    static func full(_ id: String) -> String { trait(id).map { name(id) + " · " + $0 } ?? name(id) }
    static func effort(_ id: String) -> String {
        ["low", "medium", "high"].contains(id) ? L10n.text("chat.effort.\(id)") : id
    }
}

/// Novel mode's dialogue colouring (§8.3): text inside "…", “…”, 「…」 and 『…』 (the marks included) is dialogue, the rest
/// narration. Quotes nest; a closing mark with nothing open stays narration. A quote still open at the end is dialogue to
/// the end, so while an answer streams nothing already shown ever changes colour. A blank line ends any open quote.
enum ChatNovel {
    struct Segment: Equatable, Sendable { var text: String; var dialogue: Bool }
    private static let pairs: [Character: Character] = ["\"": "\"", "“": "”", "「": "」", "『": "』"]

    /// For each character: true inside a quote.
    static func flags(_ text: String) -> [Bool] {
        var stack: [Character] = []
        var flags: [Bool] = []
        flags.reserveCapacity(text.count)
        var previous: Character?
        for ch in text {
            if ch == "\n", previous == "\n" { stack.removeAll() }
            if let top = stack.last, ch == pairs[top]! {
                flags.append(true); stack.removeLast()
            } else if pairs[ch] != nil {
                stack.append(ch); flags.append(true)
            } else {
                flags.append(!stack.isEmpty)
            }
            previous = ch
        }
        return flags
    }

    static func segments(_ text: String) -> [Segment] {
        var out: [Segment] = []
        for (ch, dialogue) in zip(text, flags(text)) {
            if out.last?.dialogue == dialogue { out[out.count - 1].text.append(ch) } else { out.append(Segment(text: String(ch), dialogue: dialogue)) }
        }
        return out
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

/// The capabilities this app has code for (§4, §11). A bot that needs any other asks for an update.
enum ChatCapability: String, CaseIterable, Sendable {
    case exercise, images, videos, choices, censor
    /// §13.2: the simpler censor tool, by preset.
    case censorPreset = "censor_preset"
    /// Locks the censor so the person cannot change it. A character still can.
    case censorLock = "censor_lock"
    /// Any censor tool: the picture's part tags, and a task that plays in the image viewer.
    var changesCensor: Bool { self == .censor || self == .censorPreset || self == .censorLock }
    static let known = Set(allCases.map(\.rawValue))
}

/// §11.2: what this app tells the server it can do right now, with every chat request. `videos` only while video mode is
/// usable (Safe Mode off and a video website connected, as video mode itself decides); otherwise nothing, and the request is
/// what an older app sends.
enum ChatSupports {
    static let videos = "videos"
    /// §13: this app can change the censor (every iOS build since the tool).
    static let censor = "censor"
    /// An exercise's own answers after Done or Skip are shown (`ChatExercise.replies`).
    static let replies = "replies"
    static func current(safeMode: Bool, videoSites: Int) -> [String] {
        (videoUsable(safeMode: safeMode, videoSites: videoSites) ? [videos] : []) + [censor, replies]
    }
    static func videoUsable(safeMode: Bool, videoSites: Int) -> Bool { !safeMode && videoSites > 0 }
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
    /// This device entered a tier code that is still in the settings: unsafe (tester) bots are listed.
    var unlocked: Bool
    /// The tier code's label (§8.5, §9.2), or "" without one.
    var tier: String
    /// Today's credits and the bonus (§9.1). Nil when the server sent none.
    var credits: ChatCredits?
    var notice: ChatText?
    var bots: [ChatBot]

    init(access: Access, unlocked: Bool = false, tier: String = "", credits: ChatCredits? = nil, notice: ChatText? = nil, bots: [ChatBot]) {
        self.access = access; self.unlocked = unlocked; self.tier = tier; self.credits = credits; self.notice = notice; self.bots = bots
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
        tier = ((try? c.decodeIfPresent(String.self, forKey: .tier)) ?? nil)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        credits = try? c.decodeIfPresent(ChatCredits.self, forKey: .credits)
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
    /// `censor` (§13) on this device: the settings before it, for the card's Undo. Never sent.
    var censor: ChatCensorRecord?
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
    /// Assistant only: the credits this answer cost (§9.1 `done.cost`).
    var cost: Int?

    /// Ended by its length limit (§8.6): "이어서 쓰기" may follow.
    var cut: Bool { stop == "max_tokens" }

    var refused: Bool { stop == "refusal" }
}

/// §12: what the server folded of a conversation, kept with it on this device. `through` is the id of the last message folded
/// into `text`; the messages after it are sent as they are, and the summary goes with them. The transcript is unchanged.
struct ChatSummary: Codable, Equatable, Sendable {
    var text: String
    var through: UUID

    /// The longest text the server takes back (characters).
    static let maximumText = 6000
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
    /// §8.4: the model and reasoning level picked, when the user picked one.
    var model: String?
    var effort: String?
    /// §11.2: what this app can do now (`["videos"]`), or nil (left out of the body).
    var supports: [String]?
    /// §12: the summary of the messages before these, or nil (left out of the body).
    var summary: Summary?
    /// §13.3: one line saying how the censor is set now, for a bot with a censor tool; nil (left out) otherwise.
    var censorState: String?
    var messages: [Message]

    struct Summary: Encodable, Equatable, Sendable { var text: String }

    static let maximumBytes = 64 * 1024
    static let maximumUserText = 2000
    static let maximumResultText = 600
    static let maximumCensorState = 300

    /// The stored history as the server takes it. Oldest messages are dropped until the body fits, always starting on a
    /// user message with text (the server does the same with its own window); the start's opening message (§7.2) stays
    /// in front while nothing after it had to be dropped. Assistant text has `{{user}}` filled in. Nil when nothing can
    /// be sent.
    static func make(bot: String, locale: String, start: String? = nil, user: String? = nil, model: String? = nil, effort: String? = nil,
                     supports: [String] = [], summary: String? = nil, censorState: String? = nil, history: [ChatMessage]) -> ChatWireRequest? {
        let censorState = censorState.map { String($0.prefix(maximumCensorState)) }
        let supports = supports.isEmpty ? nil : supports
        let user = userName(user)
        let summary = summary.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : Summary(text: String($0.prefix(ChatSummary.maximumText))) }
        let all = history.map { wire($0, user: user) }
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
                let request = ChatWireRequest(bot: bot, locale: locale, start: start, user: user, model: model, effort: effort, supports: supports, summary: summary, censorState: censorState, messages: [opening] + messages)
                if fits(request) { return request }
            }
            messages[0].results = nil
            let request = ChatWireRequest(bot: bot, locale: locale, start: start, user: user, model: model, effort: effort, supports: supports, summary: summary, censorState: censorState, messages: messages)
            if fits(request) { return request }
            first += 1
        }
        return nil
    }

    /// The name as the server takes it: trimmed, at most 40 characters, nil when empty.
    static func userName(_ name: String?) -> String? {
        name.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(ChatUserName.maximumLength)) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// One stored message as the server takes it: assistant text with `{{user}}` filled in, user text and results cut to size.
    static func wire(_ message: ChatMessage, user: String?) -> Message {
        switch message.role {
        case .assistant:
            return Message(role: .assistant, text: ChatUserName.apply(message.text, name: user),
                           tools: message.tools.isEmpty ? nil : message.tools.map { Tool(name: $0.name, input: $0.input) })
        case .user:
            return Message(role: .user, text: String(message.text.prefix(maximumUserText)), results: message.results.map { $0.map { String($0.prefix(maximumResultText)) } })
        }
    }
}

/// §12 `POST /v1/compact`: the earlier summary (if any) and the messages to fold into a new one.
struct ChatCompactRequest: Encodable, Equatable, Sendable {
    var bot: String
    var locale: String
    var user: String?
    var summary: ChatWireRequest.Summary?
    var messages: [ChatWireRequest.Message]

    /// Nil when there is nothing to fold or the body would be too large (the conversation then just goes on trimmed).
    static func make(bot: String, locale: String, user: String?, summary: String?, folded: [ChatMessage]) -> ChatCompactRequest? {
        guard !folded.isEmpty else { return nil }
        let user = ChatWireRequest.userName(user)
        let request = ChatCompactRequest(bot: bot, locale: locale, user: user,
                                         summary: summary.map { ChatWireRequest.Summary(text: String($0.prefix(ChatSummary.maximumText))) },
                                         messages: folded.map { ChatWireRequest.wire($0, user: user) })
        guard ((try? JSONEncoder().encode(request))?.count ?? .max) <= ChatWireRequest.maximumBytes else { return nil }
        return request
    }
}

// MARK: - The answer (§3.2)

enum ChatEvent: Equatable, Sendable {
    case text(String)
    case tool(name: String, input: ChatJSON)
    /// `cost`: the credits this answer took; `credits`: what is left after it (§9.1). `compact`: §12, the request was longer
    /// than the bot's window: fold all but this many of the newest messages into the summary.
    case done(stop: String?, cost: Int?, credits: ChatCredits?, compact: Int? = nil)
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
            struct Body: Decodable {
                struct Compact: Decodable { var keep: Int }
                var stop: String?; var cost: Int?; var credits: ChatCredits?; var compact: Int?
                init(from decoder: Decoder) throws {
                    let c = try decoder.container(keyedBy: CodingKeys.self)
                    stop = try? c.decodeIfPresent(String.self, forKey: .stop)
                    cost = (try? c.decodeIfPresent(Int.self, forKey: .cost)).flatMap { $0 }.map { max(0, $0) }
                    credits = try? c.decodeIfPresent(ChatCredits.self, forKey: .credits)
                    compact = (try? c.decodeIfPresent(Compact.self, forKey: .compact)).flatMap { $0 }.map(\.keep).flatMap { $0 >= 1 ? $0 : nil }
                }
                enum CodingKeys: String, CodingKey { case stop, cost, credits, compact }
            }
            let body = try? JSONDecoder().decode(Body.self, from: data)
            self = .done(stop: body?.stop, cost: body?.cost, credits: body?.credits, compact: body?.compact)
        case "error":
            struct Body: Decodable { var error: String }
            self = .error((try? JSONDecoder().decode(Body.self, from: data))?.error ?? "upstream")
        default: return nil
        }
    }
}

// MARK: - Errors (§3)

enum ChatError: Error, Equatable, LocalizedError, Sendable {
    /// 403 `code` from `/v1/redeem`: no such code.
    case badCode
    /// 403 `expired`: the coupon's date has passed.
    case expired
    /// 403 `used`: this device already used that coupon.
    case used
    /// 403 `code` from `/v1/chat`: a tester bot, and this device has not entered the code (or it was withdrawn).
    case needsCode
    /// 403 `closed`: the beta is closed for now.
    case closed
    /// 403 `full`: no more devices can join that tier, or the coupon has run out.
    case full
    /// 429 `rate`: too many wrong codes.
    case rate
    /// 401 `token`: this device must join again.
    case token
    /// 429 `credits` (§9.1): fewer credits left than this message is expected to cost.
    case credits
    /// 429 `budget`: this month's budget is used up.
    case budget
    /// 404 `bot`: the bot is gone.
    case bot
    /// 400 `request`: the conversation could not be read.
    case request
    /// 502 `upstream` or an `error` event: the reply could not be made.
    case upstream
    /// 404 `off` (§12, §15): the feature is not configured on the server now.
    case off
    case offline
    case server(Int)

    static func from(code: String?, status: Int) -> ChatError {
        switch code {
        case "code": return .badCode
        case "closed": return .closed
        case "full": return .full
        case "rate": return .rate
        case "token": return .token
        case "expired": return .expired
        case "used": return .used
        case "credits", "daily": return .credits
        case "budget": return .budget
        case "bot": return .bot
        case "request": return .request
        case "upstream": return .upstream
        case "off": return .off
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
        case .credits: return L10n.text("chat.error.credits")
        case .expired: return L10n.text("chat.error.expired")
        case .used: return L10n.text("chat.error.used")
        case .budget: return L10n.text("chat.error.budget")
        case .bot: return L10n.text("chat.error.bot")
        case .request: return L10n.text("chat.error.request")
        case .upstream: return L10n.text("chat.error.upstream")
        case .off: return L10n.text("assistant.error.off")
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
