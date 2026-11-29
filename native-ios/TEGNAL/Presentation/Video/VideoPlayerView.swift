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

        let fullVideo: CGRect = {
            if immersive { return CGRect(origin: .zero, size: size) }
            // An upright video gets more room; everything else keeps the film shape.
            let shape: CGFloat = playback.detail?.isVertical == true ? 4 / 5 : 9 / 16
            let height = min(size.width * shape, size.height * (playback.detail?.isVertical == true ? 0.6 : 0.5))
            return CGRect(x: 0, y: safe.top, width: size.width, height: height)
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
            Color.black.opacity(Double(1 - progress)).allowsHitTesting(full)
            if !immersive {
                VideoPlayerDetails(item: item)
                    .frame(width: size.width, height: max(0, size.height - fullVideo.maxY))
                    .offset(y: fullVideo.maxY + progress * size.height * 0.4)
                    .opacity(Double(max(0, 1 - progress * 2.2)))
                    .allowsHitTesting(full && progress == 0)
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
                .clipShape(RoundedRectangle(cornerRadius: 12 * progress, style: .continuous))
                .frame(width: video.width, height: video.height)
                .offset(x: video.minX, y: video.minY)
                .allowsHitTesting(full)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .statusBarHidden(immersive)
        .persistentSystemOverlays(immersive ? .hidden : .automatic)
        .accessibilityIdentifier("video.player")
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
        withAnimation(Self.spring) {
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
            Color.clear.frame(width: videoWidth)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                Text(item.uploader?.name ?? VideoFormat.duration(item.duration)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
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

/// Everything about the playing video, under the picture: what it is, what can be done with it,
/// its most-watched moments, who is in it, and what to watch after.
struct VideoPlayerDetails: View {
    let item: VideoItem
    @State private var expanded = false
    @State private var autoplays = VideoPreferences.autoplaysNext
    private var playback: VideoPlayback { .shared }
    private var store: VideoStore { .shared }
    private var router: VideoRouter { .shared }

    var body: some View {
        let detail = playback.detail
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    heading(detail).id("top")
                    actions
                    if let detail {
                        if !playback.peaks.isEmpty || !detail.chapters.isEmpty { moments(detail) }
                        if let uploader = detail.item.uploader { uploaderRow(uploader) }
                        if !detail.performers.isEmpty { performers(detail.performers) }
                        if !detail.categories.isEmpty || !detail.tags.isEmpty { topics(detail) }
                    } else if playback.phase == .loading {
                        placeholder
                    }
                    upNext
                }
                .padding(.vertical, 14)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(Color(uiColor: .systemBackground))
            .onChange(of: item.id) { _, _ in expanded = false; reader.scrollTo("top", anchor: .top) }
        }
    }

    private func heading(_ detail: VideoDetail?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(item.title).font(.title3.weight(.bold)).lineLimit(expanded ? nil : 2)
                .onTapGesture { withAnimation(.snappy) { expanded.toggle() } }
                .accessibilityIdentifier("video.title")
            Text(meta(detail)).font(.footnote).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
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

    private func pill(_ title: String, symbol: String, active: Bool = false) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 14, weight: .semibold))
            Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
        }
        .padding(.horizontal, 14).frame(height: 38)
        .foregroundStyle(active ? Color.black : .primary)
        .background(active ? AnyShapeStyle(VideoStyle.accent) : AnyShapeStyle(Color(uiColor: .secondarySystemFill)), in: Capsule())
        .contentShape(Capsule())
    }

    private var actions: some View {
        let saved = store.isSaved(item)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button { VideoActions.toggleSaved(item) } label: { pill(L10n.text(saved ? "video.saved" : "Save"), symbol: saved ? "bookmark.fill" : "bookmark", active: saved) }
                    .accessibilityIdentifier("video.save")
                Button { router.filing = item } label: { pill(store.folders.first { $0.id == store.folderID(of: item) }?.name ?? L10n.text("Folder"), symbol: "folder") }
                    .accessibilityIdentifier("video.folder")
                ShareLink(item: TubeSiteParser.videoURL(key: item.key)) { pill(L10n.text("Share"), symbol: "square.and.arrow.up") }
                VideoOptionsMenu { pill(playback.rate == 1 ? L10n.text("Speed") : String(format: "%g×", playback.rate), symbol: "gauge.with.dots.needle.67percent", active: playback.rate != 1) }
                Button { playback.loops.toggle() } label: { pill(L10n.text("Repeat"), symbol: "repeat", active: playback.loops) }
            }
            .buttonStyle(VideoPressStyle())
            .padding(.horizontal, 16)
        }
    }

    /// The most-watched moments, and the ones the uploader named, each as a picture to jump to.
    private func moments(_ detail: VideoDetail) -> some View {
        let chapters = detail.chapters
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: chapters.isEmpty ? "sparkles" : "list.bullet.indent").font(.footnote.weight(.bold)).foregroundStyle(VideoStyle.accent)
                Text(L10n.text(chapters.isEmpty ? "Most Replayed" : "Moments")).font(.headline)
            }.padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 10) {
                    if chapters.isEmpty {
                        ForEach(playback.peaks, id: \.self) { peak in
                            VideoMomentTile(seconds: max(0, peak - 3), title: nil)
                        }
                    } else {
                        ForEach(chapters) { VideoMomentTile(seconds: Double($0.start), title: $0.title) }
                    }
                }.padding(.horizontal, 16)
            }
        }
    }

    private func uploaderRow(_ person: VideoPerson) -> some View {
        let following = store.isFollowing(person)
        return HStack(spacing: 12) {
            Button { router.open(person) } label: {
                HStack(spacing: 12) {
                    VideoAvatar(person: person, size: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(person.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                            if person.verified { Image(systemName: "checkmark.seal.fill").font(.caption).foregroundStyle(.blue) }
                        }
                        Text([person.subscribers.map { L10n.text("%@ subscribers", $0) }, person.videoCount.map { L10n.text("%@ videos", $0) }]
                            .compactMap { $0 }.joined(separator: " · ").ifEmpty(VideoText.title(person.kind)))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .buttonStyle(VideoPressStyle(scale: 0.98))
            .accessibilityIdentifier("video.uploader")
            Spacer(minLength: 0)
            Button { store.toggleFollow(person) } label: {
                Label(L10n.text(following ? "Following" : "Follow"), systemImage: following ? "checkmark" : "plus").font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.bordered).buttonBorderShape(.capsule).tint(following ? .secondary : .accentColor)
            .sensoryFeedback(.selection, trigger: following)
        }
        .padding(.horizontal, 16)
    }

    private func performers(_ people: [VideoPerson]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(people) { person in
                    Button { router.open(person) } label: {
                        HStack(spacing: 8) {
                            VideoAvatar(person: person, size: 28)
                            Text(person.name).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                        }
                        .padding(.leading, 5).padding(.trailing, 13).frame(height: 38)
                        .background(Color(uiColor: .secondarySystemFill), in: Capsule())
                    }
                }
            }
            .buttonStyle(VideoPressStyle())
            .padding(.horizontal, 16)
        }
    }

    /// Categories and tags as Work Information draws tags: a tap lists them, a hold keeps one in the Tags tab.
    private func topics(_ detail: VideoDetail) -> some View {
        VideoFlow(spacing: 8) {
            ForEach(detail.categories) { category in
                topic(VideoTopic(kind: .category, name: category.name, ref: category.id), color: .accentColor) { router.open(category) }
            }
            ForEach(detail.tags.prefix(expanded ? 60 : 10), id: \.self) { tag in
                topic(VideoTopic(kind: .tag, name: tag), color: .secondary) { router.search(tag) }
            }
        }
        .padding(.horizontal, 16)
    }

    private func topic(_ topic: VideoTopic, color: Color, open: @escaping () -> Void) -> some View {
        let saved = store.isSaved(topic)
        return Button(action: open) {
            HStack(spacing: 4) {
                if saved { SavedTagStar(font: .caption) }
                Text(topic.name)
            }
            .foregroundStyle(color == .secondary ? Color.primary : color)
            .modifier(ArtworkTagPill(color: color == .secondary ? .gray : color))
            .modifier(SavedTagResponse(saved: saved))
        }
        .buttonStyle(.plain)
        .contextMenu { ArtworkTagMenu(copy: topic.name, saved: saved, save: { store.toggle(topic) }) }
        .accessibilityAction(named: L10n.text(saved ? "Remove Saved Tag" : "Save Tag")) { store.toggle(topic) }
    }

    private var placeholder: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Circle().fill(Color(uiColor: .secondarySystemFill)).frame(width: 44, height: 44)
                RoundedRectangle(cornerRadius: 5).fill(Color(uiColor: .secondarySystemFill)).frame(width: 160, height: 14)
            }
            RoundedRectangle(cornerRadius: 5).fill(Color(uiColor: .tertiarySystemFill)).frame(height: 32)
        }
        .padding(.horizontal, 16).videoShimmer()
    }

    private var upNext: some View {
        let queue = store.queue.filter { $0.id != item.id }
        let related = playback.related
        return VStack(alignment: .leading, spacing: 4) {
            if !queue.isEmpty || !related.isEmpty {
                HStack {
                    Text(L10n.text("video.upNext")).font(.headline)
                    if !queue.isEmpty {
                        // The whole list, to reorder or clear.
                        Button { router.showsQueue = true } label: {
                            HStack(spacing: 3) {
                                Text(String(queue.count)).monospacedDigit()
                                Image(systemName: "chevron.right").font(.caption2.weight(.bold))
                            }.font(.subheadline.weight(.semibold)).padding(.horizontal, 10).frame(height: 30)
                                .background(Color(uiColor: .secondarySystemFill), in: Capsule())
                        }
                        .buttonStyle(VideoPressStyle())
                        .accessibilityLabel(L10n.text("video.upNext"))
                        .accessibilityIdentifier("video.details.queue")
                    }
                    Spacer()
                    Toggle(L10n.text("Autoplay"), isOn: $autoplays).font(.footnote).foregroundStyle(.secondary)
                        .toggleStyle(.switch).controlSize(.mini).fixedSize().tint(VideoStyle.accent)
                        .onChange(of: autoplays) { _, value in VideoPreferences.autoplaysNext = value }
                }
                .padding(.horizontal, 16).padding(.bottom, 6)
            }
            ForEach(queue) { queued in row(queued, queued: true) }
            ForEach(related) { row($0, queued: false) }
        }
    }

    private func row(_ listed: VideoItem, queued: Bool) -> some View {
        Button { playback.open(listed) } label: {
            VideoRow(item: listed, subtitle: queued ? [L10n.text("In Up Next"), listed.uploader?.name].compactMap { $0 }.joined(separator: " · ") : nil)
                .padding(.horizontal, 16).padding(.vertical, 7)
        }
        .buttonStyle(VideoPressStyle(scale: 0.98))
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
                        .overlay { if let tile { Image(uiImage: tile).resizable().scaledToFill().transition(.opacity) } }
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
