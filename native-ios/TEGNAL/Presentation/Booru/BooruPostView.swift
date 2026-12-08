import SwiftUI
import Translation
import NaturalLanguage

/// VoiceOver's Next and Previous in the image viewer.
private struct ViewerStepActions: ViewModifier {
    let move: (Int) -> Void
    func body(content: Content) -> some View {
        content
            .accessibilityAction(named: L10n.text("Next")) { move(1) }
            .accessibilityAction(named: L10n.text("Previous")) { move(-1) }
    }
}

enum BooruFailureNavigation {
    static func swipe(_ translation: CGSize) -> Int? {
        guard abs(translation.width) > 50, abs(translation.width) > abs(translation.height) * 1.3 else { return nil }
        return translation.width < 0 ? 1 : -1
    }
}

/// Keep the edges tappable and horizontal swipes available even when WebKit
/// has no usable document. Only the center panel owns links and vertical scroll.
struct BooruMediaFailureView: View {
    let post: BooruPost
    let server: BooruServer
    var removed = false
    /// Why the server would not answer and what to do about it; shown in place of the general
    /// explanation, so the one thing to do next stays on screen.
    var connection: String? = nil
    var validate: (() -> Void)? = nil
    let onGesture: (BooruMediaGesture) -> Void
    let retry: () -> Void
    private var page: URL { server.pageURL(post: post) }
    private var email: URL {
        var components = URLComponents(string: "mailto:contact@nextline.work")!
        components.queryItems = [.init(name: "subject", value: "TEGNAL: " + L10n.text("Unable to Load")),
                                 .init(name: "body", value: page.absoluteString)]
        return components.url!
    }
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black.opacity(0.9).contentShape(Rectangle())
                    .onTapGesture { point in onGesture(.tap(point.x / max(1, geometry.size.width))) }
                ScrollView {
                    VStack(spacing: 16) {
                        if let connection, !removed {
                            Image(systemName: "wifi.exclamationmark").font(.largeTitle)
                            Text(L10n.text("Unable to Load")).font(.title2.bold())
                            Text(connection).foregroundStyle(.secondary)
                                .accessibilityIdentifier("booru.failure.connection")
                            if let validate {
                                Button(action: validate) { Label(L10n.text("Validate Client"), systemImage: "checkmark.shield").frame(maxWidth: .infinity) }
                                    .buttonStyle(.borderedProminent).controlSize(.large).tint(.blue)
                                    .accessibilityIdentifier("booru.failure.validate")
                            }
                            Button(action: retry) { Text(L10n.text("Try Again")).frame(maxWidth: .infinity) }
                                .buttonStyle(.bordered).controlSize(.large)
                                .accessibilityIdentifier("booru.failure.retry")
                            Link(destination: page) { Label(L10n.text("Open on Website"), systemImage: "safari") }
                                .font(.callout).padding(.top, 4)
                                .accessibilityIdentifier("booru.failure.website")
                        } else {
                        Image(systemName: removed ? "trash" : "photo.badge.exclamationmark").font(.largeTitle)
                        Text(L10n.text(removed ? "Deleted Post" : "Unable to Load")).font(.title2.bold())
                        Text(L10n.text(removed ? "This post was deleted or removed from the website." : "The media could not be loaded or its format is unavailable on this device."))
                            .foregroundStyle(.secondary)
                        Link(destination: page) { Label(L10n.text("Open on Website"), systemImage: "safari").frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent).controlSize(.large).tint(.blue)
                            .accessibilityIdentifier("booru.failure.website")
                        if !removed {
                            Text(L10n.text("If you can view this post on the website, contact the developer so we can fix it. Include the post link."))
                                .font(.callout).foregroundStyle(.secondary)
                            Link(L10n.text("Official Discord"), destination: URL(string: "https://discord.gg/DFT9Hm66Gz")!)
                                .accessibilityIdentifier("booru.failure.discord")
                            Link("contact@nextline.work", destination: email).font(.callout)
                                .accessibilityIdentifier("booru.failure.email")
                            Button(L10n.text("Try Again"), action: retry).buttonStyle(.bordered)
                        }
                        }
                    }.multilineTextAlignment(.center).readableWidth(.notice).padding(.vertical, 24)
                }
                .padding(.horizontal, 44).padding(.top, geometry.safeAreaInsets.top + 36).padding(.bottom, 230)
            }
            .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { value in
                if let delta = BooruFailureNavigation.swipe(value.translation) { onGesture(.swipe(delta)) }
            })
        }.accessibilityIdentifier(removed ? "booru.removed" : "booru.failure")
    }
}

struct BooruViewerBatch {
    let posts: [BooruPost]
    let hasMore: Bool
    var failure: String? = nil
}

/// Keep activity in shared state so an in-flight response reads the latest
/// lifecycle, rather than the scenePhase captured by its starting View value.
@MainActor @Observable final class BooruViewerPagination {
    var isActive = false
    private(set) var isLoading = false
    var hasMore = true
    private(set) var requestedFromID: String?
    var wantsNext: Bool { requestedFromID != nil }

    func requestAdvance(from id: String) { requestedFromID = id }
    func cancelAdvance() { requestedFromID = nil }
    func beginRequest() -> Bool {
        guard isActive, !isLoading, hasMore else { return false }
        isLoading = true
        return true
    }
    func finishRequest() { isLoading = false }
    func takeAdvance(currentID: String, nextExists: Bool) -> Bool {
        guard let requestedFromID else { return false }
        guard requestedFromID == currentID else { cancelAdvance(); return false }
        guard isActive else { return false }
        guard nextExists else {
            if !isLoading { cancelAdvance() }
            return false
        }
        cancelAdvance()
        return true
    }
}

struct BooruViewerAccessNavigation {
    enum Destination: Equatable { case post(Int), loadMore, close }
    private(set) var restrictedIDs = Set<String>()
    private(set) var pendingID: String?
    private(set) var direction = 1
    private(set) var enteredByNavigation = false
    private var requestedMore = false

    init(removedIDs: Set<String> = []) { restrictedIDs = removedIDs }

    mutating func moved(_ delta: Int) {
        if delta != 0 { direction = delta < 0 ? -1 : 1; enteredByNavigation = true }
        pendingID = nil; requestedMore = false
    }
    mutating func restrict(_ id: String) {
        restrictedIDs.insert(id)
        guard pendingID != id else { return }
        pendingID = id; requestedMore = false
    }
    mutating func removed(_ id: String) -> Bool {
        restrictedIDs.insert(id)
        guard enteredByNavigation else { return false }
        restrict(id)
        return true
    }
    mutating func recordRemovals(_ posts: [BooruPost]) {
        restrictedIDs.formUnion(posts.lazy.filter(\.isRemoved).map(\.id))
    }
    func candidate(in ids: [String], startingAt index: Int, direction: Int, excluding: Set<String>) -> Int? {
        var index = index
        while ids.indices.contains(index) {
            if !restrictedIDs.contains(ids[index]), !excluding.contains(ids[index]) { return index }
            index += direction < 0 ? -1 : 1
        }
        return nil
    }
    mutating func destination(in ids: [String], current: Int, canLoadMore: Bool, excluding: Set<String>) -> Destination {
        if let next = candidate(in: ids, startingAt: current + direction, direction: direction, excluding: excluding) { return .post(next) }
        if direction > 0, canLoadMore, !requestedMore { requestedMore = true; return .loadMore }
        if let previous = candidate(in: ids, startingAt: current - direction, direction: -direction, excluding: excluding) { return .post(previous) }
        if canLoadMore, !requestedMore { requestedMore = true; return .loadMore }
        return .close
    }
}

/// A tag opened from the details for its study page.
struct BooruStudiedTag: Identifiable, Hashable { let name: String; var id: String { name } }

enum BooruViewerSheet: Equatable, Identifiable {
    case information, settings, folder, downloads, note(BooruNote)
    var id: String {
        switch self {
        case .information: "information"
        case .settings: "settings"
        case .folder: "folder"
        case .downloads: "downloads"
        case .note(let note): "note:\(note.id)"
        }
    }
}

extension View {
    /// Cuts a long modifier chain into pieces. Each modifier wraps the type of everything before it, and a
    /// chain as long as the viewers' makes a type so deeply nested that building it overflows the main
    /// thread's stack on a device (1 MB there, far more on the simulator).
    func typeErased() -> AnyView { AnyView(self) }
}

struct BooruPostView: View {
    @Environment(\.discoveryContext) private var discovery
    @State private var sheet: BooruViewerSheet?
    @State private var studiedTag: BooruStudiedTag?
    @State private var confirmingDownloadDelete = false
    @State private var askingCloudConsent = false
    @State private var askingComicTextModels = false
    @State private var confirmingDownloadCancel = false
    private var showDownloads: Bool {
        get { sheet == .downloads }
        nonmutating set { setSheet(.downloads, visible: newValue) }
    }
    @State private var posts: [BooruPost]
    var loadMore: (() async -> BooruViewerBatch)?
    var positionChanged: (BooruPost) -> Void
    var willClose: (BooruPost) -> Void
    var contextForPost: ((BooruPost) -> DiscoveryContext)?
    private var activeDiscovery: DiscoveryContext { contextForPost?(post) ?? discovery }
    @State private var pagination = BooruViewerPagination()
    @State private var accessNavigation = BooruViewerAccessNavigation()
    @State private var pagingTask: Task<Void, Never>?
    /// A tap looking past pictures the censor window shows nothing of, and whether it is still looking.
    @State private var shownSearch: Task<Void, Never>?
    @State private var shownSearchID = UUID()
    @State private var seekingShown = false
    private var loadingMore: Bool { pagination.isLoading }
    private var wantsNext: Bool { pagination.wantsNext }
    private var hasMorePages: Bool { pagination.hasMore }
    private let initialServer: BooruServer
    private var server: BooruServer { store.servers.first { $0.id == post.serverID } ?? initialServer }
    let source: any BooruProviding
    var challenge: ChallengeSessionController?
    /// Shown in place of the roulette's viewer controls while `challenge` runs (a chatbot exercise has its own).
    var challengeControls: AnyView?
    @Environment(BooruStore.self) private var store
    @Environment(AppEnvironment.self) private var env
    @Environment(\.booruBrowsingMode) private var browsingMode
    @Environment(\.dismiss) private var dismiss
    @State private var post: BooruPost
    @State private var viewing = TasteViewingSession()
    @State private var notes: [BooruNote] = []
    @State private var notesError: String?
    @State private var loadedNotesKey: String?
    @Environment(\.scenePhase) private var scenePhase
    @State private var menuVisible = false
    @SwiftUI.AppStorage("booru.videoMenuHintSeen", store: ReaderPreferences.booruDefaults) private var videoMenuHintSeen = false
    private var readerSettings: Bool {
        get { sheet == .settings }
        nonmutating set { setSheet(.settings, visible: newValue) }
    }
    @State private var guide = ReaderGuideSession()
    @State private var pendingGuide = false
    @SwiftUI.AppStorage("reader.helpHidden", store: ReaderPreferences.booruDefaults) private var helpHidden = false
    private var filing: Bool {
        get { sheet == .folder }
        nonmutating set { setSheet(.folder, visible: newValue) }
    }
    @State private var translationRequest: ReaderTranslationRequest?
    /// AI translation over every post as it comes into view, as the comics reader translates pages.
    @State private var translation = ReaderTranslationSession(area: .image)
    /// The switch under the image stays after it turns translation off, until Translate closes it.
    @State private var showsTranslationBar = false
    @SwiftUI.AppStorage(ReaderTranslationStyle.backgroundKey, store: ReaderPreferences.booruDefaults) private var translationBackground = ReaderTranslationStyle.Background.white.rawValue
    @SwiftUI.AppStorage(ReaderTranslationStyle.opacityKey, store: ReaderPreferences.booruDefaults) private var translationOpacity = 1.0
    @State private var viewport = BooruViewerViewport()
    @State private var zoomed = false
    @State private var toast: String?
    /// The server's reason for a failed load, shown on the failure screen until the work changes.
    @State private var connectionFailure: String?
    @State private var validatingServer: BooruServer?
    @State private var saveFeedback: WorkSaveFeedback?
    @State private var exiting = false
    @State private var showJump = false
    @State private var jumpText = ""
    @State private var previousIdleTimer = false
    @SwiftUI.AppStorage("reader.rtl", store: ReaderPreferences.booruDefaults) private var rtl = false
    @SwiftUI.AppStorage("reader.bottomMenu", store: ReaderPreferences.booruDefaults) private var bottomMenu = false
    @SwiftUI.AppStorage("reader.pageNumber", store: ReaderPreferences.booruDefaults) private var pageNumber = false
    @SwiftUI.AppStorage("reader.keepAwake", store: ReaderPreferences.booruDefaults) private var keepAwake = true
    @SwiftUI.AppStorage("reader.dimming", store: ReaderPreferences.booruDefaults) private var dimming = 0.0
    @SwiftUI.AppStorage("reader.tapNavigation", store: ReaderPreferences.booruDefaults) private var tapNavigation = true
    @SwiftUI.AppStorage(ReaderPreferences.doubleTapZoomKey, store: ReaderPreferences.booruDefaults) private var doubleTapZoom = true
    @SwiftUI.AppStorage(ViewerGesture.hold.key, store: ReaderPreferences.booruDefaults) private var holdAction = ""
    @SwiftUI.AppStorage(ViewerGesture.doubleTap.key, store: ReaderPreferences.booruDefaults) private var doubleTapAction = ""
    @SwiftUI.AppStorage(ViewerGesture.twoFingerTap.key, store: ReaderPreferences.booruDefaults) private var twoFingerAction = ""
    @SwiftUI.AppStorage("reader.autoAdvance", store: ReaderPreferences.booruDefaults) private var autoAdvance = false
    @SwiftUI.AppStorage("reader.autoSeconds", store: ReaderPreferences.booruDefaults) private var autoSeconds = 10.0
    @SwiftUI.AppStorage(BooruImageQuality.viewerKey, store: ReaderPreferences.booruDefaults) private var imageQuality = BooruImageQuality.automatic
    @SwiftUI.AppStorage("booru.showNotes", store: ReaderPreferences.booruDefaults) private var showNotes = true
    /// Original Image, switched for the picture on screen; starts as the Image Quality setting says.
    @State private var original = false
    /// The level the picture on screen loads at: Original Image overrides the setting either way.
    private var shownQuality: BooruImageQuality { original ? .original : imageQuality == .original ? .automatic : imageQuality }
    /// A long image is moved through by taps on the side, arrow keys and auto-advance before the next one shows.
    @State private var longSteps = BooruLongImageSteps()
    /// Auto-advance moved through a long image instead of going on: it waits again before the next step.
    @State private var autoSteps = 0
    private var info: Bool {
        get { sheet == .information }
        nonmutating set { setSheet(.information, visible: newValue) }
    }
    private var selectedNote: BooruNote? {
        get { if case .note(let note) = sheet { return note }; return nil }
        nonmutating set { if let newValue { sheet = .note(newValue) } else if selectedNote != nil { sheet = nil } }
    }
    private func setSheet(_ target: BooruViewerSheet, visible: Bool) {
        if visible { sheet = target } else if sheet == target { sheet = nil }
    }
    @State private var mediaStatus = "loading"
    @State private var loadingIndicatorID: String?
    @State private var retry = 0
    @State private var refreshedMediaID: String?
    init(post: BooruPost, posts: [BooruPost], server: BooruServer, source: any BooruProviding, loadMore: (() async -> BooruViewerBatch)? = nil, positionChanged: @escaping (BooruPost) -> Void = { _ in }, willClose: @escaping (BooruPost) -> Void = { _ in }, contextForPost: ((BooruPost) -> DiscoveryContext)? = nil, challenge: ChallengeSessionController? = nil, challengeControls: AnyView? = nil) {
        self.challenge = challenge; self.challengeControls = challengeControls
        _posts = State(initialValue: posts); self.loadMore = loadMore; self.positionChanged = positionChanged; self.willClose = willClose; self.contextForPost = contextForPost; self.initialServer = server; self.source = source; _post = State(initialValue: post)
        _accessNavigation = State(initialValue: BooruViewerAccessNavigation(removedIDs: Set(posts.lazy.filter(\.isRemoved).map(\.id))))
        _original = State(initialValue: BooruImageQuality.viewer == .original)
    }
    private var index: Int { posts.firstIndex(where: { $0.id == post.id }) ?? 0 }
    /// Changes when the censor window changes, so a picture already open is covered again.
    private var censorMark: String {
        let settings = CensorState.shared.settings
        return settings.enabled ? settings.signature : "off"
    }
    private func recordViewing(_ post: BooruPost) {
        guard challenge == nil, let dwell = viewing.finish() else { return }
        UsageRecorder.shared.add(.viewing, .image, dwell.seconds)
        try? store.recordDwell(dwell, post: post, context: contextForPost?(post) ?? discovery)
    }
    private var isActive: Bool { !exiting && (challenge != nil || env.mode == browsingMode) && scenePhase == .active }
    private var mediaActive: Bool {
        isActive && sheet == nil && !post.isRemoved && mediaStatus != "removed" && store.isVisible(post) && !accessNavigation.restrictedIDs.contains(post.id) && translationRequest == nil && !info && !readerSettings && !filing && !showJump && selectedNote == nil
    }
    private var resolvesMissingMedia: Bool { server.engine.usesGelbooruPages || server.engine == .danbooru }
    private var mediaReady: Bool { ["ready", "playing", "ended"].contains(mediaStatus) }
    private var waitingForMedia: Bool { mediaStatus == "loading" || loadingMore && wantsNext }
    private var mayLoadNotes: Bool { isActive && (info || sheet == nil && showNotes && mediaReady) }
    private var mayAutoAdvance: Bool {
        autoAdvance && guide.step == nil && isActive && sheet == nil && translationRequest == nil && !menuVisible && !showJump && !zoomed && ["ready", "ended"].contains(mediaStatus)
    }
    private var autoAdvanceTaskID: String {
        [String(guide.step?.rawValue ?? -1), String(autoSteps), post.id, mediaStatus, sheet?.id ?? "", translationRequest?.id.uuidString ?? "", String(autoAdvance),
         String(autoSeconds), String(menuVisible), String(showJump), String(zoomed), String(isActive)].joined(separator: ":")
    }
    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                // A downloaded image or video is shown from the device, as its download resolved it.
                let downloaded = DownloadStore.shared.downloadedMedia(post)
                if post.isRemoved || mediaStatus == "removed" {
                    BooruMediaFailureView(post: post, server: server, removed: true, onGesture: gesture, retry: {})
                } else if downloaded != nil || post.viewerURL(shownQuality) != nil || resolvesMissingMedia && mediaStatus != "unavailable" {
                    BooruMediaView(post: downloaded?.post ?? post, server: server, quality: shownQuality, active: mediaActive, failed: mediaStatus == "error", notes: notes, showNotes: showNotes,
                                   onNote: { selectedNote = $0 }, onStatus: { [postID = post.id] status in
                                       if post.id == postID, !accessNavigation.restrictedIDs.contains(postID) { mediaStatus = status }
                                   }, onGesture: gesture, onGoldRequired: { [postID = post.id] in skipGoldRestricted(postID) },
                                   onRemoved: { [postID = post.id] in removedPost(postID) },
                                   onCensorFailed: { [postID = post.id] message in if post.id == postID { connectionFailure = message } },
                                   doubleTapZoom: doubleTapZoom && viewerAction(.doubleTap) != .none,
                                   zoomsOnDoubleTap: viewerAction(.doubleTap) == .zoom,
                                   translation: translation.balloons(for: post.id) ?? [],
                                   translationStyle: ReaderTranslationStyle(background: translationBackground, opacity: translationOpacity),
                                   localVideo: downloaded?.file, rtl: rtl, steps: longSteps)
                        .ignoresSafeArea().id("\(server.id)-\(retry)-\(censorMark)")
                    #if DEBUG
                    if Showcase.enabled {
                        // The test still reads when the picture is ready; the screenshot shows nothing of it.
                        Color.clear.frame(width: 1, height: 1).accessibilityElement().accessibilityLabel(mediaStatus).accessibilityIdentifier("booru.mediaStatus")
                    } else if BooruUITestSupport.enabled || BooruUITestSupport.liveEnabled {
                        Text("\(post.postID):\(zoomed ? "zoomed" : "fit")").font(.caption2).foregroundStyle(.white).accessibilityIdentifier("booru.viewerState").frame(maxHeight: .infinity, alignment: .bottom).allowsHitTesting(false)
                        Text(mediaStatus).font(.caption2).foregroundStyle(.white).accessibilityIdentifier("booru.mediaStatus")
                            .accessibilityValue(post.fileURL?.absoluteString ?? "unresolved")
                            .frame(maxHeight: .infinity, alignment: .top)
                            .allowsHitTesting(false)
                    }
                    #endif
                    if loadingIndicatorID == post.id && waitingForMedia && isActive { ProgressView().tint(.white).allowsHitTesting(false).accessibilityIdentifier("booru.loading") }
                    if mediaStatus == "error" { mediaFailure }
                } else {
                    mediaFailure
                }
                Color.black.opacity(min(0.65, max(0, dimming))).ignoresSafeArea().allowsHitTesting(false)
                VStack {
                    if let toast { Text(toast).font(.subheadline.bold()).padding(12).background(.regularMaterial, in: Capsule()).accessibilityIdentifier("booru.toast") }
                    Spacer()
                    if seekingShown {
                        Label { Text(L10n.text("Skipping pictures the window hides")) } icon: { ProgressView().controlSize(.small) }
                            .font(.footnote.weight(.semibold)).padding(.horizontal, 12).padding(.vertical, 8)
                            .background(.black.opacity(0.6), in: Capsule()).accessibilityIdentifier("booru.seekingShown")
                    }
                    if !showsQuickMenu, pageNumber { Text("\(index + 1) / \(posts.count)").font(.caption).padding(6).background(.black.opacity(0.5), in: Capsule()) }
                }.padding(16)
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    if showsQuickMenu {
                        quickMenu
                            .padding(.horizontal, 10).padding(.bottom, 10)
                            .transition(.move(edge: .bottom))
                    }
                }
                .ignoresSafeArea(edges: .bottom)
                .zIndex(1)
            }
            .animation(NativeReaderView.menuMotion, value: menuVisible)
            .overlay {
                if let translationRequest {
                    ReaderTranslationView(loadImage: {
                        try await BooruThumbnailCache.shared.translationImage(post: post, server: server, rect: translationRequest.rect)
                    }, booru: true, failed: { message in self.translationRequest = nil; toast = message })
                        .id(translationRequest.id).frame(maxWidth: .infinity, maxHeight: .infinity).background(.black).transition(.opacity)
                }
            }
            .overlay(alignment: .top) {
                if translation.isOn, !menuVisible, sheet == nil, !post.isVideo {
                    ReaderTranslationRetry(working: translation.isWorking(on: post.id)) { followTranslation(retryCurrent: true) }
                        .padding(.top, 8)
                }
            }
            .overlay(alignment: .bottom) {
                if showsTranslationBar, !menuVisible, sheet == nil {
                    ReaderTranslationModeBar(mode: translationMode, select: setTranslationMode)
                        // On the row of Live Text's own buttons, which sit this far above the safe area.
                        .padding(.bottom, ReaderTranslationModeBar.bottomInset)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: showsTranslationBar)
            .onChange(of: translation.message) { _, message in if let message { toast = message; translation.message = nil } }
            .foregroundStyle(.white).tint(.white).preferredColorScheme(.dark)
            .typeErased()
            .overlay(alignment: .top) {
                ReaderDismissHandle(identifier: "booru.exitHandle", dismiss: closeViewer)
                    .ignoresSafeArea(edges: .top).allowsHitTesting(false)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if bottomMenu && !menuVisible && translationRequest == nil { menuActions(compact: true).padding(12).modifier(ReaderMenuGlass()).padding(.horizontal, 12).padding(.bottom, 6) }
            }
            .overlay(alignment: .topTrailing) {
                if let challenge, translationRequest == nil {
                    if let challengeControls { challengeControls } else { ChallengeViewerControls(controller: challenge) }
                }
            }
            .overlay {
                if challenge == nil, translationRequest == nil, env.chat.playThread != nil { ChatPet(place: .viewer) }
            }
            .onChange(of: challenge?.session.phase) { _, phase in
                if phase == .idle || phase == .ended { closeViewer() }
            }
            .background(VideoMenuGesture(enabled: (post.isVideo || viewerAction(.twoFingerTap) != .none) && sheet == nil && translationRequest == nil && !showJump) {
                // On a video two fingers keep opening the menu; on an image they do what was chosen.
                if post.isVideo { withAnimation(NativeReaderView.menuMotion) { menuVisible.toggle() } } else { viewerGesture(.twoFingerTap) }
            })
            .accessibilityAction(named: L10n.text("Open Menu")) { menuVisible = true }
            // The next and previous image in viewing order, from the picture or from a page that could not load.
            .modifier(ViewerStepActions(move: accessibleMove))
            .modifier(ViewerGestureAccessibilityActions(actions: ViewerGesture.customActions(booru: true).filter { !post.isVideo || $0.gesture == .hold }, perform: viewerGesture))
            .background(ReaderKeyboardCommands(enabled: sheet == nil && !showJump, action: shortcut))
            .statusBarHidden(true)
            .persistentSystemOverlays(.hidden)
            .toolbar(.hidden, for: .navigationBar).toolbar(.hidden, for: .tabBar)
            .interactiveDismissDisabled()
            .typeErased()
            .task(id: post.id) {
                if store.confirmedGoldRestrictedIDs.contains(post.id) { skipGoldRestricted(post.id); return }
                try? store.observeTaste(post, context: activeDiscovery)
                if challenge == nil { env.recentImages.opened(post); UsageRecorder.shared.add(.opened, .image) }
                positionChanged(post)
            }
            .task(id: "\(post.id):\(waitingForMedia):\(isActive)") {
                loadingIndicatorID = nil
                guard isActive, waitingForMedia else { return }
                if !(loadingMore && wantsNext), let url = post.viewerURL(shownQuality),
                   BooruViewerImageCache.shared.cachedImage(url: url, server: server) != nil { return }
                do { try await Task.sleep(for: .milliseconds(150)); try Task.checkCancellation() }
                catch { return }
                if !(loadingMore && wantsNext), let url = post.viewerURL(shownQuality),
                   BooruViewerImageCache.shared.cachedImage(url: url, server: server) != nil { return }
                loadingIndicatorID = post.id
            }
            .task(id: "\(post.id):\(posts.count):\(imageQuality.rawValue):\(mediaActive):\(mediaReady)") { await preloadNeighbors() }
            .task(id: "\(post.id):\(mediaReady):\(isActive)") {
                guard isActive, mediaReady, index >= posts.count - 5 else { return }
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                requestMore()
            }
            .task(id: mediaReady && isActive && !helpHidden && sheet == nil && !menuVisible && !showJump && translationRequest == nil) {
                guard mediaReady, isActive, !helpHidden, !guide.hasStarted, sheet == nil, !menuVisible, !showJump, translationRequest == nil else { return }
                guide.start()
            }
            .alert(L10n.text("Go to Page"), isPresented: $showJump) {
                TextField(L10n.text("Page Number"), text: $jumpText).keyboardType(.numberPad)
                Button(L10n.text("Go")) { if let number = Int(jumpText), posts.indices.contains(number - 1) { move(number - 1 - index) } }
                Button(L10n.text("Cancel"), role: .cancel) {}
            }
            // Tapped while it downloads: cancel it, or (when it stopped) start it again.
            .alert(L10n.text("Cancel Download?"), isPresented: $confirmingDownloadCancel) {
                Button(L10n.text("Cancel Download"), role: .destructive) {
                    DownloadStore.shared.removePost(post.id); toast = L10n.text("Download canceled")
                }.accessibilityIdentifier("booru.download.cancel")
                if DownloadStore.shared.isPostStalled(post) {
                    Button(L10n.text("Resume")) { DownloadStore.shared.resumePost(post) }
                }
                Button(L10n.text("Keep Downloading"), role: .cancel) {}
            } message: {
                Text(L10n.text("The part downloaded so far is deleted."))
            }
            .sheet(isPresented: $askingCloudConsent) {
                CloudTranslationConsent { setTranslationMode(.ai) }
            }
            .typeErased()
            .sheet(isPresented: $askingComicTextModels) {
                ComicTextDownloadPrompt { setTranslationMode(.ai) }
            }
            .alert(L10n.text("Delete Download?"), isPresented: $confirmingDownloadDelete) {
                Button(L10n.text("Delete"), role: .destructive) { deleteDownload() }
                    .accessibilityIdentifier("booru.download.delete")
                Button(L10n.text("Cancel"), role: .cancel) {}
            } message: {
                Text(L10n.text("This removes the downloaded files from this device."))
            }
            .typeErased()
            .onAppear {
                previousIdleTimer = UIApplication.shared.isIdleTimerDisabled; UIApplication.shared.isIdleTimerDisabled = keepAwake
                pagination.isActive = isActive
                if isActive { completePendingAdvance() }
            }
            .onChange(of: isActive, initial: true) { _, active in
                pagination.isActive = active
                if active { completePendingAdvance() }
            }
            .onChange(of: store.confirmedGoldRestrictedIDs) { _, ids in
                if ids.contains(post.id) { skipGoldRestricted(post.id) }
            }
            .onChange(of: keepAwake) { _, value in UIApplication.shared.isIdleTimerDisabled = value }
            .typeErased()
            .onChange(of: post) { previous, current in
                if previous.id != current.id { recordViewing(previous); viewing.resume(); if !isActive { viewing.pause() } }
                if previous.id != current.id { followTranslation() }
            }
            .onChange(of: isActive, initial: true) { _, active in
                if active { viewing.resume() } else { viewing.pause() }
            }
            .onDisappear {
                translation.stop()
                UIApplication.shared.isIdleTimerDisabled = previousIdleTimer
                pagination.isActive = false; pagination.cancelAdvance(); pagingTask?.cancel()
                recordViewing(post)
            }
            .onChange(of: imageQuality) { _, value in original = value == .original }
            .onChange(of: post.viewerURL(shownQuality)) { _, _ in mediaStatus = "loading" }
            .onChange(of: post.isVideo, initial: true) { _, video in
                if video && !videoMenuHintSeen { videoMenuHintSeen = true; toast = L10n.text("Tap with two fingers for the video menu") }
            }
            .workSaveFeedback($saveFeedback, identifier: "booru.toast")
            .announcesNotice(toast)
            .typeErased()
            .task(id: toast) {
                guard toast != nil else { return }
                do { try await Task.sleep(for: .seconds(2)); toast = nil } catch {}
            }
            .task(id: autoAdvanceTaskID) {
                guard mayAutoAdvance else { return }
                do {
                    try await Task.sleep(for: .seconds(min(120, max(2, autoSeconds))))
                    try Task.checkCancellation()
                    if await longSteps.step(1) { autoSteps += 1; return }
                    try Task.checkCancellation()
                    if index < posts.count - 1 || loadMore != nil && hasMorePages { moveToShown(1) } else { autoAdvance = false }
                } catch {}
            }
            .task(id: mediaStatus == "error" ? post.id : "") {
                guard mediaStatus == "error", resolvesMissingMedia, refreshedMediaID != post.id else { return }
                refreshedMediaID = post.id
                do {
                    let resolved = try await source.details(server: server, post: post)
                    try Task.checkCancellation()
                    if resolved.fileURL != post.fileURL || resolved.sampleURL != post.sampleURL {
                        post = resolved; mediaStatus = "loading"
                        if let folder = store.folderID(for: post) { try store.saveFavorite(post, folderID: folder) }
                    }
                } catch {
                    if !Task.isCancelled {
                        if error as? BooruPostAccessError == .removed { removedPost(post.id) }
                        else if error as? BooruPostAccessError == .goldRequired { skipGoldRestricted(post.id) }
                        // Kept for the failure screen rather than flashed: it only matters if the image fails too.
                        else { connectionFailure = BooruConnectionMessage.describe(error) }
                    }
                }
            }
            .task(id: post.id + ":\(retry)") { await resolveCurrentPost() }
            .onChange(of: post.id) { connectionFailure = nil }
            .appSheet(item: $validatingServer, onDismiss: { retryMedia() }) { server in
                BooruValidationView(server: server, initialURL: server.pageURL(postID: post.postID))
            }
            .task(id: "\(post.id):\(retry):\(mayLoadNotes)") {
                let key = "\(post.id):\(retry)"
                guard mayLoadNotes, loadedNotesKey != key else { return }
                do {
                    let result = try await source.notes(server: server, postID: post.postID)
                    try Task.checkCancellation()
                    notes = result; loadedNotesKey = key
                } catch {
                    if !Task.isCancelled { notesError = error.localizedDescription; loadedNotesKey = key }
                }
            }
        }
        .presentationBackground(.clear)
        .overlayPreferenceValue(ReaderGuideMenuBounds.self) { bounds in
            if let step = guide.step, sheet == nil, translationRequest == nil, !showJump {
                ReaderGuideOverlay(step: step, configuration: ReaderGuideConfiguration(booru: true, defaults: ReaderPreferences.booruDefaults),
                                   menuBounds: bounds, next: advanceGuide, finish: finishGuide)
            }
        }
        .onChange(of: menuVisible) { _, visible in if visible { guide.openedMenu() } }
        .appSheet(item: $sheet, onDismiss: {
            if pendingGuide { pendingGuide = false; menuVisible = false; guide.start() }
        }) { target in
            switch target {
            case .information: details
            case .settings: ReaderSettingsView(booru: true, onShowGuide: { pendingGuide = true; sheet = nil })
            case .folder: BooruFolderPicker(post: post).environment(\.discoveryContext, activeDiscovery)
            case .downloads: DownloadsSheet(mode: .booru)
            case .note(let note):
                NavigationStack {
                    BooruNoteTranslationView(text: note.body)
                        .navigationTitle(L10n.text("Notes")).navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .confirmationAction) {
                            Button(L10n.text("Done")) { sheet = nil }.accessibilityIdentifier("booru.noteClose").keyboardShortcut(.cancelAction)
                        } }
                }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
            }
        }
        .background(ReaderExitGesture(enabled: isActive && sheet == nil && !zoomed && !showJump && translationRequest == nil, movesContainer: true, progress: { _ in }, exit: { closeViewer() }))
        // The rating prompt waits until this screen closes.
        .storeReviewPlay()
    }
    private var translationMode: ReaderTranslationMode {
        if translation.isOn { return .ai }
        return translationRequest != nil ? .standard : .off
    }
    /// Translate in the quick menu starts the mode last chosen, AI unless the standard translation
    /// was picked, with the switch under the image; while that switch shows, it stops translating
    /// and closes the switch. The same as the comics reader.
    private func translate() {
        menuVisible = false
        if showsTranslationBar || translationMode != .off {
            setTranslationMode(.off)
            showsTranslationBar = false
            return
        }
        showsTranslationBar = true
        setTranslationMode(ReaderTranslationSession.isSupported && ReaderPreferences.continuousTranslation ? .ai : .standard)
    }
    /// The switch under the image; AI or standard becomes what Translate starts next time.
    private func setTranslationMode(_ mode: ReaderTranslationMode) {
        guard mode != translationMode else { return }
        if mode == .ai, CloudTranslator.needsConsent {
            askingCloudConsent = true
            return
        }
        // AI translation reads images with the comic text models, as in the comics reader: it waits for them.
        if mode == .ai, ComicTextReader.missing(ai: true) {
            askingComicTextModels = true
            return
        }
        translation.stop()
        translationRequest = nil
        switch mode {
        case .off: break
        case .standard:
            ReaderPreferences.continuousTranslation = false
            guard !post.isVideo else { return }
            translationRequest = .init(index: index, rect: viewport.rect)
        case .ai:
            ReaderPreferences.continuousTranslation = true
            translation.toggle(booru: true)
            followTranslation()
        }
    }
    /// Translates only the post on screen.
    private func followTranslation(retryCurrent: Bool = false) {
        let item = post
        guard translation.isOn else { return }
        guard !item.isVideo else {
            translation.follow([], language: nil)
            return
        }
        let server = store.servers.first(where: { $0.id == item.serverID }) ?? self.server
        let area = retryCurrent ? ReaderTranslationCrop.partialArea(viewport.rect) : nil
        let job = ReaderTranslationJob(index: index, key: item.id, crop: area) {
            try await BooruThumbnailCache.shared.translationImage(post: item, server: server, rect: area ?? ReaderTranslationCrop.fullPage)
        }
        translation.follow([job], language: nil, tags: item.tags, continues: false, retryCurrent: retryCurrent)
    }
    private func shortcut(_ command: ReaderShortcut) {
        guard sheet == nil, !showJump else { return }
        if command == .exit {
            if translationRequest != nil { translationRequest = nil } else { closeViewer() }
            return
        }
        guard translationRequest == nil else { return }
        switch command {
        case .previous: step(rtl ? 1 : -1) { move($0) }
        case .next: step(rtl ? -1 : 1) { move($0) }
        case .forward: step(1) { move($0) }
        case .back: step(-1) { move($0) }
        case .menu: withAnimation(NativeReaderView.menuMotion) { menuVisible.toggle() }
        case .favorite: toggleFavorite()
        case .details: info = true
        case .exit: break
        }
    }
    private var mediaFailure: some View {
        BooruMediaFailureView(post: post, server: server, connection: connectionFailure,
                              validate: { validatingServer = server }, onGesture: gesture) { retryMedia() }
    }
    private func retryMedia() { connectionFailure = nil; mediaStatus = "loading"; retry += 1 }
    /// A failure screen carries its own actions, so the menu waits for a tap instead of covering
    /// them; a tap or swipe on the screen still opens it or moves on.
    private var showsQuickMenu: Bool { menuVisible }
    private var quickMenu: some View {
        ViewerQuickMenuPanel(close: { withAnimation(NativeReaderView.menuMotion) { menuVisible = false } }) {
            HStack(spacing: 12) {
                ViewerQuickMenuCircle(icon: "chevron.left", label: L10n.text("Previous")) { move(-1) }
                    .disabled(index == 0).accessibilityIdentifier("booru.previous")
                Button { jumpText = String(index + 1); showJump = true } label: {
                    Text("\(index + 1) / \(posts.count)").font(.headline.monospacedDigit())
                        .frame(maxWidth: .infinity).frame(height: 44)
                        .background(Capsule().fill(.white.opacity(0.12)))
                }.accessibilityIdentifier("booru.position")
                ViewerQuickMenuCircle(icon: "chevron.right", label: L10n.text("Next")) { move(1) }
                    .disabled(index >= posts.count - 1 && (loadMore == nil || !hasMorePages)).accessibilityIdentifier("booru.next")
                ViewerQuickMenuCircle(icon: "xmark", label: L10n.text("Close Menu")) { withAnimation(NativeReaderView.menuMotion) { menuVisible = false } }
                    .accessibilityIdentifier("booru.menuClose")
            }
        } actions: {
            menuActions(compact: false)
        }
        .anchorPreference(key: ReaderGuideMenuBounds.self, value: .bounds) { $0 }
    }
    /// What Share sends: a folder's image as its file, a website's image as its page.
    private var shareURL: URL {
        if server.isLocalFolder, let address = post.fileURL, let file = LocalFolders.file(for: address) { return file }
        return server.pageURL(post: post)
    }

    private func menuActions(compact: Bool) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: compact ? 4 : 3), spacing: compact ? 18 : 20) {
            // As in the comics viewer: a downloaded image shows a filled icon and offers to delete the
            // download; while it downloads, a ring turns around the icon and fills, and a tap offers to cancel.
            let downloaded = DownloadStore.shared.isDownloaded(post)
            let progress = downloaded ? nil : DownloadStore.shared.postProgress(post)
            // An image in a folder on this device is already there to download.
            if !server.isLocalFolder {
            menuButton(L10n.text(downloaded ? "Downloaded" : progress != nil ? "Downloading" : "Download Work"),
                       icon: downloaded ? "arrow.down.circle.fill" : progress != nil ? "arrow.down" : "arrow.down.circle",
                       id: downloaded ? "download.done" : progress != nil ? "download.progress" : "download", compact: compact, progress: progress) {
                if downloaded { confirmingDownloadDelete = true }
                else if progress != nil { confirmingDownloadCancel = true }
                else { DownloadStore.shared.enqueue(post, server: server); viewing.note(.download) }
            }
            }
            menuButton(L10n.text(store.isFavorite(post) ? "Remove Favorite" : "Add Favorite"), icon: store.isFavorite(post) ? "heart.fill" : "heart", id: "favorite", compact: compact,
                       color: store.isFavorite(post) ? WorkSaveResult.added(.booru).color : nil) { toggleFavorite() }
            menuButton(L10n.text("Save to Folder"), icon: "folder", id: "folder", compact: compact) { filing = true }
            menuButton(L10n.text(showsTranslationBar || translation.isOn ? "Stop Translating" : "Translate"), icon: "translate", id: "translate", compact: compact,
                       color: showsTranslationBar || translation.isOn ? .accentColor : nil) { translate() }
                .disabled(!showsTranslationBar && (post.isVideo || mediaStatus != "ready"))
            menuButton(L10n.text("Exit"), icon: "rectangle.portrait.and.arrow.right", id: "close", compact: compact) { closeViewer() }
            menuButton(L10n.text("Notes"), icon: showNotes ? "text.bubble.fill" : "text.bubble", id: "notes", compact: compact) { showNotes.toggle() }
            menuButton(L10n.text("Details"), icon: "info.circle", id: "info", compact: compact) { info = true }
            // A folder's image is shared as the file itself; a website's as its page.
            ShareLink(item: shareURL) { menuLabel(L10n.text("Share"), icon: "square.and.arrow.up", compact: compact) }
                .simultaneousGesture(TapGesture().onEnded { viewing.note(.share) })
            menuButton(L10n.text("More Settings"), icon: "slider.horizontal.3", id: "readerSettings", compact: compact) { readerSettings = true }
        }.buttonStyle(.plain).foregroundStyle(.white).tint(.white)
    }
    @ViewBuilder private func menuLabel(_ title: String, icon: String, compact: Bool, color: Color? = nil, progress: Double? = nil) -> some View {
        if compact {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: progress == nil ? 21 : 13, weight: progress == nil ? .regular : .semibold)).foregroundStyle(color ?? .white)
                    .frame(width: 26, height: 26)
                    .overlay { if let progress { DownloadProgressRing(progress: progress, lineWidth: 2.5) } }
                Text(title).font(.system(size: 9, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
            }.frame(maxWidth: .infinity, minHeight: 44)
            // A bar of small captions that cannot grow: a long press shows the one under the finger large.
            .accessibilityShowsLargeContentViewer { Label(title, systemImage: icon) }
        } else {
            ViewerQuickMenuLabel(title: title, icon: icon, color: color, progress: progress)
        }
    }
    private func menuButton(_ title: String, icon: String, id: String, compact: Bool, color: Color? = nil, progress: Double? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) { menuLabel(title, icon: icon, compact: compact, color: color, progress: progress) }.accessibilityLabel(title)
            .accessibilityValue(progress.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "")
            .accessibilityIdentifier("booru." + id)
    }
    /// Deletes this image's download; the viewer goes on showing it from the server.
    private func deleteDownload() {
        DownloadStore.shared.removePost(post.id)
        toast = L10n.text("Download deleted")
    }
    private func viewerAction(_ gesture: ViewerGesture) -> ViewerAction {
        _ = (holdAction, doubleTapAction, twoFingerAction, doubleTapZoom)
        return gesture.action(booru: true)
    }
    /// A hold, double tap or two-finger tap on an image does what Gestures in the Viewer says.
    private func viewerGesture(_ gesture: ViewerGesture) {
        let action = viewerAction(gesture)
        ViewerGestureFeedback.triggered(action)
        switch action {
        case .favorite, .bookmark: toggleFavorite()
        case .folder: filing = true
        case .download:
            guard !server.isLocalFolder, !DownloadStore.shared.isDownloaded(post), DownloadStore.shared.postProgress(post) == nil else { return }
            DownloadStore.shared.enqueue(post, server: server); viewing.note(.download)
            toast = L10n.text("Downloading")
        case .share: ViewerGestureFeedback.share(shareURL)
        case .details, .previews: info = true
        case .menu: withAnimation(NativeReaderView.menuMotion) { menuVisible.toggle() }
        case .translate: if showsTranslationBar || !post.isVideo && mediaStatus == "ready" { translate() }
        case .zoom, .none: break
        }
    }
    private func toggleFavorite() {
        saveFeedback = .perform(post: post) { try BooruFavoriteAction.toggle(post, store: store, context: activeDiscovery) }
    }
    private func advanceGuide() {
        switch guide.step {
        case .navigation: guide.advance(); menuVisible = true
        case .tools: guide.advance(); menuVisible = false
        case .exit: finishGuide()
        case nil: break
        }
    }
    private func finishGuide() { guide.finish(); helpHidden = true }
    private func closeViewer() {
        guard !exiting else { return }
        if guide.step != nil { finishGuide() }
        exiting = true
        pagination.isActive = false; pagination.cancelAdvance()
        willClose(post)
        dismiss()
    }
    /// VoiceOver's Next and Previous: the image changes and its place in the list is read.
    private func accessibleMove(_ delta: Int) {
        guard sheet == nil, translationRequest == nil, !showJump else { return }
        let before = post.id
        move(delta)
        DispatchQueue.main.async {
            // More are on their way: the image changes once they arrive.
            if post.id == before, pagination.wantsNext { return }
            let words = post.id == before ? L10n.text(delta > 0 ? "Last Page" : "First Page") : L10n.text("%@ of %@", String(index + 1), String(posts.count))
            UIAccessibility.post(notification: .pageScrolled, argument: words)
        }
    }

    private func gesture(_ gesture: BooruMediaGesture) {
        guard sheet == nil, translationRequest == nil, !showJump else { return }
        switch gesture {
        case .shortcut(let command): shortcut(command)
        case .tap(let x):
            if (0.3...0.7).contains(x) { withAnimation(NativeReaderView.menuMotion) { menuVisible.toggle() } }
            else if tapNavigation {
                let delta = (x < 0.3 ? -1 : 1) * (rtl ? -1 : 1)
                step(delta) { moveToShown($0) }
            }
        case .swipe(let delta): if !zoomed { move(delta * (rtl ? -1 : 1)) }
        case .hold: viewerGesture(.hold)
        case .doubleTap: viewerGesture(.doubleTap)
        case .details: if !zoomed { info = true }
        case .zoom(let value): if zoomed != value { zoomed = value; if value { viewing.note(.zoom) } }
        case .viewport(let rect):
            viewport.rect = rect

        }
    }
    /// Through a long image a screen at a time in reading order, then on to the next or previous one.
    private func step(_ delta: Int, otherwise: @escaping (Int) -> Void) {
        let shown = post.id
        Task { @MainActor in
            if await longSteps.step(delta) { return }
            if post.id == shown { otherwise(delta) }
        }
    }
    private func resolveCurrentPost() async {
        notes = []; notesError = nil
        if post.isRemoved { removedPost(post.id); return }
        if resolvesMissingMedia && post.viewerURL(shownQuality) == nil {
            do {
                let resolved = try await source.details(server: server, post: post)
                try Task.checkCancellation()
                post = resolved; positionChanged(resolved)
                if let i = posts.firstIndex(where: { $0.id == resolved.id }) { posts[i] = resolved }
                if resolved.viewerURL(shownQuality) == nil { mediaStatus = "unavailable" }
                if let folder = store.folderID(for: post) { try store.saveFavorite(post, folderID: folder) }
            } catch {
                if !Task.isCancelled {
                    if error as? BooruPostAccessError == .removed { removedPost(post.id) }
                    else if error as? BooruPostAccessError == .goldRequired { skipGoldRestricted(post.id) }
                    else { mediaStatus = "error"; connectionFailure = BooruConnectionMessage.describe(error) }
                }
            }
        }
    }

    private var details: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("ID") {
                        HStack {
                            Text(String(post.postID)).textSelection(.enabled).accessibilityIdentifier("booru.postID")
                            Button { UIPasteboard.general.string = String(post.postID) } label: { Image(systemName: "doc.on.doc") }
                                .accessibilityLabel(L10n.text("Copy ID")).accessibilityIdentifier("booru.copyID")
                        }
                    }
                    LabeledContent(L10n.text("Server"), value: server.displayName)
                    LabeledContent(L10n.text("Resolution"), value: "\(post.width) × \(post.height)")
                    LabeledContent(L10n.text("Format"), value: post.fileExtension.uppercased())
                    BooruScoreRow(server: server, post: post)
                    if !post.isVideo && !post.isAnimated {
                        Toggle(L10n.text("Original Image"), isOn: $original)
                    }
                    if !server.isLocalFolder { Link(L10n.text("Open on Website"), destination: server.pageURL(post: post)) }
                }
                Section {
                    PromptAnalyzerRow(post: post, source: source)
                }
                ForEach(ArtworkTagGroup.make(tags: post.tags, artists: post.artists, categories: post.tagCategories ?? [:], mode: .images)) { group in
                    Section {
                        ForEach(group.tags) { tag in
                            tagRow(tag.query, category: group.category, title: tag.name, original: tag.original).tint(group.category.color).foregroundStyle(group.category.color)
                        }
                    } header: { ArtworkTagHeading(category: group.category) }
                }
                if !post.poolIDs.isEmpty {
                    Section(L10n.text("Pools")) {
                        ForEach(post.poolIDs, id: \.self) { id in
                            NavigationLink("Pool #\(id)") { BooruFeedView(server: server, source: source, pool: .init(id: id, name: "Pool #\(id)", count: 0)) }
                        }
                    }
                }
                if !server.isLocalFolder { BooruCommentsSection(server: server, postID: post.postID) }
                Section(L10n.text("Notes")) {
                    if let notesError {
                        Text(notesError).foregroundStyle(.secondary)
                        Button(L10n.text("Try Again")) { retry += 1 }
                    } else if notes.isEmpty { Text(L10n.text("No Notes")).foregroundStyle(.secondary) }
                    ForEach(Array(notes.enumerated()), id: \.element.id) { index, note in
                        VStack(alignment: .leading, spacing: 6) { Text("#\(index + 1)").font(.caption).foregroundStyle(.secondary); Text(note.body).textSelection(.enabled) }
                    }
                }
                Section(L10n.text("Content Controls")) {
                    if !server.isLocalFolder {
                        NavigationLink { ContentReportView(page: server.pageURL(post: post)) } label: {
                            Label(L10n.text("Report Content"), systemImage: "flag")
                        }.accessibilityIdentifier("booru.report")
                    }
                    Button(L10n.text("Hide This Post"), systemImage: "eye.slash") { hideContent(rule: "id:\(post.postID)") }
                        .accessibilityIdentifier("booru.hidePost")
                    if !post.artists.isEmpty {
                        Menu(L10n.text("Block Artist"), systemImage: "person.crop.circle.badge.xmark") {
                            ForEach(post.artists, id: \.self) { artist in
                                Button(artist) { hideContent(rule: "artist:" + artist) }
                            }
                        }
                    }
                }
            }.navigationTitle(L10n.text("Details")).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { info = false }.keyboardShortcut(.cancelAction) } }
                .navigationDestination(item: $studiedTag) { StudyTagView(name: $0.name, source: source) }
        }.presentationDragIndicator(.visible)
            .task(id: post.id) {
                guard server.engine.usesGelbooruPages, post.tagCategories == nil else { return }
                do {
                    let resolved = try await source.details(server: server, post: post)
                    try Task.checkCancellation()
                    post = resolved
                    if let index = posts.firstIndex(where: { $0.id == resolved.id }) { posts[index] = resolved }
                } catch { if !Task.isCancelled { toast = BooruConnectionMessage.describe(error) } }
            }
    }
    private func hideContent(rule: String) {
        store.perform {
            let old = store.blacklist(serverID: server.id)
            try store.setBlacklist(old.isEmpty ? rule : old + "\n" + rule, serverID: server.id)
            info = false
            closeViewer()
        }
    }

    private func tagRow(_ tag: String, category: ArtworkTagCategory, title: String? = nil, original: String? = nil) -> some View {
        HStack {
            NavigationLink { BooruFeedView(server: server, source: source, initialQuery: tag) } label: {
                // A translated tag keeps the tag itself beneath it, so that what is searched is never hidden.
                VStack(alignment: .leading, spacing: 2) {
                    Text(title ?? tag.replacingOccurrences(of: "_", with: " "))
                    if let original { Text(original).font(.caption).foregroundStyle(.secondary) }
                }
            }
                .accessibilityAction(named: L10n.text("Save Tag")) { saveTag(tag, kind: SavedCollectionKind(category: category).rawValue) }
            Menu { tagMenu(tag, category: category) } label: {
                let saved = store.savedTags(serverID: server.id, kind: SavedCollectionKind(category: category).rawValue).contains(tag)
                Image(systemName: saved ? "star.fill" : "ellipsis.circle").symbolEffect(.bounce, value: saved)
            }.buttonStyle(.borderless)
        }
        // Holding the row offers the same as its button, and copying the tag.
        .contextMenu {
            tagMenu(tag, category: category)
            Button(L10n.text("Copy Tag"), systemImage: "doc.on.doc") { UIPasteboard.general.string = tag }
                .accessibilityIdentifier("tag.menu.copy")
        }
    }
    @ViewBuilder private func tagMenu(_ tag: String, category: ArtworkTagCategory) -> some View {
        Button(L10n.text(store.savedTags(serverID: server.id, kind: SavedCollectionKind(category: category).rawValue).contains(tag) ? "Remove Saved Tag" : "Save Tag"), systemImage: "tag") { saveTag(tag, kind: SavedCollectionKind(category: category).rawValue) }
            .accessibilityIdentifier("tag.menu.save")
        Button(L10n.text("Save Artist"), systemImage: "person") { saveTag(tag, kind: "artist") }
        Button(L10n.text("About This Tag"), systemImage: "graduationcap") { studiedTag = BooruStudiedTag(name: tag) }
        Button(L10n.text("Blacklist Tag"), systemImage: "eye.slash") {
            store.perform {
                let old = store.blacklist(serverID: server.id)
                try store.setBlacklist(old.isEmpty ? tag : old + "\n" + tag, serverID: server.id)
                info = false
                closeViewer()
            }
        }
    }
    private func saveTag(_ tag: String, kind: String) {
        do {
            let saved = !store.savedTags(serverID: server.id, kind: kind).contains(tag)
            try store.toggleTag(tag, serverID: server.id, kind: kind)
            SavedTagFeedback.notify(saved: saved)
            toast = L10n.text(saved ? "Saved to Tags" : "Removed from Tags")
        } catch { toast = error.localizedDescription }
    }
    private func move(_ delta: Int) {
        guard pagination.isActive else { return }
        let next = accessNavigation.candidate(in: posts.map(\.id), startingAt: index + delta,
                                             direction: delta < 0 ? -1 : 1, excluding: store.confirmedGoldRestrictedIDs)
        guard let next else {
            if delta > 0, loadMore != nil, hasMorePages { pagination.requestAdvance(from: post.id); requestMore() }
            else { pagination.cancelAdvance() }
            return
        }
        pagination.cancelAdvance()
        accessNavigation.moved(delta)
        // The jump alert dismisses independently. Retain the ready document,
        // crop and notes when its selected page has not changed.
        guard next != index else { return }
        selectPost(at: next)
    }
    /// How many pictures one tap checks, loading more pages on the way, before it stays put.
    static let shownSearchLimit = 60
    /// A tap to the next or the previous picture. With a censor window on (it keeps one part and covers the rest), pictures
    /// where that part is not found are passed over both ways, and so are videos and animations, which it covers whole; going
    /// forward, more pages load on the way. A picture that cannot be checked is shown. When none is found the viewer stays
    /// and says so. A new tap replaces a search still going.
    private func moveToShown(_ delta: Int) {
        shownSearch?.cancel(); shownSearch = nil; seekingShown = false
        let censor = CensorSettings.loadIfEnabled()
        guard censor.keepsParts, pagination.isActive, delta != 0 else { move(delta); return }
        let direction = delta < 0 ? -1 : 1
        let startID = post.id, searchID = UUID()
        shownSearchID = searchID
        shownSearch = Task {
            defer { if shownSearchID == searchID { shownSearch = nil; seekingShown = false } }
            var from = index + direction, checked = 0
            while checked < Self.shownSearchLimit {
                guard let next = accessNavigation.candidate(in: posts.map(\.id), startingAt: from, direction: direction,
                                                            excluding: store.confirmedGoldRestrictedIDs) else {
                    // The list ends here: going forward, the next page, and on.
                    let before = posts.count
                    guard direction > 0, loadMore != nil, hasMorePages, pagination.beginRequest() else { break }
                    seekingShown = true
                    await extendFeed()
                    pagination.finishRequest()
                    guard !Task.isCancelled, post.id == startID, posts.count > before else { break }
                    continue
                }
                let item = posts[next]
                var shows = cachedShowsKeptPart(item, censor: censor)
                if shows == nil, !(item.isVideo || item.isAnimated) {
                    seekingShown = true
                    fetchAhead(from: next, direction: direction)
                    shows = await showsKeptPart(item, censor: censor)
                }
                guard !Task.isCancelled, post.id == startID else { return }
                if shows != false { move(next - index); return }
                from = next + direction; checked += 1
            }
            guard !Task.isCancelled, post.id == startID else { return }
            toast = L10n.text(direction > 0 ? "No picture ahead shows what the window keeps" : "No picture before this shows what the window keeps")
        }
    }
    /// What is already known without checking: false for videos and animations, the earlier check's answer otherwise.
    private func cachedShowsKeptPart(_ item: BooruPost, censor: CensorSettings) -> Bool? {
        if item.isVideo || item.isAnimated { return false }
        guard let url = item.viewerURL(imageQuality),
              let host = store.servers.first(where: { $0.id == item.serverID }) else { return nil }
        return CensorEngine.shared.kept(url: url, server: host, settings: censor)
    }
    /// Whether the censor window shows something of this still; nil when it cannot be told.
    private func showsKeptPart(_ item: BooruPost, censor: CensorSettings) async -> Bool? {
        guard let url = item.viewerURL(imageQuality),
              let host = store.servers.first(where: { $0.id == item.serverID }) else { return nil }
        return (try? await CensorEngine.shared.censored(url: url, server: host, settings: censor))?.kept
    }
    /// Downloads the next few stills in the search's way at once, so each check finds its picture already there.
    private func fetchAhead(from start: Int, direction: Int) {
        var pending: [(URL, BooruServer)] = []
        var at = start + direction
        while posts.indices.contains(at), pending.count < 4 {
            let item = posts[at]
            at += direction
            guard !item.isVideo, !item.isAnimated, let url = item.viewerURL(imageQuality),
                  let host = store.servers.first(where: { $0.id == item.serverID }) else { continue }
            pending.append((url, host))
        }
        for (url, host) in pending { Task.detached(priority: .utility) { await BooruViewerImageCache.shared.prefetch(url: url, server: host) } }
    }
    private func selectPost(at next: Int) {
        viewport.rect = CGRect(x: 0, y: 0, width: 1, height: 1); translationRequest = nil
        post = posts[next]; original = imageQuality == .original; mediaStatus = "loading"; zoomed = false; notes = []; loadedNotesKey = nil
        positionChanged(post)
    }
    private func skipGoldRestricted(_ id: String) {
        guard !exiting, post.id == id else { return }
        store.recordGoldRestriction(post)
        accessNavigation.restrict(id)
        pagination.cancelAdvance()
        mediaStatus = "restricted"
        continueAfterRestriction()
    }
    private func removedPost(_ id: String) {
        guard !exiting, post.id == id else { return }
        pagination.cancelAdvance()
        mediaStatus = "removed"; notes = []; zoomed = false
        if accessNavigation.removed(id) { continueAfterRestriction() }
    }
    private func continueAfterRestriction() {
        guard pagination.isActive, !pagination.isLoading, accessNavigation.pendingID == post.id else { return }
        let destination = accessNavigation.destination(in: posts.map(\.id), current: index,
                                                       canLoadMore: loadMore != nil && hasMorePages,
                                                       excluding: store.confirmedGoldRestrictedIDs)
        switch destination {
        case .post(let next):
            let direction = accessNavigation.direction
            accessNavigation.moved(direction)
            selectPost(at: next)
        case .loadMore: requestMore()
        case .close: closeViewer()
        }
    }
    private func requestMore() {
        guard loadMore != nil, pagination.beginRequest() else { return }
        pagingTask = Task {
            await extendFeed()
            pagination.finishRequest()
            guard !Task.isCancelled else { return }
            completePendingAdvance()
        }
    }
    private func extendFeed() async {
        guard let loadMore else { return }
        let batch = await loadMore()
        guard !Task.isCancelled else { return }
        var seen = Set(posts.map(\.id))
        posts += batch.posts.filter { seen.insert($0.id).inserted }
        accessNavigation.recordRemovals(batch.posts)
        pagination.hasMore = batch.hasMore
        if let failure = batch.failure { toast = failure }
    }
    private func completePendingAdvance() {
        if accessNavigation.pendingID == post.id { continueAfterRestriction(); return }
        let next = accessNavigation.candidate(in: posts.map(\.id), startingAt: index + 1, direction: 1,
                                             excluding: store.confirmedGoldRestrictedIDs)
        if pagination.takeAdvance(currentID: post.id, nextExists: next != nil), let next { move(next - index) }
    }
    private func preloadNeighbors() async {
        #if DEBUG
        if BooruUITestSupport.enabled { return }
        #endif
        guard mediaActive, mediaReady, !ProcessInfo.processInfo.isLowPowerModeEnabled,
              ProcessInfo.processInfo.thermalState == .nominal || ProcessInfo.processInfo.thermalState == .fair else { return }
        // Wait for a settled page; fast swipes should not fetch four originals.
        try? await Task.sleep(for: .milliseconds(200))
        guard !Task.isCancelled else { return }
        let next = index + 1
        guard posts.indices.contains(next) else { return }
        var item = posts[next]
        guard let host = store.servers.first(where: { $0.id == item.serverID }) else { return }
        if item.viewerURL(imageQuality) == nil, host.engine.usesGelbooruPages,
           let resolved = try? await source.details(server: host, post: item) {
            guard !Task.isCancelled else { return }
            item = resolved
            if let i = posts.firstIndex(where: { $0.id == item.id }) { posts[i] = item }
        }
        if !item.isVideo, let url = item.viewerURL(imageQuality) {
            await BooruViewerImageCache.shared.prefetch(url: url, server: host)
            // With Censor on, check the next still too, so it is covered when the reader gets there.
            let censor = CensorSettings.loadIfEnabled()
            if censor.enabled, !item.isAnimated, !Task.isCancelled {
                await CensorEngine.shared.prefetch(url: url, server: host, settings: censor)
            }
            // With a window on, a tap passes over pictures it shows nothing of: check ahead to the next one it shows.
            if censor.keepsParts { await prefetchShown(after: next, censor: censor) }
        }
    }

}

extension BooruPostView {
    /// Checks the stills after `start` until one the window shows something of, at most eight, so a tap need not wait.
    fileprivate func prefetchShown(after start: Int, censor: CensorSettings) async {
        var from = start, checked = 0
        while checked < 8, posts.indices.contains(from), !Task.isCancelled {
            let item = posts[from]
            from += 1
            if item.isVideo || item.isAnimated { continue }
            guard let url = item.viewerURL(imageQuality),
                  let host = store.servers.first(where: { $0.id == item.serverID }) else { return }
            if let known = CensorEngine.shared.kept(url: url, server: host, settings: censor) { if known { return } else { continue } }
            checked += 1
            if (try? await CensorEngine.shared.censored(url: url, server: host, settings: censor))?.kept != false { return }
        }
    }
}

/// Panning updates the next translation crop without rebuilding the viewer.
private final class BooruViewerViewport {
    var rect = CGRect(x: 0, y: 0, width: 1, height: 1)
}

/// Two fingers reach the app menu without intercepting a video's native play,
/// seek, mute, or fullscreen controls. Single taps outside video still work.
private struct VideoMenuGesture: UIViewRepresentable {
    var enabled: Bool
    var action: () -> Void
    func makeUIView(context: Context) -> VideoMenuGestureView { VideoMenuGestureView() }
    func updateUIView(_ view: VideoMenuGestureView, context: Context) { view.action = action; view.tap.isEnabled = enabled }
    static func dismantleUIView(_ view: VideoMenuGestureView, coordinator: ()) { view.tap.view?.removeGestureRecognizer(view.tap) }
}
private final class VideoMenuGestureView: UIView, UIGestureRecognizerDelegate {
    var action: () -> Void = {}
    lazy var tap: UITapGestureRecognizer = {
        let value = UITapGestureRecognizer(target: self, action: #selector(openMenu))
        value.numberOfTouchesRequired = 2; value.cancelsTouchesInView = false; value.delegate = self
        return value
    }()
    override func didMoveToWindow() {
        super.didMoveToWindow(); tap.view?.removeGestureRecognizer(tap); window?.addGestureRecognizer(tap)
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    @objc private func openMenu() { action() }
}

/// A note opens directly into Apple Translation using the image viewer's target language.
struct BooruNoteTranslationView: View {
    let text: String
    var body: some View {
        if #available(iOS 18.0, *) {
            AutomaticallyTranslatedBooruNote(text: text, target: ReaderTranslationLanguage.resolved(ReaderTranslationLanguage.preference(booru: true)))
        } else if #available(iOS 17.4, *) {
            SystemTranslatedBooruNote(text: text)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(L10n.text("Translation requires iOS 17.4 or later.")).foregroundStyle(.secondary)
                    Text(text).textSelection(.enabled)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
            }
        }
    }
}

@available(iOS 17.4, *)
private struct SystemTranslatedBooruNote: View {
    let text: String
    @State private var translating = false
    var body: some View {
        ScrollView { Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(24) }
            .translationPresentation(isPresented: $translating, text: text)
            .task { translating = true }
    }
}

@available(iOS 18.0, *)
private struct AutomaticallyTranslatedBooruNote: View {
    let text: String
    let target: String
    @State private var translated: String?
    @State private var failure: String?
    @State private var configuration: TranslationSession.Configuration?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let translated {
                    Text(translated).textSelection(.enabled).accessibilityIdentifier("booru.note.translation")
                } else if let failure {
                    Text(failure).foregroundStyle(.secondary)
                    Button(L10n.text("Try Again")) { self.failure = nil; configuration?.invalidate() }
                } else { ProgressView(L10n.text("Translating…")).accessibilityIdentifier("booru.note.translating") }
                if translated != text {
                    Divider()
                    Text(L10n.text("Original Text")).font(.caption).foregroundStyle(.secondary)
                    Text(text).textSelection(.enabled).foregroundStyle(.secondary)
                        .accessibilityIdentifier("booru.note.original")
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
        }
        .task {
            let recognizer = NLLanguageRecognizer(); recognizer.processString(text)
            let source = recognizer.dominantLanguage.map { Locale.Language(identifier: $0.rawValue) }
            let destination = Locale.Language(identifier: target)
            if let source, source.languageCode == destination.languageCode { translated = text }
            else { configuration = .init(source: source, target: destination) }
        }
        .translationTask(configuration) { session in
            do {
                let response = try await session.translate(text)
                try Task.checkCancellation()
                translated = response.targetText
            } catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
    }
}
