import SwiftUI

enum VideoRoute: Hashable {
    case feed(title: String, request: VideoFeedRequest)
    case categories
    case history
    case folder(VideoFolder)
    case following
    case downloads
}

/// Where video mode's screens lead, and what is shown over all of them. The player, which sits over
/// every tab, sends the person to a list (a tag, a performer) by way of Explore.
@MainActor @Observable
final class VideoRouter {
    static let shared = VideoRouter()
    var explore: [VideoRoute] = []
    var library: [VideoRoute] = []
    var tags: [VideoRoute] = []
    var smart: [VideoRoute] = []
    /// Set to move to Explore; the root clears it once there.
    var wantsExplore = false
    /// What was just saved or queued, said over the tabs.
    var notice: VideoNotice?
    /// The video whose folder is being chosen.
    var filing: VideoItem?
    var showsQueue = false

    func open(_ route: VideoRoute) {
        VideoPlayback.shared.minimize()
        explore.append(route)
        wantsExplore = true
    }
    func open(_ person: VideoPerson) { open(Self.route(person)) }
    func open(_ category: VideoCategory) { open(Self.route(category)) }
    func search(_ text: String) { open(Self.route(search: text)) }

    static func route(_ person: VideoPerson) -> VideoRoute {
        .feed(title: person.name, request: VideoFeedRequest(scope: .person(person), sort: .newest))
    }
    static func route(_ category: VideoCategory) -> VideoRoute {
        .feed(title: category.name, request: VideoFeedRequest(scope: .category(category), sort: .hot))
    }
    static func route(search text: String) -> VideoRoute {
        .feed(title: text, request: VideoFeedRequest(scope: .search(text), sort: .featured))
    }
}

extension View {
    func videoDestinations() -> some View {
        navigationDestination(for: VideoRoute.self) { route in
            switch route {
            case .feed(let title, let request): VideoFeedView(title: title, request: request)
            case .categories: VideoCategoriesView()
            case .history: VideoFolderContentsView(kind: .history)
            case .folder(let folder): VideoFolderContentsView(kind: .folder(folder))
            case .following: VideoFollowingView()
            case .downloads: VideoFolderContentsView(kind: .downloads)
            }
        }
    }

    /// Keeps a list's last rows clear of the bar above the tabs: the small player, or what plays next.
    func videoMiniClearance() -> some View { modifier(VideoMiniClearance()) }
}

@MainActor enum VideoBarClearance {
    /// Whether a bar sits above the tabs: the small player, or Up Next while nothing plays.
    static var active: Bool {
        let stage = VideoPlayback.shared.stage
        return stage == .mini || (stage == .hidden && !VideoStore.shared.queue.isEmpty)
    }
}

private struct VideoMiniClearance: ViewModifier {
    func body(content: Content) -> some View {
        let inset: CGFloat = VideoBarClearance.active ? VideoMiniPlayer.height + 8 : 0
        content.safeAreaPadding(.bottom, inset).animation(.snappy, value: inset)
    }
}

/// Video mode: the tabs every library has, with the player over them.
struct VideoRootView: View {
    @Binding var selectedTab: AppTab
    @Environment(AppEnvironment.self) private var env
    @Environment(\.scenePhase) private var scenePhase
    @State private var router = VideoRouter.shared
    @State private var chatOpen = false
    private var playback: VideoPlayback { .shared }

    private var source: any VideoProviding {
        #if DEBUG
        if VideoUITestSupport.enabled { return VideoUITestSupport.source }
        #endif
        // The chosen website's own reader: each kind of website reads its pages its own way.
        return VideoStore.shared.selectedSite.map(VideoSources.client(for:)) ?? TubeClient.shared
    }
    // The screens take the reader from `\.videoSource`, which asks for the chosen website's each time:
    // tabs drawn in their own hosts may update before this view does, and would keep the old reader.
    private var active: Bool { env.mode == .video }

    var body: some View {
        ZStack {
            // Above the tab bar, while a website pauses picture downloads.
            SiteCooldownNotice().padding(.bottom, 96).frame(maxHeight: .infinity, alignment: .bottom).zIndex(5)
            AppTabLayout(selection: $selectedTab, mode: .video,
                saved: NavigationStack(path: $router.library) { tab("Saved") { VideoSavedView() } },
                explore: NavigationStack(path: $router.explore) { tab("Explore") { VideoFeedView.exploring() } },
                collections: NavigationStack(path: $router.tags) { tab("Tags") { VideoTagsView() } },
                settings: SettingsSplitHost(booru: true, video: true) {
                    SettingsHome(booru: true, video: true) {
                        // The website comes first, as in the other libraries' settings; each website's sign-in is inside it.
                        SettingsPageLink(id: "video.settings.connection") { VideoSitesView() } label: {
                            LabeledContent { Text(VideoStore.shared.selectedSite?.name ?? "").lineLimit(1) } label: {
                                Label { Text(L10n.text("Website Connection")) } icon: { SettingsIconTile(symbol: "globe", tint: .blue) }
                            }
                        }.accessibilityIdentifier("video.settings.connection")
                        SettingsPageLink(id: "video.settingsLink") { VideoSettingsView() } label: {
                            Label { Text(L10n.text("Video Playback")) } icon: { SettingsIconTile(symbol: "play.rectangle.fill", tint: .orange) }
                        }.accessibilityIdentifier("video.settingsLink")
                        SettingsPageLink(id: "video.recapLink") { RecapHomeView(video: true) } label: {
                            Label { Text(L10n.text("Recap")) } icon: { SettingsIconTile(symbol: "book.pages.fill", tint: .indigo) }
                        }.accessibilityIdentifier("video.recapLink")
                        // The chatbots open as their own space over everything, as from image mode's settings.
                        ChatSettingsEntry(open: $chatOpen)
                    }
                    .appRootHeader("Settings")
                    .videoMiniClearance()
                    .chatArea(isPresented: $chatOpen, source: BooruClient.shared)
                },
                smart: AnyView(NavigationStack(path: $router.smart) { tab("Smart") { VideoSmartView(explore: { selectedTab = .works }) } }))
            if !env.adultModesClosed {
                VideoQueueAccessory(hidden: selectedTab == .settings)
                if playback.host == .videoMode { VideoPlayerOverlay() }
                VideoNoticeOverlay()
                VideoCarryOverlay()
            }
        }
        .environment(\.isDisplayedAppModeActive, active)
        .appSheet(item: $router.filing) { VideoFolderPicker(item: $0) }
        .appSheet(isPresented: $router.showsQueue) {
            VideoQueueView().presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
        .onAppear { wire() }
        .onChange(of: VideoStore.shared.selectedSiteID) { _, _ in
            // Pages pushed from the website chosen before (a person, a category, a search) are not the new one's.
            router.explore = []
            router.tags = []
            router.smart = []
            wire()
        }
        .onChange(of: router.wantsExplore) { _, wants in
            guard wants else { return }
            selectedTab = .works
            router.wantsExplore = false
        }
        .onChange(of: active) { _, _ in leftIfNeeded() }
        .onChange(of: scenePhase) { _, phase in
            // Leaving the front: a playing video gets ready to float before the app reaches the background.
            if active, phase == .inactive { playback.willLeaveFront() }
            if phase == .active { playback.cameToFront() }
            leftIfNeeded()
        }
        .onChange(of: env.adultModesClosed) { _, closed in if closed { playback.close() } }
        // Censor on: a clip already playing in a list stops; none starts while it stays on.
        .onChange(of: env.censorEnabled) { _, on in if on { VideoPreviewer.shared.stop() } }
        .onChange(of: playback.stage) { _, _ in syncPreviews() }
    }

    /// Hands the chosen website's reader to the player, downloads, previews and picture refresh.
    private func wire() {
        if playback.host == .videoMode || playback.item == nil { playback.source = source }
        VideoDownloads.shared.source = source
        VideoPreviewer.shared.headers = source.playbackHeaders
        syncPreviews()
        // A saved or watched video whose picture address has gone stale gets a fresh one from its page.
        let source = source, store = VideoStore.shared
        Task {
            await VideoThumbnailCache.shared.setRefresh { item in
                guard await store.holds(item) else { return nil }
                return try? await source.detail(key: item.key).item.thumbnailURL
            }
            await VideoThumbnailCache.shared.setHolds { item in await store.holds(item) }
            store.readPage = { item in try? await source.detail(key: item.key) }
        }
    }

    /// A tab's root, under the header every library's tabs wear. Safe Mode shows only all-ages images, so it hides the videos.
    @ViewBuilder private func tab<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        if env.adultModesClosed {
            ContentUnavailableView {
                Label(L10n.text("Hidden in Safe Mode"), systemImage: "eye.slash")
            } description: {
                Text(L10n.text("Safe Mode shows only all-ages images. Video Mode comes back when you turn it off in Settings."))
            }
            .appRootHeader(title)
            .accessibilityIdentifier("video.safeMode.hidden")
        } else if VideoStore.shared.sites.isEmpty, title != "Settings" {
            // No video website connected yet: the same way in as the other libraries show.
            WebsiteSetupView().appRootHeader(title)
        } else {
            content().appRootHeader(title).videoDestinations()
        }
    }

    private func leftIfNeeded() {
        // Another mode, the home scene or the app switcher: the video stops unless it floats in its own window.
        if !active { playback.leftScreen() } else if scenePhase == .background { playback.leftScreen(background: true) }
        syncPreviews()
    }

    private func syncPreviews() {
        VideoPreviewer.shared.suspended = !active || scenePhase != .active || playback.stage == .full
    }
}

/// What plays next, as a bar above the tabs while nothing is playing: the place, and the look, of
/// comics mode's Up Next. Once a video plays, the small player takes this place.
struct VideoQueueAccessory: View {
    let hidden: Bool
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var bounce = 0
    private var store: VideoStore { .shared }
    private var visible: Bool { !hidden && VideoPlayback.shared.stage == .hidden && !store.queue.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            if visible, let next = store.queue.first {
                HStack(spacing: 10) {
                    Button { VideoRouter.shared.showsQueue = true } label: {
                        HStack(spacing: 10) {
                            Color.black.frame(width: 89, height: 50).overlay { VideoThumbnail(item: next) }
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .phaseAnimator([1.0, 1.12, 1.0], trigger: bounce) { cover, scale in cover.scaleEffect(UIAccessibility.isReduceMotionEnabled ? 1 : scale) }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(next.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                Text(L10n.text("video.upNextCount", String(store.queue.count))).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    .contentTransition(.numericText())
                            }
                            Spacer(minLength: 0)
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.text("video.upNext"))
                    .accessibilityValue(L10n.text("%@ videos", String(store.queue.count)))
                    .accessibilityIdentifier("video.queueBar.list")
                    Button { if let item = store.popQueue() { VideoPlayback.shared.open(item) } } label: {
                        Image(systemName: "play.fill").font(.system(size: 18, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(.primary.opacity(0.15)))
                            .contentShape(Circle())
                    }
                    .buttonStyle(VideoPressStyle(scale: 0.9))
                    .accessibilityLabel(L10n.text("video.play"))
                    .accessibilityIdentifier("video.queueBar.play")
                }
                .padding(.leading, 14).padding(.trailing, 10)
                .frame(height: VideoMiniPlayer.height)
                .modifier(ReadingQueueBarBackground())
                .frame(maxWidth: VideoMiniPlayer.maximumWidth)
                .padding(.horizontal, 21)
                .padding(.bottom, ReadingQueueAccessory.tabsAtBottom(sizeClass) ? 57 : 12)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityIdentifier("video.queueBar")
            }
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .animation(.snappy, value: visible)
        .onChange(of: store.queue.count) { old, new in if new > old { bounce += 1 } }
    }
}

/// A video's card being carried to Up Next: held in a list, then moved, as comics mode carries a work.
@MainActor @Observable
final class VideoCarry {
    static let shared = VideoCarry()
    private(set) var carried: VideoItem?
    private(set) var location: CGPoint = .zero
    private(set) var isOverDropZone = false
    /// The drop panel's frame on screen, measured while it shows.
    @ObservationIgnored var dropZone: CGRect = .null
    @ObservationIgnored private var watch: Task<Void, Never>?

    /// The hold gesture's side of it, for one card.
    func carry(_ item: VideoItem) -> WorkCarry {
        WorkCarry(isCarrying: { self.carried != nil }, move: { location, isHeld in
            if self.carried == nil { self.begin(item, at: location, isHeld: isHeld) } else { self.move(to: location) }
        }, end: { self.end() })
    }

    func begin(_ item: VideoItem, at location: CGPoint, isHeld: @escaping () -> Bool = { true }) {
        carried = item
        move(to: location)
        // A safety net: a gesture that ends without saying so still puts the card and the panel away.
        watch?.cancel()
        watch = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
                guard let self, self.carried != nil else { return }
                if !isHeld() { withAnimation(.easeOut(duration: 0.2)) { _ = self.end() }; return }
            }
        }
    }

    func move(to location: CGPoint) {
        guard carried != nil else { return }
        self.location = location
        let over = dropZone.contains(location)
        if over != isOverDropZone { isOverDropZone = over }
    }

    /// Lets go of the card: it joins Up Next when let go over the panel. A video already waiting keeps its place.
    @discardableResult func end(store: VideoStore = .shared) -> Bool {
        defer { carried = nil; isOverDropZone = false; watch?.cancel(); watch = nil }
        guard let carried, isOverDropZone, !store.isQueued(carried) else { return false }
        store.enqueue(carried)
        return true
    }
}

/// The panel a carried video is let go on, with its card following the finger: comics mode's, worded for videos.
struct VideoCarryOverlay: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// The last carried video, kept so the card can fade where it was let go.
    @State private var shown: VideoItem?
    private var carry: VideoCarry { .shared }
    private var store: VideoStore { .shared }

    var body: some View {
        // Both stay in place and only fade and scale, as comics mode's do.
        let active = carry.carried != nil
        GeometryReader { proxy in
            let origin = proxy.frame(in: .global).origin
            ZStack(alignment: .bottom) {
                if shown != nil {
                    ReadingQueueDropPanel(over: carry.isOverDropZone, title: L10n.text(carry.isOverDropZone ? "video.releaseToUpNext" : "video.dragToUpNext"),
                                          count: store.queue.isEmpty ? nil : L10n.text("video.upNextCount", String(store.queue.count)))
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { carry.dropZone = $0 }
                        .frame(maxWidth: ReadingQueueAccessory.maximumWidth)
                        .padding(.horizontal, 16)
                        .padding(.bottom, ReadingQueueAccessory.tabsAtBottom(sizeClass) ? 64 : 12)
                        .opacity(active ? 1 : 0)
                        .offset(y: active ? 0 : 40)
                }
                if let item = carry.carried ?? shown {
                    VideoCarryCard(item: item)
                        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.white.opacity(0.12)))
                        .shadow(color: .black.opacity(0.28), radius: 24, y: 12)
                        .scaleEffect(active ? (carry.isOverDropZone ? 0.82 : 1) : 0.3)
                        .opacity(active ? 1 : 0)
                        // Centred on the finger, even where that reaches past the screen's edge.
                        .position(x: carry.location.x - origin.x, y: carry.location.y - origin.y)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .bottom)
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.78), value: carry.isOverDropZone)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: active)
        .onChange(of: carry.carried?.id, initial: true) { _, _ in if let carried = carry.carried { shown = carried } }
        .onChange(of: carry.isOverDropZone) { _, over in if over { UISelectionFeedbackGenerator().selectionChanged() } }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The card a carried video shows: its picture beside its title, as a carried work shows its cover.
private struct VideoCarryCard: View {
    let item: VideoItem
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Color.black.frame(width: 142, height: 80).overlay { VideoThumbnail(item: item) }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 6) {
                Text(item.title).font(.headline).lineLimit(3)
                let byline = VideoText.byline(item)
                if !byline.isEmpty { Text(byline).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14).frame(width: 320, alignment: .topLeading)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }
}

/// Chooses which connected video website is browsed, where image mode keeps its server menu.
struct VideoSiteMenu: View {
    var compact = false
    private var store: VideoStore { .shared }
    var body: some View {
        // Image mode's server menu; one video website is browsed at a time.
        LibrarySiteMenu(sites: store.sites.map { .init(id: $0.id, name: $0.name) },
                        picking: .one(selected: store.selectedSite?.id, select: { id in
                            if let site = store.sites.first(where: { $0.id == id }) { store.select(site) }
                        }), compact: compact,
                        accessibilityLabel: L10n.text("Servers") + ": " + (store.selectedSite?.name ?? L10n.text("None")),
                        identifier: "video.site")
    }
}
