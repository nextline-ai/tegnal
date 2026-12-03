import AVKit
import SwiftUI

/// Puts the one shared video view where SwiftUI wants it.
struct VideoSurfaceHost: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .black
        container.clipsToBounds = true
        let surface = VideoPlayback.shared.surface
        surface.frame = container.bounds
        surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(surface)
        return container
    }
    func updateUIView(_ view: UIView, context: Context) {
        let surface = VideoPlayback.shared.surface
        if surface.superview !== view { surface.frame = view.bounds; view.addSubview(surface) }
    }
}

/// The time under a finger on the seek bar, with the picture of that moment.
private struct VideoScrubPreview: View {
    let seconds: Double
    let chapter: String?
    @State private var tile: UIImage?
    private var playback: VideoPlayback { .shared }

    var body: some View {
        VStack(spacing: 6) {
            if playback.hasPreviews {
                Color.black
                    .overlay { CensorVeiled(tile) { tile in if let tile { Image(uiImage: tile).resizable().scaledToFill() } } }
                    .frame(width: 176, height: 99)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.85), lineWidth: 1.5) }
                    .shadow(color: .black.opacity(0.5), radius: 10, y: 4)
            }
            VStack(spacing: 1) {
                Text(VideoFormat.duration(Int(seconds))).font(.system(size: 17, weight: .bold, design: .rounded)).monospacedDigit()
                if let chapter { Text(chapter).font(.caption.weight(.medium)).lineLimit(1) }
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.8), radius: 4)
        }
        // One picture covers a few seconds; ask again only when the finger reaches the next.
        .task(id: Int(seconds) / 4) {
            if let image = await playback.previewTile(at: seconds) { tile = image }
        }
        .accessibilityHidden(true)
    }
}

/// How much each part of the video is watched again, drawn as a low hill range over the seek bar.
private struct VideoHeatShape: Shape {
    let heat: [Double]
    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard heat.count > 1 else { return path }
        let step = rect.width / CGFloat(heat.count - 1)
        func point(_ index: Int) -> CGPoint {
            CGPoint(x: rect.minX + CGFloat(index) * step, y: rect.maxY - CGFloat(min(1, max(0, heat[index]))) * rect.height)
        }
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: point(0))
        for index in 1..<heat.count {
            let previous = point(index - 1), current = point(index)
            let middle = (previous.x + current.x) / 2
            path.addCurve(to: current, control1: CGPoint(x: middle, y: previous.y), control2: CGPoint(x: middle, y: current.y))
        }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// How the seek bar holds on to a Most Replayed moment (2026-11-30, owner): a finger that comes within `enter` points of a
/// peak's mark, not moving fast, lands exactly on it; it lets go once the finger is more than `leave` points away, so a
/// spot just beside a peak can still be reached by coming at it from the other side. Distances are on screen, not in time.
enum VideoSnap {
    static let enter: CGFloat = 8
    static let leave: CGFloat = 14
    /// Points per second; faster than this the finger is travelling, not looking for a moment.
    static let maxSpeed: CGFloat = 700

    /// The peak (an index into `peaks`, their x positions in points) the finger at `x` is held on, given the one it was held
    /// on (`current`) and how fast it moves.
    static func resolve(x: CGFloat, peaks: [CGFloat], current: Int?, speed: CGFloat) -> Int? {
        if let current, peaks.indices.contains(current), abs(x - peaks[current]) <= leave { return current }
        guard abs(speed) <= maxSpeed else { return nil }
        let nearest = peaks.indices.min { abs(x - peaks[$0]) < abs(x - peaks[$1]) }
        guard let nearest, abs(x - peaks[nearest]) <= enter else { return nil }
        return nearest
    }
}

/// The seek bar: what is played and loaded, the most-watched hills above it (full screen only), the uploader's marks and
/// the Most Replayed marks on it, and under a finger the picture of where it would go.
struct VideoScrubber: View {
    /// The moment under the finger while it is down; the controls show its picture.
    @Binding var scrub: Double?
    var showsHeat = true
    /// The Most Replayed moments to mark, in seconds; the player's own when left out.
    var moments: [Double]?
    private var playback: VideoPlayback { .shared }
    /// The moments that fall inside the playing video (a site's heat may run past a stream that ends sooner).
    private var peaks: [Double] {
        let duration = clock.duration
        return (moments ?? playback.peaks).filter { $0 >= 0 && (duration <= 0 || $0 <= duration) }
    }
    private var clock: VideoClock { playback.clock }
    @State private var lastSeek = Date.distantPast
    @State private var notch = 0
    /// The Most Replayed moment the finger is held on, and a count that goes up each time it catches one (for the tap felt).
    @State private var snapped: Int?
    @State private var caught = 0

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let duration = max(clock.duration, 1)
            let fraction = CGFloat(min(1, max(0, (scrub ?? clock.time) / duration)))
            let dragging = scrub != nil
            let track: CGFloat = dragging ? 7 : 4
            ZStack(alignment: .bottomLeading) {
                if showsHeat, let heat = playback.detail?.heat, heat.count > 1 {
                    let shape = VideoHeatShape(heat: heat)
                    ZStack(alignment: .leading) {
                        shape.fill(.white.opacity(0.22))
                        shape.fill(VideoStyle.accent.opacity(0.75)).mask(alignment: .leading) { Rectangle().frame(width: width * fraction) }
                    }
                    .frame(height: dragging ? 30 : 18)
                    .padding(.bottom, 13 + track / 2 + 3)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.28))
                    Capsule().fill(.white.opacity(0.4)).frame(width: width * CGFloat(min(1, max(0, clock.buffered / duration))))
                    Capsule().fill(VideoStyle.accent).frame(width: width * fraction)
                    ForEach(playback.detail?.chapters ?? []) { chapter in
                        // A gap in the bar where the uploader marked a moment.
                        Rectangle().fill(.black.opacity(0.7)).frame(width: 2)
                            .offset(x: width * CGFloat(Double(chapter.start) / duration) - 1)
                    }
                }
                .frame(height: track)
                .padding(.bottom, 13 - track / 2)
                // The Most Replayed moments: a small dot on the bar at each, the one the finger holds a little larger.
                ForEach(Array(peaks.enumerated()), id: \.offset) { index, peak in
                    let side: CGFloat = snapped == index ? 8 : 5
                    Circle().fill(.white).frame(width: side, height: side)
                        .overlay { Circle().strokeBorder(.black.opacity(0.35), lineWidth: 1) }
                        .offset(x: width * CGFloat(min(1, max(0, peak / duration))) - side / 2)
                        .padding(.bottom, 13 - side / 2)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                Circle().fill(.white)
                    .frame(width: dragging ? 20 : 13, height: dragging ? 20 : 13)
                    .shadow(color: .black.opacity(0.4), radius: 3)
                    .offset(x: width * fraction - (dragging ? 10 : 6.5))
                    .padding(.bottom, 13 - (dragging ? 10 : 6.5))
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let x = min(width, max(0, value.location.x))
                    let peaks = self.peaks
                    let marks = peaks.map { width * CGFloat(min(1, max(0, $0 / duration))) }
                    let held = VideoSnap.resolve(x: x, peaks: marks, current: snapped, speed: value.velocity.width)
                    if let held, held != snapped { caught += 1 }
                    snapped = held
                    let target = held.map { peaks[$0] } ?? Double(x / max(1, width)) * duration
                    playback.isScrubbing = true
                    scrub = target
                    notch = mark(at: target)
                    // The picture follows the finger, a few times a second; the exact frame comes when it lifts.
                    if Date().timeIntervalSince(lastSeek) > 0.12 { lastSeek = Date(); playback.seek(to: target, precise: false) }
                }
                .onEnded { _ in
                    if let scrub { playback.seek(to: scrub) }
                    scrub = nil
                    snapped = nil
                    playback.isScrubbing = false
                })
            .animation(.snappy(duration: 0.18), value: dragging)
        }
        // Without the hills (the inline player) the bar needs only its own touch band, so the row above it sits lower.
        .frame(height: showsHeat ? 52 : 34)
        .sensoryFeedback(.selection, trigger: notch)
        .sensoryFeedback(.impact(weight: .light), trigger: caught)
        .accessibilityElement()
        .accessibilityLabel(L10n.text("Position"))
        .accessibilityValue(L10n.text("%1$@ of %2$@", VideoFormat.duration(Int(clock.time)), VideoFormat.duration(Int(clock.duration))))
        .accessibilityAdjustableAction { direction in
            playback.skip(by: direction == .increment ? Double(VideoPreferences.skipSeconds) : -Double(VideoPreferences.skipSeconds))
        }
        .accessibilityIdentifier("video.scrubber")
    }

    /// Which of the uploader's marked stretches a moment falls in, so a finger feels each mark it crosses. (A Most Replayed
    /// moment is felt when the bar catches it.)
    private func mark(at seconds: Double) -> Int {
        (playback.detail?.chapters ?? []).filter { Double($0.start) <= seconds }.count
    }
}

private struct VideoTimeLabel: View {
    var scrub: Double?
    private var clock: VideoClock { VideoPlayback.shared.clock }
    var body: some View {
        (Text(VideoFormat.duration(Int(scrub ?? clock.time))).foregroundStyle(.white)
            + Text(" / " + VideoFormat.duration(Int(clock.duration))).foregroundStyle(.white.opacity(0.65)))
            .font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
    }
}

/// A hairline of progress along the picture's bottom edge while the controls are away.
private struct VideoProgressLine: View {
    private var clock: VideoClock { VideoPlayback.shared.clock }
    var body: some View {
        GeometryReader { proxy in
            Rectangle().fill(VideoStyle.accent).frame(width: proxy.size.width * clock.fraction)
        }
        .frame(height: 2.5)
        .background(.white.opacity(0.2))
        .allowsHitTesting(false)
    }
}

/// Counts down to the next video once this one ends.
private struct VideoEndCard: View {
    let next: VideoItem?
    let cancelled: Bool
    let cancel: () -> Void
    @State private var progress = 0.0
    private var playback: VideoPlayback { .shared }
    private static let wait = 6.0

    var body: some View {
        let counts = next != nil && VideoPreferences.autoplaysNext && !cancelled
        VStack(spacing: 14) {
            if let next {
                HStack(spacing: 12) {
                    Color.black.aspectRatio(16 / 9, contentMode: .fit).overlay { VideoThumbnail(item: next) }
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous)).frame(width: 128)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(next.title).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(2)
                        Text(VideoText.byline(next)).font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }.frame(maxWidth: 380)
            }
            HStack(spacing: 12) {
                Button { playback.play() } label: {
                    Image(systemName: "arrow.counterclockwise").font(.system(size: 16, weight: .semibold))
                        .frame(width: 40, height: 40).foregroundStyle(.white).background(.white.opacity(0.18), in: Circle())
                }.accessibilityLabel(L10n.text("video.replay")).accessibilityIdentifier("video.replay")
                if next != nil {
                    Button { playback.playNext() } label: {
                        HStack(spacing: 8) {
                            if counts {
                                ZStack {
                                    Circle().stroke(.black.opacity(0.2), lineWidth: 2.5)
                                    Circle().trim(from: 0, to: progress).stroke(.black, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
                                }.frame(width: 16, height: 16)
                            } else { Image(systemName: "forward.end.fill") }
                            Text(L10n.text("Play Next")).font(.subheadline.weight(.semibold))
                        }
                        .padding(.horizontal, 16).frame(height: 40).foregroundStyle(.black).background(.white, in: Capsule())
                    }.accessibilityIdentifier("video.playNext")
                    if counts {
                        Button(L10n.text("Cancel"), action: cancel).font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.85))
                    }
                }
            }
            .buttonStyle(VideoPressStyle())
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.72))
        .task(id: counts) {
            guard counts else { progress = 0; return }
            withAnimation(.linear(duration: Self.wait)) { progress = 1 }
            try? await Task.sleep(for: .seconds(Self.wait))
            if !Task.isCancelled { playback.playNext() }
        }
    }
}

/// Everything drawn over the playing picture, and every gesture on it.
///
/// A tap shows or hides the controls. A double tap on a side skips. Holding plays at double speed
/// for as long as the finger stays. A sideways drag anywhere scrubs, with the picture of the moment
/// it would land on. A drag down puts the player away, which the overlay follows through `onPull`.
struct VideoControls: View {
    let immersive: Bool
    /// The top edge kept clear of the status bar or a notch, per side.
    var insets = EdgeInsets()
    let toggleImmersive: () -> Void
    /// A downward drag, in points, and whether the finger lifted (with its speed).
    let onPull: (CGFloat, _ ended: Bool, _ velocity: CGFloat) -> Void
    @State private var visible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var scrub: Double?
    @State private var panOrigin: Double?
    @State private var axis: Axis?
    @State private var skipped: (amount: Int, id: Int)?
    @State private var skipTask: Task<Void, Never>?
    @State private var holding = false
    @State private var rateBeforeHold: Float = 1
    @State private var endCancelled = false
    @State private var resumeNotice: Double?
    @GestureState private var pressed = false
    private var playback: VideoPlayback { .shared }

    private var chapterTitle: String? {
        guard let scrub else { return nil }
        return playback.detail?.chapters.last { Double($0.start) <= scrub }?.title
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                gestureLayer(size)
                if playback.phase == .loading || (playback.isBuffering && playback.isPlaying && scrub == nil) {
                    ProgressView().controlSize(.large).tint(.white).allowsHitTesting(false)
                }
                if case .failed(let error) = playback.phase { failure(error).simultaneousGesture(pullGesture) }
                else if playback.ended, scrub == nil {
                    VideoEndCard(next: playback.upNext, cancelled: endCancelled) { endCancelled = true }.simultaneousGesture(pullGesture)
                } else {
                    chrome(size)
                }
                if let scrub {
                    VideoScrubPreview(seconds: scrub, chapter: chapterTitle)
                        .frame(maxHeight: .infinity, alignment: .center)
                        .offset(y: playback.hasPreviews ? -10 : 0)
                        .allowsHitTesting(false).transition(.opacity.combined(with: .scale(scale: 0.92)))
                }
                if let skipped { skipFlash(skipped.amount, size: size) }
                if holding { speedPill }
                if let resumeNotice, !playback.ended { resumeToast(resumeNotice) }
            }
        }
        .onChange(of: playback.isPlaying) { _, playing in playing ? scheduleHide() : show() }
        .onChange(of: playback.item?.id) { _, _ in endCancelled = false; show() }
        .onChange(of: playback.ended) { _, ended in if !ended { endCancelled = false } }
        .onChange(of: playback.resumedFrom) { _, value in announceResume(value) }
        .onAppear { scheduleHide(); announceResume(playback.resumedFrom) }
        .animation(.easeOut(duration: 0.2), value: visible)
        .animation(.snappy(duration: 0.2), value: scrub != nil)
        .animation(.snappy(duration: 0.2), value: holding)
    }

    // MARK: Gestures

    private func gestureLayer(_ size: CGSize) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture(count: 2).onEnded { value in
                if value.location.x < size.width * 0.36 { skip(-VideoPreferences.skipSeconds) }
                else if value.location.x > size.width * 0.64 { skip(VideoPreferences.skipSeconds) }
                else { playback.togglePlay() }
            }.exclusively(before: SpatialTapGesture().onEnded { _ in visible ? hide() : show() }))
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.4).sequenced(before: DragGesture(minimumDistance: 0))
                .updating($pressed) { value, state, _ in if case .second(true, _) = value { state = true } })
            // Measured on the screen: the picture moves and shrinks under the finger while it is pulled down, and a translation
            // measured in its own moving frame would feed back into the pull and flicker.
            .simultaneousGesture(DragGesture(minimumDistance: 14, coordinateSpace: .global)
                .onChanged { value in
                    guard !holding else { return }
                    if axis == nil { axis = abs(value.translation.width) > abs(value.translation.height) ? .horizontal : .vertical }
                    if axis == .horizontal {
                        guard playback.phase == .ready else { return }
                        if panOrigin == nil { panOrigin = playback.clock.time; playback.isScrubbing = true }
                        // The whole width moves a minute and a half, or the whole video when it is shorter.
                        let span = min(max(playback.clock.duration, 1), 90)
                        scrub = min(max(0, (panOrigin ?? 0) + Double(value.translation.width / max(1, size.width)) * span), playback.clock.duration)
                    } else if value.translation.height > 0 || !immersive {
                        onPull(value.translation.height, false, 0)
                    }
                }
                .onEnded { value in
                    if axis == .horizontal, let scrub { playback.seek(to: scrub) }
                    else if axis == .vertical { onPull(value.translation.height, true, value.predictedEndTranslation.height - value.translation.height) }
                    scrub = nil; panOrigin = nil; axis = nil
                    playback.isScrubbing = false
                })
            .simultaneousGesture(MagnifyGesture().onEnded { value in
                guard immersive else { return }
                if value.magnification > 1.12 { playback.fills = true } else if value.magnification < 0.9 { playback.fills = false }
            })
            .onChange(of: pressed) { _, down in
                // Held: double speed until the finger lifts.
                if down, playback.isPlaying, playback.phase == .ready, axis == nil {
                    rateBeforeHold = playback.rate
                    playback.rate = 2
                    holding = true
                } else if holding {
                    playback.rate = rateBeforeHold
                    holding = false
                }
            }
            .sensoryFeedback(.impact(weight: .medium), trigger: holding)
            .accessibilityHidden(true)
    }

    /// The cards that cover the picture (the end, a failure) can still be pulled down with it.
    private var pullGesture: some Gesture {
        DragGesture(minimumDistance: 14, coordinateSpace: .global)
            .onChanged { value in if value.translation.height > 0, !immersive { onPull(value.translation.height, false, 0) } }
            .onEnded { value in onPull(value.translation.height, true, value.predictedEndTranslation.height - value.translation.height) }
    }

    private func skip(_ seconds: Int) {
        playback.skip(by: Double(seconds))
        // Taps in a row add up on screen: 10, 20, 30.
        let total = (skipped.map { $0.amount.signum() == seconds.signum() ? $0.amount : 0 } ?? 0) + seconds
        withAnimation(.snappy(duration: 0.18)) { skipped = (total, (skipped?.id ?? 0) + 1) }
        skipTask?.cancel()
        skipTask = Task {
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { skipped = nil }
        }
    }

    private func skipFlash(_ amount: Int, size: CGSize) -> some View {
        VStack(spacing: 4) {
            Image(systemName: amount < 0 ? "backward.fill" : "forward.fill").font(.title2)
                .symbolEffect(.bounce, value: amount)
            Text(L10n.text("%@ seconds", String(abs(amount)))).font(.footnote.weight(.semibold)).monospacedDigit()
        }
        .foregroundStyle(.white)
        .frame(width: size.width * 0.36, height: size.height)
        .background {
            // A soft arc from the side that was tapped.
            Ellipse().fill(.white.opacity(0.14)).frame(width: size.width * 0.6, height: size.height * 1.5)
                .offset(x: amount < 0 ? -size.width * 0.14 : size.width * 0.14)
        }
        .clipped()
        .frame(maxWidth: .infinity, alignment: amount < 0 ? .leading : .trailing)
        .allowsHitTesting(false)
        .transition(.opacity)
        .sensoryFeedback(.impact(weight: .light), trigger: amount)
    }

    private var speedPill: some View {
        HStack(spacing: 6) {
            Text("2×").font(.system(size: 15, weight: .bold, design: .rounded))
            Image(systemName: "forward.fill").font(.footnote).symbolEffect(.variableColor.iterative, options: .repeating)
        }
        .foregroundStyle(.white).padding(.horizontal, 14).frame(height: 34)
        .background(.black.opacity(0.6), in: Capsule())
        .frame(maxHeight: .infinity, alignment: .top).padding(.top, insets.top + 12)
        .allowsHitTesting(false).transition(.opacity.combined(with: .move(edge: .top)))
    }

    // MARK: Showing and hiding

    private func show() { visible = true; scheduleHide() }
    private func hide() { hideTask?.cancel(); visible = false }
    private func scheduleHide() {
        hideTask?.cancel()
        guard playback.isPlaying else { return }
        hideTask = Task {
            try? await Task.sleep(for: .seconds(3.2))
            // VoiceOver and Switch Control move through the controls one at a time, and Voice Control needs them in sight to name
            // them: with either running, or with Keep Controls Visible on, they stay.
            guard !Task.isCancelled, playback.isPlaying, scrub == nil, !UIAccessibility.isVoiceOverRunning,
                  !UIAccessibility.isSwitchControlRunning, !VideoPreferences.keepsControls else { return }
            visible = false
        }
    }

    private func announceResume(_ position: Double?) {
        guard let position, position > 0 else { return }
        withAnimation(.snappy) { resumeNotice = position }
        AccessibilityNotification.Announcement(L10n.text("Resumed at %@", VideoFormat.duration(Int(position)))).post()
        Task {
            try? await Task.sleep(for: .seconds(5))
            withAnimation(.easeOut) { if resumeNotice == position { resumeNotice = nil } }
        }
    }

    private func resumeToast(_ position: Double) -> some View {
        HStack(spacing: 10) {
            Text(L10n.text("Resumed at %@", VideoFormat.duration(Int(position)))).font(.footnote.weight(.medium)).foregroundStyle(.white)
            Button(L10n.text("Start Over")) {
                playback.seek(to: 0)
                withAnimation(.easeOut) { resumeNotice = nil }
            }
            .font(.footnote.weight(.bold)).foregroundStyle(VideoStyle.accent)
            .accessibilityIdentifier("video.startOver")
        }
        .padding(.horizontal, 14).frame(minHeight: 36)
        .background(.black.opacity(0.7), in: Capsule())
        .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, visible ? 74 : 16)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    // MARK: Chrome

    private func chrome(_ size: CGSize) -> some View {
        ZStack {
            if visible {
                // One even veil, so the three controls and the bar read on any picture.
                LinearGradient(stops: [.init(color: .black.opacity(0.5), location: 0), .init(color: .black.opacity(0.28), location: 0.35),
                                       .init(color: .black.opacity(0.28), location: 0.6), .init(color: .black.opacity(0.62), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                    .allowsHitTesting(false)
                VStack(spacing: 0) {
                    topRow
                    Spacer(minLength: 0)
                    bottomRows
                }
                .padding(.top, insets.top).padding(.bottom, insets.bottom)
                .padding(.leading, insets.leading).padding(.trailing, insets.trailing)
                if scrub == nil { transport }
            } else {
                if playback.isMuted { mutedChip }
                if !immersive { VideoProgressLine().frame(maxHeight: .infinity, alignment: .bottom) }
            }
        }
        .transition(.opacity)
    }

    private func icon(_ name: String, size: CGFloat = 18) -> some View {
        Image(systemName: name).font(.system(size: size, weight: .semibold)).foregroundStyle(.white)
            .frame(width: 44, height: 44).contentShape(Rectangle())
    }

    private var topRow: some View {
        HStack(spacing: 2) {
            Button { immersive ? toggleImmersive() : playback.minimize() } label: { icon("chevron.down", size: 20) }
                .accessibilityLabel(L10n.text(immersive ? "Exit Full Screen" : "Minimize Player"))
                .accessibilityIdentifier("video.minimize")
            if immersive, let item = playback.item {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                    if let name = item.uploader?.name { Text(name).font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1) }
                }
            }
            Spacer(minLength: 8)
            if !playback.peaks.isEmpty {
                // Straight to the next of the moments people watch again.
                Button { playback.jumpToNextPeak(); show() } label: { icon("sparkles") }
                    .accessibilityLabel(L10n.text("Jump to Most Replayed"))
                    .accessibilityIdentifier("video.highlight")
            }
            VideoOptionsMenu { icon("ellipsis") }
                .simultaneousGesture(TapGesture().onEnded { hideTask?.cancel() })
        }
        .padding(.horizontal, 6).padding(.top, 2)
    }

    /// A round button over the picture: a larger glyph on a soft disc (the end card's material), 44 points to touch.
    private func roundIcon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
            .frame(width: 40, height: 40)
            .background(.white.opacity(0.18), in: Circle())
            .frame(width: 44, height: 44).contentShape(Circle())
    }

    /// Three controls, no more: the previous video, play or pause, the next video (2026-11-30, owner: skipping is a double tap
    /// on either side). A side with nowhere to go is dimmed and does nothing.
    private var transport: some View {
        HStack(spacing: 44) {
            Button { playback.playPrevious(); show() } label: { icon("backward.end.fill", size: 26) }
                .disabled(playback.trail.isEmpty)
                .opacity(playback.trail.isEmpty ? 0.35 : 1)
                .accessibilityLabel(L10n.text("Previous Video"))
                .accessibilityIdentifier("video.previous")
            Button { playback.togglePlay() } label: {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 38, weight: .bold)).foregroundStyle(.white)
                    .contentTransition(.symbolEffect(.replace.downUp))
                    .frame(width: 72, height: 72).contentShape(Circle())
            }
            .opacity(playback.phase == .loading ? 0 : 1)
            .accessibilityLabel(L10n.text(playback.isPlaying ? "Pause" : "video.play"))
            .accessibilityIdentifier("video.playPause")
            Button { playback.playNext(); show() } label: { icon("forward.end.fill", size: 26) }
                .disabled(playback.upNext == nil)
                .opacity(playback.upNext == nil ? 0.35 : 1)
                .accessibilityLabel(L10n.text("Next Video"))
                .accessibilityIdentifier("video.next")
        }
        .shadow(color: .black.opacity(0.35), radius: 8)
        .buttonStyle(VideoPressStyle(scale: 0.88))
    }

    private var bottomRows: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                VideoTimeLabel(scrub: scrub).padding(.leading, 8)
                if playback.rate != 1, !holding {
                    Text(String(format: "%g×", playback.rate)).font(.system(size: 11, weight: .bold, design: .rounded)).foregroundStyle(.black)
                        .padding(.horizontal, 5).padding(.vertical, 2).background(VideoStyle.accent, in: RoundedRectangle(cornerRadius: 4))
                }
                Spacer()
                Button { playback.isMuted.toggle(); show() } label: { roundIcon(playback.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill") }
                    .accessibilityLabel(L10n.text(playback.isMuted ? "Turn Sound On" : "Turn Sound Off"))
                    .accessibilityIdentifier("video.mute")
                Button(action: toggleImmersive) { roundIcon(immersive ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") }
                    .accessibilityLabel(L10n.text(immersive ? "Exit Full Screen" : "Full Screen"))
                    .accessibilityIdentifier("video.fullScreen")
            }
            .buttonStyle(VideoPressStyle(scale: 0.9))
            .padding(.trailing, 6)
            .frame(height: 44)
            // The inline player draws no hills (2026-11-30, owner), so its bar is shorter and this row sits just above it.
            VideoScrubber(scrub: $scrub, showsHeat: immersive).padding(.horizontal, 14)
                .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in hideTask?.cancel() }.onEnded { _ in scheduleHide() })
        }
        .padding(.horizontal, 2).padding(.bottom, immersive ? 6 : 0)
    }

    private var mutedChip: some View {
        Button { playback.isMuted = false } label: {
            HStack(spacing: 6) {
                Image(systemName: "speaker.slash.fill").font(.caption.weight(.bold))
                Text(L10n.text("Tap for Sound")).font(.caption.weight(.semibold))
            }
            .foregroundStyle(.white).padding(.horizontal, 11).frame(height: 30)
            .background(.black.opacity(0.6), in: Capsule())
        }
        .buttonStyle(VideoPressStyle())
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.leading, insets.leading + 10).padding(.top, insets.top + 10)
        .accessibilityIdentifier("video.unmute")
    }

    private func failure(_ error: VideoError) -> some View {
        let message = VideoText.message(error)
        return VStack(spacing: 10) {
            Image(systemName: message.symbol).font(.title).foregroundStyle(.white.opacity(0.8))
            Text(message.title).font(.headline).foregroundStyle(.white)
            Text(message.detail).font(.footnote).foregroundStyle(.white.opacity(0.75)).multilineTextAlignment(.center).frame(maxWidth: 360)
            HStack(spacing: 12) {
                Button { playback.minimize() } label: {
                    Text(L10n.text("Close")).font(.subheadline.weight(.semibold)).padding(.horizontal, 18).frame(minHeight: 38)
                        .foregroundStyle(.white).background(.white.opacity(0.18), in: Capsule())
                }
                Button { playback.retry() } label: {
                    Text(L10n.text("Try Again")).font(.subheadline.weight(.semibold)).padding(.horizontal, 18).frame(minHeight: 38)
                        .foregroundStyle(.black).background(.white, in: Capsule())
                }.accessibilityIdentifier("video.player.retry")
            }.padding(.top, 4)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.8))
        .accessibilityIdentifier("video.player.failure")
    }
}

/// Speed, picture size, repeat, fill and the sleep timer.
struct VideoOptionsMenu<Label: View>: View {
    @ViewBuilder var label: () -> Label
    private var playback: VideoPlayback { .shared }

    var body: some View {
        Menu {
            Section {
                Menu {
                    Picker(L10n.text("Speed"), selection: Binding(get: { playback.rate }, set: { playback.rate = $0 })) {
                        ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 2], id: \.self) { Text($0 == 1 ? L10n.text("Normal") : String(format: "%g×", $0)).tag($0) }
                    }
                } label: { SwiftUI.Label(L10n.text("Speed"), systemImage: "gauge.with.dots.needle.67percent") }
                if !playback.heights.isEmpty {
                    Menu {
                        Picker(L10n.text("Picture Quality"), selection: Binding(get: { VideoPreferences.quality }, set: { playback.setQuality($0) })) {
                            Text(L10n.text("Automatic")).tag(0)
                            ForEach(playback.heights, id: \.self) { Text(verbatim: "\($0)p").tag($0) }
                        }
                    } label: {
                        SwiftUI.Label(playback.height > 0 ? L10n.text("Picture Quality") + " · \(playback.height)p" : L10n.text("Picture Quality"), systemImage: "sparkles.tv")
                    }
                }
            }
            Section {
                if playback.upNext != nil {
                    Button { playback.playNext() } label: { SwiftUI.Label(L10n.text("Next Video"), systemImage: "forward.end") }
                }
                if !playback.trail.isEmpty {
                    Button { playback.playPrevious() } label: { SwiftUI.Label(L10n.text("Previous Video"), systemImage: "backward.end") }
                }
            }
            Section {
                Toggle(isOn: Binding(get: { VideoPreferences.autoplaysNext }, set: { VideoPreferences.autoplaysNext = $0 })) {
                    SwiftUI.Label(L10n.text("Play the Next Video"), systemImage: "play.square.stack")
                }
                Toggle(isOn: Binding(get: { playback.loops }, set: { playback.loops = $0 })) { SwiftUI.Label(L10n.text("Repeat"), systemImage: "repeat") }
                Toggle(isOn: Binding(get: { playback.fills }, set: { playback.fills = $0 })) { SwiftUI.Label(L10n.text("Fill Screen"), systemImage: "arrow.up.left.and.arrow.down.right") }
            }
            if let item = playback.item {
                // Sharing lives here, not beside Save (2026-11-30, owner).
                Section {
                    ShareLink(item: VideoSources.current.shareURL(key: item.key)) { SwiftUI.Label(L10n.text("Share"), systemImage: "square.and.arrow.up") }
                        .accessibilityIdentifier("video.options.share")
                }
            }
            Section {
                if playback.canPictureInPicture {
                    Button { playback.togglePictureInPicture() } label: { SwiftUI.Label(L10n.text("Picture in Picture"), systemImage: "pip.enter") }
                }
                Menu {
                    Button(L10n.text("Off")) { playback.sleep(after: nil) }
                    ForEach([15, 30, 60], id: \.self) { minutes in
                        Button(L10n.text("%@ minutes", String(minutes))) { playback.sleep(after: minutes) }
                    }
                } label: { SwiftUI.Label(L10n.text("Sleep Timer"), systemImage: playback.sleepsAt == nil ? "moon.zzz" : "moon.zzz.fill") }
            }
        } label: { label() }
        .accessibilityLabel(L10n.text("Playback Options"))
        .accessibilityIdentifier("video.options")
    }
}
