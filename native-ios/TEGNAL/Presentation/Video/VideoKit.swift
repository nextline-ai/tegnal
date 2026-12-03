import SwiftUI

/// Words and numbers as video mode writes them.
enum VideoText {
    /// 2_800_000 → "2.8M" ("280만" in Korean).
    static func compact(_ value: Int) -> String {
        value.formatted(.number.notation(.compactName).locale(Locale(identifier: L10n.language)))
    }
    static func views(_ value: Int) -> String { L10n.text("%@ views", compact(value)) }

    /// Who uploaded it, how many watched and when, on one line.
    static func byline(_ item: VideoItem, showsUploader: Bool = true) -> String {
        var parts: [String] = []
        if showsUploader, let name = item.uploader?.name, !name.isEmpty { parts.append(name) }
        if let count = item.views { parts.append(views(count)) }
        if let rating = item.rating { parts.append("\(rating)%") }
        return parts.joined(separator: " · ")
    }

    static func title(_ sort: VideoSort) -> String {
        switch sort {
        case .featured: return L10n.text("Featured")
        case .hot: return L10n.text("Hot")
        case .mostViewed: return L10n.text("Most Viewed")
        case .topRated: return L10n.text("Top Rated")
        case .newest: return L10n.text("Newest")
        case .longest: return L10n.text("Longest")
        }
    }
    static func title(_ period: VideoPeriod) -> String {
        switch period {
        case .day: return L10n.text("Today")
        case .week: return L10n.text("This Week")
        case .month: return L10n.text("This Month")
        case .year: return L10n.text("This Year")
        case .all: return L10n.text("All Time")
        }
    }
    static func title(_ length: VideoLength) -> String {
        switch length {
        case .any: return L10n.text("Any Length")
        case .short: return L10n.text("Under 10 min")
        case .medium: return L10n.text("10–30 min")
        case .long: return L10n.text("Over 30 min")
        }
    }
    static func title(_ production: VideoProduction) -> String {
        switch production {
        case .any: return L10n.text("Any Production")
        case .professional: return L10n.text("Professional")
        case .homemade: return L10n.text("Homemade")
        }
    }
    static func title(_ kind: VideoPerson.Kind) -> String {
        switch kind {
        case .model: return L10n.text("Model")
        case .pornstar: return L10n.text("Performer")
        case .channel: return L10n.text("Channel")
        case .user: return L10n.text("Uploader")
        }
    }
    static func message(_ error: VideoError) -> (title: String, detail: String, symbol: String) {
        switch error {
        case .removed:
            return (L10n.text("Video Unavailable"), L10n.text("This video was removed or turned off by its uploader."), "film.stack")
        case .regionBlocked:
            return (L10n.text("Not Available Here"), L10n.text("The website does not show this video in your country."), "globe")
        case .membersOnly:
            return (L10n.text("Members Only"), L10n.text("The website plays this video for paying members only."), "lock")
        case .blocked:
            return (L10n.text("Can’t Reach the Website"), L10n.text("The website did not answer. Check your connection, or turn on Bypass Network Filtering in Settings, then try again."), "wifi.exclamationmark")
        case .unreadable, .http:
            return (L10n.text("Couldn’t Load"), L10n.text("The website answered in a way this app could not read. Try again in a moment."), "exclamationmark.triangle")
        }
    }
}

/// The accent video mode uses for progress, the playing mark and selected chips.
enum VideoStyle {
    static let accent = Color(red: 1, green: 0.56, blue: 0.0)
    /// The accent as words and marks on the page: deeper in light appearance, where the bright orange reads at only 2.3:1.
    static let accentText = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 1, green: 0.56, blue: 0, alpha: 1)
        : UIColor(red: 0xC2 / 255, green: 0x41 / 255, blue: 0x0C / 255, alpha: 1) })
    static let accentTextHex = (light: "C2410C", dark: "FF8F00")
    static let cardRadius: CGFloat = 16
}

/// A video's picture from the cache, 16:9, with a quiet placeholder while it loads.
struct VideoThumbnail: View {
    let item: VideoItem
    @State private var image: UIImage?
    @State private var retry = 0

    var body: some View {
        Color(uiColor: .secondarySystemFill)
            .overlay {
                // With Censor on, only a strong blur of the picture.
                CensorVeiled(image ?? VideoThumbnailCache.shared.cached(item)) { image in
                    if let image {
                        Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
                    } else {
                        Image(systemName: "play.rectangle.fill").font(.title).foregroundStyle(.quaternary)
                    }
                }
            }
            .clipped()
            .task(id: "\(item.id):\(retry)") {
                if let cached = VideoThumbnailCache.shared.cached(item) { image = cached; return }
                let loaded = await VideoThumbnailCache.shared.image(for: item)
                withAnimation(.easeOut(duration: 0.2)) { image = loaded }
            }
            // A website that paused pictures answers again: a missing one is asked for once more.
            .onReceive(NotificationCenter.default.publisher(for: SiteCooldown.changed)) { _ in
                if image == nil, let host = item.thumbnailURL?.host, SiteCooldown.shared.cooling(host) == nil { retry += 1 }
            }
            .accessibilityHidden(true)
    }
}

/// A picture by its address: a person's face, a category's tile.
struct VideoRemoteImage: View {
    let url: URL?
    var symbol = "person.fill"
    @State private var image: UIImage?

    var body: some View {
        Color(uiColor: .secondarySystemFill)
            .overlay {
                CensorVeiled(image ?? url.flatMap({ VideoThumbnailCache.shared.cached($0) })) { image in
                    if let image {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else {
                        Image(systemName: symbol).foregroundStyle(.tertiary)
                    }
                }
            }
            .clipped()
            .task(id: url) {
                guard let url else { image = nil; return }
                image = await VideoThumbnailCache.shared.image(url: url)
            }
            .accessibilityHidden(true)
    }
}

struct VideoAvatar: View {
    let person: VideoPerson
    var size: CGFloat = 40
    var body: some View {
        Group {
            if person.avatarURL != nil {
                VideoRemoteImage(url: person.avatarURL)
            } else {
                // Lists name the uploader without a picture; their initial stands in.
                LinearGradient(colors: Self.colors(for: person.id), startPoint: .topLeading, endPoint: .bottomTrailing)
                    .overlay { Text(String(person.name.prefix(1)).uppercased()).font(.system(size: size * 0.42, weight: .bold, design: .rounded)).foregroundStyle(.white) }
            }
        }
        .frame(width: size, height: size)
        .clipShape(person.kind == .channel ? AnyShape(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)) : AnyShape(Circle()))
        .accessibilityHidden(true)
    }

    static func colors(for key: String) -> [Color] {
        let palette: [[Color]] = [[.orange, .pink], [.purple, .blue], [.teal, .green], [.indigo, .purple], [.pink, .red], [.blue, .cyan]]
        let sum = key.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 9973 }
        return palette[sum % palette.count]
    }
}

/// A light sweeping across a placeholder while its content loads.
private struct VideoShimmer: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: CGFloat = -1
    func body(content: Content) -> some View {
        content
            .overlay {
                if !reduceMotion {
                    GeometryReader { proxy in
                        LinearGradient(colors: [.clear, Color.white.opacity(0.14), .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: proxy.size.width * 0.6)
                            .offset(x: phase * proxy.size.width * 1.4)
                    }
                    .allowsHitTesting(false)
                }
            }
            .clipped()
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.linear(duration: 1.3).repeatForever(autoreverses: false)) { phase = 1 }
            }
    }
}

extension View {
    func videoShimmer() -> some View { modifier(VideoShimmer()) }
}

/// A small label over a picture, drawn as the other libraries draw a work's page count and language.
struct VideoBadge: View {
    @Environment(\.artworkCellStyle) private var style
    @ScaledMetric(relativeTo: .caption2) private var size: CGFloat = 11
    /// Parts shown in one capsule, split by a thin line: "HD | 10:12".
    let parts: [String]
    init(text: String) { parts = [text] }
    init(parts: [String]) { self.parts = parts }
    var body: some View {
        HStack(spacing: style.inset(4)) {
            ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                if index > 0 { Rectangle().fill(.primary.opacity(0.55)).frame(width: 1, height: style.fontSize(size) * 0.85) }
                Text(verbatim: part).monospacedDigit()
            }
        }
        .font(.system(size: style.fontSize(size), weight: .bold)).lineLimit(1).fixedSize()
        .padding(.horizontal, max(4, style.inset(6))).padding(.vertical, max(2, style.inset(2)))
        .background(.ultraThinMaterial, in: Capsule())
    }
}

/// A video kept on this device: a black check on white at the picture's top left, shaped and spaced
/// like the length badge at the bottom (same type size, padding and inset from the corner), so it
/// follows the picture's rounded corner, as comics' downloaded mark follows the page badge.
struct VideoDownloadedBadge: View {
    @Environment(\.artworkCellStyle) private var style
    @ScaledMetric(relativeTo: .caption2) private var size: CGFloat = 11
    /// The length badge's own inset where it is placed by hand (the list rows); nil uses the grid's.
    var inset: CGFloat?
    var body: some View {
        Text(Image(systemName: "checkmark")).font(.system(size: style.fontSize(size), weight: .bold)).foregroundStyle(.black)
            .lineLimit(1).fixedSize()
            .padding(.horizontal, max(4, style.inset(6))).padding(.vertical, max(2, style.inset(2)))
            .background(.white, in: Capsule())
            .padding(inset ?? style.inset(6))
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// How far a video was watched, along the bottom edge of its picture.
struct VideoWatchedBar: View {
    let watch: VideoWatch?
    var body: some View {
        if let watch, watch.position > 5 {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Rectangle().fill(.white.opacity(0.3))
                    Rectangle().fill(VideoStyle.accent).frame(width: proxy.size.width * (watch.finished ? 1 : watch.fraction))
                }
            }.frame(height: 3)
        }
    }
}

/// What a video's card does on a double tap and on a hold, as Settings has them. The defaults are
/// comics mode's: a double tap adds it to Up Next and a hold saves it.
enum VideoCardAction: String, CaseIterable, Identifiable {
    case none, save, upNext, folder, menu
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: L10n.text("No Action")
        case .save: L10n.text("Save")
        case .upNext: L10n.text("video.addToUpNext")
        case .folder: L10n.text("Save to Folder")
        case .menu: L10n.text("Show Menu")
        }
    }
    static let doubleTapKey = "video.gesture.doubleTap"
    static let holdKey = "video.gesture.hold"
    static let doubleTapChoices: [VideoCardAction] = [.none, .upNext, .save, .folder]
    static let holdChoices: [VideoCardAction] = [.save, .upNext, .folder, .menu]
    static var doubleTap: VideoCardAction {
        ContentPreferences.defaults.string(forKey: doubleTapKey).flatMap(VideoCardAction.init(rawValue:)).flatMap { doubleTapChoices.contains($0) ? $0 : nil } ?? .upNext
    }
    static var hold: VideoCardAction {
        ContentPreferences.defaults.string(forKey: holdKey).flatMap(VideoCardAction.init(rawValue:)).flatMap { holdChoices.contains($0) ? $0 : nil } ?? .save
    }
}

/// A short notice over video mode's tabs: what was just saved or queued, and a way to file it.
struct VideoNotice: Identifiable, Equatable {
    let id = UUID()
    var symbol: String
    var tint: Color
    var message: String
    /// The video just saved, while the notice offers to change its folder.
    var filing: VideoItem?
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

@MainActor enum VideoActions {
    /// Saves a video or takes it out of the library, and says so.
    static func toggleSaved(_ item: VideoItem, store: VideoStore = .shared) {
        if store.toggleSaved(item) {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            VideoRouter.shared.notice = VideoNotice(symbol: "bookmark.fill", tint: .yellow, message: L10n.text("video.savedNotice"), filing: item)
        } else {
            UISelectionFeedbackGenerator().selectionChanged()
            VideoRouter.shared.notice = VideoNotice(symbol: "bookmark.slash", tint: .secondary, message: L10n.text("video.unsavedNotice"))
        }
    }

    static func enqueue(_ item: VideoItem, next: Bool = false, store: VideoStore = .shared) {
        store.enqueue(item, next: next)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        VideoRouter.shared.notice = VideoNotice(symbol: "text.line.last.and.arrowtriangle.forward", tint: VideoStyle.accentText, message: L10n.text("video.queuedNotice"))
    }

    static func filed(_ item: VideoItem, in folder: VideoFolder) {
        VideoRouter.shared.notice = VideoNotice(symbol: "bookmark.fill", tint: .yellow, message: L10n.text("Saved to folder '%@'", folder.name), filing: item)
    }

    static func perform(_ action: VideoCardAction, on item: VideoItem) {
        switch action {
        case .save: toggleSaved(item)
        case .upNext: enqueue(item)
        case .folder: VideoRouter.shared.filing = item
        case .none, .menu: break
        }
    }
}

/// The notice itself, drawn as the other libraries draw theirs after a save.
struct VideoNoticeOverlay: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var router = VideoRouter.shared
    var body: some View {
        VStack {
            Spacer(minLength: 0)
            if let notice = router.notice {
                HStack(spacing: 12) {
                    Label { Text(notice.message).font(.subheadline.weight(.semibold)).lineLimit(1) } icon: {
                        Image(systemName: notice.symbol).foregroundStyle(notice.tint)
                    }
                    .accessibilityElement(children: .ignore).accessibilityLabel(notice.message)
                    .accessibilityIdentifier("video.notice")
                    if let item = notice.filing {
                        Button(L10n.text("Change Folder")) { router.filing = item; router.notice = nil }
                            .font(.subheadline.weight(.semibold)).fixedSize().accessibilityIdentifier("video.notice.folder")
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 12)
                .background(.regularMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                .padding(16)
                .transition(.opacity.combined(with: reduceMotion ? .identity : .scale(scale: 0.96)))
                .id(notice.id)
            }
        }
        // Above the tabs and whichever bar sits over them.
        .padding(.bottom, 57 + (VideoBarClearance.active ? VideoMiniPlayer.height + 8 : 0))
        .frame(maxWidth: .infinity)
        .allowsHitTesting(router.notice?.filing != nil)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: router.notice?.id)
        .announcesNotice(router.notice.map { $0.filing != nil ? $0.message + ". " + L10n.text("Change Folder") : $0.message }, id: router.notice?.id)
        .task(id: router.notice?.id) {
            guard let current = router.notice else { return }
            do { try await Task.sleep(for: .seconds(current.filing != nil ? 5 : 3)); if router.notice?.id == current.id { router.notice = nil } } catch { }
        }
    }
}

/// A press that gives a little, as a physical key does.
struct VideoPressStyle: ButtonStyle {
    var scale: CGFloat = 0.96
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}

/// Lays chips out in rows, wrapping to the next when one is full.
struct VideoFlow: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews: subviews).size
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, origin) in arrange(width: bounds.width, subviews: subviews).origins.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }
    private func arrange(width: CGFloat, subviews: Subviews) -> (size: CGSize, origins: [CGPoint]) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (CGSize(width: widest, height: y + rowHeight), origins)
    }
}

/// What a list shows when it could not be read.
struct VideoFailureView: View {
    let error: VideoError
    let retry: () -> Void
    var body: some View {
        let message = VideoText.message(error)
        ContentUnavailableView {
            Label(message.title, systemImage: message.symbol)
        } description: {
            Text(message.detail)
        } actions: {
            Button(L10n.text("Try Again"), action: retry).buttonStyle(.borderedProminent).accessibilityIdentifier("video.retry")
        }
    }
}

/// The actions a video offers wherever it is listed.
struct VideoItemMenu: View {
    let item: VideoItem
    var store: VideoStore = .shared
    var openUploader: ((VideoPerson) -> Void)?
    var body: some View {
        Button {
            VideoPlayback.shared.open(item)
        } label: { Label(L10n.text("video.play"), systemImage: "play.fill") }
        Button {
            VideoActions.enqueue(item, next: true)
        } label: { Label(L10n.text("Play Next"), systemImage: "text.line.first.and.arrowtriangle.forward") }
        Button {
            VideoActions.enqueue(item)
        } label: { Label(L10n.text("video.addToUpNext"), systemImage: "text.line.last.and.arrowtriangle.forward") }
        Divider()
        Button {
            VideoActions.toggleSaved(item)
        } label: {
            store.isSaved(item) ? Label(L10n.text("Remove from Saved"), systemImage: "bookmark.slash") : Label(L10n.text("Save"), systemImage: "bookmark")
        }
        Button { VideoRouter.shared.filing = item } label: { Label(L10n.text("Save to Folder"), systemImage: "folder") }
        if VideoDownloads.shared.download(for: item) == nil {
            Button { VideoDownloads.shared.add(item) } label: { Label(L10n.text("video.download"), systemImage: "arrow.down.circle") }
        } else {
            Button(role: .destructive) { VideoDownloads.shared.remove(item) } label: { Label(L10n.text("video.removeDownload"), systemImage: "trash") }
        }
        if let uploader = item.uploader, let openUploader {
            Button { openUploader(uploader) } label: { Label(uploader.name, systemImage: "person.crop.circle") }
        }
        ShareLink(item: VideoSources.current.shareURL(key: item.key)) { Label(L10n.text("Share"), systemImage: "square.and.arrow.up") }
    }
}

/// Keeps a video on the device, as comics' viewer keeps a work: a ring turns around the icon and fills
/// while the file comes ("Downloading"), the icon is filled once it is whole ("Downloaded"). Tapping
/// a finished one asks before deleting it; tapping one still coming asks before cancelling it, and
/// offers to try again when it stopped.
struct VideoDownloadButton: View {
    let item: VideoItem
    /// The label's inside height (and least width), to stand as tall as a button beside it; nil keeps its own size.
    var side: CGFloat?
    /// A round glyph drawn at the headline size looks smaller than Save's bookmark (a tall glyph) at the same size: this one is
    /// drawn larger, in the same weight, so the two stand as tall as each other (2026-11-30, owner).
    @ScaledMetric(relativeTo: .headline) private var glyphSize: CGFloat = 18.5
    @State private var confirmingDelete = false
    @State private var confirmingCancel = false
    private var glyph: Font { side == nil ? .headline : .system(size: glyphSize, weight: .semibold) }
    private var downloads: VideoDownloads { .shared }
    var body: some View {
        let downloaded = downloads.isDownloaded(item)
        let progress = downloads.unfinishedProgress(item)
        // The ring stands where the round glyph stood, as wide.
        let ring = side == nil ? 20 : glyphSize + 2
        Button {
            if downloaded { confirmingDelete = true }
            else if progress != nil { confirmingCancel = true }
            else { downloads.add(item); UISelectionFeedbackGenerator().selectionChanged() }
        } label: {
            Group {
                if let progress {
                    Image(systemName: "arrow.down").font(.system(size: ring * 0.5, weight: .semibold))
                        .frame(width: ring, height: ring)
                        .overlay { DownloadProgressRing(progress: progress, lineWidth: 2.5) }
                } else {
                    Image(systemName: downloaded ? "arrow.down.circle.fill" : "arrow.down.circle").font(glyph)
                }
            }
            .frame(minWidth: side, minHeight: side)
        }
        .alert(L10n.text("Cancel Download?"), isPresented: $confirmingCancel) {
            Button(L10n.text("Cancel Download"), role: .destructive) {
                downloads.remove(item)
                VideoRouter.shared.notice = VideoNotice(symbol: "xmark.circle", tint: .secondary, message: L10n.text("Download canceled"))
            }.accessibilityIdentifier("video.download.cancel")
            // Stopped (it failed): start it again.
            if downloads.isStalled(item) { Button(L10n.text("Resume")) { downloads.add(item) } }
            Button(L10n.text("Keep Downloading"), role: .cancel) {}
        } message: { Text(L10n.text("What was downloaded so far is deleted.")) }
        .alert(L10n.text("Delete Download?"), isPresented: $confirmingDelete) {
            Button(L10n.text("Delete"), role: .destructive) {
                downloads.remove(item)
                VideoRouter.shared.notice = VideoNotice(symbol: "trash", tint: .secondary, message: L10n.text("Download deleted"))
            }.accessibilityIdentifier("video.download.delete")
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: { Text(L10n.text("This removes the downloaded files from this device.")) }
        .accessibilityLabel(L10n.text(downloaded ? "Downloaded" : progress != nil ? "Downloading" : "video.download"))
        .accessibilityValue(progress.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "")
        .accessibilityIdentifier(downloaded ? "video.download.done" : progress != nil ? "video.download.progress" : "video.download")
    }
}

extension VideoText {
    /// How a download stands, in a few words; nil for a video not being kept.
    @MainActor static func state(_ entry: VideoDownload?, progress: Double) -> String? {
        guard let entry else { return nil }
        switch entry.state {
        case .waiting: return L10n.text("video.download.waiting")
        case .loading: return L10n.text("video.download.loading", String(Int(progress * 100)))
        case .failed: return L10n.text("video.download.failed")
        case .done: return ByteCountFormatter.string(fromByteCount: entry.bytes, countStyle: .file) + (entry.height > 0 ? " · \(entry.height)p" : "")
        }
    }
}
