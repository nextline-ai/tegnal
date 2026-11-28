import SwiftUI

/// One bot's conversation, the single surface for everything the bot does: the opening (greeting, or the chosen start's
/// situation and first message, §7), the messages kept on this device, the answer as it arrives, and the tools under each
/// answer — including an exercise running in place, with a bar under the navigation bar while its card is out of view.
struct ChatConversationView: View {
    let chat: ChatStore
    let botID: String
    let source: any BooruProviding
    @State private var input = ""
    @State private var confirmingNew = false
    @State private var showingNotice = false
    @State private var enteringCode = false
    @State private var showingInfo = false
    @State private var panelDetent: ChatPanelDetent = .peek
    /// Where the input bar starts and where the top safe area ends, in window space: full spans between them.
    @State private var inputTop: CGFloat = 700
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var bot: ChatBot? { chat.bot(botID) }
    private var messages: [ChatMessage] { chat.messages(botID) }
    private var sending: Bool { chat.isSending(botID) }
    private var tint: Color { bot.map(ChatAvatar.color) ?? .indigo }
    private var start: ChatStart? { bot.flatMap { chat.start(of: $0) } }
    private var run: ChatExerciseRun? { chat.run.flatMap { $0.botID == botID ? $0 : nil } }
    /// Before the user's first message: the play guide and suggested replies show.
    private var fresh: Bool { !messages.contains { $0.role == .user } }
    private var canSend: Bool {
        !sending && !chat.closed && chat.state.noticeAccepted && !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if let bot { header(bot) }
                    opening
                    ForEach(messages) { message in
                        row(message).id(message.id)
                    }
                    if let streaming = chat.streaming, sending {
                        if streaming.text.isEmpty { assistantRow { ChatTypingIndicator(tint: tint) } }
                        else { assistantRow { bubble(streaming.text, streaming: true) } }
                    }
                    if fresh, !sending, let start, let bot { guide(start, bot: bot) }
                    footer
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .frame(maxWidth: 760).frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .modifier(ChatTopEdge())
            .simultaneousGesture(TapGesture().onEnded { focused = false })
            .background(Color(uiColor: .systemGroupedBackground))
            // The exercise panel sits right above the input bar, so the conversation and the field stay usable at
            // every height and the keyboard pushes both up together.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    if let target = chat.panelExercise(botID) {
                        ChatExercisePanel(exercise: target.exercise, toolID: target.tool.id, messageID: target.message.id, botID: botID,
                                          chat: chat, source: source, tint: tint, detent: $panelDetent, available: max(200, inputTop - Self.windowSafeTop))
                            .id(target.tool.id)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    inputBar
                }
                .animation(reduceMotion ? nil : .snappy(duration: 0.35), value: chat.panelExercise(botID)?.tool.id)
            }
            .onChange(of: chat.panelExercise(botID)?.tool.id) { old, new in
                // A new exercise rises a little by itself; the chat stays in view above it.
                if new != nil, new != old, chat.run?.toolID != new { panelDetent = .peek }
                scrollDown(proxy)
            }
            .onChange(of: chat.panelRaise) { _, _ in panelDetent = .full }
            // Pulling the panel up puts the keyboard away; the panel needs the room.
            .onChange(of: panelDetent) { _, detent in
                if detent > .peek { focused = false }
                // The bottom inset follows the panel; keep the latest rows in view above it.
                if detent == .peek { Task { try? await Task.sleep(for: .milliseconds(320)); scrollDown(proxy) } }
            }
            .onChange(of: messages.count) { _, _ in scrollDown(proxy) }
            .onChange(of: chat.streaming?.text.count ?? 0) { _, _ in scrollDown(proxy, animated: false) }
            .onChange(of: focused) { _, value in
                // Typing: the panel steps down to its peek bar, which stays above the field.
                if value { panelDetent = .peek; scrollDown(proxy) }
            }
            .onChange(of: sending) { _, now in
                // The finished answer's tools lay out after its text: follow them down.
                if !now { Task { try? await Task.sleep(for: .milliseconds(150)); scrollDown(proxy) } }
            }
        }
        .tint(tint)
        .toolbar(.hidden, for: .tabBar)
        // Full covers the navigation bar too; lowering the panel (grabber, drag, the input) brings it back.
        .toolbar(panelFull ? .hidden : .automatic, for: .navigationBar)
        .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: panelFull)
        // The transcript scrolls under the navigation bar: give that edge a real surface so the header, bubbles and
        // the bar's title and buttons never overlap (settings pages leave the bar clear; a chat needs the edge).

        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Button { showingInfo = true } label: {
                    HStack(spacing: 8) {
                        if let bot { ChatAvatar(bot: bot, size: 28) }
                        Text(bot?.name.text ?? L10n.text("chat.title")).font(.headline).lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("chat.info.open", bot?.name.text ?? ""))
                .accessibilityIdentifier("chat.header")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { confirmingNew = true } label: { Image(systemName: "square.and.pencil") }
                    .accessibilityLabel(L10n.text("chat.new")).accessibilityIdentifier("chat.new")
                    .disabled(messages.isEmpty && !sending)
            }
        }
        .confirmationDialog(L10n.text("chat.new.confirm"), isPresented: $confirmingNew, titleVisibility: .visible) {
            if let bot, bot.starts.count > 1 {
                ForEach(bot.starts) { option in
                    Button(L10n.text("chat.new.with", option.title)) { chat.newConversation(botID, start: option.id) }
                }
            } else {
                Button(L10n.text("chat.new"), role: .destructive) { chat.newConversation(botID) }
            }
        } message: { Text(L10n.text("chat.new.message")) }
        // The notice comes before the first message (§5); the input stays off until it is accepted.
        .onAppear { if !chat.state.noticeAccepted { showingNotice = true } }
        .sheet(isPresented: $showingNotice) { ChatNoticeView(chat: chat) }
        .appSheet(isPresented: $enteringCode, onDismiss: {
            if chat.unlocked, chat.failure(botID) == .needsCode { chat.clearFailure(botID); chat.retry(botID) }
        }) { ChatCodeSheet(chat: chat) }
        .appSheet(isPresented: $showingInfo) { if let bot { ChatBotInfoView(bot: bot, chat: chat) } }
    }

    private var panelFull: Bool { panelDetent == .full && chat.panelExercise(botID) != nil }

    /// The window's top safe area (status bar or Dynamic Island): full reaches up to it.
    static var windowSafeTop: CGFloat {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first(where: \.isKeyWindow)?.safeAreaInsets.top ?? 59
    }

    private func scrollDown(_ proxy: ScrollViewProxy, animated: Bool = true) {
        if animated && !reduceMotion { withAnimation(.snappy) { proxy.scrollTo("bottom", anchor: .bottom) } }
        else { proxy.scrollTo("bottom", anchor: .bottom) }
    }

    private func header(_ bot: ChatBot) -> some View {
        Button { showingInfo = true } label: {
            VStack(spacing: 6) {
                ChatAvatar(bot: bot, size: 72)
                HStack(spacing: 6) {
                    Text(bot.name.text).font(.title3.weight(.bold))
                    if !bot.safe { ChatTesterBadge() }
                }
                if let summary = bot.summary, !summary.isEmpty {
                    Text(summary.text).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                if !bot.hashtags.isEmpty {
                    Text(bot.hashtags.prefix(5).map { "#" + $0 }.joined(separator: " ")).font(.caption).foregroundStyle(tint)
                }
            }
            .frame(maxWidth: .infinity).padding(.top, 8).padding(.bottom, 4)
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
                    ChatRichText(text: chat.display(start.situation, bot: bot), images: bot.images, tint: tint, secondary: true)
                        .font(.callout)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(tint.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .accessibilityIdentifier("chat.situation")
                }
                // Once sent, the opening message is the first message in the history and shows there.
                if messages.first?.start == nil, !start.message.isEmpty {
                    assistantRow { bubble(start.message) }
                }
            } else if let greeting = bot.greeting, !greeting.isEmpty {
                assistantRow { bubble(greeting.text) }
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
            .padding(.leading, ChatLayout.indent)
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
                ChatBubble(role: .user, text: message.text, name: L10n.text("chat.you"), tint: tint)
            }
        case .assistant:
            let latest = message.id == messages.last?.id
            VStack(alignment: .leading, spacing: 10) {
                if !ChatImageTags.plain(message.text).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || message.text.contains("<img") {
                    assistantRow { bubble(message.text) }
                }
                if message.refused {
                    Label(L10n.text("chat.refusal"), systemImage: "hand.raised").font(.footnote).foregroundStyle(.secondary)
                        .padding(.leading, ChatLayout.indent)
                        .accessibilityIdentifier("chat.refusal")
                }
                ForEach(message.tools) { tool in
                    ChatToolView(chat: chat, botID: botID, message: message, tool: tool, latest: latest, source: source, tint: tint)
                        .padding(.leading, ChatLayout.indent)
                }
            }
        }
    }

    /// An assistant row: the bot's small avatar, then the content.
    private func assistantRow<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if let bot { ChatAvatar(bot: bot, size: ChatLayout.avatar).padding(.top, 2) }
            content()
            Spacer(minLength: 24)
        }
    }

    private func bubble(_ text: String, streaming: Bool = false) -> some View {
        let shown = bot.map { chat.display(text, bot: $0) } ?? text
        return ChatRichText(text: shown, images: bot?.images ?? [], tint: tint)
            .textSelection(.enabled)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: ChatBubbleShape(mine: false))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel((bot?.name.text ?? "") + ": " + ChatImageTags.plain(shown))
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
        if let failure = chat.failure(botID) {
            VStack(alignment: .leading, spacing: 10) {
                Label(failure.localizedDescription, systemImage: "exclamationmark.triangle.fill").font(.subheadline)
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if failure == .needsCode {
                    Button(L10n.text("chat.code.title"), systemImage: "key.fill") { enteringCode = true }
                        .buttonStyle(.bordered).buttonBorderShape(.capsule).accessibilityIdentifier("chat.failure.enterCode")
                } else if failure.retryable && messages.last?.role == .user {
                    Button(L10n.text("Try Again"), systemImage: "arrow.clockwise") { chat.retry(botID) }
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
        } else if let remaining = chat.remaining, chat.dailyLimit > 0, remaining <= chat.lowThreshold {
            Text(remaining == 0 ? L10n.text("chat.remaining.none") : L10n.text("chat.remaining.low", String(remaining)))
                .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                .accessibilityIdentifier("chat.remaining")
        }
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField(L10n.text("chat.placeholder"), text: $input, axis: .vertical)
                .lineLimit(1...5)
                .focused($focused)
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
        .frame(maxWidth: 760).frame(maxWidth: .infinity)
        .background(.bar)
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { inputTop = $0 }
    }

    private func send(_ text: String) {
        guard !sending, !chat.closed, chat.state.noticeAccepted,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if text == input { input = "" }
        chat.send(text, to: botID)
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
    @State private var top: CGFloat = 0
    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { proxy in max(proxy.safeAreaInsets.top, proxy.frame(in: .global).minY) } action: { top = $0 }
            .overlay(alignment: .top) {
                let height = top + 18
                ZStack {
                    Rectangle().fill(.ultraThinMaterial)
                    Rectangle().fill(Color(uiColor: .systemGroupedBackground).opacity(0.82))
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
            .padding(.horizontal, 16).padding(.vertical, 14)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: ChatBubbleShape(mine: false))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text("chat.typing"))
    }
}
