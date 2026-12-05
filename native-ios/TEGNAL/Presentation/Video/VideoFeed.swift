import AVFoundation
import SwiftUI

private struct VideoSourceKey: EnvironmentKey {
    static let defaultValue: (any VideoProviding)? = nil
}
extension EnvironmentValues {
    /// The website video mode reads from: the chosen website's reader, looked up each time it is asked for,
    /// so a list never reads with the reader of the website chosen before (a fixture in UI tests).
    var videoSource: any VideoProviding {
        get {
            self[VideoSourceKey.self] ?? VideoSources.currentReader
        }
        set { self[VideoSourceKey.self] = newValue }
    }
}

extension VideoSources {
    /// The chosen website's reader as the screens use it (a fixture in UI tests).
    nonisolated static var currentReader: any VideoProviding {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--video-ui-test") { return MainActor.assumeIsolated { VideoUITestSupport.source } }
        #endif
        return current
    }
}

extension PageJump {
    /// A tube website numbers the pages of its listings, searches and people's pages (`page=N`, as
    /// its own pager links them), so any page is one request. Its front page is one page only.
    static func video(_ scope: VideoFeedRequest.Scope) -> PageJump {
        if case .home = scope { return .unavailable }
        return .numbered(lastPage: nil)
    }
}

/// One list of videos, read a page at a time as the person scrolls.
@MainActor @Observable
final class VideoFeedLoader {
    enum Phase: Equatable { case idle, loading, loaded, failed(VideoError) }
    private(set) var items: [VideoItem] = []
    private(set) var phase: Phase = .idle
    private(set) var hasMore = true
    private(set) var loadingMore = false
    private(set) var total: Int?
    private(set) var request: VideoFeedRequest?
    /// The last page read.
    private(set) var page = 0
    /// The page the list starts on: 1, or the page a jump went to.
    private(set) var firstPage = 1
    @ObservationIgnored private var seen: Set<String> = []
    @ObservationIgnored private var task: Task<Void, Never>?

    /// Reads the first page of a request, or `startPage` with the one request the website's own
    /// "page N" link makes. The list on screen stays until the new one arrives when `keeps` is set,
    /// as a pull to refresh wants.
    func load(_ request: VideoFeedRequest, source: any VideoProviding, keeps: Bool = false, startPage: Int = 1) async {
        task?.cancel()
        self.request = request
        if !keeps { items = []; seen = [] }
        if items.isEmpty { phase = .loading }
        firstPage = PageJump.video(request.scope).page(startPage) ?? 1
        page = firstPage - 1
        hasMore = true
        let work = Task { await self.next(source: source, replacing: true) }
        task = work
        await work.value
    }

    /// A pull to refresh: the website is asked again, past the short memory of lists, and the list on
    /// screen stays until the new one arrives.
    func refresh(_ request: VideoFeedRequest, source: any VideoProviding, startPage: Int = 1) async {
        await source.forgetLists()
        await load(request, source: source, keeps: true, startPage: startPage)
    }

    func loadMoreIfNeeded(after item: VideoItem, source: any VideoProviding) {
        guard hasMore, !loadingMore, phase == .loaded, let index = items.firstIndex(where: { $0.id == item.id }), index >= items.count - 6 else { return }
        loadingMore = true
        task = Task { await self.next(source: source, replacing: false) }
    }

    private func next(source: any VideoProviding, replacing: Bool) async {
        guard let request else { return }
        defer { loadingMore = false }
        do {
            let result = try await source.feed(request, page: page + 1)
            guard !Task.isCancelled, self.request == request else { return }
            page += 1
            if replacing { items = []; seen = [] }
            let fresh = result.items.filter { seen.insert($0.id).inserted }
            items += fresh
            total = result.total ?? total
            // A page that brought nothing new is the end, whatever the website's page links say.
            hasMore = result.hasMore && !fresh.isEmpty
            phase = .loaded
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled, self.request == request else { return }
            if items.isEmpty { phase = .failed(error as? VideoError ?? .blocked) } else { hasMore = false; phase = .loaded }
        }
    }
}

/// Plays the short clip of whichever card sits in the middle of the screen. One player for all lists.
@MainActor @Observable
final class VideoPreviewer {
    static let shared = VideoPreviewer()
    @ObservationIgnored let player: AVPlayer = {
        let player = AVPlayer()
        player.isMuted = true
        player.allowsExternalPlayback = false
        player.preventsDisplaySleepDuringVideoPlayback = false
        return player
    }()
    /// The card whose clip is on screen.
    private(set) var playing: String?
    @ObservationIgnored private var candidates: [String: VideoItem] = [:]
    @ObservationIgnored private var order: [String] = []
    @ObservationIgnored private var dwell: Task<Void, Never>?
    /// When the list last moved. A clip starts only after the list has rested this long: one card, one clip, and none
    /// while the person is looking through the list.
    @ObservationIgnored private var lastMove = Date.distantPast
    static let rest: TimeInterval = 2
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var loop: NSObjectProtocol?
    @ObservationIgnored var headers: [String: String] = [:]
    /// Lists stop previewing while the full player covers them or the app is elsewhere.
    var suspended = false { didSet { if suspended != oldValue { suspended ? stop() : schedule() } } }

    static var allowed: Bool {
        // With Censor on no clip plays: lists show only a strong blur of each video's picture.
        if ReaderPreferences.booruDefaults.bool(forKey: CensorSettings.enabledKey) { return false }
        // Previews start on their own, so they also follow Accessibility's Auto-Play Video Previews switch.
        if ProcessInfo.processInfo.isLowPowerModeEnabled || UIAccessibility.isReduceMotionEnabled || !UIAccessibility.isVideoAutoplayEnabled { return false }
        switch VideoPreferences.previews {
        case .always: return !VideoNetwork.shared.isConstrained
        case .wifi: return !VideoNetwork.shared.isExpensive && !VideoNetwork.shared.isConstrained
        case .never: return false
        }
    }

    /// A card came into, or left, the middle band of the screen.
    func report(_ item: VideoItem, centered: Bool) {
        if centered {
            guard item.previewURL != nil else { return }
            candidates[item.id] = item
            order.removeAll { $0 == item.id }
            order.append(item.id)
        } else {
            candidates[item.id] = nil
            order.removeAll { $0 == item.id }
        }
        schedule()
    }

    /// The list moved: the wait for a clip starts over (a clip already playing keeps playing while its card stays in the middle).
    func moved() { lastMove = Date() }

    private func schedule() {
        let target = suspended || !Self.allowed ? nil : order.last
        guard target != playing else { return }
        dwell?.cancel()
        if playing != nil, target != playing { stop() }
        guard let target, let item = candidates[target] else { return }
        // A card must rest in the middle with the list still for a while; scrolling starts the wait over.
        dwell = Task {
            while true {
                let quiet = Date().timeIntervalSince(lastMove)
                if quiet >= Self.rest { break }
                try? await Task.sleep(for: .seconds(Self.rest - quiet))
                if Task.isCancelled { return }
            }
            guard order.last == target, !suspended else { return }
            start(item)
        }
    }

    private func start(_ item: VideoItem) {
        guard let url = item.previewURL else { return }
        let playerItem = AVPlayerItem(asset: AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers]))
        playerItem.preferredForwardBufferDuration = 2
        if let loop { NotificationCenter.default.removeObserver(loop) }
        loop = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: playerItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.player.seek(to: .zero); self?.player.play() }
        }
        statusObservation = playerItem.observe(\.status, options: [.new]) { [weak self] observed, _ in
            let ready = observed.status == .readyToPlay
            Task { @MainActor in
                guard let self, self.player.currentItem === observed, ready else { return }
                // The picture gives way to the clip only once the clip has a frame to show.
                withAnimation(.easeOut(duration: 0.25)) { self.playing = item.id }
            }
        }
        player.replaceCurrentItem(with: playerItem)
        player.play()
    }

    func stop() {
        dwell?.cancel()
        statusObservation = nil
        if playing != nil { playing = nil }
        player.replaceCurrentItem(with: nil)
    }
}

private struct VideoPreviewSurface: UIViewRepresentable {
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
    }
    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        let layer = view.layer as! AVPlayerLayer
        layer.player = VideoPreviewer.shared.player
        layer.videoGravity = .resizeAspectFill
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: Surface, context: Context) {}
    static func dismantleUIView(_ view: Surface, coordinator: ()) { (view.layer as! AVPlayerLayer).player = nil }
}

/// A video's picture as lists show it: the clip while it rests mid-screen, its length, whether it is
/// saved and how far it was watched.
struct VideoPicture: View {
    let item: VideoItem
    var previews = true
    /// Off in the person's own lists, where every video is a saved one.
    var showsSaved = true
    @Environment(\.artworkCellStyle) private var style
    @ScaledMetric(relativeTo: .caption2) private var markSize: CGFloat = 13
    private var store: VideoStore { .shared }
    private var previewer: VideoPreviewer { .shared }
    @SwiftUI.AppStorage(CensorSettings.enabledKey, store: ReaderPreferences.booruDefaults) private var censored = false

    var body: some View {
        Color.black
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay { VideoThumbnail(item: item) }
            .overlay { if previews, !censored, previewer.playing == item.id { VideoPreviewSurface().transition(.opacity) } }
            .overlay(alignment: .bottomTrailing) {
                let parts = (item.isHD ? ["HD"] : []) + (item.duration > 0 ? [VideoFormat.duration(item.duration)] : [])
                if !parts.isEmpty { VideoBadge(parts: parts).padding(style.inset(6)) }
            }
            .overlay(alignment: .topLeading) {
                let downloaded = VideoDownloads.shared.isDownloaded(item)
                HStack(alignment: .top, spacing: 0) {
                    // Kept on this device: it plays from here.
                    if downloaded { VideoDownloadedBadge() }
                    if showsSaved, store.isSaved(item) {
                        // The mark comics wear once bookmarked.
                        Image(systemName: "bookmark.fill").font(.system(size: style.fontSize(markSize))).foregroundStyle(.yellow)
                            .padding(style.inset(8)).background(.ultraThinMaterial, in: Circle()).padding(style.inset(downloaded ? 2 : 8))
                            .transition(.scale(scale: 0.4).combined(with: .opacity))
                    }
                }
            }
            .overlay(alignment: .bottom) { VideoWatchedBar(watch: store.watch(for: item)) }
            .clipShape(RoundedRectangle(cornerRadius: style.radius(12), style: .continuous))
            .animation(.spring(duration: 0.3, bounce: 0.4), value: store.isSaved(item))
    }
}

/// A video in a grid, lettered as the other libraries letter a work: the title, then who and how many.
struct VideoCard: View {
    let item: VideoItem
    var showsUploader = true
    /// Shown in the byline's place: how much is left, when it was watched.
    var caption: String?
    var previews = true
    var showsSaved = true
    @Environment(\.artworkCellStyle) private var style
    @ScaledMetric(relativeTo: .subheadline) private var titleSize: CGFloat = 15
    @ScaledMetric(relativeTo: .caption) private var captionSize: CGFloat = 12
    @Environment(\.feedTitleTarget) private var titleTarget
    @State private var titleState = FeedTitleState()
    private var shownTitle: String { titleState.shown(item.title, target: titleTarget) }

    var body: some View {
        VStack(alignment: .leading, spacing: style.inset(6)) {
            VideoPicture(item: item, previews: previews, showsSaved: showsSaved)
            VStack(alignment: .leading, spacing: style.inset(2)) {
                Text(shownTitle).font(.system(size: style.fontSize(titleSize, minimum: 10), weight: .medium))
                    .foregroundStyle(.primary).lineLimit(2).multilineTextAlignment(.leading)
                let line = caption ?? VideoText.byline(item, showsUploader: showsUploader)
                if !line.isEmpty {
                    Text(line).font(.system(size: style.fontSize(captionSize, minimum: 9))).foregroundStyle(.secondary).lineLimit(1)
                }
            }.padding(.horizontal, style.inset(2))
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(shownTitle)
        .accessibilityValue([VideoFormat.duration(item.duration), caption ?? VideoText.byline(item),
                             VideoDownloads.shared.isDownloaded(item) ? L10n.text("Downloaded") : ""].filter { !$0.isEmpty }.joined(separator: ", "))
        // Titles translate only while they are shown, and only where video mode turned it on.
        .task(id: FeedTitleState.id(item.title, target: titleTarget)) {
            if let loaded = await FeedTitleState.load(item.title, target: titleTarget) { titleState = loaded }
        }
    }
}

/// A card in a website's list: a tap plays it, and a double tap and a hold do what Settings gives them.
struct VideoFeedCell: View {
    let item: VideoItem
    var showsUploader = true
    var caption: String?
    var openUploader: ((VideoPerson) -> Void)?
    @Environment(\.isDisplayedAppModeActive) private var active
    @Environment(\.videoSource) private var source
    @SwiftUI.AppStorage(VideoCardAction.doubleTapKey, store: ContentPreferences.defaults) private var doubleTapChoice = ""
    @SwiftUI.AppStorage(VideoCardAction.holdKey, store: ContentPreferences.defaults) private var holdChoice = ""
    private var previewer: VideoPreviewer { .shared }
    private var store: VideoStore { .shared }

    var body: some View {
        // Read through the stored values so a change in Settings redraws the cell.
        let _ = (doubleTapChoice, holdChoice)
        let doubleTap = VideoCardAction.doubleTap, hold = VideoCardAction.hold
        VideoCard(item: item, showsUploader: showsUploader, caption: caption)
            .modifier(ThumbnailTaps(tap: { VideoPlayback.shared.open(item) }, doubleTap: doubleTap == .none ? nil : { VideoActions.perform(doubleTap, on: item) }))
            // The page is asked for while a second tap may still come, so playing starts no later for the wait.
            .simultaneousGesture(TapGesture().onEnded { if doubleTap != .none { let source = source, key = item.key; Task { _ = try? await source.detail(key: key) } } })
            .hoverEffect(.highlight)
            .modifier(VideoHold(action: hold, item: item, openUploader: openUploader))
            .onGeometryChange(for: Bool.self) { proxy in
                // The middle band of the screen: where the eye rests while scrolling.
                let frame = proxy.frame(in: .global), height = UIScreen.main.bounds.height
                return frame.midY > height * 0.2 && frame.midY < height * 0.62
            } action: { centered in
                previewer.report(item, centered: centered && active)
            }
            // Any movement of the list restarts the wait for a clip.
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { _ in previewer.moved() }
            .onDisappear { previewer.report(item, centered: false) }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { VideoPlayback.shared.open(item) }
            .accessibilityAction(named: L10n.text(store.isSaved(item) ? "Remove from Saved" : "Save")) { VideoActions.toggleSaved(item) }
            .accessibilityAction(named: L10n.text("video.addToUpNext")) { VideoActions.enqueue(item) }
            .accessibilityAction(named: L10n.text("Save to Folder")) { VideoRouter.shared.filing = item }
            .accessibilityIdentifier("video.card.\(item.key)")
    }
}

private struct VideoHold: ViewModifier {
    let action: VideoCardAction
    let item: VideoItem
    let openUploader: ((VideoPerson) -> Void)?
    @ViewBuilder func body(content: Content) -> some View {
        if action == .menu { content.contextMenu { VideoItemMenu(item: item, openUploader: openUploader) } }
        // As in comics mode: a hold does its action, and moving the finger soon after the hold carries the card to Up Next.
        else { content.workHold(carry: VideoCarry.shared.carry(item), bookmark: { VideoActions.perform(action, on: item) }) }
    }
}

/// A card in the person's own lists: a tap plays it, a hold opens its menu, and while choosing it is ticked.
struct VideoLibraryCell<Menu: View>: View {
    let item: VideoItem
    var caption: String?
    var selection: Binding<Set<String>>?
    var showsSaved = false
    @ViewBuilder var menu: () -> Menu

    var body: some View {
        Group {
            if let selection {
                Button {
                    if selection.wrappedValue.contains(item.id) { selection.wrappedValue.remove(item.id) } else { selection.wrappedValue.insert(item.id) }
                } label: {
                    VideoCard(item: item, caption: caption, previews: false, showsSaved: showsSaved).overlay(alignment: .topTrailing) {
                        Image(systemName: selection.wrappedValue.contains(item.id) ? "checkmark.circle.fill" : "circle")
                            .font(.title2).foregroundStyle(.white, .blue).padding(10)
                    }
                }
                .accessibilityValue(selection.wrappedValue.contains(item.id) ? L10n.text("Selected") : "")
            } else {
                Button { VideoPlayback.shared.open(item) } label: { VideoCard(item: item, caption: caption, previews: false, showsSaved: showsSaved) }
                    .contextMenu { menu() }
            }
        }
        .buttonStyle(.plain)
        .id(item.id)
        .accessibilityIdentifier("video.card.\(item.key)")
    }
}

/// The shape of a card, shown while a list loads.
struct VideoCardPlaceholder: View {
    @Environment(\.artworkCellStyle) private var style
    var body: some View {
        VStack(alignment: .leading, spacing: style.inset(6)) {
            RoundedRectangle(cornerRadius: style.radius(12), style: .continuous)
                .fill(Color(uiColor: .secondarySystemFill)).aspectRatio(16 / 9, contentMode: .fit)
            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: 4).fill(Color(uiColor: .secondarySystemFill)).frame(height: 13)
                RoundedRectangle(cornerRadius: 4).fill(Color(uiColor: .tertiarySystemFill)).frame(width: 110, height: 11)
            }.padding(.horizontal, style.inset(2))
        }
        .videoShimmer()
        .accessibilityHidden(true)
    }
}

/// A list of the website's videos in the shared grid, with what it shows while loading, empty or unreachable.
struct VideoFeedGrid: View {
    let loader: VideoFeedLoader
    var showsUploader = true
    var openUploader: ((VideoPerson) -> Void)?
    /// Leaves out videos by their id: ones already watched, in Smart.
    var hidden: Set<String> = []
    let retry: () -> Void
    @Environment(\.videoSource) private var source

    var body: some View {
        switch loader.phase {
        case .idle, .loading:
            ArtworkGrid(mode: .video, surroundingPadding: 16, topMarginScale: 0.5) { _ in
                ForEach(0..<8, id: \.self) { _ in VideoCardPlaceholder() }
            }
        case .failed(let error):
            VideoFailureView(error: error, retry: retry).padding(.top, 40)
        case .loaded:
            let items = hidden.isEmpty ? loader.items : loader.items.filter { !hidden.contains($0.id) }
            if items.isEmpty {
                ContentUnavailableView(L10n.text("No Videos"), systemImage: "play.rectangle.on.rectangle", description: Text(L10n.text("Nothing matched. Try other words or fewer filters.")))
                    .padding(.top, 40)
            } else {
                ArtworkGrid(mode: .video, surroundingPadding: 16, topMarginScale: 0.5) { _ in
                    ForEach(items) { item in
                        VideoFeedCell(item: item, showsUploader: showsUploader, openUploader: openUploader)
                            .onAppear { loader.loadMoreIfNeeded(after: item, source: source) }
                    }
                }
                if loader.hasMore { ProgressView(L10n.text("Loading")).padding(24) }
            }
        }
    }
}

/// A list of the website's videos as a screen, laid out as the other libraries lay out Explore: the
/// search field on top, the filters and the order under it, then the grid. Explore's root is one;
/// so is a search, a category and a person's page.
struct VideoFeedView: View {
    /// Nil at Explore's root, which wears the mode's own header.
    var title: String?
    @State private var request: VideoFeedRequest
    /// What an emptied search field goes back to.
    private let home: VideoFeedRequest
    @Environment(\.videoSource) private var source
    @Environment(\.isDisplayedAppModeActive) private var active
    @State private var loader = VideoFeedLoader()
    @State private var person: VideoPerson?
    @State private var searchText: String
    @State private var suggestions = VideoSuggestions()
    @State private var jumped: (request: VideoFeedRequest, page: Int)?
    @State private var choosingPage = false
    @State private var viewportHeight: CGFloat = 0
    @State private var confirmingHistoryClear = false
    @FocusState private var searchFocused: Bool
    private var store: VideoStore { .shared }
    private var router: VideoRouter { .shared }

    init(title: String? = nil, request: VideoFeedRequest) {
        self.title = title
        var home = request
        var text = ""
        if case .search(let query) = request.scope { text = query; home.scope = .browse; home.sort = .featured }
        self.home = home
        _request = State(initialValue: request)
        _searchText = State(initialValue: text)
    }

    /// Explore's root, in the order last chosen there.
    static func exploring() -> VideoFeedView {
        let defaults = ContentPreferences.defaults
        // Explore opens on the website's own main feed (its default order). An order kept from before
        // that was the rule, when Explore opened on Hot, is let go once.
        if !defaults.bool(forKey: "video.explore.mainFeed") {
            defaults.removeObject(forKey: "video.explore.sort")
            defaults.set(true, forKey: "video.explore.mainFeed")
        }
        var request = VideoFeedRequest()
        request.sort = VideoSort(rawValue: defaults.string(forKey: "video.explore.sort") ?? "") ?? .featured
        request.period = VideoPeriod(rawValue: ContentPreferences.defaults.string(forKey: "video.explore.period") ?? "") ?? .week
        return VideoFeedView(request: request)
    }

    private var isRoot: Bool { title == nil }
    private var query: String? { if case .search(let text) = request.scope { return text }; return nil }
    private var isPerson: Bool { if case .person = request.scope { return true }; return false }
    private var category: VideoCategory? { if case .category(let value) = request.scope { return value }; return nil }
    /// A category and a person's page list what they are; only the website's own lists can be searched.
    private var showsSearch: Bool { !isPerson && category == nil }
    private var trimmed: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// What the star in the title bar keeps in the Tags tab.
    private var topic: VideoTopic? {
        if let category { return VideoTopic(kind: .category, name: category.name, ref: category.id) }
        if let query, !isRoot { return VideoTopic(kind: .search, name: query) }
        return nil
    }

    var body: some View {
        ScrollViewReader { proxy in
        SearchScrollView(text: $searchText, focused: $searchFocused, prompt: L10n.text("Search videos"), identifier: "video.search", showsField: showsSearch, topID: "video.top", submit: { submit(searchText) }) {
            searchPanel
        } controls: {
            if person == nil { filters.padding(.horizontal, 16).padding(.top, 8) }
        } content: {
                LazyVStack(spacing: 8) {
                    if let person { VideoPersonHeader(person: person).padding(.bottom, 4); filters }
                    if loader.firstPage > 1 {
                        ExplorePageHeader(page: loader.firstPage, identifier: "video.page", previous: { jump(to: loader.firstPage - 1) }, first: { jump(to: 1) })
                    }
                    VideoFeedGrid(loader: loader, showsUploader: person == nil, openUploader: person == nil ? { router.open($0) } : nil,
                                  retry: { Task { await loader.load(request, source: source, startPage: startPage) } })
                }
                .padding(.horizontal, 16).padding(.bottom, 16).padding(.top, 8)
        }
        .clearTopScrollEdge()
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await loader.refresh(request, source: source, startPage: startPage) }
        .searchHistoryClearAlert(isPresented: $confirmingHistoryClear) { store.clearSearches() }
        .pageJumpPrompt(isPresented: $choosingPage, jump: PageJump.video(request.scope), suggested: loader.page + 1) { jump(to: $0) }
        .toolbar {
            // Quick Jump, then the site menu, on every list of the website; a pushed list's star comes first.
            ToolbarItem(placement: .topBarTrailing) {
                AppToolbarActions {
                    if let topic { VideoTopicStar(topic: topic) }
                    ExploreJumpMenu(jump: PageJump.video(request.scope), firstPage: loader.firstPage, identifier: "video.jump",
                                    top: { searchFocused = false; proxy.scrollTo("video.top", anchor: .top) },
                                    choosePage: { searchFocused = false; choosingPage = true }, first: { jump(to: 1) })
                    VideoSiteMenu(compact: true)
                }
            }
        }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewportHeight = $0 }
        .onChange(of: searchText) { _, text in
            // Emptying the field goes back to the list it started from.
            if text.isEmpty, query != nil, isRoot { request = home }
        }
        .task(id: request) {
            if isRoot, query == nil {
                ContentPreferences.defaults.set(request.sort.rawValue, forKey: "video.explore.sort")
                ContentPreferences.defaults.set(request.period.rawValue, forKey: "video.explore.period")
            }
            // Returning to the tab keeps the list and its place.
            // A list already read, or being read (another website chosen starts it at once), is not asked for twice.
            if loader.request == request, loader.phase == .loaded || loader.phase == .loading { return }
            await loader.load(request, source: source, startPage: startPage)
        }
        .task {
            guard case .person(let listed) = request.scope else { return }
            person = store.follows.first { $0.id == listed.id } ?? listed
            if let fresh = try? await source.profile(listed) { person = fresh; store.refresh(fresh) }
        }
        .task(id: "\(searchFocused):\(trimmed)") {
            guard searchFocused, !trimmed.isEmpty, trimmed != query else { suggestions = VideoSuggestions(); return }
            // Wait for a pause in typing before asking the website.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            if let found = try? await source.suggestions(trimmed), !Task.isCancelled { suggestions = found }
        }
        .videoMiniClearance()
        // Another website chosen: its own list, from the top.
        .onChange(of: VideoStore.shared.selectedSite?.id) { _, _ in switchedSite() }
        .modifier(VideoFeedTitle(title: title))
        .accessibilityIdentifier(isRoot ? "video.explore" : "video.feedScreen")
    }

    // MARK: Pages

    /// The page a jump went to, kept for the list it was made in; any other list starts on page 1.
    private var startPage: Int { jumped?.request == request ? jumped?.page ?? 1 : 1 }

    /// Goes straight to a page with the one request the website's own pager makes for it.
    private func jump(to page: Int) {
        guard let page = PageJump.video(request.scope).page(page) else { return }
        jumped = (request, page)
        Task { await loader.load(request, source: source, startPage: page) }
    }

    // MARK: Search

    @ViewBuilder private var searchPanel: some View {
        if searchFocused || confirmingHistoryClear {
            if trimmed.isEmpty {
                if !store.searches.isEmpty || !store.topics(.search).isEmpty {
                    SearchHistoryPanel(history: store.searches, saved: store.topics(.search).map(\.name), open: { searchText = $0; submit($0) },
                                       star: { store.toggle(VideoTopic(kind: .search, name: $0)) }, remove: { store.removeSearch($0) },
                                       confirmingClear: $confirmingHistoryClear)
                        .searchResultsPanel(height: SearchHistoryPanel.height(availableHeight: viewportHeight))
                }
            } else if !suggestionRows.isEmpty {
                suggestionList.searchResultsPanel(height: max(60, min(280, CGFloat(suggestionRows.count) * 47)))
            }
        }
    }

    private enum Suggestion: Identifiable {
        case query(String), person(VideoPerson)
        var id: String {
            switch self {
            case .query(let text): "q:" + text
            case .person(let person): "p:" + person.id
            }
        }
    }
    private var suggestionRows: [Suggestion] {
        suggestions.people.prefix(3).map(Suggestion.person) + suggestions.queries.prefix(8).map(Suggestion.query)
    }

    private var suggestionList: some View {
        let rows = suggestionRows
        return ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(rows) { row in
                    Button {
                        switch row {
                        case .query(let text): searchText = text; submit(text)
                        case .person(let person): searchFocused = false; router.open(person)
                        }
                    } label: {
                        HStack(spacing: 8) {
                            switch row {
                            case .query(let text):
                                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                                Text(text).foregroundStyle(.primary).lineLimit(1)
                            case .person(let person):
                                Image(systemName: person.kind == .channel ? "play.tv" : "person").foregroundStyle(.secondary)
                                Text(person.name).foregroundStyle(.primary).lineLimit(1)
                                Text(VideoText.title(person.kind)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 4)
                        }.searchSuggestionRow()
                    }
                    .accessibilityIdentifier("video.search.suggestion")
                    if row.id != rows.last?.id { Divider() }
                }
            }
        }.buttonStyle(.plain)
    }

    private func submit(_ text: String) {
        searchFocused = false
        suggestions = VideoSuggestions()
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { if query != nil { request = home }; return }
        store.recordSearch(text)
        UsageRecorder.shared.add(.searches, .video)
        var next = request
        if query == nil { next.sort = .featured }
        next.scope = .search(text)
        request = next
    }

    // MARK: Filters

    /// What the chosen kind of website offers its lists.
    private var capabilities: VideoCapabilities { (VideoStore.shared.selectedSite?.engine ?? .tube).capabilities }
    private var sorts: [VideoSort] {
        if query != nil { return capabilities.searchSorts }
        if isPerson { return capabilities.personSorts }
        return capabilities.browseSorts
    }
    /// Filters apply where the website takes them: some take them on searches only.
    private var filtersApply: Bool { !isPerson && (query != nil || !capabilities.filtersOnlySearch) }
    private func title(_ sort: VideoSort) -> String { sort == .featured && query != nil ? L10n.text("Most Relevant") : VideoText.title(sort) }
    private var activeFilters: Int { (request.length != .any ? 1 : 0) + (request.production != .any ? 1 : 0) + (request.hdOnly ? 1 : 0) }
    private var usesPeriod: Bool { capabilities.periodSorts.contains(request.sort) && (query != nil || !capabilities.filtersOnlySearch || request.sort != .featured) }

    private var filters: some View {
        HStack(spacing: 8) {
            if filtersApply {
                BrowseFilterMenu(title: activeFilters == 0 ? L10n.text("Filters") : L10n.text("Filters") + " \(activeFilters)", icon: "line.3.horizontal.decrease") {
                    if capabilities.lengths {
                        Picker(L10n.text("Length"), selection: $request.length) {
                            ForEach(VideoLength.allCases) { Text(VideoText.title($0)).tag($0) }
                        }
                    }
                    if capabilities.productions {
                        Picker(L10n.text("Production"), selection: $request.production) {
                            ForEach(VideoProduction.allCases) { Text(VideoText.title($0)).tag($0) }
                        }
                    }
                    if capabilities.hdOnly { Toggle(L10n.text("HD Only"), isOn: $request.hdOnly) }
                }.accessibilityIdentifier("video.filters")
            }
            if isRoot, query == nil {
                NavigationLink(value: VideoRoute.categories) {
                    Label(L10n.text("Categories"), systemImage: "square.grid.2x2").font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12).frame(minHeight: 40)
                        .selectorBackground(in: Capsule())
                }.accessibilityIdentifier("video.categories")
            }
            Spacer(minLength: 0)
            BrowseFilterMenu(title: usesPeriod && request.period != .all ? title(request.sort) + " · " + VideoText.title(request.period) : title(request.sort), icon: "arrow.up.arrow.down") {
                Picker(L10n.text("Sort"), selection: $request.sort) { ForEach(sorts) { Text(title($0)).tag($0) } }
                if usesPeriod {
                    Picker(L10n.text("Period"), selection: $request.period) {
                        ForEach(capabilities.periods) { Text(VideoText.title($0)).tag($0) }
                    }
                }
            }.accessibilityIdentifier("video.sort")
            GridColumnsButton()
        }
        .sensoryFeedback(.selection, trigger: request.sort)
        .onAppear(perform: settleFilters)
        .onChange(of: request) { _, _ in settleFilters() }
    }

    /// A sort, period or filter the chosen website does not offer becomes one it does (the first offered).
    /// Another website chosen: its own list, from the top, with only the sorts and filters it offers.
    /// The reader is the chosen website's, asked for now rather than taken from the screen's last drawing.
    private func switchedSite() {
        jumped = nil
        var settled = request
        settle(&settled)
        if settled != request { request = settled }
        let request = settled, source = VideoSources.currentReader
        Task { await loader.load(request, source: source) }
    }

    private func settleFilters() {
        var settled = request
        settle(&settled)
        if settled != request { request = settled }
    }

    private func settle(_ settled: inout VideoFeedRequest) {
        if !sorts.isEmpty, !sorts.contains(settled.sort) { settled.sort = sorts[0] }
        let usesPeriod = capabilities.periodSorts.contains(settled.sort) && (query != nil || !capabilities.filtersOnlySearch || settled.sort != .featured)
        if usesPeriod, !capabilities.periods.contains(settled.period) { settled.period = capabilities.periods.last ?? .all }
        if !capabilities.productions { settled.production = .any }
    }
}

/// A pushed list names itself in the bar, with a star that keeps it in the Tags tab; Explore's root keeps the mode's header.
private struct VideoFeedTitle: ViewModifier {
    let title: String?
    @ViewBuilder func body(content: Content) -> some View {
        if let title { content.navigationTitle(title).navigationBarTitleDisplayMode(.inline) } else { content }
    }
}

/// The star that keeps a pushed list in the Tags tab.
private struct VideoTopicStar: View {
    let topic: VideoTopic
    private var store: VideoStore { .shared }
    var body: some View {
        let saved = store.isSaved(topic)
        Button { store.toggle(topic) } label: { Image(systemName: saved ? "star.fill" : "star").foregroundStyle(saved ? Color.yellow : Color.accentColor) }
            .sensoryFeedback(.selection, trigger: saved)
            .accessibilityLabel(L10n.text(saved ? "Remove Saved Tag" : "Save Tag"))
            .accessibilityIdentifier("video.topic.save")
    }
}

/// A person's page top: who they are, their counts, and following them.
struct VideoPersonHeader: View {
    let person: VideoPerson
    private var store: VideoStore { .shared }
    var body: some View {
        let following = store.isFollowing(person)
        HStack(spacing: 14) {
            VideoAvatar(person: person, size: 64)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(person.name).font(.title3.bold()).lineLimit(1)
                    if person.verified { Image(systemName: "checkmark.seal.fill").foregroundStyle(.blue).font(.subheadline) }
                }
                Text([VideoText.title(person.kind), person.subscribers.map { L10n.text("%@ subscribers", $0) }, person.videoCount.map { L10n.text("%@ videos", $0) }]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
            Button { store.toggleFollow(person) } label: {
                Label(L10n.text(following ? "Following" : "Follow"), systemImage: following ? "checkmark" : "plus").font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.bordered).buttonBorderShape(.capsule).tint(following ? .secondary : .accentColor)
            .sensoryFeedback(.selection, trigger: following)
            .accessibilityIdentifier("video.follow")
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
