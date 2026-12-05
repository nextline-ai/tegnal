import SwiftUI
import UIKit

// The character who holds the censor, sitting on the screen while her task plays in Image Mode. Folded, she is a round
// portrait of her face with the task's ring and time; she rests against either side and can be dragged or thrown there.
// A new line from her peeks out beside the portrait. Tapped, a panel opens with her line, the task, the answers to pick
// after Done or Skip, and a field to talk.

/// Where she rests, the same on every screen: the side, and her centre's height on the device's screen. Whether her panel is open.
@MainActor @Observable
final class ChatPetSession {
    static let shared = ChatPetSession()
    var open = false { didSet { if !open { composing = false } else { hidePeek() } } }
    /// The field is up over the keyboard, apart from her panel, which stays where it is.
    var composing = false
    /// What the person is writing to her; kept while the field is down.
    var draft = ""
    /// Her newest line beside the portrait, on whichever surface she sits: it follows her from the chat into the viewer.
    private(set) var peek: String?
    /// The answer whose line has peeked out, so another surface does not show it again.
    @ObservationIgnored private var peeked: UUID?
    @ObservationIgnored private var peekToken = 0

    /// Shows an answer's line once, for long enough to read it: about 4 s plus a little per character, 5 to 16 s.
    func peek(_ text: String, answer: UUID, reduceMotion: Bool) {
        guard answer != peeked else { return }
        peeked = answer
        guard !open, !text.isEmpty else { return }
        peekToken += 1
        let token = peekToken
        let seconds = min(16, max(5, 4 + Double(text.count) * 0.09))
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.34, dampingFraction: 0.8)) { peek = text }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            guard token == peekToken else { return }
            withAnimation(.easeOut(duration: 0.3)) { peek = nil }
        }
    }

    func hidePeek() {
        peekToken += 1
        peek = nil
    }
    private(set) var anchor: Anchor?

    struct Anchor: Equatable {
        /// She rests against the trailing edge, else the leading one.
        var trailing: Bool
        /// Her centre, in points from the top of the screen (not of the view she is drawn over), so going into the viewer or
        /// the chat does not move her.
        var screenY: CGFloat
    }

    private init() {
        let defaults = UserDefaults.standard
        if let y = defaults.object(forKey: "chat.pet.screenY") as? Double {
            anchor = Anchor(trailing: defaults.object(forKey: "chat.pet.trailing") as? Bool ?? true, screenY: CGFloat(y))
        }
    }

    func move(to anchor: Anchor) {
        self.anchor = anchor
        UserDefaults.standard.set(anchor.trailing, forKey: "chat.pet.trailing")
        UserDefaults.standard.set(Double(anchor.screenY), forKey: "chat.pet.screenY")
    }
}

/// She sits over a whole surface (`overlay { ChatPet(place:) }`) while a conversation's character is playing
/// (`ChatStore.playThread`). Only her portrait, her peek and her open panel take touches.
struct ChatPet: View {
    enum Place {
        case library, viewer, chat
        var key: String {
            switch self {
            case .library: "library"
            case .viewer: "viewer"
            case .chat: "chat"
            }
        }
        /// Where she first rests, before she is ever moved: a share of the surface's height.
        var firstHeight: CGFloat { self == .library ? 0.7 : 0.3 }
        /// Room kept clear at the bottom: the dock, or the viewer's menu.
        var bottomInset: CGFloat { self == .viewer ? 64 : 84 }
    }

    var place: Place
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var session: ChatPetSession { .shared }
    @State private var drag: CGSize?
    @State private var keyboard = ChatPetKeyboard()

    static let portrait: CGFloat = 60
    static let head: CGFloat = portrait + 12
    private static let margin: CGFloat = 8

    private var thread: UUID? { env.chat.playThread }
    private var bot: ChatBot? { thread.flatMap { env.chat.bot(of: $0) } }
    private var run: ChatExerciseRun? {
        guard let run = env.chat.run, run.resident, run.threadID == thread else { return nil }
        return run
    }
    private var tint: Color { bot.map(ChatAvatar.color) ?? Color(red: 0.88, green: 0.11, blue: 0.28) }
    private var speaking: Bool { thread.map { env.chat.isSending($0) } ?? false }
    private var finishing: ChatStore.FinishReplies? { thread.flatMap { env.chat.finishReplies($0) } }
    private var goal: Bool { run?.goalReached == true }
    /// Her latest answer, so a new one can peek out.
    private var latest: UUID? { thread.flatMap { env.chat.messages($0).last(where: { $0.role == .assistant })?.id } }

    /// Moments the app can see. She decides which picture each one uses, and which one wins.
    private var moments: Set<String> {
        var on: Set<String> = []
        if CensorState.shared.broken { on.insert("unlocked") }
        if session.open || speaking { on.insert("speaking") }
        if run?.goalReached == true { on.insert("finished") }
        if run?.paused == true { on.insert("paused") }
        on.insert(run == nil ? "staying" : "playing")
        return on
    }

    var body: some View {
        if let thread, let bot {
            GeometryReader { proxy in
                let top = proxy.frame(in: .global).minY
                let center = headCenter(in: proxy.size, top: top)
                ZStack(alignment: .topLeading) {
                    if session.open {
                        // A tap outside folds her panel, as a popover does.
                        Color.black.opacity(0.001)
                            .onTapGesture { setOpen(false) }
                            .accessibilityHidden(true)
                        panel(thread: thread, bot: bot, center: center, in: proxy.size)
                    } else if let peek = session.peek {
                        peekBubble(peek, center: center, in: proxy.size)
                    }
                    portrait(bot: bot, in: proxy.size, top: top)
                        .position(center)
                    if session.open && session.composing {
                        // Sits on the keyboard's top, wherever this surface is on the screen.
                        ChatPetComposer(thread: thread, tint: tint)
                            .frame(width: min(proxy.size.width - 16, 500))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                            .padding(.bottom, (keyboard.top.map { max(0, proxy.size.height - ($0 - top)) } ?? 0) + 8)
                            .opacity(keyboard.top == nil ? 0 : 1)
                    }
                }
                .animation(.spring(response: 0.32, dampingFraction: 0.9), value: keyboard.top)
            }
            // The keyboard does not push her or her panel; only the field rides on it.
            .ignoresSafeArea(.keyboard)
            .onAppear { notePeek(thread, bot: bot) }
            .onChange(of: latest) { notePeek(thread, bot: bot) }
            .onChange(of: speaking) { notePeek(thread, bot: bot) }
            .onChange(of: finishing?.toolID) { _, toolID in
                if toolID != nil { setOpen(true) }
            }
            .sensoryFeedback(.success, trigger: goal) { old, new in !old && new }
        }
    }

    // MARK: Portrait

    private var trailing: Bool { session.anchor?.trailing ?? true }

    /// `top`: the surface's top on the screen, so the stored height means the same place on every surface.
    private func headCenter(in size: CGSize, top: CGFloat) -> CGPoint {
        let half = Self.head / 2
        let x = trailing ? size.width - Self.margin - half : Self.margin + half
        let low = half + 6, high = max(low, size.height - place.bottomInset - half)
        let y = session.anchor.map { $0.screenY - top } ?? place.firstHeight * size.height
        var center = CGPoint(x: x, y: min(high, max(low, y)))
        if let drag {
            center.x = min(size.width - half, max(half, center.x + drag.width))
            center.y = min(high, max(low, center.y + drag.height))
        }
        return center
    }

    private func portrait(bot: ChatBot, in size: CGSize, top: CGFloat) -> some View {
        ZStack {
            ChatPetRing(run: run, tint: tint)
            ChatPetPortrait(bot: bot, picture: bot.poseFace(matching: moments), tint: tint)
                .frame(width: Self.portrait, height: Self.portrait)
                .overlay(Circle().strokeBorder(.white.opacity(0.92), lineWidth: 2))
        }
        .frame(width: Self.head, height: Self.head)
        .overlay(alignment: .bottom) {
            if let run { ChatPetClock(run: run, tint: tint).offset(y: 9) }
        }
        .overlay(alignment: .topLeading) {
            if speaking && !session.open { ChatPetTyping(tint: tint).offset(x: -6, y: -4).transition(.scale.combined(with: .opacity)) }
        }
        .scaleEffect(drag == nil ? 1 : 1.08)
        .shadow(color: .black.opacity(drag == nil ? 0.28 : 0.38), radius: drag == nil ? 10 : 16, y: drag == nil ? 4 : 8)
        .contentShape(Circle())
        .onTapGesture { setOpen(!session.open) }
        .gesture(
            // Measured on the screen: in her own space the circle moves under the finger and each step skews the next.
            DragGesture(minimumDistance: 4, coordinateSpace: .global)
                .onChanged { value in
                    if drag == nil { withAnimation(.easeOut(duration: 0.15)) { session.hidePeek() } }
                    drag = value.translation
                }
                .onEnded { value in
                    drag = value.translation
                    let end = headCenter(in: size, top: top)
                    var landed = ChatPetSession.Anchor(trailing: end.x > size.width / 2, screenY: end.y + top)
                    // Thrown towards a side, she lands there.
                    let thrown = value.predictedEndTranslation.width - value.translation.width
                    if abs(thrown) > 120 { landed.trailing = thrown > 0 }
                    withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.4, dampingFraction: 0.74)) {
                        session.move(to: landed)
                        drag = nil
                    }
                }
        )
        .sensoryFeedback(.impact(weight: .light), trigger: session.open)
        .sensoryFeedback(.selection, trigger: trailing)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(bot.name.text)
        .accessibilityValue(status(bot: bot, at: .now))
        .accessibilityHint(L10n.text(session.open ? "chat.pet.fold" : "chat.pet.unfold"))
        .accessibilityAction { setOpen(!session.open) }
        .accessibilityIdentifier("chat.pet")
    }

    private func setOpen(_ open: Bool) {
        withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.36, dampingFraction: 0.84)) {
            session.open = open
        }
    }

    /// A finished answer that arrived in the last minute peeks out once, here or on the surface she moves to next.
    private func notePeek(_ thread: UUID, bot: ChatBot) {
        guard !speaking, let answer = env.chat.messages(thread).last(where: { $0.role == .assistant }),
              answer.date.timeIntervalSinceNow > -60 else { return }
        session.peek(ChatPet.plain(ChatPet.spoken(answer, display: { env.chat.display($0, bot: bot) })), answer: answer.id, reduceMotion: reduceMotion)
    }

    /// What she says in an answer. An answer of tools alone says its task's command, so her line is never blank.
    static func spoken(_ answer: ChatMessage, display: (String) -> String) -> String {
        let text = display(answer.text)
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
        let task = answer.tools.last { $0.name == ChatCapability.exercise.rawValue }.flatMap { ChatExercise($0.input) }
        return task.map { [$0.title, $0.instruction].filter { !$0.isEmpty }.joined(separator: " ") } ?? ""
    }

    /// The end of a long line: the bubble shows what she said last, with the start cut.
    static func tail(_ text: String, limit: Int = 110) -> String {
        guard text.count > limit else { return text }
        let cut = text.suffix(limit)
        let start = cut.firstIndex(where: \.isWhitespace).map { cut.index(after: $0) } ?? cut.startIndex
        return "…" + cut[start...]
    }

    /// Her new line, beside the portrait towards the middle of the screen. A tap opens the panel.
    private func peekBubble(_ text: String, center: CGPoint, in size: CGSize) -> some View {
        let width = max(120, min(270, size.width - Self.head - Self.margin * 4))
        let x = trailing ? center.x - Self.head / 2 - 8 - width / 2 : center.x + Self.head / 2 + 8 + width / 2
        // Kept on the screen when she sits near the top or the bottom.
        let y = min(max(center.y, 70), size.height - 70)
        return Text(ChatPet.tail(text))
            .font(.subheadline)
            .foregroundStyle(.primary)
            .lineLimit(5)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(.regularMaterial, in: ChatPetBubbleShape(tail: trailing ? .trailing : .leading))
            .overlay(ChatPetBubbleShape(tail: trailing ? .trailing : .leading).stroke(tint.opacity(0.35), lineWidth: 1))
            .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
            .contentShape(Rectangle())
            .onTapGesture { setOpen(true) }
            .frame(width: width, alignment: trailing ? .trailing : .leading)
            .position(x: x, y: y)
            .transition(.asymmetric(insertion: .scale(scale: 0.5, anchor: trailing ? .trailing : .leading).combined(with: .opacity),
                                    removal: .opacity))
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(ChatPet.plain(text))
            .accessibilityHint(L10n.text("chat.pet.unfold"))
            .accessibilityIdentifier("chat.pet.peek")
    }

    // MARK: Panel

    /// The panel opens above her when she sits low, below her when she sits high, against her side.
    private func panel(thread: UUID, bot: ChatBot, center: CGPoint, in size: CGSize) -> some View {
        let width = min(size.width - 16, 380)
        let above = center.y > size.height * 0.55
        let gap = Self.head / 2 + 14
                return ChatPetPanel(place: place, thread: thread, bot: bot, run: run, tint: tint, picture: bot.poseFace(matching: moments),
                            close: { setOpen(false) }, talk: { talk(thread) })
            .frame(width: width)
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: Alignment(horizontal: trailing ? .trailing : .leading, vertical: above ? .bottom : .top))
            .padding(.horizontal, 8)
            .padding(.top, above ? 0 : center.y + gap)
            .padding(.bottom, above ? max(0, size.height - center.y + gap) : 0)
            .transition(.scale(scale: 0.86, anchor: UnitPoint(x: trailing ? 0.95 : 0.05, y: above ? 1 : 0)).combined(with: .opacity))
    }

    private func talk(_ thread: UUID) {
        setOpen(false)
        switch place {
        case .chat:
            env.chat.returnToPictures()
        case .library:
            env.chat.present(thread)
        case .viewer:
            dismiss()
            Task { try? await Task.sleep(for: .milliseconds(450)); env.chat.present(thread) }
        }
    }

    // MARK: Words

    private func status(bot: ChatBot, at date: Date) -> String {
        ChatPetPanel.status(run: run, speaking: speaking, finishing: finishing != nil, at: date)
    }

    /// One plain line for the peek: pictures and Markdown marks dropped.
    static func plain(_ text: String) -> String {
        var out = text.replacingOccurrences(of: #"<img[^>]*>"#, with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: #"!\[[^\]]*\]\([^)]*\)"#, with: "", options: .regularExpression)
        for mark in ["**", "__", "`", "#", "> "] { out = out.replacingOccurrences(of: mark, with: "") }
        return out.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

/// The open panel: who she is and how the task stands, her line, the task's controls, the answers to pick, and the field.
private struct ChatPetPanel: View {
    let place: ChatPet.Place
    let thread: UUID
    let bot: ChatBot
    let run: ChatExerciseRun?
    let tint: Color
    let picture: (url: URL, closeUp: Bool)?
    let close: () -> Void
    let talk: () -> Void
    @Environment(AppEnvironment.self) private var env
    @State private var lineHeight: CGFloat = 0

    private var chat: ChatStore { env.chat }
    private var models: CensorModelStore { .shared }
    private var finishing: ChatStore.FinishReplies? { chat.finishReplies(thread) }
    private var sending: Bool { chat.isSending(thread) }

    /// The line under her name: writing, the time left or the count, done, paused, or waiting for an answer.
    static func status(run: ChatExerciseRun?, speaking: Bool, finishing: Bool, at date: Date) -> String {
        if speaking { return L10n.text("chat.typing") }
        guard let run else { return L10n.text(finishing ? "chat.pet.status.answer" : "chat.pet.status.staying") }
        if run.goalReached { return L10n.text("chat.pet.status.finished") }
        if run.paused { return L10n.text("chat.pet.status.paused") }
        if run.isTime { return L10n.text("chat.pet.status.left", ChatExerciseText.clock(run.remaining(at: date))) }
        return L10n.text("chat.pet.status.count", String(run.count), String(run.exercise.goal.value))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            message
            if let failure = chat.failures[thread] { failureRow(failure) }
            if models.installed.isEmpty { modelRow }
            if let run { ChatPetTaskCard(run: run, tint: tint, finish: finish) }
            if let finishing { replies(finishing) } else if let offered { offered }
            field
            if run == nil && finishing == nil && !sending {
                Button { withAnimation { chat.putPetAway() } } label: {
                    Label(L10n.text("chat.pet.away"), systemImage: "xmark.circle")
                        .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).frame(minHeight: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("chat.pet.away")
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(.white.opacity(0.16)))
        .shadow(color: .black.opacity(0.3), radius: 24, y: 10)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.pet.panel")
    }

    private var header: some View {
        HStack(spacing: 10) {
            ChatPetPortrait(bot: bot, picture: picture, tint: tint)
                .frame(width: 42, height: 42)
                .overlay(Circle().strokeBorder(tint.opacity(0.7), lineWidth: 1.5))
            VStack(alignment: .leading, spacing: 1) {
                Text(bot.name.text).font(.headline).lineLimit(1)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(Self.status(run: run, speaking: sending, finishing: finishing != nil, at: context.date))
                        .font(.caption).monospacedDigit()
                        .foregroundStyle(sending ? tint : .secondary)
                        .lineLimit(1)
                }
                .accessibilityIdentifier("chat.pet.status")
            }
            Spacer(minLength: 8)
            headerButton(place == .chat ? "photo.on.rectangle" : "bubble.left.and.text.bubble.right",
                         L10n.text(place == .chat ? "chat.play.pictures" : "chat.play.talk"), action: talk)
                .accessibilityIdentifier(place == .chat ? "chat.pet.pictures" : "chat.pet.talk")
            headerButton("chevron.down", L10n.text("chat.pet.fold"), action: close)
                .accessibilityIdentifier("chat.pet.fold")
        }
    }

    private func headerButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 36, height: 36)
                .background(Color.primary.opacity(0.08), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(ChatPetPressStyle())
        .accessibilityLabel(label)
    }

    /// Her latest line in a speech bubble that grows up to a few lines, then scrolls; dots while she starts writing.
    private var message: some View {
        let text = line
        return Group {
            if sending && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ChatTypingIndicator(tint: tint, bare: true)
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollView {
                    ChatRichText(text: text, images: bot.images, tint: tint)
                        .padding(.horizontal, 14).padding(.vertical, 11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { lineHeight = $0 }
                }
                .defaultScrollAnchor(sending ? .bottom : .top)
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(max(lineHeight, 44), 210))
            }
        }
        .background(Color.primary.opacity(0.06), in: ChatPetBubbleShape(tail: .top))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("chat.pet.line")
    }

    /// What she is writing now, else her latest answer.
    private var line: String {
        if sending { return chat.display(chat.streaming?.text ?? "", bot: bot) }
        return chat.messages(thread).last(where: { $0.role == .assistant }).map { ChatPet.spoken($0, display: { chat.display($0, bot: bot) }) } ?? ""
    }

    /// The choices her latest answer offers, as under it in the conversation, until one is picked.
    private var offered: AnyView? {
        guard !sending, let answer = chat.messages(thread).last, answer.role == .assistant,
              let tool = answer.tools.last(where: { $0.name == ChatCapability.choices.rawValue && $0.result == nil }),
              let choices = ChatChoices(tool.input) else { return nil }
        return AnyView(
            ChatChoicesView(choices: choices, chosen: nil, enabled: !chat.closed, tint: tint) { option in
                chat.choose(option, tool: tool.id, in: answer.id, thread: thread)
            }
            .accessibilityIdentifier("chat.pet.choices")
        )
    }

    private func failureRow(_ failure: ChatError) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(failure.localizedDescription).font(.caption).foregroundStyle(.secondary).lineLimit(3)
            Spacer(minLength: 4)
            if failure.retryable {
                Button(L10n.text("Try Again")) { chat.retry(thread) }
                    .font(.caption.weight(.semibold)).buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small).tint(tint)
                    .disabled(sending)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// Without a detection model the window covers nothing: the download, then the censor turns on.
    private var modelRow: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "eye.slash.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.text("chat.censor.needsModels")).font(.caption).fixedSize(horizontal: false, vertical: true)
                if let progress = models.progressText {
                    Text(progress).font(.caption2).foregroundStyle(.secondary)
                } else if case .failed(let message) = models.phase {
                    Text(message).font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            if models.progressText == nil {
                Button(L10n.text("chat.censor.download")) { models.downloadAll(thenEnable: true) }
                    .font(.caption.weight(.semibold)).buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.small).tint(tint)
                    .disabled(models.isBusy)
                    .accessibilityIdentifier("chat.pet.download")
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .padding(10)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    /// Done or Skip was pressed: one of these goes with the result. Typing below works too.
    private func replies(_ finishing: ChatStore.FinishReplies) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.text(finishing.completed ? "chat.finish.prompt.done" : "chat.finish.prompt.skip"))
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(Array(finishing.replies.enumerated()), id: \.offset) { index, reply in
                Button { chat.answerFinish(reply, thread: thread) } label: {
                    HStack(spacing: 8) {
                        Text(reply).font(.subheadline.weight(.semibold)).multilineTextAlignment(.leading)
                        Spacer(minLength: 4)
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 19))
                    }
                    .foregroundStyle(tint)
                    .padding(.horizontal, 14).padding(.vertical, 11)
                    .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(tint.opacity(0.3)))
                    .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(ChatPetPressStyle())
                .disabled(chat.closed || sending)
                .accessibilityIdentifier("chat.pet.reply.\(index)")
            }
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.pet.replies")
    }

    /// Looks like a field; a tap brings the real one up over the keyboard, so a tall panel never hides it.
    private var field: some View {
        let session = ChatPetSession.shared
        return HStack(alignment: .bottom, spacing: 8) {
            Button { withAnimation(.spring(response: 0.32, dampingFraction: 0.9)) { session.composing = true } } label: {
                Text(session.draft.isEmpty ? L10n.text("chat.pet.say") : session.draft)
                    .foregroundStyle(session.draft.isEmpty ? .tertiary : .primary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 19, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 19, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(chat.closed)
            .accessibilityLabel(L10n.text("chat.pet.say"))
            .accessibilityValue(session.draft)
            .accessibilityIdentifier("chat.pet.field")
            Button { ChatPetComposer.send(session, chat: chat, thread: thread) } label: {
                ChatPetSendLabel(enabled: ChatPetComposer.canSend(session, chat: chat, thread: thread), tint: tint)
            }
            .buttonStyle(ChatPetPressStyle())
            .disabled(!ChatPetComposer.canSend(session, chat: chat, thread: thread))
            .accessibilityLabel(L10n.text("chat.pet.send"))
            .accessibilityIdentifier("chat.pet.send")
        }
    }

    /// Done or Skip stays here: the panel offers the answers, the one picked goes with the result, and her answer arrives here.
    private func finish(_ completed: Bool) {
        ChatPetSession.shared.composing = false
        withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) { chat.finishRun(completed: completed) }
    }
}

/// The task as it stands: its title, the time left or the count, a bar, and Done and Skip.
private struct ChatPetTaskCard: View {
    let run: ChatExerciseRun
    let tint: Color
    let finish: (Bool) -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let accent = run.goalReached ? Color.green : tint
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(L10n.text("chat.pet.task")).font(.caption2.weight(.heavy)).foregroundStyle(accent)
                    Text(run.exercise.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                }
                HStack(alignment: .center, spacing: 12) {
                    Text(run.isTime ? ChatExerciseText.clock(run.remaining(at: context.date)) : "\(run.count) / \(run.exercise.goal.value)")
                        .font(.system(size: 30, weight: .bold, design: .rounded)).monospacedDigit()
                        .contentTransition(.numericText(countsDown: run.isTime))
                        .foregroundStyle(run.paused ? .secondary : .primary)
                        .accessibilityIdentifier("chat.pet.timer")
                    if run.goalReached {
                        Image(systemName: "checkmark.seal.fill").font(.title3).foregroundStyle(.green)
                            .transition(.scale.combined(with: .opacity))
                            .accessibilityLabel(L10n.text("chat.pet.status.finished"))
                    }
                    Spacer(minLength: 4)
                    if run.isTime {
                        roundButton(run.paused ? "play.fill" : "pause.fill",
                                    L10n.text(run.paused ? "chat.exercise.resume" : "chat.exercise.pause")) { run.togglePause() }
                            .disabled(run.goalReached)
                            .opacity(run.goalReached ? 0.35 : 1)
                    } else {
                        roundButton("plus", L10n.text("Increase Count")) { run.adjust(1) }
                    }
                }
                ProgressView(value: ChatPetRing.progress(run, at: context.date)).tint(accent)
                    .animation(.linear(duration: 0.9), value: ChatPetRing.progress(run, at: context.date))
                HStack(spacing: 8) {
                    Button { finish(true) } label: {
                        Label(L10n.text("chat.exercise.done"), systemImage: "checkmark")
                            .font(.subheadline.weight(.bold)).foregroundStyle(.white)
                            .frame(maxWidth: .infinity).frame(height: 42)
                            .background(accent, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(ChatPetPressStyle())
                    .accessibilityIdentifier("chat.pet.done")
                    Button { finish(false) } label: {
                        Text(L10n.text("chat.exercise.skip")).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                            .padding(.horizontal, 18).frame(height: 42)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(ChatPetPressStyle())
                    .accessibilityIdentifier("chat.pet.skip")
                }
            }
            .padding(12)
            .background(accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .animation(.snappy, value: run.goalReached)
        }
    }

    private func roundButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .bold)).foregroundStyle(tint)
                .frame(width: 42, height: 42)
                .background(tint.opacity(0.16), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(ChatPetPressStyle())
        .accessibilityLabel(label)
    }
}

/// The ring around her portrait: how much of the task is done, green once the goal is reached.
private struct ChatPetRing: View {
    let run: ChatExerciseRun?
    let tint: Color

    static func progress(_ run: ChatExerciseRun, at date: Date) -> Double {
        if run.goalReached { return 1 }
        let goal = Double(max(1, run.exercise.goal.value))
        if run.isTime { return min(1, max(0, 1 - Double(run.remaining(at: date)) / goal)) }
        return min(1, Double(run.count) / goal)
    }

    var body: some View {
        if let run {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let accent = run.goalReached ? Color.green : tint
                let progress = Self.progress(run, at: context.date)
                ZStack {
                    Circle().fill(.ultraThinMaterial)
                    Circle().inset(by: 2.5).stroke(Color.primary.opacity(0.16), lineWidth: 5)
                    Circle().inset(by: 2.5)
                        .trim(from: 0, to: progress)
                        .stroke(accent, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 0.9), value: progress)
                }
            }
        } else {
            Circle().fill(.ultraThinMaterial).overlay(Circle().inset(by: 1.5).stroke(tint.opacity(0.75), lineWidth: 3))
        }
    }
}

/// Time left (or the count) on a small capsule under the portrait.
private struct ChatPetClock: View {
    let run: ChatExerciseRun
    let tint: Color

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 3) {
                if run.goalReached {
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy))
                } else if run.paused {
                    Image(systemName: "pause.fill").font(.system(size: 8, weight: .heavy))
                }
                Text(run.isTime ? ChatExerciseText.clock(run.remaining(at: context.date)) : "\(run.count)/\(run.exercise.goal.value)")
                    .font(.system(size: 11, weight: .bold, design: .rounded)).monospacedDigit()
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(run.goalReached ? Color.green : run.paused ? Color.gray : tint, in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.9), lineWidth: 1.5))
            .fixedSize()
        }
        .accessibilityHidden(true)
    }
}

/// Three dots on her portrait while she writes.
private struct ChatPetTyping: View {
    let tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.3)) { context in
            let step = Int(context.date.timeIntervalSinceReferenceDate / 0.3) % 3
            HStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { index in
                    Circle().fill(tint).frame(width: 5, height: 5).opacity(reduceMotion || index == step ? 1 : 0.35)
                }
            }
            .padding(.horizontal, 7).padding(.vertical, 6)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.35)))
        }
        .accessibilityHidden(true)
    }
}

/// A rounded bubble with a small tail: sideways towards her portrait, or up towards the panel's header.
private struct ChatPetBubbleShape: Shape {
    enum Tail { case leading, trailing, top }
    var tail: Tail

    func path(in rect: CGRect) -> Path {
        var path = Path(roundedRect: rect, cornerRadius: 16, style: .continuous)
        switch tail {
        case .top:
            let x = rect.minX + 26
            path.move(to: CGPoint(x: x - 7, y: rect.minY + 0.5))
            path.addLine(to: CGPoint(x: x, y: rect.minY - 6))
            path.addLine(to: CGPoint(x: x + 7, y: rect.minY + 0.5))
            path.closeSubpath()
        case .leading, .trailing:
            let edge = tail == .trailing ? rect.maxX : rect.minX
            let out: CGFloat = tail == .trailing ? 6 : -6
            let inside: CGFloat = tail == .trailing ? -0.5 : 0.5
            path.move(to: CGPoint(x: edge + inside, y: rect.midY - 7))
            path.addLine(to: CGPoint(x: edge + out, y: rect.midY))
            path.addLine(to: CGPoint(x: edge + inside, y: rect.midY + 7))
            path.closeSubpath()
        }
        return path
    }
}

/// Shrinks a little under the finger.
private struct ChatPetPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// Her face in a circle: the pose's close-up, or the pose cropped to her face. Her colour and initial until it arrives;
/// the last face stays while the next one loads, then cross-fades.
struct ChatPetPortrait: View {
    let bot: ChatBot
    let picture: (url: URL, closeUp: Bool)?
    let tint: Color
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Circle().fill(LinearGradient(colors: [tint.opacity(0.7), tint], startPoint: .topLeading, endPoint: .bottomTrailing))
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .id(image)
                        .transition(.opacity)
                } else {
                    Text(String(bot.name.text.prefix(1)))
                        .font(.system(size: proxy.size.width * 0.42, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipShape(Circle())
        }
        .task(id: picture?.url) {
            guard let picture, let face = await ChatPetFace.image(picture.url, closeUp: picture.closeUp) else { return }
            withAnimation(.easeInOut(duration: 0.3)) { image = face }
        }
        .accessibilityHidden(true)
    }
}

/// Her face from a pose. A close-up (`poses[].face`) is shown as it is; a full pose is cropped to a square around where a
/// standing figure's face is, the upper middle. Pictures come through `ChatPictureCache`; nothing is stored beyond this launch.
@MainActor
enum ChatPetFace {
    private static var cache: [URL: UIImage] = [:]

    /// The square kept from a full pose of this size: centred across, a little below the top, 38% of the width wide.
    nonisolated static func crop(_ size: CGSize) -> CGRect {
        let side = min(size.width * 0.38, size.height)
        let top = max(0, min(size.height * 0.06, size.height - side))
        return CGRect(x: (size.width - side) / 2, y: top, width: side, height: side)
    }

    static func image(_ url: URL, closeUp: Bool) async -> UIImage? {
        if !closeUp, let cut = cache[url] { return cut }
        guard let full = await ChatPictureCache.shared.image(url) else { return nil }
        if closeUp { return full }
        let rect = crop(full.size)
        let format = UIGraphicsImageRendererFormat()
        format.scale = full.scale
        format.opaque = true
        let cut = UIGraphicsImageRenderer(size: rect.size, format: format).image { _ in
            full.draw(at: CGPoint(x: -rect.minX, y: -rect.minY))
        }
        cache[url] = cut
        return cut
    }
}

/// The field over the keyboard: what she is told goes from here, and the keyboard folds once it is sent.
private struct ChatPetComposer: View {
    let thread: UUID
    let tint: Color
    @Environment(AppEnvironment.self) private var env
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var session = ChatPetSession.shared
        HStack(alignment: .bottom, spacing: 8) {
            TextField(L10n.text("chat.pet.say"), text: $session.draft, axis: .vertical)
                .lineLimit(1...5)
                .focused($focused)
                .submitLabel(.send)
                .onSubmit { Self.send(session, chat: env.chat, thread: thread) }
                .padding(.horizontal, 14).padding(.vertical, 8)
                // One line is as tall as the send button beside it.
                .frame(minHeight: Self.height)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: Self.height / 2, style: .continuous))
                .accessibilityIdentifier("chat.pet.composer")
            Button { Self.send(session, chat: env.chat, thread: thread) } label: {
                ChatPetSendLabel(enabled: Self.canSend(session, chat: env.chat, thread: thread), tint: tint, size: Self.height)
            }
            .buttonStyle(ChatPetPressStyle())
            .disabled(!Self.canSend(session, chat: env.chat, thread: thread))
            .accessibilityLabel(L10n.text("chat.pet.send"))
            .accessibilityIdentifier("chat.pet.composer.send")
        }
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(.white.opacity(0.16)))
        .shadow(color: .black.opacity(0.25), radius: 16, y: 6)
        .onAppear { focused = true }
        // The keyboard went down (a tap elsewhere, or the system): the field goes with it.
        .onChange(of: focused) { _, now in if !now { session.composing = false } }
    }

    static let height: CGFloat = 40

    @MainActor static func canSend(_ session: ChatPetSession, chat: ChatStore, thread: UUID) -> Bool {
        !chat.closed && !chat.isSending(thread) && !session.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @MainActor static func send(_ session: ChatPetSession, chat: ChatStore, thread: UUID) {
        guard canSend(session, chat: chat, thread: thread) else { return }
        let text = session.draft
        session.draft = ""
        session.composing = false
        chat.send(text, in: thread)
    }
}

private struct ChatPetSendLabel: View {
    let enabled: Bool
    let tint: Color
    var size: CGFloat = 37
    var body: some View {
        Image(systemName: "arrow.up").font(.system(size: 15, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(enabled ? AnyShapeStyle(tint) : AnyShapeStyle(Color.secondary.opacity(0.35)), in: Circle())
    }
}

/// Where the keyboard's top is on the screen, or nil while it is down.
@MainActor @Observable
private final class ChatPetKeyboard {
    var top: CGFloat?
    @ObservationIgnored nonisolated(unsafe) private var tokens: [NSObjectProtocol] = []

    init() {
        let center = NotificationCenter.default
        tokens.append(center.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { [weak self] note in
            guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            let screen = UIScreen.main.bounds.height
            MainActor.assumeIsolated { self?.top = frame.minY < screen - 1 ? frame.minY : nil }
        })
        tokens.append(center.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.top = nil }
        })
    }

    deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
}
