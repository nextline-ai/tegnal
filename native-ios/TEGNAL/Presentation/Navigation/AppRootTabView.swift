import SwiftUI

public struct AppRootTabView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var selectedTab: AppTab = .folders
    @State private var didSetup = false

    public init() {}

    public var body: some View {
        let studying = StudyMode.shared.active
        let stage = HomeStage.shared
        ZStack {
            // Behind the home scene, the library is built only for someone who goes there.
            if stage.libraryMounted || (!studying && stage.place != .home) {
                library.accessibilityHidden(studying).allowsHitTesting(!studying)
            }
            // Learning mode takes over the whole screen, dock included; the library waits underneath.
            if studying, stage.studyMounted || stage.place != .home {
                Group {
                    // The course on screen, on its engine: the 2D course's own screens, or the deck that the AI lab and every
                    // imported course play on. Learning mode opens on the AI lab.
                    switch StudyMode.shared.engine {
                    case .tags: StudyModeRoot().id(StudyMode.shared.courseID).transition(.move(edge: .trailing))
                    case .deck: LabRoot().id(StudyMode.shared.courseID).transition(.move(edge: .leading))
                    }
                }
                .environment(env).environment(env.booru).environment(\.locale, Locale(identifier: L10n.language))
                .transition(.opacity.combined(with: .scale(scale: 1.03))).zIndex(1)
            }
        }
        .onAppear {
            guard !didSetup else { return }
            didSetup = true
            // The lab's records live in the image database and travel with it.
            LabStore.shared.attach(env.booru.database)
            LabGoods.shared.attach(env.booru)
            // Since when this person has used TEGNAL, for the member badge; the lab's records are read by now.
            Task { await MemberBadge.shared.refresh(backups: env.backups.items.map(\.createdAt)) }
            // Video mode's library lives there too.
            VideoStore.shared.attach(env.booru.database)
            VideoDownloads.shared.attach(env.booru.database)
            VideoDownloads.shared.connect(to: VideoStore.shared)
            #if DEBUG
            VideoUITestSupport.seedIfAsked(VideoStore.shared)
            #endif
            setupApp()
        }
        // A sync or a restored backup may have brought lab records from another device.
        .onChange(of: env.booru.revision) {
            LabStore.shared.reload(); VideoStore.shared.reload()
            // A synced or restored start date may be earlier than this device's.
            Task { await MemberBadge.shared.refresh(backups: env.backups.items.map(\.createdAt)) }
        }
        .modifier(BackupReminderModifier())
        .onChange(of: studying) { _, studying in stage.follow(studying: studying) }
        // A tab Siri asked for.
        .onChange(of: SiriNavigator.shared.tab, initial: true) { _, tab in
            if let tab { selectedTab = tab; SiriNavigator.shared.tab = nil }
        }
        // Filling in saved works is the library's work; it waits until the library has been opened.
        .onChange(of: stage.libraryOpened, initial: true) { _, opened in if opened { fillLibrary() } }
        .onChange(of: env.isSiteVerified) { _, verified in
            if verified, stage.libraryOpened { fillLibrary() }
        }
    }

    private var library: some View {
        RetainedModeContainer(mode: env.mode,
            manga: AnyView(mangaTabs.feedTitleTranslation(video: false).environment(\.displayedAppMode, .manga).environment(env).environment(env.booru).environment(\.locale, Locale(identifier: L10n.language)).clearTopScrollEdge()),
            booru: AnyView(BooruRootView(selectedTab: $selectedTab).environment(\.displayedAppMode, .booru).environment(env).environment(env.booru).environment(\.locale, Locale(identifier: L10n.language)).clearTopScrollEdge()),
            video: AnyView(VideoRootView(selectedTab: $selectedTab).feedTitleTranslation(video: true).environment(\.displayedAppMode, .video).environment(env).environment(env.booru).environment(\.locale, Locale(identifier: L10n.language)).clearTopScrollEdge()))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .clearTopScrollEdge()
        .toolbarBackground(.hidden, for: .navigationBar)
    }

    private var mangaTabs: some View { ComicsRootTabs(selection: $selectedTab) }

    private func setupApp() {
        #if DEBUG
        if ContentUITestSupport.enabled { return }
        #endif
        env.database.syncFoldersToAppGroup()
        observeShareNotifications()
        consumePendingShare()
    }

    private func fillLibrary() {
        #if DEBUG
        if ContentUITestSupport.enabled { return }
        #endif
        env.startCoverQueue()
    }

    private func syncFoldersToAppGroup() {
        env.database.syncFoldersToAppGroup()
    }

    private func observeShareNotifications() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterAddObserver(
            center,
            nil,
            { _, _, _, _, _ in
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .didReceiveShareExtensionNotification, object: nil)
                }
            },
            AppStorage.darwinNotificationName,
            nil,
            .deliverImmediately
        )

        NotificationCenter.default.addObserver(forName: .didReceiveShareExtensionNotification, object: nil, queue: .main) { _ in
            consumePendingShare()
        }
    }

    private func consumePendingShare() {
        let pendingURL = AppStorage.pendingShareURL
        guard FileManager.default.fileExists(atPath: pendingURL.path),
              let data = try? Data(contentsOf: pendingURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = json["text"] as? String else {
            return
        }

        try? FileManager.default.removeItem(at: pendingURL)

        var folderId = json["folder_id"] as? Int64
        if let newFolderName = json["new_folder_name"] as? String, !newFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let created = try? env.database.createFolder(name: newFolderName) {
                folderId = created.id
            }
        }

        let ids = GalleryIDParser.parse(text)
        guard !ids.isEmpty else { return }

        Task {
            for id in ids {
                _ = try? env.database.upsertWork(
                    galleryId: id,
                    folderId: folderId,
                    metadataSource: nil,
                    catalogMatched: false,
                    site: ComicSites.active
                )
            }
            env.startCoverQueue()
        }
    }
}

public extension Notification.Name {
    static let didReceiveShareExtensionNotification = Notification.Name("didReceiveShareExtensionNotification")
}

extension View {
    @ViewBuilder
    func adaptableTabStyleIfAvailable() -> some View {
        #if !targetEnvironment(macCatalyst)
        if #available(iOS 18.0, visionOS 2.0, *) {
            self.tabViewStyle(.sidebarAdaptable)
        } else {
            self
        }
        #else
        self
        #endif
    }
}


/// Retain each library's state while connecting only the selected navigation tree.
private struct RetainedModeContainer: UIViewControllerRepresentable {
    let mode: AppMode
    let manga: AnyView
    let booru: AnyView
    var video = AnyView(EmptyView())
    func makeUIViewController(context: Context) -> RetainedModeController { RetainedModeController() }
    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController: RetainedModeController, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }
    func updateUIViewController(_ controller: RetainedModeController, context: Context) {
        controller.update(mode: mode, manga: manga, booru: booru, video: video)
    }
}

private final class ModeTransitionFrameTick: NSObject {
    let action: (CADisplayLink) -> Void
    init(action: @escaping (CADisplayLink) -> Void) { self.action = action }
    @objc func advance(_ link: CADisplayLink) { action(link) }
}

final class RetainedModeController: UIViewController {
    private var hosts: [AppMode: UIHostingController<AnyView>] = [:]
    private var selected: AppMode = .booru
    private struct Request {
        let mode: AppMode
        let manga: AnyView
        let booru: AnyView
        let video: AnyView
        func root(for mode: AppMode) -> AnyView {
            switch mode {
            case .manga: return manga
            case .booru: return booru
            case .video: return video
            }
        }
    }
    private var pending: Request?
    private var updateScheduled = false
    private var transitionAnimator: UIViewPropertyAnimator?
    private var transitionID: UUID?
    private var transitionStartLink: CADisplayLink?
    private var transitionBody: UIView?
    deinit { transitionStartLink?.invalidate() }
    override var childForStatusBarHidden: UIViewController? { hosts[selected] }
    override var childForStatusBarStyle: UIViewController? { hosts[selected] }
    func update(mode: AppMode, manga: AnyView, booru: AnyView, video: AnyView = AnyView(EmptyView())) {
        // Representable updates run inside SwiftUI's parent transaction. Defer
        // child-host creation and containment until that transaction has finished.
        if pending == nil, selected == mode, hosts[mode]?.parent === self { return }
        pending = Request(mode: mode, manga: manga, booru: booru, video: video)
        guard !updateScheduled else { return }
        updateScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.updateScheduled = false
            guard let request = self.pending else { return }
            self.pending = nil
            self.apply(request)
        }
    }

    private func apply(_ request: Request) {
        let mode = request.mode
        guard selected != mode || hosts[mode]?.parent !== self else { return }
        let outgoing = hosts[selected].flatMap { $0.parent === self ? $0 : nil }
        outgoing?.view.isUserInteractionEnabled = false
        outgoing?.view.accessibilityElementsHidden = true
        let animates = outgoing != nil && view.window != nil && !UIAccessibility.isReduceMotionEnabled
        // Capture only the already rendered body, outside the SwiftUI update
        // transaction. Never duplicate or move the live navigation/tab materials.
        var snapshot: UIView?
        if animates, let outgoing {
            let surface = transitionBody ?? bodySurface(in: outgoing)
            let region = transitionBody.map { view.convert($0.bounds, from: $0) } ?? view.bounds
            if region.width > 0, region.height > 0 {
                snapshot = surface.resizableSnapshotView(from: surface.convert(region, from: view), afterScreenUpdates: false, withCapInsets: .zero)
                snapshot?.frame = region
                if let snapshot { hideSnapshotFromAccessibility(snapshot) }
            }
        }
        transitionStartLink?.invalidate(); transitionStartLink = nil
        transitionAnimator?.stopAnimation(true); transitionAnimator = nil; transitionID = nil
        transitionBody?.removeFromSuperview(); transitionBody = nil
        for (key, host) in hosts where key != mode { detach(host) }
        // The library slides the way the switch's thumb moved.
        let forward = mode.order > selected.order
        selected = mode
        let active: UIHostingController<AnyView>
        if let host = hosts[mode] {
            active = host
        } else {
            // The roots own stable bindings and shared observable models. Their
            // own updates preserve navigation; replacing rootView here re-enters
            // nested TabView/NavigationStack rendering during a mode change.
            let host = UIHostingController(rootView: request.root(for: mode))
            hosts[mode] = host
            active = host
        }
        let alreadyAttached = active.parent === self
        if !alreadyAttached {
            UIView.performWithoutAnimation {
                addChild(active)
                active.view.translatesAutoresizingMaskIntoConstraints = false
                active.view.backgroundColor = .systemBackground
                active.view.isOpaque = true
                view.addSubview(active.view)
                NSLayoutConstraint.activate([
                    active.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                    active.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                    active.view.topAnchor.constraint(equalTo: view.topAnchor),
                    active.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
                ])
                active.didMove(toParent: self)
            }
        }
        // Keep the selected host and both bars still and opaque. Two frozen body
        // panels move edge-to-edge inside one clipped stage, with no opacity fade.
        active.view.isHidden = false
        active.view.accessibilityElementsHidden = false
        active.view.isUserInteractionEnabled = true
        active.view.alpha = 1
        view.bringSubviewToFront(active.view)
        if let snapshot {
            let originalRegion = snapshot.frame
            let stage = transitionPanel(identifier: "mode.transition.body")
            UIView.performWithoutAnimation { view.layoutIfNeeded() }
            install(stage, in: active, region: originalRegion)
            snapshot.frame = stage.bounds
            stage.addSubview(snapshot)
            transitionBody = stage
            let id = UUID()
            transitionID = id
            // Newly mounted navigation/tab bars need a display boundary to settle
            // before computing their shared body region and capturing its content.
            var frames = 0
            let target = ModeTransitionFrameTick { [weak self, weak active, weak stage] link in
                guard let self, let active, let stage, self.transitionID == id, self.selected == mode else {
                    link.invalidate(); return
                }
                frames += 1
                guard frames >= 2 else { return }
                link.invalidate(); self.transitionStartLink = nil
                self.startSlide(mode: mode, forward: forward, active: active, stage: stage, outgoing: snapshot,
                                originalRegion: originalRegion, id: id)
            }
            let link = CADisplayLink(target: target, selector: #selector(ModeTransitionFrameTick.advance(_:)))
            transitionStartLink = link
            link.add(to: .main, forMode: .common)
        }
        setNeedsStatusBarAppearanceUpdate()
    }

    private func hideSnapshotFromAccessibility(_ snapshot: UIView) {
        snapshot.isUserInteractionEnabled = false
        snapshot.isAccessibilityElement = false
        snapshot.accessibilityElementsHidden = true
        snapshot.accessibilityElements = []
    }

    private func transitionPanel(identifier: String) -> UIView {
        let panel = UIView()
        panel.backgroundColor = .systemBackground
        panel.isOpaque = true
        panel.clipsToBounds = true
        panel.isUserInteractionEnabled = false
        panel.isAccessibilityElement = false
        panel.accessibilityElementsHidden = true
        panel.accessibilityElements = []
        panel.accessibilityIdentifier = identifier
        return panel
    }

    private func startSlide(mode: AppMode, forward: Bool, active: UIViewController, stage: UIView, outgoing: UIView,
                            originalRegion: CGRect, id: UUID) {
        let region = originalRegion.intersection(view.bounds)
        let surface = bodySurface(in: active)
        let sourceRegion = surface.convert(region, from: view)
        // A reattached host may not have a cached rendered surface yet. Flush its
        // drawing here, outside the SwiftUI transaction, before taking its snapshot.
        guard !region.isNull, region.width > 0, region.height > 0,
              let incoming = surface.resizableSnapshotView(from: sourceRegion, afterScreenUpdates: true, withCapInsets: .zero) else {
            stage.removeFromSuperview(); transitionBody = nil; transitionID = nil
            return
        }
        hideSnapshotFromAccessibility(incoming)
        install(stage, in: active, region: region)
        let outgoingPanel = transitionPanel(identifier: "mode.transition.outgoing")
        let incomingPanel = transitionPanel(identifier: "mode.transition.incoming")
        outgoingPanel.frame = stage.bounds; incomingPanel.frame = stage.bounds
        outgoing.frame = originalRegion.offsetBy(dx: -region.minX, dy: -region.minY)
        outgoingPanel.addSubview(outgoing)
        incoming.frame = incomingPanel.bounds
        incomingPanel.addSubview(incoming)
        stage.addSubview(outgoingPanel); stage.addSubview(incomingPanel)
        let distance = region.width * (forward ? 1.0 : -1.0)
        incomingPanel.transform = CGAffineTransform(translationX: distance, y: 0)
        let animation = UIViewPropertyAnimator(duration: AppModeSwitchTransition.librarySeconds, curve: .easeInOut) {
            outgoingPanel.transform = CGAffineTransform(translationX: -distance, y: 0)
            incomingPanel.transform = .identity
        }
        animation.addCompletion { [weak self, weak stage] _ in
            guard let self, self.transitionID == id, self.selected == mode else { return }
            stage?.removeFromSuperview(); self.transitionBody = nil
            self.transitionAnimator = nil; self.transitionID = nil
        }
        transitionAnimator = animation
        animation.startAnimation()
    }

    private func tabController(in host: UIViewController) -> UITabBarController? {
        if let tabs = host as? UITabBarController { return tabs }
        if let navigation = host as? UINavigationController {
            return navigation.visibleViewController.flatMap { tabController(in: $0) }
        }
        for child in host.children where child.viewIfLoaded?.window != nil {
            if let tabs = tabController(in: child) { return tabs }
        }
        return nil
    }

    private func navigationController(in host: UIViewController) -> UINavigationController? {
        if let navigation = host as? UINavigationController { return navigation }
        if let tabs = host as? UITabBarController {
            return tabs.selectedViewController.flatMap { navigationController(in: $0) }
        }
        for child in host.children where child.viewIfLoaded?.window != nil {
            if let navigation = navigationController(in: child) { return navigation }
        }
        return nil
    }

    private func bodySurface(in host: UIViewController) -> UIView {
        // Snapshot the content below BOTH native bars. Its backdrop can slide
        // behind the navigation controls without duplicating their icons/thumb.
        navigationController(in: host)?.visibleViewController?.view
            ?? tabController(in: host)?.selectedViewController?.view ?? host.view
    }

    private func install(_ stage: UIView, in host: UIViewController, region: CGRect) {
        let surface = bodySurface(in: host)
        let container: UIView = navigationController(in: host)?.view ?? tabController(in: host)?.view ?? view
        var branch = surface
        while let parent = branch.superview, parent !== container { branch = parent }
        if branch.superview === container {
            // Native navigation and tab bars remain above the body. Their live
            // glass samples the moving content all the way to the screen edges.
            container.insertSubview(stage, aboveSubview: branch)
            stage.frame = container.convert(region, from: view)
        } else {
            view.addSubview(stage)
            stage.frame = region
        }
    }

    private func detach(_ host: UIHostingController<AnyView>) {
        guard host.parent === self else { return }
        host.view.isUserInteractionEnabled = false
        host.view.accessibilityElementsHidden = true
        UIView.performWithoutAnimation {
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
        }
        host.view.alpha = 1
    }
}

/// Both libraries share the same destinations, including a persistent recommendation workspace.
struct AppTabLayout<Saved: View, Explore: View, Collections: View, Settings: View>: View {
    @Binding var selection: AppTab
    @Environment(AppEnvironment.self) private var env
    @State private var showingRecap = false
    @State private var showingReadingQueue = false
    @State private var readingQueued: IdentifiableInt64?
    @State private var siriWork: IdentifiableInt64?
    let mode: AppMode
    let saved: Saved
    let explore: Explore
    let collections: Collections
    let settings: Settings
    /// A library whose Smart tab is not the taste engine's brings its own.
    var smart: AnyView? = nil
    private var collectionsTitle: String { L10n.text("Tags") }
    private var collectionsIcon: String { "tag" }
    private var settingsTitle: String { L10n.text("Settings") }
    private var settingsIcon: String { "gearshape" }
    /// Safe Mode keeps Comics Mode to Safebooru's pools, so what comes from comics websites stays out of sight.
    private var hidesComics: Bool { mode == .manga && env.adultModesClosed }
    @ViewBuilder private var insights: some View {
        if let smart { smart } else { tasteInsights }
    }
    private var tasteInsights: some View {
        NavigationStack {
            if hidesComics { SafeModeComicsPlaceholder { selection = .works }.appRootHeader("Smart") }
            else { TasteDashboard(mode: mode == .booru ? .booru : .comics, isRoot: true, explore: { selection = .works }).readingQueueClearance() }
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            if env.coverQueueState.showsHeatBanner {
                CoverFillHeatBanner(state: env.coverQueueState)
            }
            if !hidesComics, mode != .video, let date = env.taste.pendingRecap(tasteMode) {
                TasteRecapBanner(mode: tasteMode, date: date, open: { showingRecap = true }, dismiss: { env.taste.dismissRecap(tasteMode) })
                    .environment(\.timeZone, TimeZone(identifier: env.taste.control.timeZone) ?? .gmt)
                    .fixedSize(horizontal: false, vertical: true)
            }
            tabContent
                .modifier(ReadingQueueAccessory(enabled: mode == .manga && !hidesComics, showsBar: selection != .settings, read: readQueued, showList: { showingReadingQueue = true }))
        }
        .appSheet(isPresented: $showingReadingQueue) {
            ReadingQueueView(read: { id in showingReadingQueue = false; readQueued(id) })
                .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
        .appFullScreenCover(item: $readingQueued) { item in
            // The reader pages on through the rest of the list, as a playlist does.
            ContentEntryView(initialUrl: MangaUrls.readerUrl(for: item.id), siblingIDs: env.readingQueue.sequence(from: item.id))
        }
        // A comic Siri was asked to open, or to go on reading.
        .appFullScreenCover(item: $siriWork) { item in ContentEntryView(initialUrl: MangaUrls.readerUrl(for: item.id)) }
        .onChange(of: SiriNavigator.shared.work, initial: true) { _, id in
            guard let id, mode == .manga, env.mode == .manga, !hidesComics else { return }
            SiriNavigator.shared.work = nil
            siriWork = IdentifiableInt64(id: id)
        }
        .appSheet(isPresented: $showingRecap, onDismiss: { env.taste.dismissRecap(tasteMode) }) {
            NavigationStack {
                RecapHomeView(mode: tasteMode, opening: env.taste.pendingRecap(tasteMode))
                    .toolbar { ToolbarItem(placement: .topBarLeading) { Button(L10n.text("Done")) { showingRecap = false } } }
            }
        }
    }
    private var tabContent: some View {
        Group {
            if #available(iOS 18.0, *) {
                TabView(selection: $selection) {
                    Tab(L10n.text("Saved"), systemImage: "folder.fill", value: .folders) { saved.modifier(queueInset).background(SidebarStartsHidden()) }
                    Tab(L10n.text("Explore"), systemImage: "globe", value: .works) { explore.modifier(queueInset).background(SidebarStartsHidden()) }
                    Tab(collectionsTitle, systemImage: collectionsIcon, value: .artists) { collections.modifier(queueInset).background(SidebarStartsHidden()) }
                    Tab(settingsTitle, systemImage: settingsIcon, value: .settings) { settings.background(SidebarStartsHidden()) }
                    Tab(L10n.text("Smart"), systemImage: "apple.intelligence", value: .insights, role: insightsRole) { insights.modifier(queueInset).background(SidebarStartsHidden()) }
                }
            } else {
                TabView(selection: $selection) {
                    saved.modifier(queueInset).tabItem { Label(L10n.text("Saved"), systemImage: "folder.fill") }.tag(AppTab.folders)
                    explore.modifier(queueInset).tabItem { Label(L10n.text("Explore"), systemImage: "globe") }.tag(AppTab.works)
                    collections.modifier(queueInset).tabItem { Label(collectionsTitle, systemImage: collectionsIcon) }.tag(AppTab.artists)
                    settings.tabItem { Label(settingsTitle, systemImage: settingsIcon) }.tag(AppTab.settings)
                    insights.modifier(queueInset).tabItem { Label(L10n.text("Smart"), systemImage: "apple.intelligence") }.tag(AppTab.insights)
                }
            }
        }.adaptableTabStyleIfAvailable()
    }

    private var tasteMode: TasteMode { mode == .booru ? .booru : .comics }
    private var queueInset: ReadingQueueInset { ReadingQueueInset(enabled: mode == .manga && !hidesComics) }
    /// Opens a waiting work; its number names the same work on every connected site.
    private func readQueued(_ id: Int64) {
        readingQueued = IdentifiableInt64(id: id)
    }
    @available(iOS 18.0, *)
    private var insightsRole: TabRole? {
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) { return .prominent }
        #endif
        // iOS 26 gives the search role the separate trailing glass circle.
        if #available(iOS 26.0, *) { return .search }
        return nil
    }
}

/// Asks before a fill reads many works from websites that block bulk reading, offering to add
/// another website to read from instead. Imports, restores and iCloud start fills from many
/// screens, so it is shown over whatever is on screen.
@MainActor enum CoverFillSiteWarning {
    static func present(env: AppEnvironment, pending: Int, sites: [String], attempt: Int = 0) {
        guard let presenter = topViewController() else { return }
        // A screen still opening or closing can't show it yet.
        if presenter.isBeingPresented || presenter.isBeingDismissed {
            guard attempt < 4 else { return }
            env.asksBeforeBulkFill = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                env.asksBeforeBulkFill = false
                present(env: env, pending: pending, sites: sites, attempt: attempt + 1)
            }
            return
        }
        env.asksBeforeBulkFill = true
        let alert = UIAlertController(
            title: L10n.text("Add Another Website First?"),
            message: L10n.text("%1$@ works are missing covers, titles or tags. Filling them reads each work from %2$@, and this website may block your network address when one device reads many works in a short time.\n\nAdd another comics website and the missing information is read from there instead. If you fill anyway, one work is read every few seconds.",
                               String(pending), sites.joined(separator: ", ")),
            preferredStyle: .alert)
        let add = UIAlertAction(title: L10n.text("Add Website"), style: .default) { _ in
            env.answerBulkFill(.declined, pending: pending)
            presentWebsiteEditor(env: env)
        }
        alert.addAction(add)
        alert.addAction(UIAlertAction(title: L10n.text("Fill Slowly Anyway"), style: .destructive) { _ in
            env.answerBulkFill(.approved, pending: pending)
        })
        alert.addAction(UIAlertAction(title: L10n.text("Later"), style: .cancel) { _ in
            env.answerBulkFill(.declined, pending: pending)
        })
        alert.preferredAction = add
        alert.view.accessibilityIdentifier = "library.bulkFillWarning"
        presenter.present(alert, animated: true)
        // A presentation UIKit refused leaves the question to be asked next time.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            if alert.presentingViewController == nil { env.asksBeforeBulkFill = false }
        }
    }

    /// The website editor, as Website Connection opens it; the fill runs again once it closes,
    /// reading from the new website when one was added.
    private static func presentWebsiteEditor(env: AppEnvironment) {
        guard let presenter = topViewController() else { return }
        let editor = UIHostingController(rootView: AppPresentationRoot(
            environment: env, content: WebsiteConnectionEditor(server: nil).onDisappear { env.startCoverQueue() }))
        presenter.present(editor, animated: true)
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.filter { $0.activationState == .foregroundActive }.flatMap(\.windows)
        var top = (windows.first(where: \.isKeyWindow) ?? windows.first)?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        // Another question already on screen goes first; this one is asked next time.
        return top is UIAlertController ? nil : top
    }
}

private struct CoverFillHeatBanner: View {
    let state: CoverQueueState
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "thermometer.medium").font(.title3).padding(.top, 3)
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.text("Filling missing information")).font(.subheadline.bold())
                Text(L10n.text("Filling %@ works in the background may warm up your device and use battery. Recently saved works are processed first.", String(state.total)))
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Button { state.heatWarningDismissed = true } label: {
                Image(systemName: "xmark").font(.subheadline.bold()).frame(width: 44, height: 44)
            }.buttonStyle(.plain).accessibilityLabel(L10n.text("Dismiss filling notice"))
                .accessibilityIdentifier("library.fillHeatBanner.dismiss")
        }.padding(.leading, 16).padding(.vertical, 8)
            .foregroundStyle(.primary)
            .background(Color.orange.opacity(0.16), in: RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal, 16).padding(.vertical, 6)
            .accessibilityIdentifier("library.fillHeatBanner")
    }
}

private struct ComicsRootTabs: View {
    @Environment(AppEnvironment.self) private var env
    @Binding var selection: AppTab
    var body: some View {
        AppTabLayout(selection: $selection, mode: .manga,
            saved: NavigationStack {
                if env.adultModesClosed { SafeModeComicsPlaceholder { selection = .works }.appRootHeader("Saved") }
                else {
                    FoldersView()
                        .safeAreaInset(edge: .top) { if !env.isSiteVerified { ComicsConnectionCard().padding(.horizontal) } }
                        .readingQueueClearance()
                }
            },
            explore: exploration,
            collections: NavigationStack {
                if env.adultModesClosed { SafeModeComicsPlaceholder { selection = .works }.appRootHeader("Tags") }
                else { ArtistsListView().readingQueueClearance() }
            },
            settings: SettingsSplitHost { SettingsView().readingQueueClearance() })
        .environment(\.isDisplayedAppModeActive, env.mode == .manga)
    }

    @ViewBuilder private var exploration: some View {
        // Safe Mode browses Safebooru's pools, as before a comics website is connected.
        if env.booruSafeMode { NavigationStack { ComicsPoolsView(connects: false).appRootHeader("Explore") } }
        else if env.isSiteVerified { ContentEntryView(embedded: true) }
        else {
            NavigationStack {
                Group {
                    if env.booru.servers.isEmpty { ComicsSetupView() }
                    else { ComicsPoolsView() }
                }.appRootHeader("Explore").readingQueueClearance()
            }
        }
    }

}

/// Up Next sits above the tabs, where a music app keeps what plays next, and shows while works
/// wait. It is drawn here rather than as the tab bar's accessory, which the system keeps at a
/// fixed height. A carried work is let go on the larger panel drawn over the screen.
struct ReadingQueueAccessory: ViewModifier {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.horizontalSizeClass) private var sizeClass
    let enabled: Bool
    /// Settings has no works to queue, and the bar would cover its lower rows, so it steps aside there.
    var showsBar = true
    let read: (Int64) -> Void
    let showList: () -> Void
    /// Half again the height of the system's accessory bar.
    static let height: CGFloat = 72
    /// About as wide as on the largest iPhone, so on an iPad it reads as a player, not a banner.
    static let maximumWidth: CGFloat = ReadableWidth.form.rawValue
    private var visible: Bool { enabled && showsBar && !env.readingQueue.items.isEmpty && env.readingQueue.carried == nil }
    /// A wide iPad window puts the tabs along the top or in a sidebar, leaving the bottom free.
    static func tabsAtBottom(_ sizeClass: UserInterfaceSizeClass?) -> Bool { !(UIDevice.current.userInterfaceIdiom == .pad && sizeClass == .regular) }
    private var tabsAtBottom: Bool { Self.tabsAtBottom(sizeClass) }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                // It stays just above the tab bar while a keyboard is open, under the keyboard,
                // rather than rising over the search field and its results.
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    if visible {
                        ReadingQueueBar(read: read, showList: showList)
                            .frame(height: Self.height)
                            .modifier(ReadingQueueBarBackground())
                            .frame(maxWidth: Self.maximumWidth)
                            .padding(.horizontal, 21)
                            // Just above the tab bar, or just above the screen's bottom edge when the tabs are at the top.
                            .padding(.bottom, tabsAtBottom ? 57 : 12)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .ignoresSafeArea(.keyboard, edges: .bottom)
            }
            .overlay { if enabled { ReadingQueueCarryOverlay(queue: env.readingQueue) } }
            .animation(.snappy, value: visible)
    }
}

/// Keeps each tab's content, and the notices shown over it, clear of the Up Next bar: lists
/// end above it and a toast rises above it. It follows the list, not a carried work, so the
/// screen never shifts under the finger.
private struct ReadingQueueInset: ViewModifier {
    @Environment(AppEnvironment.self) private var env
    let enabled: Bool
    func body(content: Content) -> some View {
        content.environment(\.readingQueueInset, enabled && !env.readingQueue.items.isEmpty ? ReadingQueueAccessory.height + 8 : 0)
    }
}

/// What Comics Mode's library tabs show in Safe Mode. Saved comics come from comics websites, so
/// they stay saved but out of sight, and Explore offers Safebooru's pools instead.
struct SafeModeComicsPlaceholder: View {
    let explore: () -> Void
    var body: some View {
        ContentUnavailableView {
            Label(L10n.text("Hidden in Safe Mode"), systemImage: "eye.slash")
        } description: {
            Text(L10n.text("Safe Mode shows only Safebooru. Your saved comics come back when you turn it off in Settings."))
        } actions: {
            Button(L10n.text("Browse Pools"), systemImage: "rectangle.stack", action: explore)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("comics.safeMode.pools")
        }
        .accessibilityIdentifier("comics.safeMode.hidden")
    }
}

/// A wide window starts with the tabs along the top and the sidebar closed (2026-12-08, owner): the sidebar the
/// system opens on its own in landscape takes the grid's width before anyone asked for it. Its button still opens it.
/// SwiftUI has no setting for this, so the tab's view looks up its tab bar controller and closes the sidebar once,
/// before the tab first shows; later choices are the person's.
struct SidebarStartsHidden: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Probe { Probe() }
    func updateUIViewController(_ controller: Probe, context: Context) {}
    final class Probe: UIViewController {
        /// Tab bar controllers already set up, so a person's opened sidebar stays open.
        @MainActor static var handled = Set<ObjectIdentifier>()
        override func loadView() { view = UIView(); view.isUserInteractionEnabled = false }
        override func viewWillAppear(_ animated: Bool) { super.viewWillAppear(animated); hideOnce() }
        override func didMove(toParent parent: UIViewController?) { super.didMove(toParent: parent); hideOnce() }
        private func hideOnce() {
            guard #available(iOS 18.0, *) else { return }
            var next = parent
            while let controller = next, !(controller is UITabBarController) { next = controller.parent }
            guard let tabs = next as? UITabBarController, Self.handled.insert(ObjectIdentifier(tabs)).inserted else { return }
            tabs.sidebar.isHidden = true
        }
    }
}
