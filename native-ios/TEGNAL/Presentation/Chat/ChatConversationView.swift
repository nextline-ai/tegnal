import SwiftUI

/// One conversation with a bot, the single surface for everything the bot does: the opening (greeting, or the chosen start's
/// situation and first message, §7), the messages kept on this device, the answer as it arrives, and the tools under each
/// answer — including an exercise in the panel over the input. Drawn as chat bubbles or as a novel page (§8.3); the More
/// menu at the top right holds everything else (§8.2).
struct ChatConversationView: View {
    let chat: ChatStore
    let source: any BooruProviding
    /// The conversation on screen. New conversation and the bot's own list switch it in place.
    @State private var thread: UUID
    @State private var input = ""
    @State private var showingNotice = false
    @State private var enteringCode = false
    @State private var showingInfo = false
    @State private var showingModels = false
    @State private var showingThreads = false
    @State private var naming = false
    @State private var nameDraft = ""
    @State private var confirmingDelete = false
    @State private var panelDetent: ChatPanelDetent = .peek
    /// The reader moved the page during the answer in progress: nothing scrolls it for them until they send again.
    @State private var handsOn = false
    /// An answer is arriving or has just ended, so its top is what the page keeps to.
    @State private var answering = false
    /// Where the input bar starts in window space: full spans from there up to the top safe area.
    @State private var inputTop: CGFloat = 700
    @State private var focused = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    /// Beside the list of conversations (a wide window) the tabs stay: the conversation is a column, not a page over them.
    private let keepsTabBar: Bool

    init(chat: ChatStore, thread: UUID, source: any BooruProviding, keepsTabBar: Bool = false) {
        self.chat = chat; self.source = source; self.keepsTabBar = keepsTabBar
        _thread = State(initialValue: thread)
    }

    private var botID: String { chat.botID(of: thread) ?? "" }
    private var bot: ChatBot? { chat.bot(of: thread) }
    private var messages: [ChatMessage] { chat.messages(thread) }
    private var sending: Bool { chat.isSending(thread) }
    private var tint: Color { bot.map(ChatAvatar.color) ?? .indigo }
    private var start: ChatStart? { bot.flatMap { chat.start(of: $0, in: thread) } }
    private var novel: Bool { bot.map { chat.view(for: $0) == .novel } ?? false }
    /// Before the user's first message: the play guide and suggested replies show.
    private var fresh: Bool { !messages.contains { $0.role == .user } }
    private var canSend: Bool {
        !sending && !chat.closed && chat.state.noticeAccepted && !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var measure: CGFloat { novel ? ChatNovelStyle.measure : ReadableWidth.text.rawValue }

    var body: some View {
        ScrollViewReader { proxy in
            followed(scroller, proxy)
        }
        .tint(tint)
        // The chatbot area's own dock steps aside inside a conversation (§8.1).
        .toolbar(keepsTabBar ? .automatic : .hidden, for: .tabBar)
        // Full covers the navigation bar too; lowering the panel (grabber, drag, the input) brings it back.
        .toolbar(panelFull ? .hidden : .automatic, for: .navigationBar)
        .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: panelFull)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Button { showingInfo = true } label: {
                    HStack(spacing: 8) {
                        if let bot { ChatAvatar(bot: bot, size: 28) }
                        Text(bot?.name.text ?? chat.thread(thread)?.botName ?? L10n.text("chat.title")).font(.headline).lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
                .disabled(bot == nil)
                .accessibilityLabel(L10n.text("chat.info.open", bot?.name.text ?? ""))
                .accessibilityIdentifier("chat.header")
            }
            ToolbarItem(placement: .topBarTrailing) { moreMenu }
        }
        .alert(L10n.text("chat.delete.confirm"), isPresented: $confirmingDelete) {
            Button(L10n.text("chat.delete"), role: .destructive) { chat.deleteThread(thread); dismiss() }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: { Text(L10n.text("chat.delete.message")) }
        .alert(L10n.text("chat.info.name"), isPresented: $naming) {
            TextField(bot.flatMap { chat.defaultUserName ?? $0.userName } ?? L10n.text("chat.info.namePlaceholder"), text: $nameDraft)
                .textInputAutocapitalization(.words).autocorrectionDisabled()
            Button(L10n.text("Save")) { chat.setUserName(nameDraft, botID: botID) }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: { Text(L10n.text("chat.info.nameFooter")) }
        // The notice comes before the first message (§5); the input stays off until it is accepted.
        .onAppear {
            if !chat.state.noticeAccepted { showingNotice = true }
            #if DEBUG
            if input.isEmpty, let draft = ChatUITestSupport.nextDraft() { input = draft }
            #endif
        }
        #if DEBUG
        .onChange(of: sending) { _, now in if !now, input.isEmpty, let draft = ChatUITestSupport.nextDraft() { input = draft } }
        #endif
        .sheet(isPresented: $showingNotice) { ChatNoticeView(chat: chat) }
        .appSheet(isPresented: $enteringCode, onDismiss: {
            if chat.unlocked, chat.failure(thread) == .needsCode { chat.clearFailure(thread); chat.retry(thread) }
        }) { ChatCodeSheet(chat: chat) }
        .appSheet(isPresented: $showingInfo) {
            // The bot's page over this conversation: its main button comes back here.
            NavigationStack { ChatBotPage(botID: botID, chat: chat, mode: .over(thread)) { thread = $0 } }
        }
        .appSheet(isPresented: $showingModels) { if let bot { ChatModelSheet(chat: chat, bot: bot) } }
        .appSheet(isPresented: $showingThreads) {
            ChatThreadPicker(chat: chat, botID: botID, current: thread) { thread = $0 }
        }
    }

    private var transcript: some View {
        LazyVStack(alignment: .leading, spacing: novel ? ChatNovelStyle.blockGap : 14) {
            if let bot { header(bot) }
            opening
            ForEach(messages) { message in
                row(message).id(message.id)
            }
            Group { streamingRow }.id(Self.answerID)
            if fresh, !sending, let start, let bot { guide(start, bot: bot) }
            footer
            Color.clear.frame(height: 1).id("bottom")
        }
        .padding(.horizontal, novel ? 22 : 16).padding(.vertical, 12)
        .frame(maxWidth: measure).frame(maxWidth: .infinity)
    }

    @ViewBuilder private var streamingRow: some View {
        if let streaming = chat.streaming, sending {
            if streaming.text.isEmpty {
                if novel { ChatTypingIndicator(tint: tint, bare: true) } else { assistantRow { ChatTypingIndicator(tint: tint) } }
            } else if novel {
                novelText(ChatMarkdown.continuing(streaming.text, after: cutBefore(nil)))
            } else {
                assistantRow { bubble(ChatMarkdown.continuing(streaming.text, after: cutBefore(nil))) }
            }
        }
    }

    private var scroller: some View {
        ScrollView { transcript }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .modifier(ChatTopEdge(background: background))
            .simultaneousGesture(TapGesture().onEnded { focused = false })
            // The reader's own scroll wins: once they move the page during an answer, it is left where they put it.
            .simultaneousGesture(DragGesture(minimumDistance: 6).onChanged { _ in if sending { handsOn = true } })
            .background(background)
            // The exercise panel sits right above the input bar, so the conversation and the field stay usable at
            // every height and the keyboard pushes both up together.
            .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
    }

    private var bottomBar: some View {
        VStack(spacing: 0) {
            if let target = chat.panelExercise(thread) {
                ChatExercisePanel(exercise: target.exercise, toolID: target.tool.id, messageID: target.message.id, thread: thread,
                                  chat: chat, source: source, tint: tint, detent: $panelDetent, available: max(200, inputTop - Self.windowSafeTop))
                    .id(target.tool.id)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            inputBar
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.35), value: chat.panelExercise(thread)?.tool.id)
    }

    private func followed<Content: View>(_ content: Content, _ proxy: ScrollViewProxy) -> some View {
        content
            .onChange(of: chat.panelExercise(thread)?.tool.id) { old, new in
                // A new exercise rises a little by itself; the chat stays in view above it.
                if new != nil, new != old, chat.run?.toolID != new { panelDetent = .peek }
                scrollDown(proxy)
            }
            .onChange(of: chat.panelRaise) { _, _ in panelDetent = .full }
            // Done or Skip: the answers to pick come up at the bottom.
            .onChange(of: chat.finishReplies(thread)?.toolID) { _, new in if new != nil { scrollDown(proxy) } }
            // Pulling the panel up puts the keyboard away; the panel needs the room.
            .onChange(of: panelDetent) { _, detent in
                if detent > .peek { focused = false }
                // The bottom inset follows the panel; keep the latest rows in view above it.
                if detent == .peek { Task { try? await Task.sleep(for: .milliseconds(320)); scrollDown(proxy) } }
            }
            .onChange(of: messages.count) { _, _ in
                // The user's own message goes to the bottom; a finished answer stays where it is being read.
                if messages.last?.role == .user { handsOn = false; scrollDown(proxy) } else { settle(proxy) }
            }
            .onChange(of: sending) { _, now in if now { answering = true; handsOn = false } }
            .modifier(ChatFollow(thread: thread, novel: novel, streamed: chat.streaming?.text.count ?? 0, sending: sending, focused: focused) { animated in
                scrollDown(proxy, animated: animated)
            } stream: {
                // An answer is read from its top: it grows downwards until its first line reaches the top of the screen,
                // and from then on the page stays still while the rest arrives below.
                if !handsOn { proxy.scrollTo(Self.answerID, anchor: .top) }
            } settle: { settle(proxy); answering = false } reset: { panelDetent = .peek; input = "" } typing: { panelDetent = .peek })
    }

    private var background: Color { Color(uiColor: novel ? .systemBackground : .systemGroupedBackground) }
    private var panelFull: Bool { panelDetent == .full && chat.panelExercise(thread) != nil }

    /// The window's top safe area (status bar or Dynamic Island): full reaches up to it.
    static var windowSafeTop: CGFloat {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first(where: \.isKeyWindow)?.safeAreaInsets.top ?? 59
    }

    static let answerID = "answer"

    /// After an answer ends: its top stays at the top of the screen (a short one sits at the bottom as before, with its
    /// tools in view), unless the reader moved the page themself.
    private func settle(_ proxy: ScrollViewProxy) {
        guard answering, !handsOn, let last = messages.last, last.role != .user else { return }
        proxy.scrollTo(last.id, anchor: .top)
    }

    private func scrollDown(_ proxy: ScrollViewProxy, animated: Bool = true) {
        if animated && !reduceMotion { withAnimation(.snappy) { proxy.scrollTo("bottom", anchor: .bottom) } }
        else { proxy.scrollTo("bottom", anchor: .bottom) }
    }

    // MARK: More (§8.2)

    private var moreMenu: some View {
        Menu {
            Section {
                if let bot, bot.starts.count > 1 {
                    Menu {
                        ForEach(bot.starts) { option in
                            Button(option.title) { thread = chat.newThread(bot: botID, start: option.id) }
                        }
                    } label: { Label(L10n.text("chat.new"), systemImage: "square.and.pencil") }
                    .disabled(messages.isEmpty)
                } else {
                    Button { thread = chat.newThread(bot: botID) } label: { Label(L10n.text("chat.new"), systemImage: "square.and.pencil") }
                        .disabled(messages.isEmpty)
                        .accessibilityIdentifier("chat.more.new")
                }
                Button { showingThreads = true } label: { Label(L10n.text("chat.more.threads"), systemImage: "list.bullet") }
                    .accessibilityIdentifier("chat.more.threads")
            }
            if chat.canRegenerate(thread) {
                Section {
                    Button { chat.regenerate(thread) } label: {
                        Label(L10n.text("chat.more.regenerate"), systemImage: "arrow.clockwise")
                    }
                    .accessibilityIdentifier("chat.more.regenerate")
                }
            }
            if let bot {
                Section {
                    // A submenu that says what the view is now.
                    Menu {
                        Picker(selection: Binding(get: { chat.view(for: bot) }, set: { chat.setView($0, botID: bot.id) })) {
                            Label(L10n.text("chat.view.chat"), systemImage: "bubble.left.and.bubble.right").tag(ChatView.chat)
                            Label(L10n.text("chat.view.novel"), systemImage: "book").tag(ChatView.novel)
                        } label: { EmptyView() }
                        .pickerStyle(.inline)
                    } label: {
                        Label(L10n.text("chat.view"), systemImage: novel ? "book" : "bubble.left.and.bubble.right")
                        Text(L10n.text(novel ? "chat.view.novel" : "chat.view.chat"))
                    }
                    .accessibilityIdentifier("chat.more.view")
                    if bot.offersChoice {
                        Button { showingModels = true } label: {
                            Label(L10n.text("chat.more.model"), systemImage: "cpu")
                            Text(choiceLine(bot))
                        }
                        .accessibilityIdentifier("chat.more.model")
                    }
                }
                Section {
                    Button { nameDraft = chat.customUserName(bot.id) ?? ""; naming = true } label: {
                        Label(L10n.text("chat.info.name"), systemImage: "person.text.rectangle")
                        if let name = chat.userName(for: bot) { Text(name) }
                    }
                    Button { showingInfo = true } label: { Label(L10n.text("chat.info.title"), systemImage: "info.circle") }
                }
            }
            if !messages.isEmpty {
                Section {
                    Button(role: .destructive) { confirmingDelete = true } label: { Label(L10n.text("chat.more.delete"), systemImage: "trash") }
                        .accessibilityIdentifier("chat.more.delete")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel(L10n.text("chat.more"))
        .accessibilityIdentifier("chat.more")
    }

    private func choiceLine(_ bot: ChatBot) -> String {
        let pick = chat.choice(for: bot)
        return [pick.model.map(ChatModelName.name), pick.effort.map(ChatModelName.effort)].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: Transcript

    private func header(_ bot: ChatBot) -> some View {
        Button { showingInfo = true } label: {
            VStack(spacing: 6) {
                ChatAvatar(bot: bot, size: novel ? 56 : 72)
                HStack(spacing: 6) {
                    Text(bot.name.text).font(novel ? .title3.weight(.semibold) : .title3.weight(.bold))
                    if !bot.safe { ChatTesterBadge() }
                }
                if let summary = bot.summary, !summary.isEmpty {
                    Text(summary.text).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                if !bot.hashtags.isEmpty {
                    Text(bot.hashtags.prefix(5).map { "#" + $0 }.joined(separator: " ")).font(.caption).foregroundStyle(tint)
                }
                if novel { Capsule().fill(Color.secondary.opacity(0.25)).frame(width: 36, height: 3).padding(.top, 10) }
            }
            .frame(maxWidth: .infinity).padding(.top, 8).padding(.bottom, novel ? 8 : 4)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint(L10n.text("chat.info.title"))
    }

    /// The start's situation as narration and its first message, or the greeting (shown only; never sent).
    @ViewBuilder private var opening: some View {
        if let bot {
            if let start {
                if !start.situation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if novel {
                        ChatRichText(text: chat.display(start.situation, bot: bot), images: bot.images, tint: tint, style: .novel)
                            .accessibilityIdentifier("chat.situation")
                    } else {
                        ChatRichText(text: chat.display(start.situation, bot: bot), images: bot.images, tint: tint, secondary: true)
                            .font(.callout)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(tint.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .accessibilityIdentifier("chat.situation")
                    }
                }
                // Once sent, the opening message is the first message in the history and shows there.
                if messages.first?.start == nil, !start.message.isEmpty {
                    if novel { novelText(start.message) } else { assistantRow { bubble(start.message) } }
                }
            } else if let greeting = bot.greeting, !greeting.isEmpty {
                if novel { novelText(greeting.text) } else { assistantRow { bubble(greeting.text) } }
            }
        }
    }

    /// Before the first message: the start's play guide and replies to begin with.
    @ViewBuilder private func guide(_ start: ChatStart, bot: ChatBot) -> some View {
        if !start.guide.isEmpty || !start.suggestions.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                if !start.guide.isEmpty {
                    Label { ChatRichText(text: chat.display(start.guide, bot: bot), tint: tint).font(.subheadline) } icon: {
                        Image(systemName: "lightbulb").foregroundStyle(tint)
                    }
                    .accessibilityIdentifier("chat.guide")
                }
                if !start.suggestions.isEmpty {
                    ChatFlowLayout(spacing: 8) {
                        ForEach(Array(start.suggestions.enumerated()), id: \.offset) { index, suggestion in
                            let text = chat.display(suggestion, bot: bot)
                            ChatChip(text: text, tint: tint) { send(text) }
                                .disabled(!chat.state.noticeAccepted || chat.closed)
                                .accessibilityIdentifier("chat.suggestion.\(index)")
                        }
                    }
                }
            }
            .padding(.leading, novel ? 0 : ChatLayout.indent)
        }
    }

    @ViewBuilder private func row(_ message: ChatMessage) -> some View {
        switch message.role {
        case .user:
            if message.note == true || message.text.isEmpty {
                if let note = Self.resultNote(message) {
                    Label(note.text, systemImage: note.symbol).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                        .frame(maxWidth: .infinity)
                }
            } else {
                // An answer picked after Done or Skip carries the exercise's result: how it went shows above it.
                if let note = Self.resultNote(message) {
                    Label(note.text, systemImage: note.symbol).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                        .frame(maxWidth: .infinity)
                }
                if novel {
                    ChatNovelUserLine(text: message.text, tint: tint)
                } else {
                    ChatBubble(role: .user, text: message.text, name: L10n.text("chat.you"), tint: tint)
                }
            }
        case .assistant:
            let latest = message.id == messages.last?.id
            let carried = ChatMarkdown.continuing(message.text, after: cutBefore(message.id))
            let text = message.cut ? ChatMarkdown.closingOpenFence(carried) : carried
            VStack(alignment: .leading, spacing: 10) {
                if !ChatImageTags.plain(text).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || text.contains("<img") {
                    if novel { novelText(text) } else { assistantRow { bubble(text) } }
                }
                if message.refused {
                    Label(L10n.text("chat.refusal"), systemImage: "hand.raised").font(.footnote).foregroundStyle(.secondary)
                        .padding(.leading, indent)
                        .accessibilityIdentifier("chat.refusal")
                }
                ForEach(message.tools) { tool in
                    ChatToolView(chat: chat, thread: thread, message: message, tool: tool, latest: latest, source: source, tint: tint)
                        .padding(.leading, indent)
                }
                if latest, !sending, let continuation = chat.continuation(thread) { cutRow(continuation) }
            }
        }
    }

    /// The text of the cut answer this one continues: the assistant message two before it, with only the user's
    /// continuation between them. Nil (the id) is the answer still arriving.
    private func cutBefore(_ id: UUID?) -> String? {
        let all = messages
        let index = id.flatMap { id in all.firstIndex { $0.id == id } } ?? all.count
        guard index >= 2, all[index - 1].role == .user, all[index - 2].role == .assistant, all[index - 2].cut else { return nil }
        return all[index - 2].text
    }

    private var indent: CGFloat { novel ? 0 : ChatLayout.indent }

    /// Under an answer that stopped at its length limit (§8.6): a quiet note, and "이어서 쓰기" when the bot says what to send.
    private func cutRow(_ continuation: String) -> some View {
        HStack(spacing: 10) {
            Label(L10n.text("chat.cut"), systemImage: "text.append").font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if !continuation.isEmpty {
                Button { chat.continueAnswer(thread) } label: {
                    Text(L10n.text("chat.continue")).font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
                .disabled(chat.closed || !chat.state.noticeAccepted)
                .accessibilityIdentifier("chat.continue")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color(uiColor: novel ? .secondarySystemBackground : .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.leading, indent)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.cutRow")
    }

    /// An assistant row: the bot's small avatar, then the content.
    private func assistantRow<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if let bot { ChatAvatar(bot: bot, size: ChatLayout.avatar).padding(.top, 2) }
            content()
            Spacer(minLength: 24)
        }
    }

    private func bubble(_ text: String) -> some View {
        let shown = bot.map { chat.display(text, bot: $0) } ?? text
        return ChatRichText(text: shown, images: bot?.images ?? [], tint: tint)
            .textSelection(.enabled)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: ChatBubbleShape(mine: false))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel((bot?.name.text ?? "") + ": " + ChatImageTags.plain(shown))
    }

    /// The bot's words on the page, full width (§8.3).
    private func novelText(_ text: String) -> some View {
        let shown = bot.map { chat.display(text, bot: $0) } ?? text
        return ChatRichText(text: shown, images: bot?.images ?? [], tint: tint, style: .novel)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(ChatImageTags.plain(shown))
            .accessibilityIdentifier("chat.novel.text")
    }

    /// The line shown for a message that only says what happened to an exercise.
    static func resultNote(_ message: ChatMessage) -> (text: String, symbol: String)? {
        if message.note == true {
            return (message.text, message.text == L10n.text("chat.result.skipped") ? "forward.end" : "checkmark.circle.fill")
        }
        if message.results?.contains("completed") == true { return (L10n.text("chat.result.completed"), "checkmark.circle.fill") }
        if message.results?.contains("skipped") == true { return (L10n.text("chat.result.skipped"), "forward.end") }
        return nil
    }

    @ViewBuilder private var footer: some View {
        if let finish = chat.finishReplies(thread) {
            // Done or Skip was pressed: the result goes with one of these answers (or with what the person types).
            VStack(alignment: .leading, spacing: 10) {
                Label(L10n.text(finish.completed ? "chat.finish.prompt.done" : "chat.finish.prompt.skip"),
                      systemImage: finish.completed ? "checkmark.circle.fill" : "forward.end")
                    .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                ChatFlowLayout(spacing: 8) {
                    ForEach(Array(finish.replies.enumerated()), id: \.offset) { index, reply in
                        ChatChip(text: reply, tint: tint) { chat.answerFinish(reply, thread: thread) }
                            .disabled(chat.closed || !chat.state.noticeAccepted)
                            .accessibilityIdentifier("chat.finish.reply.\(index)")
                    }
                }
            }
            .padding(.leading, novel ? 0 : ChatLayout.indent)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("chat.finish.replies")
        }
        if let failure = chat.failure(thread) {
            VStack(alignment: .leading, spacing: 10) {
                Label(failureText(failure), systemImage: "exclamationmark.triangle.fill").font(.subheadline)
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if failure == .needsCode {
                    Button(L10n.text("chat.code.title"), systemImage: "key.fill") { enteringCode = true }
                        .buttonStyle(.bordered).buttonBorderShape(.capsule).accessibilityIdentifier("chat.failure.enterCode")
                } else if failure == .credits {
                    // A cheaper pick may fit what is left; the question can then go again as it is.
                    ChatFlowLayout(spacing: 8) {
                        if let bot, let cheaper = chat.cheaperChoice(for: bot) {
                            Button { showingModels = true } label: {
                                Label(L10n.text("chat.credits.cheaper", ChatModelName.name(cheaper.model)), systemImage: "cpu")
                            }
                            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).accessibilityIdentifier("chat.failure.models")
                        }
                        if messages.last?.role == .user {
                            Button(L10n.text("Try Again"), systemImage: "arrow.clockwise") { chat.retry(thread) }
                                .buttonStyle(.bordered).buttonBorderShape(.capsule).accessibilityIdentifier("chat.retry")
                        }
                    }
                } else if failure.retryable && messages.last?.role == .user {
                    Button(L10n.text("Try Again"), systemImage: "arrow.clockwise") { chat.retry(thread) }
                        .buttonStyle(.bordered).buttonBorderShape(.capsule).accessibilityIdentifier("chat.retry")
                }
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.orange.opacity(0.35)))
            .accessibilityIdentifier("chat.failure")
        }
        if chat.closed {
            Label(L10n.text("chat.list.closed"), systemImage: "pause.circle.fill").font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
        }
    }

    /// Not enough credits (§10.3) says what is left and when the week's credits come back. This is the only place the
    /// conversation shows credits.
    private func failureText(_ failure: ChatError) -> String {
        guard failure == .credits, let credits = chat.credits else { return failure.localizedDescription }
        let left = L10n.text("chat.error.creditsLeft", credits.left.formatted())
        guard let reset = credits.resetsAt else { return left }
        return left + " " + L10n.text("chat.error.creditsReset", ChatCreditText.reset(reset))
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 10) {
            // A text view rather than a vertical TextField: past five lines the field scrolls, and a
            // line broken in the middle must keep the caret in view (§ input).
            ChatInputField(text: $input, focused: $focused, placeholder: L10n.text("chat.placeholder"), maximumLines: 5,
                           enabled: !chat.closed && chat.state.noticeAccepted)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color(uiColor: .separator).opacity(0.5)))
                .disabled(chat.closed || !chat.state.noticeAccepted)
                .overlay {
                    // Until the notice is accepted, tapping the field shows it again.
                    if !chat.state.noticeAccepted {
                        Color.clear.contentShape(Rectangle()).onTapGesture { showingNotice = true }
                            .accessibilityElement().accessibilityLabel(L10n.text("chat.notice.title")).accessibilityAddTraits(.isButton)
                    }
                }
                .onChange(of: input) { _, value in
                    if value.count > ChatWireRequest.maximumUserText { input = String(value.prefix(ChatWireRequest.maximumUserText)) }
                }
                .accessibilityIdentifier("chat.input")
            Group {
                if sending {
                    Button { chat.cancel() } label: { Image(systemName: "stop.fill").font(.body.weight(.bold)).frame(width: 26, height: 26) }
                        .buttonStyle(.borderedProminent).buttonBorderShape(.circle).tint(.secondary)
                        .accessibilityLabel(L10n.text("chat.stop")).accessibilityIdentifier("chat.stop")
                } else {
                    Button { send(input) } label: { Image(systemName: "arrow.up").font(.body.weight(.bold)).frame(width: 26, height: 26) }
                        .buttonStyle(.borderedProminent).buttonBorderShape(.circle).tint(tint)
                        .disabled(!canSend)
                        .accessibilityLabel(L10n.text("chat.send")).accessibilityIdentifier("chat.send")
                }
            }
            .padding(.bottom, 1)
        }
        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 8)
        .readableWidth(.text)
        .background(.bar)
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { inputTop = $0 }
    }

    private func send(_ text: String) {
        guard !sending, !chat.closed, chat.state.noticeAccepted,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if text == input { input = "" }
        chat.send(text, in: thread)
    }
}

/// Keeps the newest rows in view as things change under them.
private struct ChatFollow: ViewModifier {
    let thread: UUID
    let novel: Bool
    let streamed: Int
    let sending: Bool
    let focused: Bool
    let scroll: (Bool) -> Void
    let stream: () -> Void
    let settle: () -> Void
    let reset: () -> Void
    let typing: () -> Void
    func body(content: Content) -> some View {
        content
            .onChange(of: thread) { _, _ in reset(); scroll(false) }
            .onChange(of: novel) { _, _ in Task { try? await Task.sleep(for: .milliseconds(100)); scroll(false) } }
            .onChange(of: streamed) { _, _ in stream() }
            // Typing: the panel steps down to its peek bar, which stays above the field.
            .onChange(of: focused) { _, value in if value { typing(); scroll(true) } }
            // The finished answer's tools lay out after its text: follow them down.
            .onChange(of: sending) { _, now in if !now { Task { try? await Task.sleep(for: .milliseconds(150)); settle() } } }
    }
}

enum ChatLayout {
    static let avatar: CGFloat = 30
    /// Tools and notes under an answer line up with its bubble, past the avatar.
    static let indent: CGFloat = avatar + 8
}

/// The navigation bar's edge over the transcript. The app keeps its bars clear (settings pages hide the bar background,
/// and that carries into pushed screens), so the conversation draws its own: the page colour under the bar, softly
/// blurred and fading out just below it, so rows scroll away under the title and buttons instead of colliding with them.
private struct ChatTopEdge: ViewModifier {
    let background: Color
    @State private var top: CGFloat = 0
    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { proxy in max(proxy.safeAreaInsets.top, proxy.frame(in: .global).minY) } action: { top = $0 }
            .overlay(alignment: .top) {
                let height = top + 18
                ZStack {
                    Rectangle().fill(.ultraThinMaterial)
                    Rectangle().fill(background.opacity(0.82))
                }
                .frame(height: height)
                .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: max(0, (height - 26) / max(height, 1))),
                                             .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
                .frame(maxHeight: .infinity, alignment: .top)
                .ignoresSafeArea(edges: .top)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }
}

/// A chat bubble: round, with a softer corner on the speaker's side.
struct ChatBubbleShape: Shape {
    let mine: Bool
    func path(in rect: CGRect) -> Path {
        let big: CGFloat = 20, small: CGFloat = 6
        return Path(roundedRect: rect, cornerRadii: RectangleCornerRadii(
            topLeading: mine ? big : small, bottomLeading: big, bottomTrailing: big, topTrailing: mine ? small : big), style: .continuous)
    }
}

struct ChatBubble: View {
    let role: ChatMessage.Role
    let text: String
    let name: String
    let tint: Color
    var body: some View {
        HStack {
            if role == .user { Spacer(minLength: 56) }
            Text(ChatRichText.attributed(text))
                .font(.body)
                .foregroundStyle(role == .user ? Color.white : Color.primary)
                .textSelection(.enabled)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(role == .user ? AnyShapeStyle(tint) : AnyShapeStyle(Color(uiColor: .secondarySystemGroupedBackground)),
                            in: ChatBubbleShape(mine: role == .user))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(name + ": " + text)
            if role == .assistant { Spacer(minLength: 56) }
        }
    }
}

struct ChatTypingIndicator: View {
    let tint: Color
    /// Novel mode: the dots alone on the page, without a bubble.
    var bare = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.35)) { context in
            let step = Int(context.date.timeIntervalSinceReferenceDate / 0.35) % 3
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { index in
                    Circle().fill(Color.secondary).frame(width: 7, height: 7)
                        .opacity(reduceMotion || index == step ? 0.9 : 0.35)
                }
            }
            .padding(.horizontal, bare ? 0 : 16).padding(.vertical, 14)
            .background(bare ? AnyShapeStyle(Color.clear) : AnyShapeStyle(Color(uiColor: .secondarySystemGroupedBackground)), in: ChatBubbleShape(mine: false))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text("chat.typing"))
    }
}

/// The chat's input: grows with its text up to `maximumLines`, then scrolls, always keeping the
/// caret in view, including after a line break typed in the middle of a long message.
struct ChatInputField: UIViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    let placeholder: String
    var maximumLines = 5
    var enabled = true

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> ChatInputTextView {
        let view = ChatInputTextView()
        view.delegate = context.coordinator
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.isScrollEnabled = false
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.accessibilityIdentifier = "chat.input"
        view.placeholder.text = placeholder
        view.text = text
        return view
    }

    func updateUIView(_ view: ChatInputTextView, context: Context) {
        context.coordinator.parent = self
        if view.text != text { view.text = text; view.refresh() }
        view.placeholder.text = placeholder
        view.isEditable = enabled
        view.maximumLines = maximumLines
        DispatchQueue.main.async {
            if focused, !view.isFirstResponder, view.window != nil, enabled { view.becomeFirstResponder() }
            else if !focused, view.isFirstResponder { view.resignFirstResponder() }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView view: ChatInputTextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 280
        let line = view.font?.lineHeight ?? 22
        let natural = view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let limit = ceil(line * CGFloat(maximumLines))
        let scrolls = natural > limit + 1
        if view.isScrollEnabled != scrolls {
            DispatchQueue.main.async { view.isScrollEnabled = scrolls; view.revealCaret() }
        }
        return CGSize(width: width, height: max(ceil(line), min(natural, limit)))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ChatInputField
        init(_ parent: ChatInputField) { self.parent = parent }
        func textViewDidChange(_ view: UITextView) {
            parent.text = view.text
            (view as? ChatInputTextView)?.refresh()
            view.invalidateIntrinsicContentSize()
            // After the field settles at its new height, the caret is brought into view.
            DispatchQueue.main.async { (view as? ChatInputTextView)?.revealCaret() }
        }
        func textViewDidChangeSelection(_ view: UITextView) { (view as? ChatInputTextView)?.revealCaret() }
        func textViewDidBeginEditing(_ view: UITextView) { if !parent.focused { parent.focused = true } }
        func textViewDidEndEditing(_ view: UITextView) { if parent.focused { parent.focused = false } }
    }
}

final class ChatInputTextView: UITextView {
    let placeholder = UILabel()
    var maximumLines = 5
    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        placeholder.textColor = .placeholderText
        placeholder.font = .preferredFont(forTextStyle: .body)
        placeholder.adjustsFontForContentSizeCategory = true
        placeholder.isAccessibilityElement = false
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        addSubview(placeholder)
        NSLayoutConstraint.activate([placeholder.leadingAnchor.constraint(equalTo: leadingAnchor), placeholder.topAnchor.constraint(equalTo: topAnchor)])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func refresh() {
        placeholder.isHidden = !text.isEmpty
        accessibilityLabel = text.isEmpty ? placeholder.text : nil
    }
    /// Scrolls just enough that the caret's line is fully visible.
    func revealCaret() {
        guard isScrollEnabled, let range = selectedTextRange else { return }
        layoutIfNeeded()
        let caret = caretRect(for: range.end)
        guard !caret.isNull, !caret.isInfinite else { return }
        scrollRectToVisible(caret.insetBy(dx: 0, dy: -2), animated: false)
    }
}

