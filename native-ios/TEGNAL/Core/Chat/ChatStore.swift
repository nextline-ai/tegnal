import Foundation
import Observation

/// What the chatbots keep on this device, in `Application Support/Chat/`: the last bot list (so it shows offline), one
/// conversation per bot, and small settings. Never part of TEGNAL's backups or sync, and excluded from device backups.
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
    }

    let directory: URL

    static var standard: ChatDisk {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return ChatDisk(directory: base.appending(path: "Chat", directoryHint: .isDirectory))
    }

    private var conversations: URL { directory.appending(path: "conversations", directoryHint: .isDirectory) }

    func state() -> State { read(State.self, directory.appending(path: "state.json")) ?? State() }
    func save(_ state: State) { write(state, directory.appending(path: "state.json")) }

    func bots() -> ChatBotList? { read(ChatBotList.self, directory.appending(path: "bots.json")) }
    func save(_ list: ChatBotList) { write(list, directory.appending(path: "bots.json")) }

    func conversation(_ botID: String) -> [ChatMessage] {
        guard ChatBot.validID(botID) else { return [] }
        return read([ChatMessage].self, conversations.appending(path: botID + ".json")) ?? []
    }
    func save(_ messages: [ChatMessage], botID: String) {
        guard ChatBot.validID(botID) else { return }
        let file = conversations.appending(path: botID + ".json")
        if messages.isEmpty { try? FileManager.default.removeItem(at: file) } else { write(messages, file) }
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

/// The chatbots: registering this device, the invite code, the bot list, and each bot's conversation (`docs/features/chatbots.md` §5).
@MainActor @Observable
final class ChatStore {
    let client: ChatClient
    @ObservationIgnored private let credentials: any ChatCredentials
    @ObservationIgnored private let disk: ChatDisk
    @ObservationIgnored private let locale: () -> String

    /// The server gave this device a token (it registers itself, without a code).
    private(set) var registered: Bool
    /// This device entered the invite code: the tester (unsafe) bots are listed.
    private(set) var unlocked: Bool
    private(set) var state: ChatDisk.State
    private(set) var list: ChatBotList?
    /// The list shown is the saved one: the server could not be reached.
    private(set) var offline = false
    private(set) var loadingList = false
    private(set) var listError: ChatError?
    /// The invite code is being checked.
    private(set) var unlocking = false
    private(set) var unlockError: ChatError?
    /// Messages left today, from the last list or answer.
    private(set) var remaining: Int?

    private var conversations: [String: [ChatMessage]] = [:]
    /// The bot whose answer is arriving.
    private(set) var sendingBot: String?
    /// The answer as it arrives; joins the conversation when it is done.
    private(set) var streaming: ChatMessage?
    private(set) var failures: [String: ChatError] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?

    init(client: ChatClient, credentials: any ChatCredentials, disk: ChatDisk, locale: @escaping () -> String = { L10n.language }) {
        self.client = client; self.credentials = credentials; self.disk = disk; self.locale = locale
        registered = credentials.token != nil
        state = disk.state()
        let saved = disk.bots()
        list = saved
        unlocked = saved?.unlocked ?? false
        remaining = saved?.remaining
    }

    /// The app's store: the real server and keychain, or the debug fixture (`ChatUITestSupport`).
    static func live() -> ChatStore {
        #if DEBUG
        if let fixture = ChatUITestSupport.store() { return fixture }
        #endif
        return ChatStore(client: ChatClient(), credentials: ChatKeychain.shared, disk: .standard)
    }

    var lowThreshold: Int { 5 }
    var dailyLimit: Int { list?.dailyLimit ?? 0 }
    var closed: Bool { list?.access == .closed }

    // MARK: Registering and the invite code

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

    /// The invite code: opens the tester bots on this device, then lists them.
    func unlock(code: String) async -> Bool {
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty, !unlocking else { return false }
        unlocking = true; unlockError = nil
        defer { unlocking = false }
        do {
            let answer = try await client.redeem(device: credentials.device, code: code)
            adopt(answer)
            guard answer.unlocked else { unlockError = .badCode; return false }
        } catch {
            unlockError = error as? ChatError ?? .offline
            return false
        }
        await refreshBots()
        return true
    }

    /// The code is being edited: the last error no longer applies.
    func clearUnlockError() { unlockError = nil }

    private func adopt(_ answer: ChatClient.Registration) {
        credentials.token = answer.token
        registered = true
        if answer.unlocked { unlocked = true }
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

    func refreshBots() async {
        guard !loadingList else { return }
        loadingList = true
        defer { loadingList = false }
        guard await register(), let token = credentials.token else { return }
        do {
            let fresh = try await client.bots(token: token)
            list = fresh; offline = false; listError = nil; remaining = fresh.remaining; unlocked = fresh.unlocked
            disk.save(fresh)
        } catch ChatError.token {
            // Registered again at once, then listed with the new token.
            forget()
            if await register(), let token = credentials.token, let fresh = try? await client.bots(token: token) {
                list = fresh; offline = false; listError = nil; remaining = fresh.remaining; unlocked = fresh.unlocked
                disk.save(fresh)
            }
        } catch {
            let failure = error as? ChatError ?? .offline
            offline = list != nil
            listError = failure
        }
    }

    func bot(_ id: String) -> ChatBot? { list?.bots.first { $0.id == id } }

    // MARK: The conversation

    func messages(_ botID: String) -> [ChatMessage] {
        if let messages = conversations[botID] { return messages }
        let messages = disk.conversation(botID)
        conversations[botID] = messages
        return messages
    }

    private func setMessages(_ messages: [ChatMessage], _ botID: String) {
        conversations[botID] = messages
        disk.save(messages, botID: botID)
    }

    func failure(_ botID: String) -> ChatError? { failures[botID] }
    func isSending(_ botID: String) -> Bool { sendingBot == botID }

    /// "새 대화": the conversation is cleared (an answer still arriving or an exercise running is stopped first), with the
    /// start chosen for the next one when given.
    func newConversation(_ botID: String, start: String? = nil) {
        if sendingBot == botID { cancel() }
        if run?.botID == botID { stopRun() }
        failures[botID] = nil
        if let start { setStart(start, botID: botID) }
        setMessages([], botID)
    }

    // MARK: Starts and the user's name (§7)

    /// The start this conversation uses: the one its first message opened with, else the one chosen for the next.
    func start(of bot: ChatBot) -> ChatStart? {
        guard !bot.starts.isEmpty else { return nil }
        if let first = messages(bot.id).first, let id = first.start { return bot.start(id) }
        return bot.start(state.starts?[bot.id])
    }

    func setStart(_ id: String, botID: String) {
        var starts = state.starts ?? [:]
        starts[botID] = id
        state.starts = starts
        disk.save(state)
    }

    /// The name the user set for this bot, else the bot's own default.
    func userName(for bot: ChatBot) -> String? { customUserName(bot.id) ?? bot.userName }
    func customUserName(_ botID: String) -> String? { state.userNames?[botID].flatMap { $0.isEmpty ? nil : $0 } }

    func setUserName(_ name: String, botID: String) {
        let name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(ChatUserName.maximumLength))
        var names = state.userNames ?? [:]
        names[botID] = name.isEmpty ? nil : name
        state.userNames = names
        disk.save(state)
    }

    /// Text the bot's settings or answers show, with `{{user}}` filled in.
    func display(_ text: String, bot: ChatBot) -> String { ChatUserName.apply(text, name: userName(for: bot)) }

    /// The results the next user message carries: one per tool of the assistant message it follows (§3.1).
    static func pendingResults(_ messages: [ChatMessage]) -> [String]? {
        guard let last = messages.last, last.role == .assistant, !last.tools.isEmpty else { return nil }
        return last.tools.map { $0.result ?? "shown" }
    }

    /// Sends what the user wrote. Empty text is sent only when it carries tool results (an exercise finished). The first
    /// message to a bot with starts puts the chosen start's opening message in front of it (§7.1).
    func send(_ text: String, to botID: String, note: Bool = false) {
        guard sendingBot == nil, !closed else { return }
        let text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(ChatWireRequest.maximumUserText))
        var messages = messages(botID)
        if messages.isEmpty, let bot = bot(botID), let start = start(of: bot) {
            messages.append(ChatMessage(role: .assistant, text: start.message, start: start.id))
        }
        let results = Self.pendingResults(messages)
        guard !text.isEmpty || results != nil else { return }
        messages.append(ChatMessage(role: .user, text: text, results: results, note: note ? true : nil))
        setMessages(messages, botID)
        stream(botID)
    }

    /// Asks again after a failure; the last message is the user's, so the same history goes again.
    func retry(_ botID: String) {
        guard sendingBot == nil, messages(botID).last?.role == .user else { return }
        stream(botID)
    }

    /// After the invite code was entered for a tester bot's `needsCode`.
    func clearFailure(_ botID: String) { failures[botID] = nil }

    func cancel() { task?.cancel() }

    /// A choice under an answer: it becomes that tool's result and the user's next message.
    func choose(_ option: String, tool toolID: UUID, in messageID: UUID, botID: String) {
        guard sendingBot == nil else { return }
        setResult(option, tool: toolID, in: messageID, botID: botID)
        send(option, to: botID)
    }

    /// An exercise was completed or skipped. On the latest answer the coach is told through the tool's result right away.
    /// When the user talked on meanwhile, the tool was already answered (`shown`), so a short note says how it went.
    func finishExercise(_ outcome: ChatExerciseOutcome, kind: ChallengeGoalRule.Mode, tool toolID: UUID, in messageID: UUID, botID: String) {
        setResult(outcome.completed ? "completed" : "skipped", outcome: outcome, tool: toolID, in: messageID, botID: botID)
        if messages(botID).last?.id == messageID { send("", to: botID) }
        else { send(ChatExerciseText.note(outcome, kind: kind), to: botID, note: true) }
    }

    private func setResult(_ result: String, outcome: ChatExerciseOutcome? = nil, tool toolID: UUID, in messageID: UUID, botID: String) {
        var messages = messages(botID)
        guard let m = messages.firstIndex(where: { $0.id == messageID }), let t = messages[m].tools.firstIndex(where: { $0.id == toolID }) else { return }
        messages[m].tools[t].result = String(result.prefix(ChatWireRequest.maximumResultText))
        if let outcome { messages[m].tools[t].outcome = outcome }
        setMessages(messages, botID)
    }

    // MARK: The running exercise

    /// The exercise running in a conversation, if any. One at a time.
    private(set) var run: ChatExerciseRun?

    func begin(_ run: ChatExerciseRun) {
        stopRun()
        self.run = run
        run.begin()
    }

    /// Exercises closed before they were started (this launch only; the tool goes back as `shown`).
    private(set) var dismissedExercises: Set<UUID> = []
    /// Per bot: an exercise raised from its marker in the transcript.
    private(set) var shownExercise: [String: UUID] = [:]
    /// Goes up each time the panel should rise to show its exercise in full.
    private(set) var panelRaise = 0

    /// The exercise the panel over a conversation shows: the running one, else one raised from its marker, else the
    /// latest answer's exercise that was neither started, finished nor closed.
    func panelExercise(_ botID: String) -> (message: ChatMessage, tool: ChatToolCall, exercise: ChatExercise)? {
        let messages = messages(botID)
        func find(_ toolID: UUID) -> (ChatMessage, ChatToolCall, ChatExercise)? {
            for message in messages.reversed() {
                if let tool = message.tools.first(where: { $0.id == toolID }), let exercise = ChatExercise(tool.input) { return (message, tool, exercise) }
            }
            return nil
        }
        if let run, run.botID == botID, let found = find(run.toolID) { return found }
        func open(_ tool: ChatToolCall) -> Bool { tool.result == nil && tool.outcome == nil && !dismissedExercises.contains(tool.id) }
        if let id = shownExercise[botID], let found = find(id), open(found.1) { return found }
        guard let last = messages.last(where: { $0.role == .assistant }) else { return nil }
        for tool in last.tools where tool.name == ChatCapability.exercise.rawValue && open(tool) {
            if let exercise = ChatExercise(tool.input) { return (last, tool, exercise) }
        }
        return nil
    }

    /// The marker was tapped: the panel shows that exercise and rises.
    func showExercise(_ toolID: UUID, in messageID: UUID, botID: String) {
        dismissedExercises.remove(toolID)
        if run?.toolID != toolID { shownExercise[botID] = toolID }
        panelRaise += 1
    }

    /// The close button on an exercise not started yet.
    func dismissExercise(_ toolID: UUID, botID: String) {
        dismissedExercises.insert(toolID)
        if shownExercise[botID] == toolID { shownExercise[botID] = nil }
    }

    /// Start (or Do it again): the exercise runs on the roulette's session engine, with its reference images.
    func startExercise(_ exercise: ChatExercise, tool toolID: UUID, in messageID: UUID, botID: String, booru: BooruStore, source: any BooruProviding) {
        guard let run = try? ChatExerciseRun(exercise: exercise, botID: botID, messageID: messageID, toolID: toolID) else { return }
        run.prepare(chat: self, booru: booru, source: source)
        shownExercise[botID] = nil
        begin(run)
        panelRaise += 1
    }

    /// Done or Skip on the running exercise.
    func finishRun(completed: Bool) {
        guard let run else { return }
        let outcome = run.outcome(completed: completed)
        // Idle closes a picture viewer opened from the exercise, as it does for the roulette.
        run.controller.skip()
        stopRun()
        finishExercise(outcome, kind: run.exercise.kind, tool: run.toolID, in: run.messageID, botID: run.botID)
    }

    /// Stops the running exercise without a result (another one started, or the conversation was cleared).
    func stopRun() {
        run?.end()
        run = nil
    }

    private func stream(_ botID: String) {
        guard let token = credentials.token else {
            // Not registered (yet, or any more): register silently, then ask.
            failures[botID] = nil
            sendingBot = botID
            streaming = ChatMessage(role: .assistant, text: "")
            Task { [weak self] in
                guard let self else { return }
                let ok = await self.register()
                self.sendingBot = nil; self.streaming = nil
                if ok, self.credentials.token != nil { self.stream(botID) } else { self.failures[botID] = self.listError ?? .offline }
            }
            return
        }
        let bot = bot(botID)
        let start = bot.flatMap { start(of: $0) }?.id
        let user = bot.flatMap { userName(for: $0) }
        guard let request = ChatWireRequest.make(bot: botID, locale: locale(), start: start, user: user, history: messages(botID)) else {
            failures[botID] = .request; return
        }
        failures[botID] = nil
        sendingBot = botID
        streaming = ChatMessage(role: .assistant, text: "")
        let client = client
        task = Task { [weak self] in
            var failure: ChatError?
            var cancelled = false
            do {
                for try await event in client.chat(token: token, request: request) {
                    guard let self else { return }
                    switch event {
                    case .text(let delta): self.streaming?.text += delta
                    case .tool(let name, let input): self.streaming?.tools.append(ChatToolCall(name: name, input: input))
                    case .done(let remaining, let stop):
                        self.streaming?.stop = stop
                        if let remaining { self.remaining = remaining }
                    case .error: break
                    }
                }
                if Task.isCancelled { cancelled = true }
            } catch is CancellationError {
                cancelled = true
            } catch {
                failure = error as? ChatError ?? .upstream
            }
            self?.finishStream(botID, failure: failure, cancelled: cancelled)
        }
    }

    private func finishStream(_ botID: String, failure: ChatError?, cancelled: Bool) {
        defer { streaming = nil; sendingBot = nil; task = nil }
        guard var answer = streaming else { return }
        if let failure {
            // The answer is dropped so the same question can be asked again.
            failures[botID] = failure
            if failure == .daily { remaining = 0 }
            if failure == .token { forget() }
            if failure == .needsCode { unlocked = false }
            return
        }
        if cancelled {
            // What arrived before Stop stays, without its tools.
            answer.tools = []
            guard !answer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        }
        var messages = messages(botID)
        messages.append(answer)
        setMessages(messages, botID)
    }

    // MARK: Exercise image source

    func setSource(kind: String, servers: [String], folder: String?) {
        state.sourceKind = kind; state.serverIDs = servers; state.folderID = folder
        disk.save(state)
    }
}
