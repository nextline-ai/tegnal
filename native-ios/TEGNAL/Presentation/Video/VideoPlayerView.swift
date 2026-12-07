import SwiftUI

/// The small player: a bar above the tabs that keeps the video in view while browsing. It has the
/// place, the size and the glass of comics mode's Up Next bar.
enum VideoMiniPlayer {
    static let height: CGFloat = ReadingQueueAccessory.height
    static let maximumWidth: CGFloat = 560
}

/// The player, over every tab of video mode. It is one view in two shapes: full, with the video on top
/// and everything about it below, and small, a bar above the tabs. The picture is the same view in
/// both, so it glides between them under the finger without a break in playback.
struct VideoPlayerOverlay: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// How far the full player has been pulled down, in points.
    @State private var pull: CGFloat = 0
    /// Fills the whole screen with the picture, when the device is not turned to do so by itself.
    @State private var immersed = false
    @State private var miniDrag: CGSize = .zero
    private var playback: VideoPlayback { .shared }
    private static let spring = Animation.spring(response: 0.42, dampingFraction: 0.86)
    /// The full player is a sheet (2026-11-30, owner): it starts right under the status bar, where a system page sheet at full
    /// height starts (measured on comics mode's work information sheet), with its own rounded top corners and a grabber, the
    /// screen it was opened from dimmed behind it.
    static let sheetGap: CGFloat = 0
    static let sheetRadius: CGFloat = 38
    /// The band at the sheet's top that holds the grabber, above the picture: the grabber as a system sheet draws it (measured on
    /// comics mode's work information sheet: 60 x 4 pt, 6 pt under the sheet's top edge) and a clear band under it, so a finger
    /// on the grabber does not land on the picture. The handle reaches a little above the sheet too, so the whole band is 44 pt
    /// to touch.
    static let grabberBand: CGFloat = 34
    static let grabberReach: CGFloat = 10
    static let grabberTop: CGFloat = 6
    static let grabberSize = CGSize(width: 60, height: 4)
    /// How wide the left edge is where a swipe to the right goes back, as the system's back gesture does.
    static let backEdge: CGFloat = 22
    /// Around and between the picture and the Up Next column on a wide window.
    static let splitMargin: CGFloat = 24

    var body: some View {
        // Measured inside the safe area, so the notch and the home bar are known; drawn over all of the screen.
        GeometryReader { proxy in
            let safe = proxy.safeAreaInsets
            let size = CGSize(width: proxy.size.width + safe.leading + safe.trailing, height: proxy.size.height + safe.top + safe.bottom)
            ZStack(alignment: .topLeading) {
                if playback.stage != .hidden, let item = playback.item {
                    content(item, size: size, safe: safe)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .ignoresSafeArea()
        }
        .environment(\.colorScheme, .dark)
        .animation(Self.spring, value: playback.stage)
        .onChange(of: playback.stage) { _, stage in
            pull = 0
            if stage != .full { leaveImmersion() }
        }
    }

    // MARK: Layout

    private func content(_ item: VideoItem, size: CGSize, safe: EdgeInsets) -> some View {
        // A phone on its side shows the picture alone.
        let sideways = verticalSizeClass == .compact && size.width > size.height
        let immersive = playback.stage == .full && (immersed || sideways)
        let travel = max(1, size.height * 0.55)
        let progress: CGFloat = playback.stage == .mini ? 1 : min(1, max(0, pull / travel))

        // The sheet (not when the picture has the whole screen): its top under the status bar, then the grabber's strip, then the
        // picture in the film shape (an upright video gets more room), then the details.
        let sheetTop: CGFloat = immersive ? 0 : safe.top + Self.sheetGap
        // A wide window (an iPad, a Mac) keeps what plays next in a column beside the picture and its details, rather than
        // stretching a phone's single column across the screen.
        let split = !immersive && LayoutClass.of(width: size.width).splits
        let side: CGFloat = LayoutClass.of(width: size.width) == .wide ? 420 : 360
        let fullVideo: CGRect = {
            if immersive { return CGRect(origin: .zero, size: size) }
            if split {
                let width = size.width - Self.splitMargin * 3 - side
                let shape: CGFloat = playback.detail?.isVertical == true ? 4 / 5 : 9 / 16
                let height = min(width * shape, size.height * 0.62)
                return CGRect(x: Self.splitMargin, y: sheetTop + Self.grabberBand, width: width, height: height)
            }
            let shape: CGFloat = playback.detail?.isVertical == true ? 4 / 5 : 9 / 16
            let height = min(size.width * shape, size.height * (playback.detail?.isVertical == true ? 0.6 : 0.5))
            return CGRect(x: 0, y: sheetTop + Self.grabberBand, width: size.width, height: height)
        }()
        let barWidth = min(size.width - 42, VideoMiniPlayer.maximumWidth)
        let tabsAtBottom = ReadingQueueAccessory.tabsAtBottom(horizontalSizeClass)
        let bar = CGRect(x: (size.width - barWidth) / 2,
                         y: size.height - safe.bottom - (tabsAtBottom ? 57 : 12) - VideoMiniPlayer.height,
                         width: barWidth, height: VideoMiniPlayer.height)
        let miniVideo = CGRect(x: bar.minX + 14, y: bar.minY + (bar.height - 50) / 2, width: 89, height: 50)
        let video = Self.blend(fullVideo, miniVideo, progress)
        let full = playback.stage == .full

        return ZStack(alignment: .topLeading) {
            if immersive {
                Color.black
            } else {
                // The screen it was opened from shows dimmed above the sheet, and more of it as the sheet is pulled down.
                Color.black.opacity(Double(0.45 * (1 - progress))).allowsHitTesting(full)
                UnevenRoundedRectangle(topLeadingRadius: Self.sheetRadius, topTrailingRadius: Self.sheetRadius, style: .continuous)
                    .fill(Color.black)
                    .frame(width: size.width, height: max(0, size.height - sheetTop))
                    // The sheet follows the finger (the picture meanwhile glides to the bar) and fades as it arrives.
                    .offset(y: sheetTop + progress * travel)
                    .opacity(Double(max(0, 1 - progress * 1.2)))
                    .allowsHitTesting(full)
                if split {
                    // The details line up with the picture's edge (they keep their own 16 pt inset), Up Next has the column on the right.
                    VideoPlayerDetails(item: item, parts: .main)
                        .frame(width: fullVideo.width + 32, height: max(0, size.height - fullVideo.maxY))
                        .offset(x: fullVideo.minX - 16, y: fullVideo.maxY + progress * travel)
                        .opacity(Double(max(0, 1 - progress * 2.2)))
                        .allowsHitTesting(full && progress == 0)
                    VideoPlayerDetails(item: item, parts: .upNext)
                        .frame(width: side + 32, height: max(0, size.height - fullVideo.minY))
                        .offset(x: size.width - Self.splitMargin - side - 16, y: fullVideo.minY - 16 + progress * travel)
                        .opacity(Double(max(0, 1 - progress * 2.2)))
                        .allowsHitTesting(full && progress == 0)
                } else {
                    VideoPlayerDetails(item: item)
                        .frame(width: size.width, height: max(0, size.height - fullVideo.maxY))
                        .offset(y: fullVideo.maxY + progress * travel)
                        .opacity(Double(max(0, 1 - progress * 2.2)))
                        .allowsHitTesting(full && progress == 0)
                }
            }
            miniBar(item, bar: bar, videoWidth: miniVideo.width)
                .opacity(Double(max(0, (progress - 0.55) / 0.45)))
                .allowsHitTesting(playback.stage == .mini)
            VideoSurfaceHost()
                .overlay { if playback.phase == .loading { VideoThumbnail(item: item).overlay(Color.black.opacity(0.35)) } }
                .overlay {
                    if full {
                        // The controls stay in place while the player is pulled, so the finger's drag is never cut short; they only fade.
                        VideoControls(immersive: immersive, insets: immersive ? safe : EdgeInsets(), toggleImmersive: { toggleImmersion(sideways: sideways) }) { distance, ended, velocity in
                            pulled(distance, ended: ended, velocity: velocity, immersive: immersive, sideways: sideways)
                        }
                        .opacity(Double(max(0.02, 1 - progress * 5)))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: split ? 12 : 12 * progress, style: .continuous))
                .frame(width: video.width, height: video.height)
                // The picture (and its poster and controls) stays inside the sheet's rounded top, at rest and while the sheet is
                // pulled: a full-width picture would otherwise stick out at the corners. The sheet's shape, placed where the sheet
                // is, relative to the picture.
                .mask(alignment: .topLeading) {
                    if immersive {
                        Rectangle()
                    } else {
                        UnevenRoundedRectangle(topLeadingRadius: Self.sheetRadius, topTrailingRadius: Self.sheetRadius, style: .continuous)
                            .frame(width: size.width, height: size.height * 2)
                            .offset(x: -video.minX, y: sheetTop + progress * travel - video.minY)
                    }
                }
                .offset(x: video.minX, y: video.minY)
                .allowsHitTesting(full)
            if !immersive && full {
                grabber(sheetTop: sheetTop, offset: progress * travel, size: size)
                backEdgeStrip(sheetTop: sheetTop, size: size)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background(ScreenKeyCommands(enabled: full, commands: keyCommands(immersive: immersive, sideways: sideways)))
        .statusBarHidden(immersive)
        .persistentSystemOverlays(immersive ? .hidden : .automatic)
        .accessibilityIdentifier("video.player")
    }

    // MARK: Keys

    /// A hardware keyboard (an iPad's, a Mac's) plays the video as players there do.
    private func keyCommands(immersive: Bool, sideways: Bool) -> [KeyCommand] {
        [KeyCommand(title: L10n.text("video.key.playPause"), input: " ") { playback.togglePlay() },
         KeyCommand(title: L10n.text("video.key.playPause"), input: "k", listed: false) { playback.togglePlay() },
         KeyCommand(title: L10n.text("video.key.back"), input: UIKeyCommand.inputLeftArrow) { playback.skip(by: -10) },
         KeyCommand(title: L10n.text("video.key.forward"), input: UIKeyCommand.inputRightArrow) { playback.skip(by: 10) },
         KeyCommand(title: L10n.text("video.key.mute"), input: "m") { playback.isMuted.toggle() },
         KeyCommand(title: L10n.text("video.key.fullScreen"), input: "f") { toggleImmersion(sideways: sideways) },
         KeyCommand(title: L10n.text("video.key.next"), input: "n", modifiers: .shift) { playback.playNext() },
         KeyCommand(title: L10n.text(immersive ? "video.key.exitFullScreen" : "video.key.minimize"), input: UIKeyCommand.inputEscape) {
             if immersive { toggleImmersion(sideways: sideways) } else { playback.minimize() }
         }]
    }

    // MARK: The sheet's grabber and the edge swipe

    /// The grabber at the sheet's top edge: a drag moves the whole player with the finger and lets go small (the bar above the
    /// tabs) or back to full, as a drag down on the picture does; a tap makes it small at once. The bar opens it again. The whole
    /// band is the handle, across the full width and from just above the sheet down to the picture (44 pt), and nothing else of
    /// the player sits in it, so a drag behaves the same wherever in the band it starts. Its drag is measured on the screen, not
    /// in the moving band.
    private func grabber(sheetTop: CGFloat, offset: CGFloat, size: CGSize) -> some View {
        Capsule().fill(Color.white.opacity(0.38)).frame(width: Self.grabberSize.width, height: Self.grabberSize.height)
            .padding(.top, Self.grabberReach + Self.grabberTop)
            .frame(width: size.width, height: Self.grabberReach + Self.grabberBand, alignment: .top)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
                .onChanged { value in pulled(value.translation.height, ended: false, velocity: 0, immersive: false, sideways: false) }
                .onEnded { value in
                    pulled(value.translation.height, ended: true, velocity: value.velocity.height, immersive: false, sideways: false)
                })
            .onTapGesture { minimize() }
            .accessibilityElement()
            .accessibilityLabel(L10n.text("Minimize Player"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { minimize() }
            .accessibilityIdentifier("video.sheet.grabber")
            .offset(y: sheetTop - Self.grabberReach + offset)
    }

    /// A swipe to the right from the left edge goes back to the screen the player was opened from, as the system's back gesture
    /// does: the player follows the finger and lets go small or back to full. Only the edge listens, so the picture's sideways
    /// scrub keeps the rest of the width.
    private func backEdgeStrip(sheetTop: CGFloat, size: CGSize) -> some View {
        Color.clear
            .frame(width: Self.backEdge, height: max(0, size.height - sheetTop - Self.grabberBand))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 8, coordinateSpace: .global)
                .onChanged { value in
                    guard value.translation.width > 0 else { return }
                    pulled(value.translation.width, ended: false, velocity: 0, immersive: false, sideways: false)
                }
                .onEnded { value in
                    pulled(max(0, value.translation.width), ended: true, velocity: max(0, value.velocity.width), immersive: false, sideways: false)
                })
            .offset(y: sheetTop + Self.grabberBand)
            .accessibilityHidden(true)
    }

    private func minimize() {
        withAnimation(reduceMotion ? nil : Self.spring) { playback.stage = .mini; pull = 0 }
    }

    private static func blend(_ from: CGRect, _ to: CGRect, _ amount: CGFloat) -> CGRect {
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * amount }
        return CGRect(x: mix(from.minX, to.minX), y: mix(from.minY, to.minY), width: mix(from.width, to.width), height: mix(from.height, to.height))
    }

    // MARK: Moving between shapes

    /// A downward drag on the picture: the player follows the finger, then settles small or back to full.
    private func pulled(_ distance: CGFloat, ended: Bool, velocity: CGFloat, immersive: Bool, sideways: Bool) {
        if immersive {
            // Full screen first steps back to the player; it does not jump straight to the bar.
            if ended, distance > 70 { toggleImmersion(sideways: sideways) }
            return
        }
        guard ended else { pull = max(0, distance); return }
        withAnimation(reduceMotion ? nil : Self.spring) {
            if distance > 130 || velocity > 260 { playback.stage = .mini }
            pull = 0
        }
    }

    private func toggleImmersion(sideways: Bool) {
        let phone = UIDevice.current.userInterfaceIdiom == .phone
        // A phone turns the screen for a wide video, as turning the device would; an upright video just fills the screen.
        if phone, playback.detail?.isVertical != true || sideways {
            requestOrientation(sideways ? .portrait : .landscapeRight)
            immersed = false
        } else {
            withAnimation(Self.spring) { immersed.toggle() }
        }
    }

    private func leaveImmersion() {
        immersed = false
        if UIDevice.current.userInterfaceIdiom == .phone, verticalSizeClass == .compact { requestOrientation(.portrait) }
    }

    private func requestOrientation(_ mask: UIInterfaceOrientationMask) {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
        scene?.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
    }

    // MARK: The small player

    private func miniBar(_ item: VideoItem, bar: CGRect, videoWidth: CGFloat) -> some View {
        HStack(spacing: 10) {
            // The picture and the title open the player, as a tap anywhere on the bar does: a button of their own, so VoiceOver
            // and Voice Control can open it too.
            Button { withAnimation(Self.spring) { playback.stage = .full } } label: {
                HStack(spacing: 10) {
                    Color.clear.frame(width: videoWidth)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                        Text(item.uploader?.name ?? VideoFormat.duration(item.duration)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint(L10n.text("video.expand"))
            .accessibilityInputLabels([L10n.text("video.expand"), item.title])
            .accessibilityIdentifier("video.mini.expand")
            if !VideoStore.shared.queue.isEmpty {
                // While a video plays this bar stands where Up Next was, so the list opens from here.
                Button { VideoRouter.shared.showsQueue = true } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "text.line.last.and.arrowtriangle.forward").font(.system(size: 14, weight: .semibold))
                        Text(String(VideoStore.shared.queue.count)).font(.footnote.weight(.semibold)).monospacedDigit().contentTransition(.numericText())
                    }
                    .padding(.horizontal, 9).frame(height: 34)
                    .background(Capsule().fill(.primary.opacity(0.15)))
                    .contentShape(Capsule())
                }
                .buttonStyle(VideoPressStyle(scale: 0.9))
                .accessibilityLabel(L10n.text("video.upNext"))
                .accessibilityValue(L10n.text("%@ videos", String(VideoStore.shared.queue.count)))
                .accessibilityIdentifier("video.mini.queue")
            }
            // A round button like Up Next's, ringed by how far the video has played.
            Button { playback.togglePlay() } label: {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 18, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace)).frame(width: 44, height: 44)
                    .background(Circle().fill(.primary.opacity(0.15)))
                    .overlay { VideoMiniProgress() }
                    .contentShape(Circle())
            }
            .buttonStyle(VideoPressStyle(scale: 0.9))
            .accessibilityLabel(L10n.text(playback.isPlaying ? "Pause" : "video.play"))
            .accessibilityIdentifier("video.mini.playPause")
            Button { withAnimation(Self.spring) { playback.close() } } label: {
                Image(systemName: "xmark").font(.system(size: 15, weight: .bold)).foregroundStyle(.secondary).frame(width: 30, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(L10n.text("Close Player"))
            .accessibilityIdentifier("video.mini.close")
        }
        .foregroundStyle(.primary)
        .padding(.leading, 14).padding(.trailing, 8)
        .frame(width: bar.width, height: bar.height)
        .modifier(ReadingQueueBarBackground())
        .contentShape(Capsule())
        .typeErased()
        .onTapGesture { withAnimation(Self.spring) { playback.stage = .full } }
        .offset(x: bar.minX + miniDrag.width, y: bar.minY + max(0, miniDrag.height))
        .opacity(Double(1 - min(1, abs(miniDrag.width) / 220)))
        .gesture(DragGesture(minimumDistance: 10)
            .onChanged { value in
                // Up opens it; sideways or down throws it away.
                miniDrag = abs(value.translation.width) > abs(value.translation.height) ? CGSize(width: value.translation.width, height: 0)
                    : CGSize(width: 0, height: max(0, value.translation.height))
            }
            .onEnded { value in
                let sideways = abs(value.translation.width) > abs(value.translation.height)
                withAnimation(Self.spring) {
                    if !sideways, value.translation.height < -24 { playback.stage = .full }
                    else if (sideways && abs(value.predictedEndTranslation.width) > 160) || (!sideways && value.predictedEndTranslation.height > 60) { playback.close() }
                    miniDrag = .zero
                }
            })
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("video.mini")
    }
}

private struct VideoMiniProgress: View {
    private var clock: VideoClock { VideoPlayback.shared.clock }
    var body: some View {
        Circle().trim(from: 0, to: clock.fraction)
            .stroke(VideoStyle.accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            .rotationEffect(.degrees(-90))
            .padding(1.25)
            .allowsHitTesting(false)
    }
}

/// The details' heading: the title (two lines, all of it on a tap) and the line of counts under it.
/// With list titles translated, the translation shows first and a tap shows the original, in full.
struct VideoDetailsHeading: View {
    let item: VideoItem
    /// Takes the column's whole width (under the picture on a wide window) instead of a readable one.
    var fills = false
    @State private var expanded = false
    @State private var showsOriginal = false
    @State private var titleState = FeedTitleState()
    @Environment(\.feedTitleTarget) private var titleTarget
    private var playback: VideoPlayback { .shared }
    private var translated: String? {
        let text = titleState.shown(item.title, target: titleTarget)
        return text == item.title ? nil : text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(showsOriginal ? item.title : translated ?? item.title).font(.title3.weight(.bold)).lineLimit(expanded ? nil : 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.snappy) {
                        if translated != nil { showsOriginal.toggle() }
                        expanded.toggle()
                    }
                }
                .accessibilityHint(translated == nil ? "" : L10n.text(showsOriginal ? "Show Translated Title" : "Show Original Title"))
                .accessibilityIdentifier("video.title")
            Text(meta(playback.detail)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.horizontal, GalleryDetailInset.label)
        .frame(maxWidth: fills ? .infinity : ReadableWidth.text.rawValue, alignment: .leading)
        .frame(maxWidth: .infinity)
        .onChange(of: item.id) { _, _ in expanded = false; showsOriginal = false }
        .task(id: FeedTitleState.id(item.title, target: titleTarget)) {
            if let loaded = await FeedTitleState.load(item.title, target: titleTarget) { titleState = loaded }
        }
    }

    private func meta(_ detail: VideoDetail?) -> String {
        var parts: [String] = []
        if let views = item.views { parts.append(VideoText.views(views)) }
        if let rating = detail?.item.rating ?? item.rating { parts.append(L10n.text("%@%% liked", String(rating))) }
        if let date = detail?.uploaded {
            parts.append(date.formatted(.relative(presentation: .named).locale(Locale(identifier: L10n.language))))
        } else if let added = item.added { parts.append(added) }
        return parts.joined(separator: " · ")
    }
}

/// Everything about the playing video, under the picture, laid out as Work Information lays out a
/// work: what it is and who posted it, one row of actions, then a headed section for each kind of
/// thing: its most-watched moments, who is in it, its categories and tags, and what plays next.
struct VideoPlayerDetails: View {
    let item: VideoItem
    /// All of it in one column, or on a wide window the details under the picture (`main`) and Up Next beside it apart.
    var parts: Parts = .all
    enum Parts { case all, main, upNext }
    @State private var showsAllTags = false
    private var playback: VideoPlayback { .shared }
    private var store: VideoStore { .shared }
    private var router: VideoRouter { .shared }
    /// A long list of tags shows this many until asked for the rest.
    private static let foldedTags = 12

    var body: some View {
        let detail = playback.detail
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                  if parts != .upNext {
                    VStack(alignment: .leading, spacing: 14) {
                        VideoDetailsHeading(item: item, fills: parts == .main)
                        if let uploader = detail?.item.uploader ?? item.uploader { uploaderRow(uploader) }
                        actions
                    }
                    .id("top")
                    if let detail {
                        if !playback.peaks.isEmpty || !detail.chapters.isEmpty { moments(detail) }
                        if !detail.performers.isEmpty {
                            section("video.cast") {
                                VideoFlow(spacing: 6) { ForEach(detail.performers) { person in pill(person.name, color: .accentColor) { router.open(person) } } }
                            }
                        }
                        if !detail.categories.isEmpty {
                            section("Categories") {
                                VideoFlow(spacing: 6) {
                                    ForEach(detail.categories) { topic(VideoTopic(kind: .category, name: $0.name, ref: $0.id), category: $0) }
                                }
                            }
                        }
                        if !detail.tags.isEmpty { tags(detail.tags) }
                    } else if playback.phase == .loading {
                        placeholder
                    }
                  }
                    if parts != .main { upNext }
                }
                .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 28)
                // Beside Up Next the details have the picture's width; alone they keep a readable column.
                .frame(maxWidth: parts == .all ? ReadableWidth.text.rawValue : .infinity, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: item.id) { _, _ in showsAllTags = false; reader.scrollTo("top", anchor: .top) }
        }
    }

    /// A headed group, as Work Information heads its own.
    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.text(title)).font(.headline).padding(.leading, GalleryDetailInset.label).accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func uploaderRow(_ person: VideoPerson) -> some View {
        let following = store.isFollowing(person)
        return HStack(spacing: 10) {
            Button { router.open(person) } label: {
                HStack(spacing: 10) {
                    VideoAvatar(person: person, size: 36)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 4) {
                            Text(person.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                            if person.verified { Image(systemName: "checkmark.seal.fill").font(.caption).foregroundStyle(.blue) }
                        }
                        Text(person.subscribers.map { L10n.text("%@ subscribers", $0) } ?? VideoText.title(person.kind))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("video.uploader")
            Button { store.toggleFollow(person) } label: {
                Text(L10n.text(following ? "Following" : "Follow")).font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.bordered).buttonBorderShape(.capsule).tint(following ? .secondary : .accentColor)
            .sensoryFeedback(.selection, trigger: following)
            .accessibilityIdentifier("video.follow")
        }
        .padding(.horizontal, GalleryDetailInset.label)
    }

    /// Saving is the one thing most people do here; keeping the file sits beside it, as tall. Sharing, speed, quality and the
    /// rest are the picture's own menu.
    private var actions: some View {
        let saved = store.isSaved(item)
        return HStack(spacing: 10) {
            Button { VideoActions.toggleSaved(item) } label: {
                Label(L10n.text(saved ? "video.saved" : "Save"), systemImage: saved ? "bookmark.fill" : "bookmark")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: actionHeight)
            }
            .contextMenu { Button(L10n.text("Save to Folder"), systemImage: "folder") { router.filing = item } }
            .accessibilityIdentifier("video.save")
            VideoDownloadButton(item: item, side: actionHeight)
        }
        .buttonStyle(.bordered).controlSize(.large)
    }
    /// The inside height of the row's buttons, so Save and Download stand as tall as each other.
    @ScaledMetric(relativeTo: .headline) private var actionHeight: CGFloat = 24

    /// The most-watched moments, or the ones the uploader named, each as a picture to jump to.
    private func moments(_ detail: VideoDetail) -> some View {
        let chapters = detail.chapters
        return section(chapters.isEmpty ? "Most Replayed" : "Moments") {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 10) {
                    if chapters.isEmpty {
                        ForEach(playback.peaks, id: \.self) { VideoMomentTile(seconds: max(0, $0 - 3), title: nil) }
                    } else {
                        ForEach(chapters) { VideoMomentTile(seconds: Double($0.start), title: $0.title) }
                    }
                }.padding(.horizontal, 16)
            }
            .padding(.horizontal, -16)
        }
    }

    private func tags(_ all: [String]) -> some View {
        let fold = ArtworkTagFold(count: all.count, limit: Self.foldedTags)
        return section("Tags") {
            VideoFlow(spacing: 6) {
                ForEach(showsAllTags || !fold.folds ? all : Array(all.prefix(fold.shown)), id: \.self) { tag in
                    topic(VideoTopic(kind: .tag, name: tag), category: nil)
                }
                if fold.folds {
                    Button { withAnimation(.snappy) { showsAllTags.toggle() } } label: {
                        HStack(spacing: 4) {
                            Text(showsAllTags ? L10n.text("Show Less") : L10n.text("Show %@ More", String(fold.hidden)))
                            Image(systemName: showsAllTags ? "chevron.up" : "chevron.down").font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(.secondary).modifier(ArtworkTagPill(color: .secondary))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func pill(_ title: String, color: Color, saved: Bool = false, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack(spacing: 4) {
                if saved { SavedTagStar(font: .caption) }
                Text(title)
            }
            .foregroundStyle(color).modifier(ArtworkTagPill(color: color))
            .modifier(SavedTagResponse(saved: saved))
        }
        .buttonStyle(.plain)
    }

    /// A category or a tag as Work Information draws a tag: a tap lists it, a hold keeps it in the Tags tab.
    private func topic(_ topic: VideoTopic, category: VideoCategory?) -> some View {
        let saved = store.isSaved(topic)
        return pill(topic.name, color: category == nil ? .primary : .accentColor, saved: saved) {
            if let category { router.open(category) } else { router.search(topic.name) }
        }
        .contextMenu { ArtworkTagMenu(copy: topic.name, saved: saved, save: { store.toggle(topic) }) }
        .accessibilityAction(named: L10n.text(saved ? "Remove Saved Tag" : "Save Tag")) { store.toggle(topic) }
    }

    private var placeholder: some View {
        VStack(alignment: .leading, spacing: 12) {
            RoundedRectangle(cornerRadius: 5).fill(Color(uiColor: .secondarySystemFill)).frame(width: 120, height: 16)
            RoundedRectangle(cornerRadius: 18).fill(Color(uiColor: .tertiarySystemFill)).frame(height: 36)
        }
        .videoShimmer()
    }

    @ViewBuilder private var upNext: some View {
        let queue = store.queue.filter { $0.id != item.id }
        let related = playback.related
        if !queue.isEmpty || !related.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(L10n.text("video.upNext")).font(.headline).padding(.leading, GalleryDetailInset.label).accessibilityAddTraits(.isHeader)
                    Spacer()
                    if !queue.isEmpty {
                        // The whole list, to reorder or clear.
                        Button { router.showsQueue = true } label: {
                            HStack(spacing: 3) {
                                Text(L10n.text("video.upNextCount", String(queue.count)))
                                Image(systemName: "chevron.right").font(.caption2.weight(.bold))
                            }.font(.subheadline.weight(.medium))
                        }
                        .accessibilityIdentifier("video.details.queue")
                    }
                }
                ForEach(queue) { row($0, queued: true) }
                ForEach(related) { row($0, queued: false) }
            }
        }
    }

    private func row(_ listed: VideoItem, queued: Bool) -> some View {
        Button { playback.open(listed) } label: {
            VideoRow(item: listed, subtitle: queued ? [L10n.text("In Up Next"), listed.uploader?.name].compactMap { $0 }.joined(separator: " · ") : nil)
        }
        .buttonStyle(.plain)
        .contextMenu { VideoItemMenu(item: listed, openUploader: { router.open($0) }) }
        .accessibilityIdentifier("video.related.\(listed.key)")
    }
}

/// A moment of the video as a small picture with its time; a tap goes there.
private struct VideoMomentTile: View {
    let seconds: Double
    let title: String?
    @State private var tile: UIImage?
    private var playback: VideoPlayback { .shared }

    var body: some View {
        Button {
            playback.seek(to: seconds)
            if !playback.isPlaying { playback.play() }
        } label: {
            if playback.hasPreviews {
                VStack(alignment: .leading, spacing: 5) {
                    Color(uiColor: .secondarySystemFill)
                        .overlay { CensorVeiled(tile) { tile in if let tile { Image(uiImage: tile).resizable().scaledToFill().transition(.opacity) } } }
                        .frame(width: 132, height: 74)
                        .overlay(alignment: .bottomLeading) { VideoBadge(text: VideoFormat.duration(Int(seconds))).padding(5) }
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    if let title { Text(title).font(.caption.weight(.medium)).foregroundStyle(.primary).lineLimit(1).frame(width: 132, alignment: .leading) }
                }
            } else {
                // No pictures for this video: the time alone, as a chip.
                HStack(spacing: 6) {
                    Text(VideoFormat.duration(Int(seconds))).font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(.primary)
                    if let title { Text(title).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                }
                .padding(.horizontal, 14).frame(height: 38)
                .background(Color(uiColor: .secondarySystemFill), in: Capsule())
            }
        }
        .buttonStyle(VideoPressStyle())
        .task(id: "\(playback.item?.id ?? ""):\(Int(seconds)):\(playback.hasPreviews)") {
            guard playback.hasPreviews else { return }
            let image = await playback.previewTile(at: seconds)
            withAnimation(.easeOut(duration: 0.2)) { tile = image }
        }
        .accessibilityLabel(title ?? L10n.text("Most Replayed"))
        .accessibilityValue(VideoFormat.duration(Int(seconds)))
        .accessibilityIdentifier("video.moment")
    }
}

private extension String {
    func ifEmpty(_ other: String) -> String { isEmpty ? other : self }
}
