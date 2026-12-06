import CryptoKit
import Foundation
import Observation

/// One conversation with a bot, as the chat list shows it (§8.1). Its messages are in their own file.
struct ChatThread: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var bot: String
    /// The bot's name when the conversation was last written, for a bot no longer listed.
    var botName: String?
    var created: Date
    var updated: Date
    var count: Int
    /// The last line, plain (no pictures or Markdown marks), at most 160 characters.
    var preview: String
    /// The last line is the user's.
    var previewMine: Bool
    /// §12: the earlier part of the conversation as the server summarised it, or nil. Older files have none.
    var summary: ChatSummary?

    init(id: UUID = UUID(), bot: String, botName: String? = nil, created: Date = Date(), updated: Date? = nil, count: Int = 0, preview: String = "", previewMine: Bool = false) {
        self.id = id; self.bot = bot; self.botName = botName; self.created = created; self.updated = updated ?? created
        self.count = count; self.preview = preview; self.previewMine = previewMine
    }

    /// The list's line for these messages: the last one with something to read.
    static func preview(_ messages: [ChatMessage]) -> (text: String, mine: Bool) {
        for message in messages.reversed() {
            let plain = ChatImageTags.plain(message.text)
                .replacingOccurrences(of: #"[*_`#>]+"#, with: "", options: .regularExpression)
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !plain.isEmpty { return (String(plain.prefix(160)), message.role == .user) }
        }
        return ("", false)
    }
}

/// What the chatbots keep on this device, in `Application Support/Chat/`: the last bot list (so it shows offline), the
/// conversations (`threads/index.json` and one `threads/<id>.json` per conversation), and small settings. Never part of
/// TEGNAL's backups or sync, and excluded from device backups. Before §8 each bot had one conversation in
/// `conversations/<bot>.json`; those move into the new store once, as that bot's first conversation.
struct ChatDisk: Sendable {
    struct State: Codable, Equatable, Sendable {
        /// The notice that conversation text goes to Anthropic was accepted.
        var noticeAccepted = false
        /// Where exercises look for reference images, as Challenge Roulette keeps it: `servers` or `folder`.
        var sourceKind = "servers"
        var serverIDs: [String] = []
        var folderID: String?
        /// Per bot: the start chosen for the next conversation (§7.1). Optional so older files still read.
        var starts: [String: String]?
        /// Per bot: the user's own name for `{{user}}` (§7.7).
        var userNames: [String: String]?
        /// The name used for every bot without its own (내 정보, §8.1).
        var defaultUserName: String?
        /// Per bot: chat or novel, when the user switched it (§8.3).
        var views: [String: String]?
        /// Per bot: the model and reasoning level picked (§8.4).
        var models: [String: String]?
        var efforts: [String: String]?
    }

    let directory: URL

    static var standard: ChatDisk {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return ChatDisk(directory: base.appending(path: "Chat", directoryHint: .isDirectory))
    }

    /// Before §8: one file per bot.
    var legacyFolder: URL { directory.appending(path: "conversations", directoryHint: .isDirectory) }
    private var threadFolder: URL { directory.appending(path: "threads", directoryHint: .isDirectory) }

    func state() -> State { read(State.self, directory.appending(path: "state.json")) ?? State() }
    func save(_ state: State) { write(state, directory.appending(path: "state.json")) }

    func bots() -> ChatBotList? { read(ChatBotList.self, directory.appending(path: "bots.json")) }
    func save(_ list: ChatBotList) { write(list, directory.appending(path: "bots.json")) }

    func threads() -> [ChatThread] { read([ChatThread].self, threadFolder.appending(path: "index.json")) ?? [] }
    func save(_ threads: [ChatThread]) { write(threads, threadFolder.appending(path: "index.json")) }

    func messages(_ thread: UUID) -> [ChatMessage] {
        read([ChatMessage].self, threadFolder.appending(path: thread.uuidString.lowercased() + ".json")) ?? []
    }
    func save(_ messages: [ChatMessage], thread: UUID) {
        let file = threadFolder.appending(path: thread.uuidString.lowercased() + ".json")
        if messages.isEmpty { try? FileManager.default.removeItem(at: file) } else { write(messages, file) }
    }

    /// The old one-per-bot file, for the migration and tests.
    func legacyConversation(_ botID: String) -> [ChatMessage] {
        guard ChatBot.validID(botID) else { return [] }
        return read([ChatMessage].self, legacyFolder.appending(path: botID + ".json")) ?? []
    }
    func saveLegacy(_ messages: [ChatMessage], botID: String) {
        guard ChatBot.validID(botID) else { return }
        write(messages, legacyFolder.appending(path: botID + ".json"))
    }

    /// The id a bot's old conversation gets: the same every time, so a migration cut short never makes it twice.
    static func legacyID(_ botID: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data(("tegnal.chat.legacy:" + botID).utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50; bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// Moves each `conversations/<bot>.json` into the thread store as that bot's conversation, then removes the old file
    /// (only once the new one and the index are written). Unreadable or empty old files are left alone.
    func migrateLegacy(into threads: inout [ChatThread]) {
        guard let files = try? FileManager.default.contentsOfDirectory(at: legacyFolder, includingPropertiesForKeys: nil) else { return }
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where file.pathExtension == "json" {
            let botID = file.deletingPathExtension().lastPathComponent
            guard ChatBot.validID(botID) else { continue }
            let id = Self.legacyID(botID)
            if !threads.contains(where: { $0.id == id }) {
                guard let messages = read([ChatMessage].self, file) else { continue }
                if !messages.isEmpty {
                    save(messages, thread: id)
                    guard self.messages(id).count == messages.count else { continue }
                    let preview = ChatThread.preview(messages)
                    threads.append(ChatThread(id: id, bot: botID, created: messages.first?.date ?? Date(), updated: messages.last?.date,
                                              count: messages.count, preview: preview.text, previewMine: preview.mine))
                    save(threads)
                }
            }
            try? FileManager.default.removeItem(at: file)
        }
        if (try? FileManager.default.contentsOfDirectory(atPath: legacyFolder.path))?.isEmpty == true {
            try? FileManager.default.removeItem(at: legacyFolder)
        }
    }

    private func read<T: Decodable>(_ type: T.Type, _ file: URL) -> T? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(T.self, from: data)
    }
    private func write<T: Encodable>(_ value: T, _ file: URL) {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(value) else { return }
        let folder = file.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: folder.path) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var root = directory
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            try? root.setResourceValues(values)
        }
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

/// The chatbots: registering this device, codes, the bot list, credits, and the conversations (`docs/features/chatbots.md`
/// §5, §8, §9). Conversations are keyed by their own id; several may belong to one bot.
@MainActor @Observable
final class ChatStore {
    let client: ChatClient
    @ObservationIgnored private let credentials: any ChatCredentials
    @ObservationIgnored private let disk: ChatDisk
    @ObservationIgnored private let locale: () -> String
    /// §11.2: what the app can do right now, sent with every chat request (`ChatSupports`). Set by the app's environment.
    @ObservationIgnored var supports: () -> [String] = { [] }
    /// §13: makes a `censor` tool's change on this device; its result for the model and the record for the card. Set by the
    /// app's environment; without it the tool's result says it could not be made.
    @ObservationIgnored var censor: ((_ tool: String, _ input: ChatJSON) -> (result: String, record: ChatCensorRecord)?)?
    /// §13.3: how the censor is set now, sent with requests to bots that have a censor tool.
    @ObservationIgnored var censorState: () -> String? = { nil }
    /// The part tags of the window in use now, after a censor tool in this answer has been applied. Empty when the
    /// choice is Advanced or there is no window.
    @ObservationIgnored var censorPartTags: () -> [String] = { [] }

    /// The server gave this device a token (it registers itself, without a code).
    private(set) var registered: Bool
    /// This device entered a tier code: the tester (unsafe) bots are listed.
    private(set) var unlocked: Bool
    private(set) var state: ChatDisk.State
    private(set) var list: ChatBotList?
    /// The list shown is the saved one: the server could not be reached.
    private(set) var offline = false
    private(set) var loadingList = false
    private(set) var listError: ChatError?
    /// A code is being checked.
    private(set) var redeeming = false
    private(set) var redeemError: ChatError?
    /// What the last code did (a tier change or a coupon), for the line under the field.
    private(set) var redeemed: ChatClient.Registration?
    /// Credits now, from the last list, code or answer (§9.1).
    private(set) var credits: ChatCredits?

    /// Every conversation, empty ones included (a new one waits for its first message).
    private(set) var threads: [ChatThread]
    private var conversations: [UUID: [ChatMessage]] = [:]
    /// The conversation whose answer is arriving.
    private(set) var sendingThread: UUID?
    /// The answer as it arrives; joins the conversation when it is done.
    private(set) var streaming: ChatMessage?
    private(set) var failures: [UUID: ChatError] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?

    init(client: ChatClient, credentials: any ChatCredentials, disk: ChatDisk, locale: @escaping () -> String = { L10n.language }) {
        self.client = client; self.credentials = credentials; self.disk = disk; self.locale = locale
        registered = credentials.token != nil
        state = disk.state()
        let saved = disk.bots()
        list = saved
        unlocked = saved?.unlocked ?? false
        credits = saved?.credits
        var threads = disk.threads()
        disk.migrateLegacy(into: &threads)
        // A conversation opened and left before its first message is not kept.
        let kept = threads.filter { $0.count > 0 }
        if kept.count != threads.count { disk.save(kept) }
        self.threads = kept
    }

    /// The app's store: the real server and keychain, or the debug fixture (`ChatUITestSupport`).
    static func live() -> ChatStore {
        #if DEBUG
        if let fixture = ChatUITestSupport.store() { return fixture }
        let store = ChatStore(client: ChatClient(), credentials: ChatKeychain.shared, disk: .standard)
        ChatUITestSupport.redeemHidden(store)
        return store
        #else
        return ChatStore(client: ChatClient(), credentials: ChatKeychain.shared, disk: .standard)
        #endif
    }

    var closed: Bool { list?.access == .closed }
    /// The tier's label, or "" (일반).
    var tier: String { list?.tier ?? "" }

    // MARK: Registering and codes

    /// Registers this device without a code, once it has no token: everyone may use the safe bots (§5).
    @discardableResult
    func register() async -> Bool {
        if registered { return true }
        do {
            let answer = try await client.redeem(device: credentials.device, code: nil)
            adopt(answer)
            return true
        } catch {
            listError = error as? ChatError ?? .offline
            offline = list != nil
            return false
        }
    }

    /// A tier code or a coupon (§9.2), then the list again (a tier may open bots, and credits change).
    @discardableResult
    func redeem(code: String) async -> Bool {
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty, !redeeming else { return false }
        redeeming = true; redeemError = nil; redeemed = nil
        defer { redeeming = false }
        do {
            let answer = try await client.redeem(device: credentials.device, code: code)
            adopt(answer)
            unlocked = answer.unlocked
            redeemed = answer
        } catch {
            redeemError = error as? ChatError ?? .offline
            return false
        }
        await refreshBots()
        return true
    }

    /// The code is being edited: the last result no longer applies.
    func clearRedeemResult() { redeemError = nil; redeemed = nil }

    private func adopt(_ answer: ChatClient.Registration) {
        credentials.token = answer.token
        registered = true
        if answer.unlocked { unlocked = true }
        if let fresh = answer.credits { credits = fresh }
    }

    /// The server no longer knows this device's token: the next request registers it again.
    private func forget() {
        credentials.token = nil
        registered = false
    }

    func acceptNotice() {
        state.noticeAccepted = true
        disk.save(state)
    }

    // MARK: Bots

    /// A refresh asked for while one runs (a code was entered meanwhile): the running one goes once more when done, so
    /// the list never stays as it was before the code.
    @ObservationIgnored private var refreshAgain = false

    func refreshBots() async {
        guard !loadingList else { refreshAgain = true; return }
        loadingList = true
        defer { loadingList = false }
        repeat {
            refreshAgain = false
            await loadList()
        } while refreshAgain
    }

    private func loadList() async {
        guard await register(), let token = credentials.token else { return }
        do {
            adopt(list: try await client.bots(token: token))
        } catch ChatError.token {
            // Registered again at once, then listed with the new token.
            forget()
            if await register(), let token = credentials.token, let fresh = try? await client.bots(token: token) { adopt(list: fresh) }
        } catch {
            let failure = error as? ChatError ?? .offline
            offline = list != nil
            listError = failure
        }
    }

    private func adopt(list fresh: ChatBotList) {
        list = fresh; offline = false; listError = nil; unlocked = fresh.unlocked
        if let fresh = fresh.credits { credits = fresh }
        disk.save(fresh)
    }

    func bot(_ id: String) -> ChatBot? { list?.bots.first { $0.id == id } }

    // MARK: Settings Assistant (§15)

    /// One question to the Settings Assistant, charged to this device's chat credits. Registers the device first when it
    /// has no token, and once again when the server no longer knows it. The credits shown follow the answer; when there
    /// are not enough the list is read again, so the reset time and what is left are current.
    func assist(_ request: ChatAssistRequest) async throws -> ChatAssistAnswer {
        do {
            let answer = try await assistOnce(request)
            if let fresh = answer.credits { credits = fresh }
            return answer
        } catch ChatError.credits {
            await refreshBots()
            throw ChatError.credits
        }
    }

    private func assistOnce(_ request: ChatAssistRequest) async throws -> ChatAssistAnswer {
        guard await register(), let token = credentials.token else { throw listError ?? .offline }
        do {
            return try await client.assist(token: token, request: request)
        } catch ChatError.token {
            forget()
            guard await register(), let token = credentials.token else { throw ChatError.token }
            return try await client.assist(token: token, request: request)
        }
    }

    // MARK: Conversations (§8.1)

    /// The chat list: conversations with something in them, newest first.
    var recentThreads: [ChatThread] { threads.filter { $0.count > 0 }.sorted { $0.updated > $1.updated } }
    func threads(of botID: String) -> [ChatThread] { recentThreads.filter { $0.bot == botID } }
    func thread(_ id: UUID) -> ChatThread? { threads.first { $0.id == id } }
    func botID(of thread: UUID) -> String? { self.thread(thread)?.bot }
    func bot(of thread: UUID) -> ChatBot? { botID(of: thread).flatMap(bot) }

    /// A new, empty conversation with this bot; with a start chosen for it when given.
    @discardableResult
    func newThread(bot botID: String, start: String? = nil) -> UUID {
        if let start { setStart(start, botID: botID) }
        // An empty one already waiting is reused rather than piling up.
        if let empty = threads.first(where: { $0.bot == botID && $0.count == 0 }) { return empty.id }
        let thread = ChatThread(bot: botID, botName: bot(botID)?.name.text)
        threads.append(thread)
        disk.save(threads)
        return thread.id
    }

    /// What a bot's card opens: its most recent conversation with something in it, else a new one (or the empty one
    /// already waiting).
    func threadToOpen(bot botID: String) -> UUID {
        threads(of: botID).first?.id ?? newThread(bot: botID)
    }

    /// Deletes a conversation for good (an answer still arriving or an exercise running in it is stopped first).
    func deleteThread(_ id: UUID) {
        if sendingThread == id { cancel() }
        if playThread == id { playThread = nil }
        waitingNotes[id] = nil
        if run?.threadID == id { stopRun(release: true) }
        failures[id] = nil
        conversations[id] = nil
        disk.save([], thread: id)
        threads.removeAll { $0.id == id }
        disk.save(threads)
    }

    func messages(_ thread: UUID) -> [ChatMessage] {
        if let messages = conversations[thread] { return messages }
        let messages = disk.messages(thread)
        conversations[thread] = messages
        return messages
    }

    private func setMessages(_ messages: [ChatMessage], _ id: UUID) {
        conversations[id] = messages
        disk.save(messages, thread: id)
        guard let index = threads.firstIndex(where: { $0.id == id }) else { return }
        // §12: a summary whose last folded message is gone (deleted, or taken back) no longer matches the conversation.
        if let summary = threads[index].summary, !messages.contains(where: { $0.id == summary.through }) { threads[index].summary = nil }
        let preview = ChatThread.preview(messages)
        threads[index].count = messages.count
        threads[index].preview = preview.text
        threads[index].previewMine = preview.mine
        threads[index].updated = Date()
        if let name = bot(threads[index].bot)?.name.text { threads[index].botName = name }
        disk.save(threads)
    }

    func failure(_ thread: UUID) -> ChatError? { failures[thread] }
    func isSending(_ thread: UUID) -> Bool { sendingThread == thread }

    // MARK: Starts and the user's name (§7)

    /// The start this conversation uses: the one its first message opened with, else the one chosen for the next.
    func start(of bot: ChatBot, in thread: UUID?) -> ChatStart? {
        guard !bot.starts.isEmpty else { return nil }
        if let thread, let first = messages(thread).first, let id = first.start { return bot.start(id) }
        return bot.start(state.starts?[bot.id])
    }

    func setStart(_ id: String, botID: String) {
        var starts = state.starts ?? [:]
        starts[botID] = id
        state.starts = starts
        disk.save(state)
    }

    /// The name the user set for this bot, else the one set for every bot, else the bot's own default.
    func userName(for bot: ChatBot) -> String? { customUserName(bot.id) ?? defaultUserName ?? bot.userName }
    func customUserName(_ botID: String) -> String? { state.userNames?[botID].flatMap { $0.isEmpty ? nil : $0 } }
    var defaultUserName: String? { state.defaultUserName.flatMap { $0.isEmpty ? nil : $0 } }

    func setUserName(_ name: String, botID: String) {
        let name = Self.cleanName(name)
        var names = state.userNames ?? [:]
        names[botID] = name.isEmpty ? nil : name
        state.userNames = names
        disk.save(state)
    }

    func setDefaultUserName(_ name: String) {
        let name = Self.cleanName(name)
        state.defaultUserName = name.isEmpty ? nil : name
        disk.save(state)
    }

    private static func cleanName(_ name: String) -> String {
        String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(ChatUserName.maximumLength))
    }

    /// Text the bot's settings or answers show, with `{{user}}` filled in.
    func display(_ text: String, bot: ChatBot) -> String { ChatUserName.apply(text, name: userName(for: bot)) }

    // MARK: View, model and credits (§8.3, §8.4, §9)

    func view(for bot: ChatBot) -> ChatView { state.views?[bot.id].flatMap(ChatView.init(rawValue:)) ?? bot.view }
    func setView(_ view: ChatView, botID: String) {
        var views = state.views ?? [:]
        views[botID] = view.rawValue
        state.views = views
        disk.save(state)
    }

    /// The pick for this bot: the remembered one while the bot still offers it, else the bot's default.
    func choice(for bot: ChatBot) -> (model: String?, effort: String?) {
        let model = state.models?[bot.id].flatMap { bot.modelChoices.contains($0) ? $0 : nil } ?? bot.defaultModel
        let effort = state.efforts?[bot.id].flatMap { bot.effortChoices.contains($0) ? $0 : nil } ?? bot.defaultEffort
        return (model, effort)
    }

    /// What the request carries: only a pick the user made and the bot still offers (else the server's default).
    func requestChoice(for bot: ChatBot) -> (model: String?, effort: String?) {
        (state.models?[bot.id].flatMap { bot.modelChoices.contains($0) ? $0 : nil },
         state.efforts?[bot.id].flatMap { bot.effortChoices.contains($0) ? $0 : nil })
    }

    func setChoice(model: String? = nil, effort: String? = nil, botID: String) {
        if let model { var models = state.models ?? [:]; models[botID] = model; state.models = models }
        if let effort { var efforts = state.efforts ?? [:]; efforts[botID] = effort; state.efforts = efforts }
        disk.save(state)
    }

    /// Average credits per message with the current pick (the server's estimate, §10.3).
    func cost(for bot: ChatBot) -> Int? {
        let pick = choice(for: bot)
        guard let model = pick.model, let effort = pick.effort else { return bot.options?.defaultChoice?.cost }
        return bot.options?.cost(model: model, effort: effort)
    }

    /// The cheapest other pick that the credits left still cover, when it is cheaper than the current one.
    func cheaperChoice(for bot: ChatBot) -> (model: String, effort: String, cost: Int)? {
        guard let options = bot.options, let current = cost(for: bot), let left = credits?.left else { return nil }
        var best: (String, String, Int)?
        for model in bot.modelChoices { for effort in bot.effortChoices {
            guard let value = options.cost(model: model, effort: effort), value < current, value <= left else { continue }
            if best == nil || value < best!.2 { best = (model, effort, value) }
        } }
        return best.map { (model: $0.0, effort: $0.1, cost: $0.2) }
    }

    // MARK: Sending

    /// The results the next user message carries: one per tool of the assistant message it follows (§3.1).
    static func pendingResults(_ messages: [ChatMessage]) -> [String]? {
        guard let last = messages.last, last.role == .assistant, !last.tools.isEmpty else { return nil }
        return last.tools.map { $0.result ?? "shown" }
    }

    /// Sends what the user wrote. Empty text is sent only when it carries tool results (an exercise finished). The first
    /// message to a bot with starts puts the chosen start's opening message in front of it (§7.1).
    func send(_ text: String, in thread: UUID, note: Bool = false) {
        guard sendingThread == nil, !closed, let botID = botID(of: thread) else { return }
        var text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(ChatWireRequest.maximumUserText))
        // An exercise that ended after the person talked on: its result goes as a line in front of what they say now.
        if let waiting = waitingNotes[thread], !note {
            text = text.isEmpty ? waiting.note : waiting.note + "\n" + text
        }
        let isNote = note || (waitingNotes[thread] != nil && text == waitingNotes[thread]?.note)
        waitingNotes[thread] = nil
        var messages = messages(thread)
        if messages.isEmpty, let bot = bot(botID), let start = start(of: bot, in: thread) {
            messages.append(ChatMessage(role: .assistant, text: start.message, start: start.id))
        }
        let results = Self.pendingResults(messages)
        guard !text.isEmpty || results != nil else { return }
        messages.append(ChatMessage(role: .user, text: text, results: results, note: isNote ? true : nil))
        setMessages(messages, thread)
        if !isNote { UsageRecorder.shared.add(.messages, nil) }
        stream(thread)
    }

    /// Asks again after a failure; the last message is the user's, so the same history goes again.
    func retry(_ thread: UUID) {
        guard sendingThread == nil, messages(thread).last?.role == .user else { return }
        stream(thread)
    }

    /// "다시 생성" (§8.2) is offered: the last message is an answer to something the user wrote, and neither that message
    /// nor the answer carries a finished exercise (its result would be lost).
    func canRegenerate(_ thread: UUID) -> Bool {
        let messages = messages(thread)
        guard sendingThread == nil, !closed, messages.count >= 2, let last = messages.last, last.role == .assistant, last.start == nil else { return false }
        let asked = messages[messages.count - 2]
        guard asked.role == .user, asked.note != true, !asked.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if asked.results?.contains(where: { $0 == "completed" || $0 == "skipped" }) == true { return false }
        if last.tools.contains(where: { $0.outcome != nil || $0.result == "completed" || $0.result == "skipped" }) { return false }
        return true
    }

    /// Removes the last answer and sends the same question again (it costs credits again).
    func regenerate(_ thread: UUID) {
        guard canRegenerate(thread) else { return }
        var messages = messages(thread)
        let removed = messages.removeLast()
        if run?.messageID == removed.id { stopRun(release: true) }
        setMessages(messages, thread)
        stream(thread)
    }

    /// The latest answer was cut by its length limit (§8.6): what "이어서 쓰기" would send, or "" when the bot set nothing
    /// (only the note shows). Nil when there is nothing to continue.
    func continuation(_ thread: UUID) -> String? {
        guard let last = messages(thread).last, last.role == .assistant, last.cut, let bot = bot(of: thread) else { return nil }
        return bot.continueText ?? ""
    }

    func continueAnswer(_ thread: UUID) {
        guard let text = continuation(thread), !text.isEmpty else { return }
        send(text, in: thread)
    }

    /// After a code was entered for a tester bot's `needsCode`.
    func clearFailure(_ thread: UUID) { failures[thread] = nil }

    func cancel() { task?.cancel() }

    /// A choice under an answer: it becomes that tool's result and the user's next message.
    func choose(_ option: String, tool toolID: UUID, in messageID: UUID, thread: UUID) {
        guard sendingThread == nil else { return }
        setResult(option, tool: toolID, in: messageID, thread: thread)
        send(option, in: thread)
    }

    /// An exercise was completed or skipped. Nothing is sent yet: the person picks an answer first (`finishReplies`), and
    /// the result goes with it. On the latest answer the result is the tool's; when the person talked on meanwhile, the
    /// tool was already answered (`shown`), so a short note in front of their answer says how it went.
    func finishExercise(_ outcome: ChatExerciseOutcome, kind: ChallengeGoalRule.Mode, tool toolID: UUID, in messageID: UUID, thread: UUID) {
        setResult(outcome.completed ? "completed" : "skipped", outcome: outcome, tool: toolID, in: messageID, thread: thread)
        if messages(thread).last?.id != messageID {
            waitingNotes[thread] = WaitingNote(toolID: toolID, completed: outcome.completed, note: ChatExerciseText.note(outcome, kind: kind))
        }
    }

    /// An exercise that ended and waits for the person's answer: Done or Skip was pressed and nothing has been sent since.
    struct FinishReplies: Equatable {
        var toolID: UUID
        var completed: Bool
        var replies: [String]
    }

    /// The finished exercise's result as a note, for an exercise the person talked over.
    private struct WaitingNote: Equatable {
        var toolID: UUID
        var completed: Bool
        var note: String
    }
    private var waitingNotes: [UUID: WaitingNote] = [:]

    /// The answers to offer now in a conversation, after Done or Skip. Nil while an answer is coming, or when nothing waits.
    func finishReplies(_ thread: UUID) -> FinishReplies? {
        guard sendingThread != thread else { return nil }
        let messages = messages(thread)
        func exercise(_ toolID: UUID) -> ChatExercise? {
            for message in messages.reversed() {
                if let tool = message.tools.first(where: { $0.id == toolID }) { return ChatExercise(tool.input) }
            }
            return nil
        }
        if let waiting = waitingNotes[thread] {
            let replies = exercise(waiting.toolID)?.replies(completed: waiting.completed) ?? ChatExerciseText.replies(completed: waiting.completed)
            return FinishReplies(toolID: waiting.toolID, completed: waiting.completed, replies: replies)
        }
        guard let last = messages.last, last.role == .assistant,
              let tool = last.tools.last(where: { $0.name == ChatCapability.exercise.rawValue && $0.outcome != nil }),
              let outcome = tool.outcome, let card = ChatExercise(tool.input) else { return nil }
        return FinishReplies(toolID: tool.id, completed: outcome.completed, replies: card.replies(completed: outcome.completed))
    }

    /// One of the answers after Done or Skip: it goes with the exercise's result.
    func answerFinish(_ reply: String, thread: UUID) {
        guard finishReplies(thread) != nil else { return }
        send(reply, in: thread)
    }

    private func setResult(_ result: String, outcome: ChatExerciseOutcome? = nil, tool toolID: UUID, in messageID: UUID, thread: UUID) {
        var messages = messages(thread)
        guard let m = messages.firstIndex(where: { $0.id == messageID }), let t = messages[m].tools.firstIndex(where: { $0.id == toolID }) else { return }
        // §12: the folded part changed, so its summary is dropped (the next long answer compacts again).
        if let through = summary(of: thread)?.through, let last = messages.firstIndex(where: { $0.id == through }), m <= last { dropSummary(thread) }
        messages[m].tools[t].result = String(result.prefix(ChatWireRequest.maximumResultText))
        if let outcome { messages[m].tools[t].outcome = outcome }
        setMessages(messages, thread)
    }

    // MARK: The running exercise

    /// The exercise running in a conversation, if any. One at a time.
    private(set) var run: ChatExerciseRun?

    /// Image Mode should search this. The token changes every time, so the same tags are searched again.
    struct Handoff: Equatable { var token: Int; var threadID: UUID; var query: String }
    private(set) var handoff: Handoff?
    /// Opens the conversation over the app. A new id presents it again.
    struct Presentation: Identifiable, Equatable { var id: Int; var threadID: UUID }
    var presentation: Presentation?
    /// Switches the app to Image Mode. The app sets this when the chat store is made.
    var playInImageMode: () -> Void = {}

    func begin(_ run: ChatExerciseRun) {
        stopRun()
        self.run = run
        run.begin()
    }

    /// The conversation whose character is sitting on the screen. A task in Image Mode puts her there, and she stays
    /// after the timer so the bubble can keep talking. Putting her away, or deleting that conversation, clears it.
    private(set) var playThread: UUID?

    /// She leaves the screen and gives the censor back. A running task stays; the timer is the reason she is sitting there.
    func putPetAway() {
        guard run == nil else { return }
        playThread = nil
        if CensorState.shared.locked { CensorState.shared.release() }
    }

    /// Opens the conversation. From the picture viewer, dismiss it first and present a moment later.
    func present(_ thread: UUID) {
        presentation = Presentation(id: (presentation?.id ?? 0) + 1, threadID: thread)
    }

    /// Leaves the conversation for the pictures of the running task.
    func returnToPictures() {
        guard let run, run.resident else { return }
        presentation = nil
        handoff = Handoff(token: (handoff?.token ?? 0) + 1, threadID: run.threadID, query: run.tags.joined(separator: " "))
        playInImageMode()
    }

    /// Exercises closed before they were started (this launch only; the tool goes back as `shown`).
    private(set) var dismissedExercises: Set<UUID> = []
    /// Per conversation: an exercise raised from its marker in the transcript.
    private(set) var shownExercise: [UUID: UUID] = [:]
    /// Goes up each time the panel should rise to show its exercise in full.
    private(set) var panelRaise = 0

    /// The exercise the panel over a conversation shows: the running one, else one raised from its marker, else the
    /// latest answer's exercise that was neither started, finished nor closed.
    func panelExercise(_ thread: UUID) -> (message: ChatMessage, tool: ChatToolCall, exercise: ChatExercise)? {
        let messages = messages(thread)
        func find(_ toolID: UUID) -> (ChatMessage, ChatToolCall, ChatExercise)? {
            for message in messages.reversed() {
                if let tool = message.tools.first(where: { $0.id == toolID }), let exercise = ChatExercise(tool.input) { return (message, tool, exercise) }
            }
            return nil
        }
        if let run, run.threadID == thread {
            // A task in Image Mode has no picture panel in the chat. Its pill is the control.
            if run.resident { return nil }
            if let found = find(run.toolID) { return found }
        }
        func open(_ tool: ChatToolCall) -> Bool { tool.result == nil && tool.outcome == nil && !dismissedExercises.contains(tool.id) }
        if let id = shownExercise[thread], let found = find(id), open(found.1) { return found }
        guard let last = messages.last(where: { $0.role == .assistant }) else { return nil }
        for tool in last.tools where tool.name == ChatCapability.exercise.rawValue && open(tool) {
            if let exercise = ChatExercise(tool.input) { return (last, tool, exercise) }
        }
        return nil
    }

    /// The marker was tapped: the panel shows that exercise and rises. A task already playing in Image Mode goes back there.
    func showExercise(_ toolID: UUID, in messageID: UUID, thread: UUID) {
        if run?.toolID == toolID, run?.resident == true { returnToPictures(); return }
        dismissedExercises.remove(toolID)
        if run?.toolID != toolID { shownExercise[thread] = toolID }
        panelRaise += 1
    }

    /// The close button on an exercise not started yet.
    func dismissExercise(_ toolID: UUID, thread: UUID) {
        dismissedExercises.insert(toolID)
        if shownExercise[thread] == toolID { shownExercise[thread] = nil }
    }

    /// Start (or Do it again): the exercise runs on the roulette's session engine, with its reference images — or videos from
    /// `videos`, video mode's reader while video mode can be used (nil: the panel says videos cannot be shown now, §11.2).
    func startExercise(_ exercise: ChatExercise, tool toolID: UUID, in messageID: UUID, thread: UUID, booru: BooruStore, source: any BooruProviding,
                       videos: (any VideoProviding)? = nil) {
        guard let run = try? ChatExerciseRun(exercise: exercise, threadID: thread, messageID: messageID, toolID: toolID) else { return }
        if playsInViewer(exercise, thread: thread) { beginInViewer(run); return }
        run.prepare(chat: self, booru: booru, source: source, videos: videos)
        shownExercise[thread] = nil
        begin(run)
        panelRaise += 1
    }

    /// Done or Skip on the running exercise. The answers to pick from then show where Done was pressed: under the
    /// conversation, or in the bubble of a character sitting on the screen.
    func finishRun(completed: Bool) {
        guard let run else { return }
        let outcome = run.outcome(completed: completed)
        // Idle closes a picture viewer opened from the exercise, as it does for the roulette.
        run.controller.skip()
        stopRun()
        finishExercise(outcome, kind: run.exercise.kind, tool: run.toolID, in: run.messageID, thread: run.threadID)
    }

    /// Stops the running exercise without a result (another one started, or the conversation was deleted).
    /// Deleting the conversation lets go of a censor it was holding, so the pictures are not stuck.
    func stopRun(release: Bool = false) {
        let held = run?.resident == true
        run?.end()
        run = nil
        if release && held { CensorState.shared.release() }
    }

    /// A preset character plays a tagged task in Image Mode. A bot with only the detailed censor tool keeps the chat's
    /// own picture panel, so a drawing task is not pulled into the viewer.
    private func playsInViewer(_ exercise: ChatExercise, thread: UUID) -> Bool {
        !exercise.tags.isEmpty && bot(of: thread)?.capabilities.contains(ChatCapability.censorPreset.rawValue) == true
    }

    private func ownsCensor(_ thread: UUID) -> Bool {
        bot(of: thread)?.capabilities.contains { ChatCapability(rawValue: $0)?.changesCensor == true } == true
    }

    /// Starts the clock, locks the censor, and asks Image Mode to search the task's tags.
    private func beginInViewer(_ run: ChatExerciseRun) {
        run.resident = true
        playThread = run.threadID
        run.skipReferences()
        shownExercise[run.threadID] = nil
        begin(run)
        // She plays with the censor on: a window that is only chosen, with the censor off, covers nothing.
        ChatCensorTool.hold(canEnable: !CensorModelStore.shared.installed.isEmpty)
        presentation = nil
        handoff = Handoff(token: (handoff?.token ?? 0) + 1, threadID: run.threadID, query: run.tags.joined(separator: " "))
        playInImageMode()
    }

    #if DEBUG
    /// The debug fixture's character starts the task of her last answer, as a real answer does (`--chat-pet`).
    func playForFixture(_ thread: UUID) {
        guard let answer = messages(thread).last(where: { $0.role == .assistant }),
              let tool = answer.tools.last(where: { $0.name == ChatCapability.exercise.rawValue }),
              let exercise = ChatExercise(tool.input),
              let run = try? ChatExerciseRun(exercise: exercise, threadID: thread, messageID: answer.id, toolID: tool.id) else { return }
        beginInViewer(run)
    }
    #endif

    private func stream(_ thread: UUID) {
        guard let botID = botID(of: thread) else { return }
        guard let token = credentials.token else {
            // Not registered (yet, or any more): register silently, then ask.
            failures[thread] = nil
            sendingThread = thread
            streaming = ChatMessage(role: .assistant, text: "")
            Task { [weak self] in
                guard let self else { return }
                let ok = await self.register()
                self.sendingThread = nil; self.streaming = nil
                if ok, self.credentials.token != nil { self.stream(thread) } else { self.failures[thread] = self.listError ?? .offline }
            }
            return
        }
        let bot = bot(botID)
        let start = bot.flatMap { start(of: $0, in: thread) }?.id
        let user = bot.flatMap { userName(for: $0) }
        let pick: (model: String?, effort: String?) = bot.map(requestChoice) ?? (nil, nil)
        // §12: with a summary, only the messages after it go, and the summary with them.
        let sent = Self.sent(messages(thread), summary: summary(of: thread))
        guard let request = ChatWireRequest.make(bot: botID, locale: locale(), start: start, user: user, model: pick.model, effort: pick.effort,
                                                 supports: supports(), summary: sent.summary?.text,
                                                 censorState: bot.map { $0.capabilities.contains { ChatCapability(rawValue: $0)?.changesCensor == true } } == true ? censorState() : nil,
                                                 history: sent.history) else {
            failures[thread] = .request; return
        }
        failures[thread] = nil
        sendingThread = thread
        streaming = ChatMessage(role: .assistant, text: "")
        let client = client
        task = Task { [weak self] in
            var failure: ChatError?
            var cancelled = false
            var keep: Int?
            do {
                for try await event in client.chat(token: token, request: request) {
                    guard let self else { return }
                    switch event {
                    case .text(let delta): self.streaming?.text += delta
                    case .tool(let name, let input): self.streaming?.tools.append(ChatToolCall(name: name, input: input))
                    case .done(let stop, let cost, let credits, let compact):
                        self.streaming?.stop = stop
                        self.streaming?.cost = cost
                        if let credits { self.credits = credits }
                        keep = compact
                    case .error: break
                    }
                }
                if Task.isCancelled { cancelled = true }
            } catch is CancellationError {
                cancelled = true
            } catch {
                failure = error as? ChatError ?? .upstream
            }
            self?.finishStream(thread, failure: failure, cancelled: cancelled)
            // §12: the server said the request was longer than the bot's window: fold the older part once, in the background.
            if failure == nil, !cancelled, let keep { self?.compact(thread, keep: keep) }
        }
    }

    // MARK: Compaction (§12)

    /// Conversations whose summary is being made.
    @ObservationIgnored private(set) var compacting: Set<UUID> = []

    /// The conversation's summary while it still matches (its last folded message is there), else nil.
    func summary(of thread: UUID) -> ChatSummary? {
        guard let summary = self.thread(thread)?.summary, messages(thread).contains(where: { $0.id == summary.through }) else { return nil }
        return summary
    }

    private func dropSummary(_ thread: UUID) {
        guard let index = threads.firstIndex(where: { $0.id == thread }), threads[index].summary != nil else { return }
        threads[index].summary = nil
        disk.save(threads)
    }

    /// What a request carries: with a summary that still matches, the messages after its last folded one; else all of them.
    static func sent(_ messages: [ChatMessage], summary: ChatSummary?) -> (summary: ChatSummary?, history: [ChatMessage]) {
        guard let summary, let last = messages.firstIndex(where: { $0.id == summary.through }) else { return (nil, messages) }
        return (summary, Array(messages[(last + 1)...]))
    }

    /// What to fold: the messages after the current summary (all of them without one) except the newest `keep`, cut so the
    /// kept part starts on a user message with text (more are kept rather than fewer; fewer only when no such message is
    /// there). Nil when nothing would be folded.
    static func compactionPlan(_ messages: [ChatMessage], after through: UUID?, keep: Int) -> (folded: [ChatMessage], through: UUID)? {
        let start = through.flatMap { id in messages.firstIndex { $0.id == id }.map { $0 + 1 } } ?? 0
        let cut = messages.count - max(1, keep)
        guard cut > start else { return nil }
        func opensTurn(_ i: Int) -> Bool { messages[i].role == .user && !messages[i].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var first = cut
        while first > start && !opensTurn(first) { first -= 1 }
        if first <= start {
            first = cut
            while first < messages.count && !opensTurn(first) { first += 1 }
            guard first < messages.count else { return nil }
        }
        return (Array(messages[start..<first]), messages[first - 1].id)
    }

    /// Folds the older part into a new summary with `/v1/compact`. Quiet: any failure leaves things as they were (the next
    /// long answer tries again); the user may keep talking meanwhile, and the result is kept only if it still matches.
    func compact(_ thread: UUID, keep: Int) {
        guard !compacting.contains(thread), let botID = botID(of: thread), let token = credentials.token else { return }
        let base = summary(of: thread)
        guard let plan = Self.compactionPlan(messages(thread), after: base?.through, keep: keep) else { return }
        let user = bot(botID).flatMap { userName(for: $0) }
        guard let request = ChatCompactRequest.make(bot: botID, locale: locale(), user: user, summary: base?.text, folded: plan.folded) else { return }
        compacting.insert(thread)
        let client = client
        Task { [weak self] in
            let result = try? await client.compact(token: token, request: request)
            guard let self else { return }
            self.compacting.remove(thread)
            guard let result else { return }
            if let credits = result.credits { self.credits = credits }
            self.keepSummary(ChatSummary(text: result.text, through: plan.through), over: base, thread: thread)
        }
    }

    /// Stores a new summary unless the conversation moved on in a way that makes it wrong: its last folded message is gone,
    /// or the summary it was built on is not the current one any more.
    func keepSummary(_ summary: ChatSummary, over base: ChatSummary?, thread: UUID) {
        guard let index = threads.firstIndex(where: { $0.id == thread }), self.summary(of: thread) == base,
              messages(thread).contains(where: { $0.id == summary.through }) else { return }
        threads[index].summary = summary
        disk.save(threads)
        #if DEBUG
        print("chat: compacted thread \(thread.uuidString.prefix(8)) through message \(summary.through.uuidString.prefix(8))")
        #endif
    }

    /// The part tags to keep in this thread's pictures: only a bot with a censor tool, and only while a window is in use.
    private func partTags(for thread: UUID) -> [String] {
        guard ownsCensor(thread) else { return [] }
        return censorPartTags()
    }

    private static func tags(in input: ChatJSON) -> [String] {
        guard case .object(let fields) = input, case .array(let items)? = fields["tags"] else { return [] }
        return items.compactMap { if case .string(let tag) = $0 { tag } else { nil } }
    }

    /// The same tool input with the window's part tag in front of the tags the answer chose.
    private static func mergingPartTags(_ part: [String], into input: ChatJSON) -> ChatJSON {
        guard case .object(var fields) = input else { return input }
        fields["tags"] = .array(ChatTags.withPart(part, extras: tags(in: input)).map(ChatJSON.string))
        return .object(fields)
    }

    private func finishStream(_ thread: UUID, failure: ChatError?, cancelled: Bool) {
        defer { streaming = nil; sendingThread = nil; task = nil }
        guard var answer = streaming else { return }
        if let failure {
            // The answer is dropped so the same question can be asked again.
            failures[thread] = failure
            if failure == .token { forget() }
            if failure == .needsCode { unlocked = false }
            // Not enough credits: the list says how many are left (it costs nothing).
            if failure == .credits { Task { await refreshBots() } }
            return
        }
        if cancelled {
            // What arrived before Stop stays, without its tools.
            answer.tools = []
            guard !answer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        }
        // §13: a censor change is made once, as the answer is kept; its result is the settings after it.
        for index in answer.tools.indices where ChatCapability(rawValue: answer.tools[index].name)?.changesCensor == true {
            if let made = censor?(answer.tools[index].name, answer.tools[index].input) {
                answer.tools[index].result = String(made.result.prefix(ChatWireRequest.maximumResultText))
                answer.tools[index].censor = made.record
            } else {
                answer.tools[index].result = "Not changed: this app could not read the change."
            }
        }
        // A window's part has to be in the picture, or Keep mosaics the whole frame. Tags the answer added stay after it.
        let part = partTags(for: thread)
        if !part.isEmpty {
            if run?.threadID == thread, let tags = run?.tags { run?.use(tags: ChatTags.withPart(part, extras: tags)) }
            for index in answer.tools.indices where answer.tools[index].name == ChatCapability.exercise.rawValue || answer.tools[index].name == ChatCapability.images.rawValue {
                let extras = Self.tags(in: answer.tools[index].input)
                if extras.isEmpty && answer.tools[index].name == ChatCapability.exercise.rawValue { continue }
                answer.tools[index].input = Self.mergingPartTags(part, into: answer.tools[index].input)
            }
        }
        var messages = messages(thread)
        messages.append(answer)
        setMessages(messages, thread)
        // A character who holds the censor starts the task herself: Image Mode opens on her tags, the timer runs, and
        // the chat's own picture panel is not the place the pictures are seen.
        if let tool = answer.tools.last(where: { $0.name == ChatCapability.exercise.rawValue }),
           let exercise = ChatExercise(tool.input), playsInViewer(exercise, thread: thread),
           let run = try? ChatExerciseRun(exercise: exercise, threadID: thread, messageID: answer.id, toolID: tool.id) {
            beginInViewer(run)
        }
    }

    /// §13: the card's Undo put the settings back; the tool's result says so to the model.
    func undoCensor(_ result: String, tool toolID: UUID, in messageID: UUID, thread: UUID) {
        var messages = messages(thread)
        guard let m = messages.firstIndex(where: { $0.id == messageID }), let t = messages[m].tools.firstIndex(where: { $0.id == toolID }) else { return }
        if let through = summary(of: thread)?.through, let last = messages.firstIndex(where: { $0.id == through }), m <= last { dropSummary(thread) }
        messages[m].tools[t].result = String(result.prefix(ChatWireRequest.maximumResultText))
        messages[m].tools[t].censor?.undone = true
        setMessages(messages, thread)
    }

    // MARK: Exercise image source

    func setSource(kind: String, servers: [String], folder: String?) {
        state.sourceKind = kind; state.serverIDs = servers; state.folderID = folder
        disk.save(state)
    }
}
