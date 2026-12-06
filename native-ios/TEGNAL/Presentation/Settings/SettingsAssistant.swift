import SwiftUI
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Changes settings from a request in the user's own words, and answers questions about them, with Claude through the
/// chat server (`POST /v1/assist`, docs/features/settings-assistant.md). Every device and iOS version has it. Each
/// question is charged to the AI chatbot credits; the prompt stays on the server, and the app sends only this mode's
/// settings list and their values now (a tag list's size, never its tags). Each request shows what changed, and Undo
/// puts it back.
///
/// Where Apple Intelligence runs, it answers instead when Claude cannot (offline, out of credits, the server off or
/// failing: the answer says so and costs nothing), or always when Use On-Device AI Only is on (then nothing is sent).
/// Both engines' answers go through the same `apply`, so they change, report and undo alike.
@MainActor @Observable final class SettingsAssistant {
    struct Change: Identifiable, Equatable {
        let id = UUID()
        let itemID: String
        let title: String
        let from: String
        let to: String
        /// The stored value before the change, for Undo.
        let previous: String
    }

    struct Turn: Identifiable {
        let id = UUID()
        let request: String
        var reply = ""
        var changes: [Change] = []
        /// A page the answer offers to open.
        var open: SettingsCategory?
        var failed = false
        var undone = false
        var pending = true
        /// The server answered (not refused, not failed): the turn goes back with the next request.
        var answered = false
        /// What the model wrote and called, as it goes back in the history.
        var answerText = ""
        var tools: [ChatAssistTool] = []
        /// What the app really did with each tool, in the tools' order (for the model, in English).
        var results: [String] = []
        /// Not enough credits: the reply says what is left and when the week's credits come back.
        var outOfCredits = false
        /// The on-device engine that answered ("Apple Intelligence"), nil for Claude.
        var onDevice: String?
        /// Why Claude was not used, when the on-device engine answered in its place (shown on the answer).
        var fallbackReason: String?
    }

    /// An on-device model that answers as Claude does: words and the same two tools, which `apply` then checks.
    struct OnDeviceEngine {
        let name: String
        /// Cheap, and never downloads anything.
        let isAvailable: @MainActor () -> Bool
        /// The request, this mode's settings and the earlier answered turns, newest last.
        let answer: @MainActor (_ request: String, _ items: [SettingsItem], _ env: AppEnvironment, _ history: [Turn]) async throws -> ChatAssistAnswer
    }

    /// What applying an answer's tools did.
    struct Applied {
        var changes: [Change] = []
        var open: SettingsCategory?
        /// One line per tool for the model, in the tools' order.
        var results: [String] = []
        /// Settings the answer asked to change that could not be, by their names on screen (or ids when unknown).
        var notChanged: [String] = []
    }

    typealias Send = @MainActor (ChatAssistRequest) async throws -> ChatAssistAnswer

    private(set) var turns: [Turn] = []
    var busy: Bool { turns.contains { $0.pending } }
    /// The network seam: the chat store in the app, a stub in tests.
    @ObservationIgnored var send: Send?

    /// Answered turns sent back with a request: the server keeps the newest 7 messages, three turns and the new question.
    static let historyTurns = 3
    static let maximumRequest = 1000
    /// What the app did with one tool, for the model (the server takes up to 2,000 characters).
    static let maximumResult = 2000

    /// The on-device engine this device has, if any (Apple Intelligence on iOS 26 and later).
    @ObservationIgnored var onDevice: OnDeviceEngine?
    /// Use On-Device AI Only: the stored switch in the app, a stub in tests.
    @ObservationIgnored var onDeviceOnly: @MainActor () -> Bool = { SettingsAssistant.onDeviceOnlySetting }

    /// With this device's own on-device engine.
    init(send: Send? = nil) {
        self.send = send
        self.onDevice = Self.appleIntelligence
    }

    init(send: Send? = nil, onDevice: OnDeviceEngine?) {
        self.send = send
        self.onDevice = onDevice
    }

    /// Use On-Device AI Only, kept on this device (never synced; in automatic backups like other device settings), off until turned on.
    static let onDeviceOnlyKey = "settings.assistant.onDeviceOnly"
    static var onDeviceOnlySetting: Bool {
        get { UserDefaults.standard.bool(forKey: onDeviceOnlyKey) }
        set { UserDefaults.standard.set(newValue, forKey: onDeviceOnlyKey) }
    }

    /// The on-device engine when it can answer now: the switch in ⓘ and the automatic fallback show only then.
    var availableOnDevice: OnDeviceEngine? { onDevice.flatMap { $0.isAvailable() ? $0 : nil } }

    /// Every device: the assistant runs on the server. UI tests see it only when they ask for it, so other tests keep a
    /// plain search field.
    static var isAvailable: Bool {
        #if DEBUG
        if ContentUITestSupport.enabled, !ProcessInfo.processInfo.arguments.contains("--settings-assistant-test") { return false }
        #endif
        return true
    }

    func ask(_ request: String, env: AppEnvironment, booru: Bool, video: Bool = false) async {
        let text = String(request.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maximumRequest))
        guard !text.isEmpty, !busy else { return }
        let items = SettingsCatalog.items(booru: booru, video: video)
        let pages = SettingsCategory.shown(video: video)
        let wire = ChatAssistRequest(locale: L10n.language, catalog: Self.catalog(items, pages: pages, mode: Self.mode(booru: booru, video: video)),
                                     values: Self.values(items, env: env), messages: Self.messages(turns, request: text))
        let turn = Turn(request: text)
        turns.append(turn)
        let local = availableOnDevice
        if onDeviceOnly() {
            // Nothing goes to the server: on-device, or a message saying it cannot answer now.
            if let local {
                await answerOnDevice(local, text, turn: turn.id, items: items, pages: pages, env: env, insteadOf: nil)
            } else {
                update(turn.id) { $0.failed = true; $0.reply = L10n.text("assistant.onDevice.unavailable") }
            }
            update(turn.id) { $0.pending = false }
            return
        }
        let send = self.send ?? { try await env.chat.assist($0) }
        do {
            let answer = try await send(wire)
            if answer.refused {
                update(turn.id) { $0.failed = true; $0.reply = L10n.text("assistant.error.refused") }
            } else {
                record(answer, turn: turn.id, items: items, pages: pages, env: env)
            }
        } catch {
            let failure = error as? ChatError ?? .offline
            if let local {
                await answerOnDevice(local, text, turn: turn.id, items: items, pages: pages, env: env, insteadOf: failure)
            } else {
                update(turn.id) {
                    $0.failed = true
                    $0.outOfCredits = failure == .credits
                    $0.reply = Self.message(for: failure, credits: env.chat.credits)
                }
            }
        }
        update(turn.id) { $0.pending = false }
    }

    /// Applies an answer from either engine and keeps it for the next request's history.
    private func record(_ answer: ChatAssistAnswer, turn id: Turn.ID, items: [SettingsItem], pages: [SettingsCategory], env: AppEnvironment,
                        onDevice: String? = nil, insteadOf failure: ChatError? = nil) {
        let applied = Self.apply(answer.tools, items: items, pages: pages, env: env)
        update(id) {
            $0.answered = true
            $0.answerText = answer.text
            $0.tools = answer.tools
            $0.results = applied.results
            $0.changes = applied.changes
            $0.open = applied.open
            $0.reply = Self.reply(answer.text, applied: applied)
            $0.onDevice = onDevice
            $0.fallbackReason = failure.map(Self.reason)
        }
    }

    /// The on-device engine's answer, free and on this device. When it was Claude's stand-in and fails too, the reply is
    /// Claude's own error, as without it.
    private func answerOnDevice(_ engine: OnDeviceEngine, _ text: String, turn id: Turn.ID, items: [SettingsItem], pages: [SettingsCategory],
                                env: AppEnvironment, insteadOf failure: ChatError?) async {
        let history = Array(turns.filter { $0.answered && $0.id != id }.suffix(2))
        do {
            let answer = try await engine.answer(text, items, env, history)
            record(answer, turn: id, items: items, pages: pages, env: env, onDevice: engine.name, insteadOf: failure)
        } catch {
            update(id) {
                $0.failed = true
                if let failure {
                    $0.outOfCredits = failure == .credits
                    $0.reply = Self.message(for: failure, credits: env.chat.credits)
                } else {
                    $0.reply = Self.onDeviceMessage(for: error, engine: engine.name)
                }
            }
        }
    }

    func undo(_ id: Turn.ID, env: AppEnvironment, booru: Bool, video: Bool = false) {
        guard let turn = turns.first(where: { $0.id == id }), !turn.undone else { return }
        let items = Dictionary(SettingsCatalog.items(booru: booru, video: video).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for change in turn.changes.reversed() { items[change.itemID]?.control?.set(env, change.previous) }
        update(id) { $0.undone = true }
    }

    func clear() { turns.removeAll { !$0.pending } }

    private func update(_ id: Turn.ID, _ edit: (inout Turn) -> Void) {
        guard let index = turns.firstIndex(where: { $0.id == id }) else { return }
        edit(&turns[index])
    }

    // MARK: Applying an answer

    /// Applies `change_settings` only to listed settings, each to a value it allows and only when it differs (a setting
    /// named twice keeps the last value), and takes an `open_page` page only when this mode's Settings has it.
    static func apply(_ tools: [ChatAssistTool], items: [SettingsItem], pages: [SettingsCategory], env: AppEnvironment) -> Applied {
        var applied = Applied()
        for tool in tools {
            switch tool.name {
            case ChatAssistTool.change:
                var lines: [String] = []
                for change in tool.changes {
                    guard let item = items.first(where: { $0.id == change.id }) else {
                        lines.append("\(change.id): no such setting"); applied.notChanged.append(change.id); continue
                    }
                    guard let control = item.control else {
                        lines.append("\(change.id): can't be changed here, only on its page"); applied.notChanged.append(item.title); continue
                    }
                    guard let value = control.normalized(change.value) else {
                        lines.append("\(change.id): \"\(change.value)\" is not an allowed value"); applied.notChanged.append(item.title); continue
                    }
                    let before = control.get(env)
                    control.set(env, value)
                    let after = control.get(env)
                    guard after != before else { lines.append("\(change.id): already \(described(control, after))"); continue }
                    lines.append("\(change.id): changed from \(described(control, before)) to \(described(control, after))")
                    if let earlier = applied.changes.firstIndex(where: { $0.itemID == change.id }) {
                        let first = applied.changes.remove(at: earlier)
                        guard first.previous != after else { continue }
                        applied.changes.append(.init(itemID: change.id, title: item.title, from: first.from, to: display(control, after), previous: first.previous))
                    } else {
                        applied.changes.append(.init(itemID: change.id, title: item.title, from: display(control, before), to: display(control, after), previous: before))
                    }
                }
                applied.results.append(String(lines.joined(separator: "; ").prefix(maximumResult)))
            case ChatAssistTool.open:
                if let page = tool.page.flatMap(SettingsCategory.init(rawValue:)), pages.contains(page) {
                    applied.open = page
                    applied.results.append("a button that opens \(page.rawValue) is shown")
                } else {
                    applied.results.append("no page \(tool.page ?? "") in this mode")
                }
            default:
                applied.results.append("unknown tool")
            }
        }
        return applied
    }

    /// The model's words; when it wrote none, the changes by name. Settings it asked for that could not change are named
    /// after its words, so a reply never claims a change that did not happen.
    static func reply(_ text: String, applied: Applied) -> String {
        var reply = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if reply.isEmpty, !applied.changes.isEmpty { reply = L10n.text("Changed %@.", applied.changes.map(\.title).joined(separator: ", ")) }
        if !applied.notChanged.isEmpty {
            let names = applied.notChanged.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            reply += (reply.isEmpty ? "" : "\n") + L10n.text("assistant.notChanged", names.joined(separator: ", "))
        }
        return reply.isEmpty ? L10n.text("Nothing was changed. Try saying which setting and how.") : reply
    }

    // MARK: What the server is sent

    static func mode(booru: Bool, video: Bool) -> String { video ? "video" : booru ? "images" : "comics" }

    /// The settings list: this mode's pages, then each setting as `id | name on screen | English name: what it does |
    /// page | allowed values` ("-" for one only its page changes). It changes only with the mode, the language and the
    /// app, so the server caches it; the values now go separately.
    static func catalog(_ items: [SettingsItem], pages: [SettingsCategory], mode: String) -> String {
        var lines = ["mode: \(mode)", "pages (id = name on screen):"]
        lines += pages.map { "\($0.rawValue) = \($0.title)" }
        lines.append("settings (id | name on screen | English name: what it does | page | allowed values):")
        var seen = Set<String>()
        for item in items where seen.insert(item.id).inserted {
            let english = item.assistantTitle + (item.hint.map { ": \($0)" } ?? "")
            lines.append([item.id, item.title, english, item.category.rawValue, item.control.map(allowed) ?? "-"].joined(separator: " | "))
        }
        return lines.joined(separator: "\n")
    }

    /// Each changeable setting's value now, `id=value`. A tag list is only its size: the user's own tags stay on the device.
    static func values(_ items: [SettingsItem], env: AppEnvironment) -> String {
        var seen = Set<String>()
        return items.compactMap { item -> String? in
            guard let control = item.control, seen.insert(item.id).inserted else { return nil }
            return "\(item.id)=\(described(control, control.get(env)))"
        }.joined(separator: "\n")
    }

    /// The answered turns (newest three) as messages, each answer's tools followed by what the app did with them, then the
    /// new request with the results of the answer before it.
    static func messages(_ turns: [Turn], request: String) -> [ChatAssistRequest.Message] {
        var messages: [ChatAssistRequest.Message] = []
        var results: [String]?
        for turn in turns.filter(\.answered).suffix(historyTurns) {
            messages.append(.init(role: "user", text: turn.request, results: results))
            messages.append(.init(role: "assistant", text: String(turn.answerText.prefix(4000)), tools: turn.tools.isEmpty ? nil : turn.tools))
            results = turn.tools.isEmpty ? nil : turn.tools.indices.map { index in
                let result = turn.results.indices.contains(index) ? turn.results[index] : "not done"
                return turn.undone && turn.tools[index].name == ChatAssistTool.change ? String((result + "; then the user undid these changes").prefix(maximumResult)) : result
            }
        }
        messages.append(.init(role: "user", text: request, results: results))
        return messages
    }

    /// The word the model uses for a value: the stored one, or its model name when that is one word.
    static func token(_ control: SettingsControl, _ value: String) -> String {
        let name = control.modelName(value)
        return name.contains(" ") ? value : name
    }

    /// A value as the model reads it; a tag list only by its size, so the user's own tags stay on the device.
    static func described(_ control: SettingsControl, _ value: String) -> String {
        if case .tags = control.kind { return "\(SettingsControl.tags(value).count) tags" }
        return token(control, value)
    }

    /// The values a setting allows, as the model reads them.
    static func allowed(_ control: SettingsControl) -> String {
        switch control.kind {
        case .toggle: return "on, off"
        case .choice(let options):
            return options.map { option in
                let name = control.modelName(option.value)
                let description = name.contains(" ") ? "\(option.title), \(name)" : option.title
                let word = token(control, option.value)
                return word == description ? word : "\(word) = \(description)"
            }.joined(separator: "; ")
        case .number(let range): return "a number from \(range.lowerBound) to \(range.upperBound)"
        case .tags: return "tags separated by spaces, with underscores inside a tag"
        }
    }

    private static func display(_ control: SettingsControl, _ value: String) -> String {
        if case .tags = control.kind { return value.isEmpty ? L10n.text("None") : value }
        return control.display(value)
    }

    /// The line under an on-device answer: which engine, and why Claude was not used when it stood in.
    static func caption(_ turn: Turn) -> String? {
        guard let name = turn.onDevice else { return nil }
        if let reason = turn.fallbackReason { return L10n.text("assistant.onDevice.fallback", name, reason) }
        return L10n.text("assistant.onDevice.answered", name)
    }

    /// Why Claude could not answer, in a few words.
    static func reason(_ failure: ChatError) -> String {
        switch failure {
        case .offline: return L10n.text("assistant.reason.offline")
        case .credits: return L10n.text("assistant.reason.credits")
        case .budget: return L10n.text("assistant.reason.budget")
        case .off, .closed: return L10n.text("assistant.reason.off")
        case .token, .badCode, .expired, .used, .full: return L10n.text("assistant.reason.signIn")
        case .rate: return L10n.text("assistant.reason.busy")
        default: return L10n.text("assistant.reason.server")
        }
    }

    /// What a failed on-device answer says when it was the only engine asked.
    static func onDeviceMessage(for error: Error, engine: String) -> String {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *), let error = error as? LanguageModelSession.GenerationError {
            switch error {
            case .guardrailViolation, .refusal: return L10n.text("assistant.onDevice.refused", engine)
            case .unsupportedLanguageOrLocale: return L10n.text("assistant.onDevice.language", engine)
            case .exceededContextWindowSize: return L10n.text("This request is too long. Try a shorter one.")
            default: break
            }
        }
        #endif
        return L10n.text("assistant.onDevice.unavailable")
    }

    /// What a failed request says: offline, out of credits (what is left and when the week's credits come back, as the
    /// chat says it), the month's budget, off, or try again.
    static func message(for failure: ChatError, credits: ChatCredits?) -> String {
        switch failure {
        case .credits:
            guard let credits else { return L10n.text("chat.error.credits") }
            let left = L10n.text("chat.error.creditsLeft", credits.left.formatted())
            guard let reset = credits.resetsAt else { return left }
            return left + " " + L10n.text("chat.error.creditsReset", ChatCreditText.reset(reset))
        case .offline: return L10n.text("chat.error.offline")
        case .budget: return L10n.text("chat.error.budget")
        case .off, .closed: return L10n.text("assistant.error.off")
        case .request: return L10n.text("This request is too long. Try a shorter one.")
        default: return L10n.text("chat.error.upstream")
        }
    }
}

// MARK: - On-device: Apple Intelligence

extension SettingsAssistant {
    /// Apple Intelligence on iOS 26 and later, when this build has FoundationModels; nil elsewhere. UI tests leave it out
    /// unless they ask for the assistant, so a test never depends on the Mac's model.
    static var appleIntelligence: OnDeviceEngine? {
        #if DEBUG
        if ContentUITestSupport.enabled, !ProcessInfo.processInfo.arguments.contains("--settings-assistant-on-device") { return nil }
        #endif
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            return OnDeviceEngine(name: "Apple Intelligence", isAvailable: { SystemLanguageModel.default.isAvailable }) { request, items, env, history in
                try await SettingsModel.answer(request: request, items: items, env: env, history: history)
            }
        }
        #endif
        return nil
    }

    /// What the small model decides, before it becomes tools: settings and values, untrusted until `apply` checks them.
    struct Plan {
        var changes: [(id: String, value: String)] = []
        var reply = ""
        var open: String?

        /// As Claude answers: the changes as one `change_settings`, a page only when nothing is to change. Its words go
        /// only with a request that changes nothing (they explain why); otherwise the reply names the changes exactly,
        /// as the small model's own wording can describe one wrongly.
        var answer: ChatAssistAnswer {
            var tools: [ChatAssistTool] = []
            if !changes.isEmpty { tools.append(.changing(changes.map { .init(id: $0.id, value: $0.value) })) }
            if changes.isEmpty, let open { tools.append(.opening(open)) }
            return ChatAssistAnswer(text: changes.isEmpty ? reply : "", tools: tools, stop: tools.isEmpty ? "end_turn" : "tool_use", cost: 0)
        }
    }

    /// Tags as the request wrote them, such as "male:males_only": the model can mistype them.
    static func requestTags(_ request: String) -> [String] {
        request.split(whereSeparator: { $0.isWhitespace || ",;\"'“”‘’「」『』()".contains($0) }).map(String.init)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "-.!?。、")) }
            .filter { token in
                guard token.unicodeScalars.allSatisfy({ $0.isASCII }), token.count > 2 else { return false }
                return token.contains("_") || (token.contains(":") && !token.hasPrefix(":") && !token.hasSuffix(":"))
            }
    }

    /// The request with each tag it writes swapped for TAG1, TAG2…: the model then cannot mistype them, and their words
    /// cannot trip its content guardrails.
    static func maskingTags(_ request: String) -> (request: String, tags: [String]) {
        var tags: [String] = []
        var masked = request
        for tag in requestTags(request) where !tags.contains(tag) {
            tags.append(tag)
            masked = masked.replacingOccurrences(of: tag, with: "TAG\(tags.count)")
        }
        return (masked, tags)
    }

    /// Puts the request's tags back into tag settings; other values pass through unchanged.
    static func unmaskingTags(_ tags: [String], in plan: Plan, items: [SettingsItem]) -> Plan {
        guard !tags.isEmpty else { return plan }
        var plan = plan
        plan.changes = plan.changes.map { change in
            guard let item = items.first(where: { $0.id == change.id }), case .tags = item.control?.kind else { return change }
            let named = SettingsControl.tags(change.value).compactMap { token -> String? in
                guard token.uppercased().hasPrefix("TAG"), let number = Int(token.dropFirst(3)), tags.indices.contains(number - 1) else { return nil }
                return tags[number - 1]
            }
            return (change.id, (named.isEmpty ? tags : named).joined(separator: " "))
        }
        // Higher numbers first, so TAG1 does not eat the start of TAG10.
        for (index, tag) in tags.enumerated().reversed() { plan.reply = plan.reply.replacingOccurrences(of: "TAG\(index + 1)", with: tag) }
        return plan
    }

    /// The settings as the small model reads them: one line each with a control, what it may be set to and its value now
    /// (a tag list only by its size).
    static func onDeviceCatalog(_ items: [SettingsItem], env: AppEnvironment) -> String {
        var seen = Set<String>()
        return items.compactMap { item in
            guard let control = item.control, seen.insert(item.id).inserted else { return nil }
            var line = "\(item.id) | \(item.assistantTitle)"
            if let hint = item.hint { line += " (\(hint))" }
            line += " | \(control.allowed) | now: "
            if case .tags = control.kind { line += "\(SettingsControl.tags(control.get(env)).count) tags" } else { line += control.modelName(control.get(env)) }
            return line
        }.joined(separator: "\n")
    }

    /// The earlier answered requests and what they changed, for the small model.
    static func onDeviceHistory(_ turns: [Turn]) -> String {
        turns.map { turn in
            let changed = turn.undone ? "undone" : turn.changes.isEmpty ? "nothing" : turn.changes.map { "\($0.itemID) to \($0.to)" }.joined(separator: ", ")
            return "Earlier request: \(turn.request) → changed: \(changed)"
        }.joined(separator: "\n")
    }
}

#if canImport(FoundationModels)
/// Two steps in one session: the model first picks the settings a request is about, then fills a schema made for just
/// those settings, where each value can only be one the setting allows.
@available(iOS 26.0, *)
enum SettingsModel {
    static var replyLanguage: String { Locale(identifier: "en").localizedString(forLanguageCode: L10n.language) ?? "English" }

    static var instructions: String {
        """
        You change the settings of TEGNAL, an app for reading comics and browsing images, for the user. \
        The settings are listed one per line as: id | name (what it does) | allowed values | current value.
        A request can ask for several things. A wish that no listed setting does exactly, or that is not about these settings at all, gets none. \
        Never pick a setting the user did not ask about. Tags in a request may be written as TAG1, TAG2 and so on; keep them exactly as written.
        """
    }

    /// The request's answer as Claude gives one, from the plan the model makes.
    @MainActor static func answer(request: String, items: [SettingsItem], env: AppEnvironment, history: [SettingsAssistant.Turn]) async throws -> ChatAssistAnswer {
        let controlled = items.filter { $0.control != nil }
        let masked = SettingsAssistant.maskingTags(request)
        let plan = try await self.plan(request: masked.request, items: controlled, env: env, history: SettingsAssistant.onDeviceHistory(history))
        return SettingsAssistant.unmaskingTags(masked.tags, in: plan, items: controlled).answer
    }

    @MainActor static func plan(request: String, items: [SettingsItem], env: AppEnvironment, history: String) async throws -> SettingsAssistant.Plan {
        // First the separate wishes, then one slot per wish that takes a setting or none, so a
        // request about something else changes nothing instead of whatever comes first in the list.
        var prompt = "Settings:\n\(SettingsAssistant.onDeviceCatalog(items, env: env))\n\n"
        if !history.isEmpty { prompt += history + "\n\n" }
        prompt += "Request: \(request)"
        let session = LanguageModelSession(instructions: instructions)
        let split = DynamicGenerationSchema(name: "Wishes", properties: [
            .init(name: "wishes", description: "Each separate thing the user asks for, in a few English words; a question or anything else is one wish too",
                  schema: DynamicGenerationSchema(arrayOf: DynamicGenerationSchema(type: String.self), minimumElements: 1, maximumElements: 6)),
        ])
        let wishes = (try? (try await session.respond(to: prompt, schema: try GenerationSchema(root: split, dependencies: []), options: GenerationOptions(sampling: .greedy)))
            .content.value([String].self, forProperty: "wishes")) ?? []
        var plan = SettingsAssistant.Plan()
        guard !wishes.isEmpty else { return plan }
        var slots: [DynamicGenerationSchema.Property] = wishes.enumerated().map { index, wish in
            .init(name: "wish\(index + 1)", description: "The setting that does exactly this: \(wish)", schema: DynamicGenerationSchema(name: "Setting\(index + 1)", anyOf: ["none"] + items.map(\.id)))
        }
        slots.append(.init(name: "open", description: "A settings page for a wish no listed setting does, otherwise none", schema: DynamicGenerationSchema(name: "Page", anyOf: SettingsCategory.allCases.map(\.rawValue) + ["none"])))
        let picked = try await session.respond(to: "For each wish, pick the one setting that does exactly that, or none.",
                                               schema: try GenerationSchema(root: DynamicGenerationSchema(name: "Picks", properties: slots), dependencies: []),
                                               options: GenerationOptions(sampling: .greedy)).content
        let open = try? picked.value(String.self, forProperty: "open")
        plan.open = open == "none" ? nil : open
        var chosen: [SettingsItem] = []
        for index in wishes.indices {
            guard let id = try? picked.value(String.self, forProperty: "wish\(index + 1)") else { continue }
            if let item = items.first(where: { $0.id == id }), !chosen.contains(where: { $0.id == id }) { chosen.append(item) }
        }
        guard !chosen.isEmpty else { return plan }

        var properties: [DynamicGenerationSchema.Property] = chosen.compactMap { item in
            guard let control = item.control else { return nil }
            var description = item.assistantTitle + (item.hint.map { " (\($0))" } ?? "") + ", now " + control.modelName(control.get(env))
            let schema: DynamicGenerationSchema
            switch control.kind {
            case .toggle: schema = DynamicGenerationSchema(name: item.id, anyOf: ["on", "off"])
            case .choice(let options): schema = DynamicGenerationSchema(name: item.id, anyOf: options.map { control.modelName($0.value) })
            case .number(let range): schema = DynamicGenerationSchema(type: Int.self, guides: [.range(range)])
            case .tags:
                description = item.assistantTitle + "; the tags to \(["search.showHiddenTags", "search.stopRequiringTags"].contains(item.id) ? "remove" : "add"), separated by spaces, written exactly as in the request"
                schema = DynamicGenerationSchema(type: String.self)
            }
            return .init(name: item.id, description: description, schema: schema)
        }
        properties.append(.init(name: "reply", description: "One or two short, friendly sentences in \(replyLanguage) saying what you changed, using setting names, never ids", schema: DynamicGenerationSchema(type: String.self)))
        let values = DynamicGenerationSchema(name: "SettingsValues", properties: properties)
        let filled = try await session.respond(to: "Now give each of those settings the value the request wants. Write the reply in \(replyLanguage).",
                                               schema: try GenerationSchema(root: values, dependencies: []), options: GenerationOptions(sampling: .greedy)).content
        for item in chosen {
            guard let control = item.control else { continue }
            if case .number = control.kind {
                if let number = try? filled.value(Int.self, forProperty: item.id) { plan.changes.append((item.id, String(number))) }
            } else if let value = try? filled.value(String.self, forProperty: item.id) {
                plan.changes.append((item.id, value))
            }
        }
        // The small model sometimes names a setting by its id; the reply names it as the screen does.
        plan.reply = chosen.reduce((try? filled.value(String.self, forProperty: "reply")) ?? "") { $0.replacingOccurrences(of: $1.id, with: $1.title) }
        return plan
    }
}
#endif
