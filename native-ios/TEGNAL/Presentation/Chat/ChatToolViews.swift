import SwiftUI

/// A tool under an answer. A tool this app does not know, or whose input does not read, shows nothing.
struct ChatToolView: View {
    let chat: ChatStore
    let thread: UUID
    let message: ChatMessage
    let tool: ChatToolCall
    /// Only the latest answer's buttons act on the conversation.
    let latest: Bool
    let source: any BooruProviding
    let tint: Color
    var body: some View {
        switch tool.name {
        case ChatCapability.exercise.rawValue:
            if let exercise = ChatExercise(tool.input) {
                ChatExerciseMarker(exercise: exercise, tool: tool, messageID: message.id, thread: thread, chat: chat, source: source, tint: tint)
            }
        case ChatCapability.images.rawValue:
            if let images = ChatImages(tool.input) { ChatImagesStrip(images: images, chat: chat, source: source) }
        case ChatCapability.videos.rawValue:
            if let videos = ChatVideos(tool.input) { ChatVideosStrip(videos: videos, chat: chat, tint: tint) }
        case ChatCapability.censor.rawValue:
            if ChatCensor(tool.input) != nil { ChatCensorCard(chat: chat, thread: thread, messageID: message.id, tool: tool, tint: tint) }
        case ChatCapability.censorPreset.rawValue:
            if ChatCensorPreset(tool.input) != nil { ChatCensorCard(chat: chat, thread: thread, messageID: message.id, tool: tool, tint: tint) }
        case ChatCapability.censorLock.rawValue:
            if ChatCensorLock(tool.input) != nil { ChatCensorCard(chat: chat, thread: thread, messageID: message.id, tool: tool, tint: tint) }
        case ChatCapability.choices.rawValue:
            if let choices = ChatChoices(tool.input) {
                ChatChoicesView(choices: choices, chosen: tool.result, enabled: latest && !chat.isSending(thread) && !chat.closed, tint: tint) { option in
                    chat.choose(option, tool: tool.id, in: message.id, thread: thread)
                }
            }
        default: EmptyView()
        }
    }
}

// MARK: - choices

/// Replies offered under an answer, as chips that wrap.
struct ChatChoicesView: View {
    let choices: ChatChoices
    let chosen: String?
    let enabled: Bool
    let tint: Color
    let choose: (String) -> Void
    var body: some View {
        ChatFlowLayout(spacing: 8) {
            ForEach(Array(choices.options.enumerated()), id: \.offset) { index, option in
                ChatChip(text: option, selected: chosen == option, tint: tint) { choose(option) }
                    .disabled(!enabled)
                    .opacity(enabled || chosen == option ? 1 : 0.45)
                    .accessibilityIdentifier("chat.choice.\(index)")
            }
        }
    }
}

/// A reply button: tinted outline, filled once chosen.
struct ChatChip: View {
    let text: String
    var selected = false
    let tint: Color
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(text).font(.subheadline.weight(.semibold)).multilineTextAlignment(.leading)
                .padding(.horizontal, 14).padding(.vertical, 9)
                .foregroundStyle(selected ? Color.white : tint)
                .background(selected ? AnyShapeStyle(tint) : AnyShapeStyle(tint.opacity(0.12)), in: Capsule())
                .overlay(Capsule().strokeBorder(tint.opacity(selected ? 0 : 0.35), lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Lays children out in rows, wrapping to the width it is given.
struct ChatFlowLayout: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: proposal.width ?? width, height: height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.items {
                let size = subviews[index].sizeThatFits(.init(width: bounds.width, height: nil))
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: .init(width: min(size.width, bounds.width), height: size.height))
                x += min(size.width, bounds.width) + spacing
            }
            y += row.height + spacing
        }
    }
    private func arrange(width: CGFloat, subviews: Subviews) -> [(items: [Int], width: CGFloat, height: CGFloat)] {
        var rows: [(items: [Int], width: CGFloat, height: CGFloat)] = []
        var current: [Int] = [], x: CGFloat = 0, height: CGFloat = 0
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.init(width: width, height: nil))
            let w = min(size.width, width)
            if !current.isEmpty && x + spacing + w > width {
                rows.append((current, x, height)); current = []; x = 0; height = 0
            }
            x += (current.isEmpty ? 0 : spacing) + w
            height = max(height, size.height)
            current.append(index)
        }
        if !current.isEmpty { rows.append((current, x, height)) }
        return rows
    }
}

// MARK: - exercise

/// An exercise's light trace in the transcript: icon, title and its state (시작 전 · 진행 중 4:12 · 완료 · 건너뜀). The exercise
/// itself lives in the panel over the conversation; tapping the row raises it, or offers Do it again once finished.
struct ChatExerciseMarker: View {
    let exercise: ChatExercise
    let tool: ChatToolCall
    let messageID: UUID
    let thread: UUID
    let chat: ChatStore
    let source: any BooruProviding
    let tint: Color
    @Environment(BooruStore.self) private var booru
    @Environment(AppEnvironment.self) private var env

    private var running: ChatExerciseRun? { chat.run.flatMap { $0.toolID == tool.id ? $0 : nil } }
    private var finished: Bool { running == nil && (tool.outcome != nil || tool.result == "completed" || tool.result == "skipped") }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.body.weight(.semibold)).foregroundStyle(finished && tool.outcome?.completed == false ? .secondary : tint)
                .frame(width: 28, height: 28)
                .background(tint.opacity(0.12), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(exercise.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                state.font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer(minLength: 8)
            if finished {
                Button(L10n.text("chat.exercise.again")) {
                    chat.startExercise(exercise, tool: tool.id, in: messageID, thread: thread, booru: booru, source: source,
                                       videos: ChatVideoSupport.source(usable: env.chatVideoUsable))
                }
                    .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small).tint(tint)
                    .accessibilityIdentifier("chat.exercise.again")
            } else {
                Image(systemName: running?.resident == true ? "photo" : "chevron.up").font(.caption.weight(.bold)).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
        .overlay(Capsule().strokeBorder(tint.opacity(running == nil ? 0.15 : 0.5)))
        .contentShape(Capsule())
        .onTapGesture { if !finished { chat.showExercise(tool.id, in: messageID, thread: thread) } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(finished ? [] : .isButton)
        .accessibilityIdentifier("chat.exercise.marker")
    }

    private var symbol: String {
        if running != nil { return "timer" }
        if finished { return tool.outcome?.completed ?? (tool.result == "completed") ? "checkmark" : "forward.end" }
        return exercise.hasVideos && exercise.tags.isEmpty ? "play.rectangle" : "pencil.and.scribble"
    }

    @ViewBuilder private var state: some View {
        if let running {
            if running.isTime {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(L10n.text("chat.exercise.running", ChatExerciseText.clock(running.remaining(at: context.date))))
                }
            } else {
                Text(L10n.text("chat.exercise.running", L10n.text("chat.count.of", String(running.count), String(exercise.goal.value))))
            }
        } else if finished {
            Text(tool.outcome.map(ChatExerciseText.summary) ?? L10n.text(tool.result == "completed" ? "chat.exercise.doneShort" : "chat.exercise.skippedShort"))
        } else {
            Text(L10n.text("chat.exercise.proposed", ChatExerciseText.goal(exercise)))
        }
    }
}

/// The references an exercise with both kinds shows.
enum ChatReferenceKind: Hashable { case images, videos }

/// How far the exercise panel is pulled up.
enum ChatPanelDetent: Int, Comparable, CaseIterable {
    case peek, full
    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// The exercise, over the conversation as a panel with a grabber, pulled between three heights:
/// peek (title, goal and Start — or, running, the time left and pause) and full, which reaches the top safe area over the
/// navigation bar (the big clock or counter and its controls first, then the instruction and every reference picture,
/// Done and Skip, the first pictures) and large (all reference pictures, their source and tags). It stays at least at
/// peek while the exercise is proposed or running; the chat above stays usable.
struct ChatExercisePanel: View {
    let exercise: ChatExercise
    let toolID: UUID
    let messageID: UUID
    let thread: UUID
    let chat: ChatStore
    let source: any BooruProviding
    let tint: Color
    @Binding var detent: ChatPanelDetent
    /// The height from the input bar up to the top safe area: what full fills.
    let available: CGFloat
    @Environment(BooruStore.self) private var booru
    @Environment(AppEnvironment.self) private var env
    /// A reference video playing in video mode's player over the chat (§11.2).
    @State private var playingVideo: VideoItem?
    /// Which references show when the exercise has both (§11.2).
    @State private var referenceKind = ChatReferenceKind.images
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @GestureState private var drag: CGFloat = 0
    @State private var viewing: BooruPost?
    @State private var choosingSource = false
    @State private var editingTags = false
    @State private var failed: String?
    @ScaledMetric(relativeTo: .body) private var peekHeight = 80
    @ScaledMetric(relativeTo: .largeTitle) private var clockSize = 52

    private var run: ChatExerciseRun? { chat.run.flatMap { $0.toolID == toolID ? $0 : nil } }

    private func height(_ detent: ChatPanelDetent) -> CGFloat {
        switch detent {
        case .peek: return peekHeight
        case .full: return max(peekHeight + 120, available)
        }
    }

    var body: some View {
        let base = height(detent)
        let current = min(height(.full), max(height(.peek), base - drag))
        VStack(spacing: 0) {
            grabber
            header.padding(.horizontal, 16).padding(.bottom, 10)
            if current > peekHeight + 24 {
                Divider().opacity(0.5)
                ScrollView {
                    details.padding(16)
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .frame(height: current, alignment: .top)
        .frame(maxWidth: .infinity)
        .background {
            UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
                .shadow(color: .black.opacity(0.28), radius: 18, y: -2)
        }
        .overlay(alignment: .top) {
            UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24, style: .continuous)
                .strokeBorder(tint.opacity(run == nil ? 0.2 : 0.45), lineWidth: 1).frame(height: 40).mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom))
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: detent)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.exercise.panel")
        .appFullScreenCover(item: $viewing) { post in
            if let run { ChatExerciseViewer(post: post, run: run, chat: chat, tint: tint) }
        }
        .appFullScreenCover(item: $playingVideo) { item in
            if let run { ChatVideoPlayer(item: item, run: run, chat: chat, tint: tint) }
        }
        .appSheet(isPresented: $choosingSource) { if let run { ChatSourceSheet(run: run, chat: chat, tint: tint) } }
        .appSheet(isPresented: $editingTags) { if let run { ChatTagsSheet(run: run, tint: tint) } }
        .alert(L10n.text("Unable to Continue"), isPresented: Binding(get: { failed != nil }, set: { if !$0 { failed = nil } })) {
            Button(L10n.text("OK"), role: .cancel) {}
        } message: { Text(failed ?? "") }
    }

    /// The grabber: drag between heights, or tap to step up (and from the top back to peek).
    private var grabber: some View {
        Capsule().fill(Color(uiColor: .tertiaryLabel)).frame(width: 36, height: 5)
            .frame(maxWidth: .infinity).frame(height: 18)
            .contentShape(Rectangle())
            .gesture(dragGesture)
            .onTapGesture { detent = detent == .full ? .peek : .full }
            .accessibilityElement()
            .accessibilityLabel(L10n.text("chat.panel.handle"))
            .accessibilityValue(L10n.text(detent == .full ? "chat.panel.full" : "chat.panel.peek"))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: detent = .full
                case .decrement: detent = .peek
                @unknown default: break
                }
            }
            .accessibilityIdentifier("chat.panel.grabber")
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .updating($drag) { value, state, _ in state = value.translation.height }
            .onEnded { value in
                // Nearer resting height, with the flick's speed counted in.
                let target = height(detent) - value.predictedEndTranslation.height
                detent = abs(height(.full) - target) < abs(height(.peek) - target) ? .full : .peek
            }
    }


    // MARK: Header (always shown)

    @ViewBuilder private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(exercise.title).font(.headline).lineLimit(1)
                    .accessibilityIdentifier("chat.exercise.title")
                if let run {
                    if run.isTime {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(run.goalReached ? L10n.text("chat.exercise.goalReached") : L10n.text("chat.exercise.left", ChatExerciseText.duration(run.remaining(at: context.date))))
                        }
                        .font(.subheadline).foregroundStyle(run.goalReached ? tint : .secondary)
                    } else {
                        Text(L10n.text("chat.count.of", String(run.count), String(exercise.goal.value)))
                            .font(.subheadline).foregroundStyle(run.goalReached ? tint : .secondary)
                    }
                } else {
                    Label(ChatExerciseText.goal(exercise), systemImage: exercise.kind == .time ? "timer" : "square.stack")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if let run {
                if detent == .peek, run.isTime {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(ChatExerciseText.clock(run.remaining(at: context.date)))
                            .font(.title2.weight(.semibold)).monospacedDigit()
                            .foregroundStyle(run.paused ? .secondary : .primary)
                            .contentTransition(.numericText(countsDown: true))
                    }
                    .accessibilityHidden(true)
                }
                if run.isTime {
                    circle(run.paused ? "play.fill" : "pause.fill", label: run.paused ? "chat.exercise.resume" : "chat.exercise.pause", prominent: false) { run.togglePause() }
                        .disabled(run.goalReached)
                        .accessibilityIdentifier("chat.exercise.pause")
                } else {
                    circle("plus", label: "Increase Count", prominent: false) { run.adjust(1) }
                        .accessibilityIdentifier("chat.exercise.increment")
                }
                if detent == .peek {
                    circle("checkmark", label: "chat.exercise.done", prominent: true) { chat.finishRun(completed: true) }
                        .accessibilityIdentifier("chat.exercise.peekDone")
                }
            } else {
                Button(action: start) {
                    Label(L10n.text("chat.exercise.start"), systemImage: "play.fill").font(.headline).padding(.horizontal, 4)
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).tint(tint)
                .accessibilityIdentifier("chat.exercise.start")
                Button { chat.dismissExercise(toolID, thread: thread) } label: {
                    Image(systemName: "xmark").font(.footnote.weight(.bold)).foregroundStyle(.secondary).frame(width: 30, height: 30)
                        .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("chat.exercise.dismiss"))
                .accessibilityIdentifier("chat.exercise.dismiss")
            }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .gesture(dragGesture)
    }

    private func circle(_ symbol: String, label: String, prominent: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.body.weight(.bold)).frame(width: 30, height: 30)
        }
        .buttonStyle(prominent ? AnyPrimitiveButtonStyle(.borderedProminent) : AnyPrimitiveButtonStyle(.bordered))
        .buttonBorderShape(.circle).tint(tint)
        .accessibilityLabel(L10n.text(label))
    }

    // MARK: Details (full)

    @ViewBuilder private var details: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let run {
                // The clock and its controls first, where the thumb is; then what to draw and the pictures.
                meter(run)
                buttons(run)
                if !exercise.instruction.isEmpty {
                    Text(exercise.instruction).font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                if exercise.hasImages && exercise.hasVideos {
                    // Both kinds: one at a time, switched at the top, so neither long grid buries the other.
                    Picker(L10n.text("chat.references.kind"), selection: $referenceKind) {
                        Text(L10n.text("chat.references")).tag(ChatReferenceKind.images)
                        Text(L10n.text("chat.references.videos")).tag(ChatReferenceKind.videos)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("chat.exercise.referenceKind")
                    if referenceKind == .images { references(run, titled: false) } else { videoReferences(run, titled: false) }
                } else if exercise.hasVideos {
                    videoReferences(run)
                } else {
                    references(run)
                }
            } else {
                if !exercise.instruction.isEmpty {
                    Text(exercise.instruction).font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if !exercise.tags.isEmpty { ChatTagChips(tags: exercise.tags) }
                if exercise.hasVideos { ChatQueryChip(query: exercise.videoQuery) }
                if exercise.hasVideos && !env.chatVideoUsable { ChatVideoUnavailable() }
                Text(L10n.text(exercise.hasVideos ? (exercise.hasImages ? "chat.exercise.startHintBoth" : "chat.exercise.startHintVideo") : "chat.exercise.startHint"))
                    .font(.footnote).foregroundStyle(.tertiary)
            }
        }
    }

    private func meter(_ run: ChatExerciseRun) -> some View {
        VStack(spacing: 8) {
            if run.isTime {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let left = run.remaining(at: context.date)
                    VStack(spacing: 8) {
                        Text(ChatExerciseText.clock(left))
                            .font(.system(size: clockSize, weight: .semibold, design: .rounded)).monospacedDigit()
                            .contentTransition(.numericText(countsDown: true))
                            .foregroundStyle(run.paused ? .secondary : .primary)
                            .accessibilityLabel(L10n.text("chat.exercise.left", ChatExerciseText.duration(left)))
                            .accessibilityIdentifier("chat.exercise.clock")
                        ChatProgressBar(value: 1 - Double(left) / Double(max(1, exercise.goal.value)), tint: tint)
                    }
                }
            } else {
                HStack(spacing: 22) {
                    Button { run.adjust(-1) } label: { Image(systemName: "minus").font(.title2.weight(.semibold)).frame(width: 52, height: 52) }
                        .buttonStyle(.bordered).buttonBorderShape(.circle).tint(tint).disabled(run.count == 0)
                        .accessibilityLabel(L10n.text("Decrease Count"))
                    Text(L10n.text("chat.count.of", String(run.count), String(exercise.goal.value)))
                        .font(.system(size: clockSize * 0.75, weight: .semibold, design: .rounded)).monospacedDigit()
                        .contentTransition(.numericText())
                        .accessibilityIdentifier("chat.exercise.count")
                    Button { run.adjust(1) } label: { Image(systemName: "plus").font(.title2.weight(.semibold)).frame(width: 52, height: 52) }
                        .buttonStyle(.borderedProminent).buttonBorderShape(.circle).tint(tint)
                        .accessibilityLabel(L10n.text("Increase Count"))
                }
                ChatProgressBar(value: Double(run.count) / Double(max(1, exercise.goal.value)), tint: tint)
            }
            if run.paused { Text(L10n.text("chat.exercise.paused")).font(.subheadline).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity)
    }

    private func buttons(_ run: ChatExerciseRun) -> some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        return VStack(spacing: 4) {
            layout {
                if run.isTime && !run.goalReached {
                    Button { run.togglePause() } label: {
                        Label(L10n.text(run.paused ? "chat.exercise.resume" : "chat.exercise.pause"), systemImage: run.paused ? "play.fill" : "pause.fill")
                            .lineLimit(1).frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered).tint(tint)
                }
                Button { chat.finishRun(completed: true) } label: {
                    Label(L10n.text("chat.exercise.done"), systemImage: "checkmark").lineLimit(1).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent).tint(tint)
                .accessibilityIdentifier("chat.exercise.done")
            }
            .font(.headline).buttonBorderShape(.capsule)
            Button(L10n.text("chat.exercise.skip")) { chat.finishRun(completed: false) }
                .font(.subheadline).foregroundStyle(.secondary).buttonStyle(.borderless).frame(minHeight: 36)
                .accessibilityIdentifier("chat.exercise.skip")
        }
    }

    @ViewBuilder private func references(_ run: ChatExerciseRun, titled: Bool = true) -> some View {
        let posts = run.loader.visiblePosts
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if titled { Text(L10n.text("chat.references")).font(.subheadline.weight(.semibold)) }
                Spacer()
                Group {
                    Button { choosingSource = true } label: {
                        Label(sourceName(run), systemImage: run.place?.kind == "folder" ? "folder" : "server.rack").font(.footnote.weight(.semibold)).lineLimit(1)
                    }
                    .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small).tint(tint)
                    .accessibilityIdentifier("chat.exercise.source")
                }
            }
            Group {
                ChatTagChips(tags: run.tags) { editingTags = true }
                if run.tags != exercise.tags && !run.searching && !exercise.tags.isEmpty {
                    Text(L10n.text("chat.exercise.fewerTags", exercise.tags.joined(separator: " "))).font(.caption).foregroundStyle(.secondary)
                }
            }
            if run.searching {
                HStack { Spacer(); ProgressView(L10n.text("chat.exercise.finding")); Spacer() }.frame(minHeight: 100)
            } else if run.place?.servers.isEmpty ?? true {
                Text(L10n.text("chat.images.noServer")).font(.footnote).foregroundStyle(.secondary)
            } else if posts.isEmpty {
                Text(run.loader.error ?? L10n.text("chat.images.none")).font(.footnote).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96, maximum: 180), spacing: 6)], spacing: 6) {
                    ForEach(posts) { post in
                        ChatReferenceThumbnail(post: post) { viewing = post }
                            .onAppear { if post.id == posts.last?.id { Task { await run.loadMore() } } }
                    }
                }
                if run.loader.loading { ProgressView().frame(maxWidth: .infinity) }
            }
        }
    }

    /// §11.2: an exercise's reference videos: video mode's cards for its query. A card plays in video mode's player, with the
    /// exercise's pill on top; the clock keeps running.
    @ViewBuilder private func videoReferences(_ run: ChatExerciseRun, titled: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if titled { Text(L10n.text("chat.references.videos")).font(.subheadline.weight(.semibold)) }
            ChatQueryChip(query: exercise.videoQuery)
            if run.videoUnavailable {
                ChatVideoUnavailable()
            } else if run.searchingVideos {
                HStack { Spacer(); ProgressView(L10n.text("chat.exercise.finding")); Spacer() }.frame(minHeight: 100)
            } else if run.videos.isEmpty {
                Text(run.videoFailure ?? L10n.text("chat.videos.none")).font(.footnote).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 260), spacing: 10)], alignment: .leading, spacing: 14) {
                    ForEach(run.videos) { item in
                        ChatVideoCard(item: item) { playingVideo = item }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.exercise.videos")
    }

    private func sourceName(_ run: ChatExerciseRun) -> String {
        guard let place = run.place else { return L10n.text("Image Source") }
        if place.kind == "folder", let id = place.folderID, let folder = booru.folders().first(where: { $0.id == id }) { return L10n.folderName(folder.name) }
        if place.servers.count == 1 { return place.servers[0].displayName }
        return place.servers.isEmpty ? L10n.text("Image Source") : L10n.text("chat.references.servers", String(place.servers.count))
    }

    private func start() {
        chat.startExercise(exercise, tool: toolID, in: messageID, thread: thread, booru: booru, source: source,
                           videos: ChatVideoSupport.source(usable: env.chatVideoUsable))
        if chat.run == nil { failed = L10n.text("chat.error.upstream") }
        else { detent = .full }
    }
}

/// A button style chosen at run time.
struct AnyPrimitiveButtonStyle: PrimitiveButtonStyle {
    private let make: (Configuration) -> AnyView
    init<S: PrimitiveButtonStyle>(_ style: S) { make = { AnyView(style.makeBody(configuration: $0)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}

struct ChatProgressBar: View {
    let value: Double
    let tint: Color
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(tint.opacity(0.15))
                Capsule().fill(tint).frame(width: proxy.size.width * min(1, max(0, value)))
            }
        }
        .frame(height: 6)
        .animation(.linear(duration: 0.9), value: value)
        .accessibilityHidden(true)
    }
}

/// Search tags as quiet chips.
struct ChatTagChips: View {
    let tags: [String]
    var edit: (() -> Void)?
    var body: some View {
        ChatFlowLayout(spacing: 6) {
            ForEach(tags, id: \.self) { tag in
                Text(tag.replacingOccurrences(of: "_", with: " "))
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
            }
            if let edit {
                Button(action: edit) {
                    Image(systemName: "pencil").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("chat.tags.edit")).accessibilityIdentifier("chat.exercise.editTags")
            }
        }
        .accessibilityElement(children: .contain)
    }
}

struct ChatReferenceThumbnail: View {
    let post: BooruPost
    let open: () -> Void
    @Environment(BooruStore.self) private var booru
    var body: some View {
        if let server = booru.servers.first(where: { $0.id == post.serverID }) {
            Button(action: open) {
                BooruThumbnail(post: post, server: server)
                    .aspectRatio(0.78, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    // The thumbnail takes no touches itself.
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("chat.images.item", post.tags.prefix(3).joined(separator: ", ")))
        }
    }
}

/// The usual picture viewer, with the exercise as a small pill on top instead of the roulette's controls.
struct ChatExerciseViewer: View {
    let post: BooruPost
    let run: ChatExerciseRun
    let chat: ChatStore
    let tint: Color
    @Environment(BooruStore.self) private var booru
    var body: some View {
        if let server = booru.servers.first(where: { $0.id == post.serverID }), let place = run.place {
            BooruPostView(post: post, posts: run.loader.visiblePosts, server: server, source: place.feed, loadMore: {
                await run.loadMore()
                return BooruViewerBatch(posts: run.loader.visiblePosts, hasMore: run.loader.hasMore, failure: run.loader.error)
            }, challenge: run.controller, challengeControls: AnyView(ChatExercisePill(run: run, chat: chat, tint: tint)))
        }
    }
}

/// The running exercise over the picture viewer (§9.3): a small pill with the time or count left. A tap opens it in place
/// to pause or resume (or count one more), Done and Skip; a tap anywhere else, or a few quiet seconds, folds it again.
/// Folded, it never finishes the exercise.
struct ChatExercisePill: View {
    let run: ChatExerciseRun
    let chat: ChatStore
    let tint: Color
    /// Over video mode's player (§11.2) it sits in the middle of the top, clear of the player's own corner buttons.
    var centered = false
    /// From the top of the safe area; over the player sheet, below its grabber.
    var top: CGFloat = 20
    /// Opens the conversation, or, from the conversation, goes back to the pictures.
    var talk: (() -> Void)? = nil
    var talkSymbol = "bubble.left.fill"
    var talkLabel = ""
    /// Done and Skip. Absent, they finish the task and open the conversation.
    var onFinish: ((Bool) -> Void)? = nil
    /// Folded, the pill is only as wide as itself, so the rest of that edge still receives touches.
    var hugs = false
    @State private var open = false
    /// Goes up with every touch inside the open pill, restarting the wait before it folds.
    @State private var touched = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    var body: some View {
        ZStack(alignment: corner) {
            if open {
                // Anywhere else folds it; nothing underneath is touched by that tap.
                Color.black.opacity(0.001).ignoresSafeArea()
                    .onTapGesture { fold() }
                    .accessibilityHidden(true)
            }
            pill
                .padding(.horizontal, 14).padding(.top, top)
        }
        .frame(maxWidth: (open || !hugs) ? .infinity : nil, maxHeight: open ? .infinity : nil, alignment: corner)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: open)
        .task(id: open ? touched : -1) {
            // VoiceOver users fold it themselves.
            guard open, !voiceOver else { return }
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { fold() }
        }
        .tint(tint)
    }

    private var corner: Alignment { centered ? .top : .topTrailing }

    private var pill: some View {
        HStack(spacing: open ? 6 : 0) {
            Button { if open { fold() } else { open = true; touched += 1 } } label: {
                HStack(spacing: 6) {
                    Image(systemName: run.goalReached ? "checkmark.circle.fill" : run.paused ? "pause.circle.fill" : "timer")
                        .foregroundStyle(run.goalReached ? tint : .white.opacity(0.85))
                    reading
                }
                .font(.subheadline.weight(.semibold)).monospacedDigit()
                .padding(.horizontal, 12).frame(height: 36)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(run.exercise.title)
            .accessibilityValue(accessibilityReading)
            .accessibilityHint(L10n.text(open ? "chat.pill.fold" : "chat.pill.open"))
            .accessibilityIdentifier("chat.exercise.pill")
            if open {
                if let talk {
                    control(talkSymbol, talkLabel.isEmpty ? L10n.text("chat.play.talk") : talkLabel, talk)
                        .accessibilityIdentifier("chat.play.talk")
                }
                if run.isTime {
                    control(run.paused ? "play.fill" : "pause.fill", L10n.text(run.paused ? "chat.exercise.resume" : "chat.exercise.pause")) { run.togglePause() }
                        .disabled(run.goalReached)
                } else {
                    control("plus", L10n.text("Increase Count")) { run.adjust(1) }
                }
                Button { finish(true) } label: {
                    Label(L10n.text("chat.exercise.done"), systemImage: "checkmark").font(.subheadline.weight(.bold)).labelStyle(.titleAndIcon)
                        .padding(.horizontal, 12).frame(height: 32)
                        .foregroundStyle(.white).background(tint, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("chat.exercise.pillDone")
                Button { finish(false) } label: {
                    Text(L10n.text("chat.exercise.skip")).font(.subheadline.weight(.semibold)).foregroundStyle(.white.opacity(0.8))
                        .padding(.horizontal, 8).frame(height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("chat.exercise.pillSkip")
                .padding(.trailing, 4)
            }
        }
        .padding(2)
        .foregroundStyle(.white)
        .background(.ultraThinMaterial, in: Capsule())
        .background(Color.black.opacity(0.35), in: Capsule())
        .overlay(Capsule().strokeBorder(tint.opacity(run.goalReached ? 0.8 : 0.4)))
        .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
        .environment(\.colorScheme, .dark)
        .simultaneousGesture(TapGesture().onEnded { touched += 1 })
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var reading: some View {
        if run.isTime {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(ChatExerciseText.clock(run.remaining(at: context.date)))
                    .foregroundStyle(run.paused ? .white.opacity(0.6) : .white)
                    .contentTransition(.numericText(countsDown: true))
            }
        } else {
            Text(L10n.text("chat.count.of", String(run.count), String(run.exercise.goal.value)))
        }
    }

    private var accessibilityReading: String {
        run.isTime ? L10n.text("chat.exercise.left", ChatExerciseText.duration(run.remaining(at: Date())))
                   : L10n.text("chat.count.of", String(run.count), String(run.exercise.goal.value))
    }

    private func control(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.subheadline.weight(.bold)).frame(width: 32, height: 32)
                .background(Color.white.opacity(0.14), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func fold() { open = false }

    private func finish(_ completed: Bool) {
        if let onFinish { onFinish(completed) } else { chat.finishRun(completed: completed) }
    }
}

/// Where the pictures come from: servers or a saved folder (the user's own image settings still apply).
struct ChatSourceSheet: View {
    let run: ChatExerciseRun
    let chat: ChatStore
    let tint: Color
    @Environment(BooruStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var kind = "servers"
    @State private var serverIDs: [String] = []
    @State private var folderID: String?
    var body: some View {
        NavigationStack {
            Form {
                Picker(L10n.text("Image Source"), selection: $kind) {
                    Text(L10n.text("Servers")).tag("servers"); Text(L10n.text("Saved Folder")).tag("folder")
                }.pickerStyle(.segmented).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                if kind == "servers" {
                    Section {
                        ForEach(store.servers) { server in
                            Toggle(server.displayName, isOn: Binding(get: { serverIDs.contains(server.id) }, set: { on in
                                serverIDs.removeAll { $0 == server.id }; if on { serverIDs.append(server.id) }
                            }))
                        }
                    }
                } else {
                    Section {
                        Picker(L10n.text("Saved Folder"), selection: $folderID) {
                            Text(L10n.text("Choose a Folder")).tag(nil as String?)
                            ForEach(store.folders()) { Text(L10n.folderName($0.name)).tag(Optional($0.id)) }
                        }
                    }
                }
                Section { } footer: { Text(L10n.text("chat.references.sourceFooter")) }
            }
            .tint(tint)
            .navigationTitle(L10n.text("Image Source")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Done")) { run.use(source: kind, servers: serverIDs, folder: folderID, chat: chat); dismiss() }
                        .disabled(kind == "servers" ? serverIDs.isEmpty : folderID == nil)
                }
            }
            .onAppear {
                kind = run.place?.kind ?? "servers"
                serverIDs = run.place?.serverIDs ?? store.selectedServerIDs
                folderID = run.place?.folderID
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// The search tags, to change by hand: up to three, separated by spaces.
struct ChatTagsSheet: View {
    let run: ChatExerciseRun
    let tint: Color
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(L10n.text("chat.tags.placeholder"), text: $text)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("chat.tags.field")
                } footer: { Text(L10n.text("chat.tags.footer")) }
            }
            .tint(tint)
            .navigationTitle(L10n.text("chat.tags.title")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Done")) {
                        run.use(tags: text.split(whereSeparator: \.isWhitespace).map(String.init)); dismiss()
                    }
                }
            }
            .onAppear { text = run.tags.joined(separator: " ") }
        }
        .presentationDetents([.medium])
    }
}

/// Where an exercise's reference images come from: the image source last chosen for exercises, else the servers chosen in
/// image mode.
@MainActor
struct ChatImageSource {
    var kind: String
    var serverIDs: [String]
    var folderID: String?
    var servers: [BooruServer]
    var feed: any BooruProviding

    init(chat: ChatStore, store: BooruStore, source: any BooruProviding) {
        let state = chat.state
        if state.sourceKind == "folder", let folder = state.folderID, store.folders().contains(where: { $0.id == folder }) {
            kind = "folder"; folderID = folder; serverIDs = state.serverIDs
            servers = store.servers
            feed = ChallengeFolderSource(store: store, folderID: folder, source: source)
        } else {
            let all = store.servers
            let chosen = state.serverIDs.filter { id in all.contains { $0.id == id } }
            let ids = chosen.isEmpty ? store.selectedServerIDs : chosen
            kind = "servers"; folderID = nil
            serverIDs = ids
            servers = all.filter { ids.contains($0.id) }
            feed = source
        }
    }

    /// Searches `tags`, or with `fallback` fewer from the end when they find nothing (§4). Blocked tags and the rating
    /// filters apply exactly as in the image feed. The loader keeps its pages for More.
    func tags(for tags: [String], store: BooruStore, fallback: Bool = true) async -> (tags: [String], loader: BooruFeedLoader) {
        var chosenLoader = BooruFeedLoader()
        guard !servers.isEmpty else { return (tags, chosenLoader) }
        func search(_ attempt: [String]) async -> BooruFeedLoader {
            let loader = BooruFeedLoader()
            loader.setBlacklists(Dictionary(servers.map { ($0.id, store.filteringBlacklist(serverID: $0.id)) }, uniquingKeysWith: { a, _ in a }))
            loader.setExcludedPostIDs(store.confirmedGoldRestrictedIDs)
            await loader.load(servers: servers, source: feed, query: attempt.joined(separator: " "), reset: true,
                              onGoldRestricted: { store.recordGoldRestrictions(serverID: $0, postIDs: $1) })
            return loader
        }
        guard fallback else { return (tags, await search(tags)) }
        var first: BooruFeedLoader?
        let chosen = await ChatTags.firstWithResults(tags) { attempt in
            let loader = await search(attempt)
            if first == nil { first = loader }
            if !loader.visiblePosts.isEmpty { chosenLoader = loader; return true }
            return loader.errors.count == servers.count ? nil : false
        }
        // Nothing anywhere: the full tags' search, so its empty state or error shows.
        if chosenLoader.visiblePosts.isEmpty, let first { chosenLoader = first }
        return (chosen, chosenLoader)
    }
}

// MARK: - images

/// A few pictures for the bot's tags inside the conversation. Tapping one opens the usual picture viewer.
struct ChatImagesStrip: View {
    let images: ChatImages
    let chat: ChatStore
    let source: any BooruProviding
    @Environment(BooruStore.self) private var store
    @State private var posts: [BooruPost] = []
    @State private var feed: (any BooruProviding)?
    @State private var loaded = false
    @State private var selected: BooruPost?
    @ScaledMetric(relativeTo: .body) private var height = 128.0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !images.caption.isEmpty {
                Label(images.caption, systemImage: "photo.on.rectangle").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            }
            if !loaded {
                ProgressView().frame(maxWidth: .infinity, minHeight: height)
            } else if posts.isEmpty {
                Text(L10n.text(store.servers.isEmpty ? "chat.images.noServer" : "chat.images.none")).font(.footnote).foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(posts) { post in
                            ChatReferenceThumbnail(post: post) { selected = post }.frame(height: height)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        .accessibilityIdentifier("chat.images")
        .task(id: images.tags) {
            let place = ChatImageSource(chat: chat, store: store, source: source)
            let result = await place.tags(for: images.tags, store: store)
            posts = Array(result.loader.visiblePosts.prefix(12)); feed = place.feed; loaded = true
        }
        .appFullScreenCover(item: $selected) { post in
            if let server = store.servers.first(where: { $0.id == post.serverID }) {
                BooruPostView(post: post, posts: posts, server: server, source: feed ?? source)
            }
        }
    }
}


// MARK: - censor (§13)

/// What a `censor` tool changed: the censor as it is now, layer by layer, with Undo and the Censor settings. When
/// it was asked to turn on before any model was downloaded, the card offers the download and turns it on after.
struct ChatCensorCard: View {
    let chat: ChatStore
    let thread: UUID
    let messageID: UUID
    let tool: ChatToolCall
    let tint: Color
    @State private var settingsOpen = false
    private var state: CensorState { .shared }
    private var models: CensorModelStore { .shared }
    private var heading: String {
        if tool.name == ChatCapability.censorLock.rawValue {
            return L10n.text(ChatCensorLock(tool.input)?.lock == "off" ? "chat.censor.unlocked" : "chat.censor.locked")
        }
        if record?.undone == true { return L10n.text("chat.censor.undone") }
        return L10n.text(record == nil ? "chat.censor.title" : "chat.censor.changed")
    }
    private var record: ChatCensorRecord? { tool.censor }

    var body: some View {
        let settings = state.settings
        let record = tool.censor
        let layers = settings.layers
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "checkerboard.rectangle").foregroundStyle(tint)
                Text(heading)
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
                Text(L10n.text(settings.enabled ? "settings.value.on" : "settings.value.off"))
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background((settings.enabled ? Color.green : Color.secondary).opacity(0.18), in: Capsule())
                    .foregroundStyle(settings.enabled ? Color.green : Color.secondary)
            }
            Text(CensorStyle.selectionTitle(settings.selection) + (settings.isEdited(settings.selection) ? " · " + L10n.text("censor.edited") : ""))
                .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(layers) { layer in
                HStack(spacing: 10) {
                    Image(systemName: CensorStyle.symbol(layer.effect))
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 24, height: 24)
                        .background(CensorStyle.tint(layer.effect).gradient, in: RoundedRectangle(cornerRadius: 6))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(layer.displayTitle).font(.footnote.weight(.semibold))
                        Text(CensorStyle.summary(layer)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            if record?.needsModels == true && models.installed.isEmpty {
                Text(L10n.text("chat.censor.needsModels")).font(.footnote).foregroundStyle(.orange)
                Button {
                    models.downloadAll(thenEnable: true)
                } label: {
                    Label(L10n.text("chat.censor.download"), systemImage: "arrow.down.circle.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).tint(tint)
                .disabled(models.isBusy)
                .accessibilityIdentifier("chat.censor.download")
                if let progress = models.progressText { Text(progress).font(.caption).foregroundStyle(.secondary) }
                if case .failed(let message) = models.phase { Text(message).font(.caption).foregroundStyle(.secondary) }
            }
            HStack(spacing: 8) {
                if let record, !record.undone, record.before != nil, !state.locked {
                    Button(L10n.text("chat.censor.undo"), systemImage: "arrow.uturn.backward") {
                        chat.undoCensor(ChatCensorTool.undo(record), tool: tool.id, in: messageID, thread: thread)
                    }
                    .accessibilityIdentifier("chat.censor.undo")
                }
                Button(L10n.text("Censor"), systemImage: "slider.horizontal.3") { settingsOpen = true }
                    .accessibilityIdentifier("chat.censor.settings")
            }
            .buttonStyle(.bordered).controlSize(.small).tint(tint)
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityIdentifier("chat.censor.card")
        .sheet(isPresented: $settingsOpen) {
            NavigationStack {
                CensorSettingsView()
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { settingsOpen = false } } }
            }
        }
    }
}
