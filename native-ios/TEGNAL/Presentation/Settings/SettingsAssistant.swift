import SwiftUI

/// Changes settings from a request in the user's own words, and answers questions about them, with Claude through the
/// chat server (`POST /v1/assist`, docs/features/settings-assistant.md). Every device and iOS version has it. Each
/// question is charged to the AI chatbot credits; the prompt stays on the server, and the app sends only this mode's
/// settings list and their values now (a tag list's size, never its tags). Each request shows what changed, and Undo
/// puts it back.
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

    init(send: Send? = nil) { self.send = send }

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
        let send = self.send ?? { try await env.chat.assist($0) }
        do {
            let answer = try await send(wire)
            if answer.refused {
                update(turn.id) { $0.failed = true; $0.reply = L10n.text("assistant.error.refused") }
            } else {
                let applied = Self.apply(answer.tools, items: items, pages: pages, env: env)
                update(turn.id) {
                    $0.answered = true
                    $0.answerText = answer.text
                    $0.tools = answer.tools
                    $0.results = applied.results
                    $0.changes = applied.changes
                    $0.open = applied.open
                    $0.reply = Self.reply(answer.text, applied: applied)
                }
            }
        } catch {
            let failure = error as? ChatError ?? .offline
            update(turn.id) {
                $0.failed = true
                $0.outOfCredits = failure == .credits
                $0.reply = Self.message(for: failure, credits: env.chat.credits)
            }
        }
        update(turn.id) { $0.pending = false }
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
