import SwiftUI

private enum ReaderSheet: String, Identifiable {
    case settings, information, downloads, previews
    var id: String { rawValue }
}

struct NativeReaderView: View {
    @Environment(\.discoveryContext) private var discovery
    @Environment(AppEnvironment.self) private var env
    let galleryID: Int64
    let initialPage: Int
    let source: any ContentProviding
    let images: PageImageStore
    let savesProgress: Bool
    let resumesProgress: Bool
    let offline: Bool
    let search: (String) -> Void
    private let openWork: ((Int64, Int?) -> Void)?
    @State private var pendingWork: (id: Int64, page: Int?)?
    let exit: () -> Void
    let changeWork: ((Int) -> Bool)?
    @SwiftUI.AppStorage("reader.continuousBackSwipe", store: ReaderPreferences.defaults) private var continuousBackSwipe = false
    @SwiftUI.AppStorage("reader.continuousWorkSwipe", store: ReaderPreferences.defaults) private var continuousWorkSwipe = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var translationRequest: ReaderTranslationRequest?
    /// The switch under the page stays after it turns translation off, until Translate closes it.
    @State private var showsTranslationBar = false
    /// Translation mode, kept while pages turn.
    @State private var translation = ReaderTranslationSession()
    @State private var visibleTranslationSpreads: [Int] = []
    /// In Continuous Scroll, the page at the middle of the screen: the one Retry Translation reads.
    @State private var centerPage: Int?
    @State private var zoomed = false
    @State private var zoomedPages: Set<Int> = []
    @State private var exiting = false
    @State private var opening: ReaderOpening
    @State private var showResume = false
    @State private var resumeReady = false
    @State private var pendingSearch: String?
    /// The Pages per View setting; Automatic (0) follows the viewer's shape.
    @SwiftUI.AppStorage(ReaderLayout.pagesKey, store: ReaderPreferences.defaults) private var pagesPreference = ReaderLayout.automatic
    @State private var viewerSize: CGSize = ReaderLayout.windowSize
    /// Pages shown side by side right now.
    private var pagesPerSpread: Int { ReaderLayout.resolved(pagesPreference, size: viewerSize, mode: mode) }
    @SwiftUI.AppStorage(ReaderLayout.coverKey, store: ReaderPreferences.defaults) private var coverPreference = true
    /// Two-page spreads with the cover by itself (`ReaderLayout.coverAlone`).
    private var coverAlone: Bool { ReaderLayout.coverAlone(coverPreference, count: pagesPerSpread, mode: mode) }
    /// Pages a spread shows by themselves for being wide (`ReaderLayout.widePages`).
    private var widePages: Set<Int> { ReaderLayout.widePages(gallery?.pages ?? []) }
    /// Pages the current spread shows: one for the cover alone or a short last spread.
    private var spreadLength: Int { ReaderLayout.length(at: currentPage, count: pagesPerSpread, total: gallery?.pages.count ?? 0, coverAlone: coverAlone, wide: widePages) }
    @SwiftUI.AppStorage("reader.autoAdvance", store: ReaderPreferences.defaults) private var autoAdvance = false
    @SwiftUI.AppStorage("reader.autoSeconds", store: ReaderPreferences.defaults) private var autoSeconds = 10.0
    @SwiftUI.AppStorage("reader.helpHidden", store: ReaderPreferences.defaults) private var helpHidden = false
    @State private var gallery: NativeGallery?
    @State private var currentPage = 0
    @State private var viewing = TasteViewingSession()
    @State private var viewedGallery: NativeGallery?
    @State private var pagePrefetcher = ReaderPagePrefetcher()
    @State private var error: String?
    @State private var retry = 0
    @State private var menuVisible = false
    @State private var showingQueue = false
    @State private var queueBarDrag: CGFloat = 0
    @State private var sheet: ReaderSheet?
    @State private var guide = ReaderGuideSession()
    @State private var pendingGuide = false
    @State private var viewports: [Int: CGRect] = [:]
    /// Long pages in the paged modes, which a tap on the side, an arrow key or auto-advance scrolls through before turning.
    @State private var pageSteps = ReaderPageSteps()
    /// Auto-advance moved through a long page instead of turning: it waits again before the next step.
    @State private var autoSteps = 0
    @State private var toast: String?
    @State private var confirmingDownloadDelete = false
    /// AI translation was asked for on a Japanese work before the comic text models were downloaded.
    @State private var askingComicTextModels = false
    @State private var askingCloudConsent = false
    /// Translation was asked for on a work that has an edition in the translation language (it is read there instead).
    @State private var editionBlock: GalleryVersion?
    /// Works whose translation the reader turned off: shared translations do not turn on by themselves again.
    @State private var declinedAutoTranslation: Set<Int64> = []
    @State private var confirmingDownloadCancel = false
    @State private var saveFeedback: WorkSaveFeedback?
    /// Whether the work is bookmarked, read again each time the quick menu opens.
    @State private var saved = false
    @State private var showJump = false
    @State private var jumpText = ""
    @State private var previousIdleTimer = false
    @SwiftUI.AppStorage("reader.mode", store: ReaderPreferences.defaults) private var mode = ReaderMode.horizontal.rawValue
    @SwiftUI.AppStorage("reader.rtl", store: ReaderPreferences.defaults) private var rtl = false
    @SwiftUI.AppStorage("reader.bottomMenu", store: ReaderPreferences.defaults) private var bottomMenu = false
    @SwiftUI.AppStorage(ReaderPreferences.versionBannerKey, store: ReaderPreferences.defaults) private var versionBanner = true
    @SwiftUI.AppStorage(ReaderTranslationStyle.backgroundKey, store: ReaderPreferences.defaults) private var translationBackground = ReaderTranslationStyle.Background.white.rawValue
    @SwiftUI.AppStorage(ReaderTranslationStyle.opacityKey, store: ReaderPreferences.defaults) private var translationOpacity = 1.0
    /// The work whose version banner was closed; opening the viewer again shows it again.
    @State private var closedVersionBanner: Int64?
    @SwiftUI.AppStorage("reader.pageNumber", store: ReaderPreferences.defaults) private var pageNumber = false
    @SwiftUI.AppStorage("reader.keepAwake", store: ReaderPreferences.defaults) private var keepAwake = true
    @SwiftUI.AppStorage("reader.prefetch", store: ReaderPreferences.defaults) private var prefetch = 3
    @SwiftUI.AppStorage("reader.dimming", store: ReaderPreferences.defaults) private var dimming = 0.0
    @SwiftUI.AppStorage("reader.tapNavigation", store: ReaderPreferences.defaults) private var tapNavigation = true
    @SwiftUI.AppStorage("reader.continuousPreviewSwipe", store: ReaderPreferences.defaults) private var continuousInformationSwipe = false

    init(galleryID: Int64, initialPage: Int, source: any ContentProviding, images: PageImageStore,
         savesProgress: Bool, offline: Bool = false, resumesProgress: Bool = true, search: @escaping (String) -> Void, exit: @escaping () -> Void, changeWork: ((Int) -> Bool)? = nil, openWork: ((Int64, Int?) -> Void)? = nil) {
        self.changeWork = changeWork
        self.galleryID = galleryID; self.initialPage = initialPage
        self.source = source; self.images = images; self.savesProgress = savesProgress; self.offline = offline
        self.resumesProgress = resumesProgress
        self.search = search; self.exit = exit; self.openWork = openWork
        let defaults = ReaderPreferences.defaults
        let saved = savesProgress ? defaults.integer(forKey: "reader_page_\(galleryID)") : 0
        let opening = ReaderResumeBehavior.stored(in: defaults).opening(initial: initialPage, saved: saved, resumesProgress: resumesProgress)
        _opening = State(initialValue: opening)
        if let cached = source.cachedGallery(galleryID) {
            _gallery = State(initialValue: cached)
            let mode = ReaderPreferences.defaults.string(forKey: "reader.mode") ?? ReaderMode.horizontal.rawValue
            let pages = ReaderLayout.resolved(ReaderPreferences.defaults.object(forKey: ReaderLayout.pagesKey) as? Int ?? ReaderLayout.automatic,
                                              size: ReaderLayout.windowSize, mode: mode)
            let cover = ReaderLayout.coverAlone(ReaderPreferences.defaults.object(forKey: ReaderLayout.coverKey) as? Bool ?? true, count: pages, mode: mode)
            _currentPage = State(initialValue: ReaderLayout.initialPage(opening.initialPage, saved: 0, total: cached.pages.count, count: pages, coverAlone: cover, wide: ReaderLayout.widePages(cached.pages)))
        }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
                .siriOnScreen(work: galleryID)
                // Turning an iPad or an iPhone Duo on its side changes how many pages Automatic shows.
                .onGeometryChange(for: CGSize.self) { $0.size } action: { if $0.width > 0, $0.height > 0 { viewerSize = $0 } }
            if let gallery, !opening.needsConfirmation || resumeReady {
                reader(gallery).ignoresSafeArea()
                    .environment(translation)
                    .overlay(Color.black.opacity(min(0.65, max(0, dimming))).allowsHitTesting(false))
            } else if let error {
                ContentFailureView(message: error) { retry += 1 }.preferredColorScheme(.dark)
            } else { ProgressView(L10n.text("Loading page")).tint(.white).foregroundStyle(.white) }

            VStack {
                if let toast {
                    Text(toast).font(.subheadline.bold()).padding(12).background(.regularMaterial, in: Capsule())
                        .accessibilityIdentifier("reader.toast")
                }
                Spacer()
                if !(menuVisible || gallery == nil), pageNumber, let gallery {
                    Text("\(currentPage + 1) / \(gallery.pages.count)")
                        .font(.caption).padding(6).background(.black.opacity(0.5), in: Capsule()).foregroundStyle(.white)
                }
            }.padding(16)

            VStack(spacing: 0) {
                Spacer(minLength: 0)
                if menuVisible || gallery == nil {
                    // Only the menu moves, by its own height, so it visibly rises and falls.
                    VStack(spacing: 10) {
                        queueBar
                        quickMenu
                    }
                    .padding(.horizontal, 10).padding(.bottom, 10)
                    .transition(.move(edge: .bottom))
                }
            }
            .ignoresSafeArea(edges: .bottom)
            // A view leaving a ZStack loses its place on top; this keeps it in front while it slides away.
            .zIndex(1)
        }
        .animation(Self.menuMotion, value: menuVisible)
        .appSheet(isPresented: $showingQueue) {
            ReadingQueueView(read: { id in showingQueue = false; menuVisible = false; openQueued(id) })
                .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
        .overlay(alignment: .top) {
            VStack {
                ReaderDismissHandle(identifier: "reader.exitHandle", dismiss: closeReader)
                Spacer()
            }.ignoresSafeArea(edges: .top).allowsHitTesting(false)
        }
        .background(ReaderExitGesture(enabled: readerActive && sheet == nil && !showJump && !zoomed,
                                      requiresTopSafeZone: mode == ReaderMode.continuous.rawValue,
                                      movesContainer: true,
                                      progress: { _ in }, exit: closeReader))
        .background(ReaderInformationGesture(enabled: ReaderInformationReveal.isEnabled(mode: mode, continuousOptIn: continuousInformationSwipe) && readerActive && gallery != nil && !zoomed && !menuVisible && sheet == nil && !showJump,
                                         reveal: { sheet = .information }))
        // The chain below is long: each modifier nests the type before it, and building that type
        // overflowed the iPhone's main thread stack (the simulator's is larger, so only a device
        // crashes). Erasing the type every couple of dozen modifiers keeps it shallow.
        .typeErased()
        .overlay(alignment: .topTrailing) {
            if let request = translationRequest, let gallery, gallery.pages.indices.contains(request.index) {
                ReaderTranslationView(page: gallery.pages[request.index], galleryID: galleryID, language: gallery.language, images: images, rect: request.rect, failed: { message in
                    guard translationRequest?.id == request.id else { return }
                    toast = message; translationRequest = nil
                })
                .id(request.id)
            }
        }
        .overlay(alignment: .bottom) {
            if showsTranslationBar, !menuVisible, sheet == nil, gallery != nil {
                ReaderTranslationModeBar(mode: translationMode, select: setTranslationMode)
                    // On the row of Live Text's own buttons, which sit this far above the safe area.
                    .padding(.bottom, ReaderTranslationModeBar.bottomInset)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: showsTranslationBar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // The banner sits above the quick menu kept at the bottom, so neither covers the other,
            // and the page number and translation switch rise above both.
            VStack(spacing: 8) {
                if let suggestion = versionSuggestion, !menuVisible, sheet == nil, translationRequest == nil {
                    ReaderVersionBanner(version: suggestion, open: { openWork?(suggestion.id, currentPage + 1) },
                                        close: { closedVersionBanner = gallery?.id })
                        .padding(.horizontal, 16).padding(.bottom, bottomMenu ? 0 : 6)
                        .transition(.opacity)
                }
                if bottomMenu && !menuVisible && gallery != nil { menuActions(compact: true).padding(.horizontal, 12).padding(.vertical, 8)
                        .modifier(ReaderMenuGlass()).padding(.horizontal, 12).padding(.bottom, 6) }
            }
            .animation(.easeInOut(duration: 0.2), value: versionSuggestion?.id)
        }
        .onChange(of: "\(translationBackground):\(translationOpacity)", initial: true) { _, _ in
            translation.style = ReaderTranslationStyle(background: translationBackground, opacity: translationOpacity)
        }
        .background(ReaderWorkSwipeGesture(enabled: continuousWorkSwipe && mode == ReaderMode.continuous.rawValue && readerActive && sheet == nil && !zoomed && !menuVisible && !showJump, excludesLeadingEdge: continuousBackSwipe) { delta in
            if changeWork?(delta) != true { toast = L10n.text("No More Works in This List") }
        })
        // The quick menu does not stop the way back: a swipe from the left edge leaves with the menu open too.
        .background(ReaderBackSwipeGesture(enabled: continuousBackSwipe && mode == ReaderMode.continuous.rawValue && readerActive && sheet == nil && !zoomed && !showJump, back: closeReader))
        .background(ReaderKeyboardCommands(enabled: readerActive && sheet == nil && !showJump, action: shortcut))
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .navigationBarBackButtonHidden(true)
        .interactiveDismissDisabled()
        .presentationBackground(.clear)
        .typeErased()
        .overlayPreferenceValue(ReaderGuideMenuBounds.self) { bounds in
            if let step = guide.step, sheet == nil, translationRequest == nil, !showJump {
                ReaderGuideOverlay(step: step, configuration: ReaderGuideConfiguration(booru: false, defaults: ReaderPreferences.defaults),
                                   menuBounds: bounds, next: advanceGuide, finish: finishGuide)
            }
        }
        .onChange(of: menuVisible) { _, visible in
            if visible { guide.openedMenu(); readSaved() }
        }
        // The quick menu may stay pinned at the bottom; the details sheet can also change the bookmark.
        .onChange(of: sheet) { _, _ in readSaved() }
        .task(id: galleryID) { readSaved() }
        // Keep VoiceOver in the reader while preserving its page and menu controls.
        // The presenting gallery/navigation stack remains mounted underneath.
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .appSheet(item: $sheet, onDismiss: {
            if let pendingSearch { self.pendingSearch = nil; search(pendingSearch) }
            if let pendingWork { self.pendingWork = nil; openWork?(pendingWork.id, pendingWork.page) }
            if pendingGuide { pendingGuide = false; menuVisible = false; guide.start() }
        }) { item in
            switch item {
            case .downloads: DownloadsSheet(mode: .manga)
            case .previews:
                if let gallery { ReaderPagePreviewsView(gallery: gallery, images: images, current: $currentPage) }
            case .settings: ReaderSettingsView(onShowGuide: { pendingGuide = true; sheet = nil })
            case .information:
                if let gallery {
                    ReaderWorkInformationView(gallery: gallery, images: images, current: $currentPage,
                        search: { pendingSearch = $0; sheet = nil }, links: openWork.map { _ in
                            // Another language keeps your place; a related work is a new start.
                            GalleryWorkLinks(source: source, openVersion: { pendingWork = ($0, currentPage + 1); sheet = nil },
                                             openRelated: { pendingWork = ($0, nil); sheet = nil })
                        })
                }
            }
        }
        .alert(L10n.text("Go to Page"), isPresented: $showJump) {
            TextField(L10n.text("Page Number"), text: $jumpText).keyboardType(.numberPad)
            Button(L10n.text("Go")) {
                if let page = Int(jumpText), let gallery { currentPage = ReaderLayout.start(min(max(page - 1, 0), gallery.pages.count - 1), count: pagesPerSpread, coverAlone: coverAlone, wide: widePages) }
            }
            Button(L10n.text("Cancel"), role: .cancel) {}
        }
        .alert(L10n.text("Continue Reading?"), isPresented: $showResume) {
            Button(L10n.text("Continue Reading")) { resolveOpening(continuing: true) }
                .accessibilityIdentifier("reader.resume.continue")
            Button(L10n.text("Cancel"), role: .cancel) { resolveOpening(continuing: false) }
                .accessibilityIdentifier("reader.resume.cancel")
        } message: {
            Text(L10n.text("Continue from page %@?", String(describing: opening.page)))
        }
        // Tapped while it downloads: cancel it, or (when it stopped) start it again.
        .alert(L10n.text("Cancel Download?"), isPresented: $confirmingDownloadCancel) {
            Button(L10n.text("Cancel Download"), role: .destructive) {
                DownloadStore.shared.removeComic(galleryID); toast = L10n.text("Download canceled")
            }.accessibilityIdentifier("reader.download.cancel")
            if DownloadStore.shared.isComicStalled(galleryID) {
                Button(L10n.text("Resume")) { DownloadStore.shared.resumeComic(galleryID) }
            }
            Button(L10n.text("Keep Downloading"), role: .cancel) {}
        } message: {
            Text(L10n.text("Pages downloaded so far are deleted."))
        }
        .sheet(isPresented: $askingComicTextModels) {
            ComicTextDownloadPrompt { setTranslationMode(.ai) }
        }
        .sheet(isPresented: $askingCloudConsent) {
            CloudTranslationConsent { setTranslationMode(.ai) }
        }
        .alert(L10n.text("Delete Download?"), isPresented: $confirmingDownloadDelete) {
            Button(L10n.text("Delete"), role: .destructive) { deleteDownload() }
                .accessibilityIdentifier("reader.download.delete")
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.text("This removes the downloaded files from this device."))
        }
        .typeErased()
        .typeErased()
        .task(id: "\(retry):\(opening.needsConfirmation)") {
            await loadGallery()
        }
        .task(id: "\(currentPage):\(pagesPerSpread):\(coverAlone):\(prefetch):\(gallery?.id ?? 0):\(mayPrefetch)") {
            guard !Task.isCancelled else { return }
            guard mayPrefetch, prefetch > 0, let gallery, gallery.pages.indices.contains(currentPage) else {
                pagePrefetcher.cancel(); return
            }
            let allowed = await images.canPrefetch
            guard !Task.isCancelled else { return }
            if allowed {
                pagePrefetcher.update(gallery: gallery, images: images, current: currentPage, count: prefetch, visibleCount: spreadLength)
            } else { pagePrefetcher.cancel() }
        }
        .workSaveFeedback($saveFeedback, identifier: "reader.toast")
        .announcesNotice(toast)
        .task(id: toast) {
            guard toast != nil else { return }
            do { try await Task.sleep(for: .seconds(2)); toast = nil } catch {}
        }
        .task(id: autoTaskID) {
            guard autoAdvance, guide.step == nil, readerActive, sheet == nil, !menuVisible, !showJump,
                  !zoomed, !exiting, translationRequest == nil, let gallery else { return }
            do {
                try await Task.sleep(for: .seconds(min(120, max(2, autoSeconds))))
                try Task.checkCancellation()
                if stepsThroughPage(1) { autoSteps += 1; return }
                let next = ReaderLayout.next(currentPage, delta: 1, count: pagesPerSpread, total: gallery.pages.count, coverAlone: coverAlone, wide: widePages)
                if next == currentPage { autoAdvance = false } else { currentPage = next }
            } catch {}
        }
        .onChange(of: "\(mode):\(rtl):\(pagesPerSpread):\(coverAlone)") { _, _ in
            viewports = [:]; zoomedPages = []; zoomed = false
            followTranslation()
        }
        .onChange(of: "\(pagesPerSpread):\(coverAlone)") { _, _ in currentPage = ReaderLayout.start(currentPage, count: pagesPerSpread, coverAlone: coverAlone, wide: widePages) }
        .onChange(of: currentPage) { _, page in
            let start = ReaderLayout.start(page, count: pagesPerSpread, coverAlone: coverAlone, wide: widePages)
            if start != page { currentPage = start }
            translationRequest = nil
            if mode != ReaderMode.continuous.rawValue {
                // A page of the new spread may already have told what part of it shows (a long page, laid out as it came in).
                let shown = start..<(start + ReaderLayout.length(at: start, count: pagesPerSpread, total: gallery?.pages.count ?? 0, coverAlone: coverAlone, wide: widePages))
                viewports = viewports.filter { shown.contains($0.key) }; zoomed = false; zoomedPages = []
            }
            if savesProgress && !opening.needsConfirmation { ReaderPreferences.defaults.set(page + 1, forKey: "reader_page_\(galleryID)") }
            showViewingPage()
            if mode != ReaderMode.continuous.rawValue { followTranslation() }
        }
        .task(id: continuousTranslationSchedule) {
            guard continuousTranslationSchedule != nil else { return }
            do {
                try await Task.sleep(for: .milliseconds(300))
                try Task.checkCancellation()
                followTranslation()
            } catch {}
        }
        .onChange(of: translation.message) { _, message in if let message { toast = message; translation.message = nil } }
        .typeErased()
        .overlay(alignment: .top) {
            if translation.isOn, !menuVisible, sheet == nil, let gallery, gallery.pages.indices.contains(retryPage) {
                let hash = gallery.pages[retryPage].hash
                // A translated page is not translated again; its shared translation can be reported.
                if translation.hasTranslation(hash) {
                    if translation.canReport(hash) {
                        ReaderTranslationReportButton(reported: translation.reported.contains(hash)) { reportTranslation(hash, $0) }
                            .padding(.top, 8)
                    }
                } else {
                    ReaderTranslationRetry(working: isTranslatingRetryPage) { followTranslation(retryCurrent: true) }
                        .padding(.top, 8)
                }
            }
        }
        // Waits for Continue Reading? to be answered: translating under the alert kept the view redrawing (its buttons
        // stopped answering) and read the first page rather than the one the reader goes to.
        .task(id: "\(gallery?.id ?? 0):\(opening.needsConfirmation)") { await showSharedTranslation() }
        .alert(editionBlock.map { L10n.text("This Work Has a %@ Edition", $0.displayName) } ?? "", isPresented: Binding(
            get: { editionBlock != nil }, set: { if !$0 { editionBlock = nil } })) {
            if let edition = editionBlock, openWork != nil {
                Button(L10n.text("Open the %@ Edition", edition.displayName)) { openWork?(edition.id, currentPage + 1) }
            }
            Button(L10n.text("OK"), role: .cancel) {}
        } message: {
            Text(L10n.text("translation.edition.message"))
        }
        .typeErased()
        .onAppear { previousIdleTimer = UIApplication.shared.isIdleTimerDisabled; UIApplication.shared.isIdleTimerDisabled = keepAwake && scenePhase == .active }
        .onChange(of: keepAwake) { _, value in UIApplication.shared.isIdleTimerDisabled = value && scenePhase == .active }
        .onChange(of: scenePhase) { _, phase in
            UIApplication.shared.isIdleTimerDisabled = keepAwake && phase == .active
            if phase != .active { pagePrefetcher.cancel() }
        }
        .onChange(of: viewingActive, initial: true) { _, active in
            if active { viewing.resume(); showViewingPage() } else { viewing.pause() }
        }
        .onChange(of: gallery?.id, initial: true) { _, _ in
            recordViewing(); viewedGallery = gallery
            if viewingActive { viewing.resume(); showViewingPage() }
        }
        .onDisappear {
            translation.stop()
            pagePrefetcher.cancel(); UIApplication.shared.isIdleTimerDisabled = previousIdleTimer; recordViewing()
            // Closed, or another work took its place: a work read to the end leaves Up Next now.
            env.readingQueue.left(galleryID)
        }
        // The rating prompt waits until this screen closes.
        .storeReviewPlay()
    }
    private var viewingActive: Bool { readerActive && gallery != nil && sheet == nil }
    private func showViewingPage() {
        guard let gallery, !gallery.pages.isEmpty else { return }
        let isLast = currentPage + spreadLength >= gallery.pages.count
        viewing.show(currentPage, isLast: isLast)
        // Read to the end, a work waiting in Up Next has been read.
        if isLast {
            env.readingQueue.finished(gallery.id)
            StoreReview.shared.success("read.\(gallery.id)")
        }
    }
    private func recordViewing() {
        guard let gallery = viewedGallery, let dwell = viewing.finish(total: gallery.pages.count) else { viewing = .init(); return }
        UsageRecorder.shared.read(dwell, area: .comics)
        let database = env.database, context = discovery
        Task.detached(priority: .utility) { try? database.recordDwell(dwell, gallery: gallery, context: context) }
    }

    @ViewBuilder private func reader(_ gallery: NativeGallery) -> some View {
        if mode == ReaderMode.continuous.rawValue {
            ReaderContinuousView(gallery: gallery, images: images, current: $currentPage, tap: tapped, gesture: viewerGesture, count: ReaderLayout.count(pagesPerSpread), rtl: rtl, viewport: viewportChanged, isActive: readerActive,
                                 translationVisibility: { visibleTranslationSpreads = $0 }, centerPage: { centerPage = $0 })
                .id("\(gallery.id):continuous:\(pagesPerSpread)")
        } else {
            ReaderPager(gallery: gallery, images: images, vertical: mode == ReaderMode.vertical.rawValue, rtl: rtl,
                        current: $currentPage, tap: tapped, gesture: viewerGesture, count: ReaderLayout.count(pagesPerSpread), viewport: viewportChanged, isActive: readerActive,
                        turn: accessibleTurn, steps: pageSteps, coverAlone: coverAlone, wide: widePages)
                .id("\(gallery.id):\(mode):\(rtl):\(pagesPerSpread):\(coverAlone)")
        }
    }

    private var quickMenu: some View {
        ViewerQuickMenuPanel(close: { withAnimation(Self.menuMotion) { menuVisible = false } }) {
            HStack(spacing: 12) {
                ViewerQuickMenuCircle(icon: "chevron.left", label: L10n.text("Previous Page")) { move(-1) }
                    .disabled(currentPage == 0).accessibilityIdentifier("reader.previous")
                Button { jumpText = String(currentPage + 1); showJump = true } label: {
                    Text("\(currentPage + 1) / \(gallery?.pages.count ?? 0)").font(.headline.monospacedDigit())
                        .frame(maxWidth: .infinity).frame(height: 44)
                        .background(Capsule().fill(.white.opacity(0.12)))
                }.accessibilityLabel(L10n.text("Page %@ / %@", String(describing: currentPage + 1), String(describing: gallery?.pages.count ?? 0))).accessibilityIdentifier("reader.position")
                ViewerQuickMenuCircle(icon: "chevron.right", label: L10n.text("Next Page")) { move(1) }
                    .disabled(currentPage + spreadLength >= (gallery?.pages.count ?? 1)).accessibilityIdentifier("reader.next")
                ViewerQuickMenuCircle(icon: "xmark", label: L10n.text("Close Menu")) { withAnimation(Self.menuMotion) { menuVisible = false } }
                    .accessibilityIdentifier("reader.menu.close")
            }
        } actions: {
            menuActions(compact: false)
        }
        .anchorPreference(key: ReaderGuideMenuBounds.self, value: .bounds) { $0 }
        .typeErased()
    }

    /// The works around the open one in Up Next. A work opened from elsewhere goes before the list.
    private var queueNeighbors: (previous: ReadingQueueItem?, next: ReadingQueueItem?) {
        let items = env.readingQueue.items
        guard let index = items.firstIndex(where: { $0.id == gallery?.id }) else { return (nil, items.first) }
        return (index > 0 ? items[index - 1] : nil, index + 1 < items.count ? items[index + 1] : nil)
    }
    /// Up Next, one row above the quick menu: the next work waiting, which the reader switches to.
    /// Swiped like a music app's player, it moves to the next or the previous work in the list.
    @ViewBuilder private var queueBar: some View {
        let neighbors = queueNeighbors
        if let shown = neighbors.next ?? neighbors.previous {
            ReadingQueueBar(read: { id in menuVisible = false; openQueued(id) }, showList: { showingQueue = true }, next: shown)
                .frame(height: 72)
                .modifier(ReadingQueueBarBackground())
                .environment(\.colorScheme, .dark)
                .frame(maxWidth: ReadableWidth.form.rawValue)
                .offset(x: queueBarDrag)
                // Ahead of the bar's buttons, so a swipe never reads as a tap.
                .highPriorityGesture(DragGesture(minimumDistance: 12)
                    .onChanged { value in
                        guard abs(value.translation.width) > abs(value.translation.height) else { return }
                        let allowed = value.translation.width < 0 ? neighbors.next != nil : neighbors.previous != nil
                        // Resists past the ends, where there is no work to move to.
                        queueBarDrag = allowed ? value.translation.width : value.translation.width / 4
                    }
                    .onEnded { value in
                        let width = value.translation.width, projected = value.predictedEndTranslation.width
                        let target = width < -60 || projected < -160 ? neighbors.next : width > 60 || projected > 160 ? neighbors.previous : nil
                        if let target {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            withAnimation(.easeIn(duration: 0.16)) { queueBarDrag = width < 0 ? -420 : 420 }
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(160))
                                queueBarDrag = 0
                                openQueued(target.id)
                            }
                        } else {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { queueBarDrag = 0 }
                        }
                    })
                .accessibilityAction(named: L10n.text("Next")) { if let next = neighbors.next { openQueued(next.id) } }
                .accessibilityAction(named: L10n.text("Previous")) { if let previous = neighbors.previous { openQueued(previous.id) } }
        }
    }
    private func openQueued(_ id: Int64) {
        if let openWork { openWork(id, 1) } else { toast = L10n.text("No More Works in This List") }
    }

    private func menuActions(compact: Bool) -> some View {
        let columns = Array(repeating: GridItem(.flexible()), count: compact ? 6 : 3)
        return LazyVGrid(columns: columns, spacing: compact ? 18 : 20) {
            // A downloaded work shows a filled icon; tapping it again offers to delete the download.
            // While it downloads, a ring turns around the icon and fills as pages arrive, in place of the Downloads page.
            let downloaded = offline || DownloadStore.shared.isDownloaded(galleryID)
            let progress = downloaded ? nil : DownloadStore.shared.comicProgress(galleryID)
            // A work read from a folder on this device is already there to download.
            if !LocalFolders.isWorkID(galleryID) {
            menuButton(L10n.text(downloaded ? "Downloaded" : progress != nil ? "Downloading" : "Download Work"),
                       icon: downloaded ? "arrow.down.circle.fill" : progress != nil ? "arrow.down" : "arrow.down.circle",
                       id: downloaded ? "download.offline" : progress != nil ? "download.progress" : "download", compact: compact, progress: progress) {
                if downloaded { confirmingDownloadDelete = true }
                else if progress != nil { confirmingDownloadCancel = true }
                else if let gallery { DownloadStore.shared.enqueue(gallery) }
            }.disabled(gallery == nil)
            }
            menuButton(L10n.text(saved ? "Remove Bookmark" : "Bookmark"), icon: saved ? "bookmark.fill" : "bookmark", id: "bookmark", compact: compact,
                       color: saved ? WorkSaveResult.added(.comics).color : nil, action: bookmark)
            menuButton(L10n.text("Preview"), icon: "square.grid.2x2", id: "previews", compact: compact) { sheet = .previews }
            menuButton(L10n.text(showsTranslationBar || translation.isOn ? "Stop Translating" : "Translate"), icon: "translate", id: "translate", compact: compact,
                       color: showsTranslationBar || translation.isOn ? .accentColor : nil) { translate() }
            menuButton(L10n.text("Work Details"), icon: "info.circle", id: "information", compact: compact) { sheet = .information }
            menuButton(L10n.text("More Settings"), icon: "slider.horizontal.3", id: "settings", compact: compact) { sheet = .settings }
        }
        .typeErased()
    }

    /// Each button is one plain type, so the grid of six is not six nested conditional types.
    private func menuButton(_ title: String, icon: String, id: String, compact: Bool, color: Color? = nil, progress: Double? = nil, action: @escaping () -> Void) -> AnyView {
        Group {
            if compact {
                Button(action: action) {
                    VStack(spacing: 6) {
                        Image(systemName: icon).font(.system(size: progress == nil ? 21 : 13, weight: .semibold)).foregroundStyle(color ?? .white)
                            .frame(width: 26, height: 26)
                            .overlay { if let progress { DownloadProgressRing(progress: progress, lineWidth: 2.5) } }
                        Text(title).font(.system(size: 9, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
                    }.frame(maxWidth: .infinity, minHeight: 44)
                }
                .foregroundStyle(.white).tint(.white).buttonStyle(.plain)
                .accessibilityLabel(title)
                // A bar of small captions that cannot grow: a long press shows the one under the finger large.
                .accessibilityShowsLargeContentViewer { Label(title, systemImage: icon) }
            } else {
                ViewerQuickMenuButton(title: title, icon: icon, color: color, progress: progress, action: action)
            }
        }
        .accessibilityValue(progress.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "")
        .disabled(gallery == nil && id != "settings")
        .accessibilityIdentifier("reader.\(id)")
        .typeErased()
    }

    private var autoTaskID: String {
        "\(guide.step?.rawValue ?? -1):\(autoSteps):\(autoAdvance):\(autoSeconds):\(currentPage):\(pagesPerSpread):\(menuVisible):\(sheet?.rawValue ?? ""):\(showJump):\(zoomed):\(exiting):\(translationRequest?.id.uuidString ?? ""):\(scenePhase):\(gallery?.id ?? 0):\(opening.needsConfirmation)"
    }
    private var readerActive: Bool { scenePhase == .active && !exiting && translationRequest == nil && !opening.needsConfirmation }
    private var mayPrefetch: Bool { readerActive && sheet == nil && !zoomed }
    private func viewportChanged(_ index: Int, rect: CGRect, scale: CGFloat) {
        if scale > 1.01 { zoomedPages.insert(index) } else { zoomedPages.remove(index) }
        zoomed = !zoomedPages.isEmpty
        // Zoomed, or a long page showing part of itself: Translate reads what is on screen.
        let partial = rect.width < 0.99 || rect.height < 0.99
        if rect.width > 0.01, rect.height > 0.01, scale > 1.01 || partial {
            if viewports[index] != rect { viewports[index] = rect }
        } else { viewports.removeValue(forKey: index) }

    }

    private func shortcut(_ command: ReaderShortcut) {
        guard sheet == nil, !showJump else { return }
        if command == .exit {
            if translationRequest != nil { translationRequest = nil } else { closeReader() }
            return
        }
        guard translationRequest == nil else { return }
        switch command {
        case .previous: advance(rtl ? 1 : -1)
        case .next: advance(rtl ? -1 : 1)
        case .forward: advance(1)
        case .back: advance(-1)
        case .menu: withAnimation(Self.menuMotion) { menuVisible.toggle() }
        case .favorite: bookmark()
        case .details: sheet = .information
        case .exit: break
        }
    }
    /// The quick menu rises and falls with the same spring.
    static let menuMotion = Animation.spring(response: 0.34, dampingFraction: 0.86)
    private func tapped(_ x: CGFloat) {
        if (0.3...0.7).contains(x) { withAnimation(Self.menuMotion) { menuVisible.toggle() } }
        else if tapNavigation { advance((x < 0.3 ? -1 : 1) * (rtl ? -1 : 1)) }
    }
    /// A tap on the side or an arrow key: through a long page a screen at a time, then to the next or previous spread.
    private func advance(_ delta: Int) {
        if stepsThroughPage(delta) { return }
        move(delta)
    }
    private func stepsThroughPage(_ delta: Int) -> Bool {
        mode != ReaderMode.continuous.rawValue && pageSteps.step(delta, spread: currentPage, count: spreadLength)
    }
    /// VoiceOver's Next Page and Previous Page, and its three-finger swipe: the page turns and its number is read.
    private func accessibleTurn(_ delta: Int) {
        guard let gallery else { return }
        let before = currentPage
        move(delta)
        let words = currentPage == before ? L10n.text(delta > 0 ? "Last Page" : "First Page") : ReaderAccessiblePaging.label(page: currentPage + 1, total: gallery.pages.count)
        UIAccessibility.post(notification: .pageScrolled, argument: words)
    }
    private func move(_ delta: Int) {
        guard let gallery else { return }
        currentPage = ReaderLayout.next(currentPage, delta: delta, count: pagesPerSpread, total: gallery.pages.count, coverAlone: coverAlone, wide: widePages)
    }
    private func advanceGuide() {
        switch guide.step {
        case .navigation: guide.advance(); menuVisible = true
        case .tools: guide.advance(); menuVisible = false
        case .exit: finishGuide()
        case nil: break
        }
    }
    /// Deletes this work's download. Opened from Downloads, the viewer has nothing left to show and closes;
    /// elsewhere it goes on reading from the website.
    private func deleteDownload() {
        DownloadStore.shared.removeComic(galleryID)
        toast = L10n.text("Download deleted")
        if source is DownloadedContentSource { closeReader() }
    }
    private func finishGuide() { guide.finish(); helpHidden = true }
    private func closeReader() {
        guard !exiting else { return }
        if guide.step != nil { finishGuide() }
        exiting = true
        exit()
    }
    /// A hold, double tap or two-finger tap on a page does what Gestures in the Viewer says.
    private func viewerGesture(_ gesture: ViewerGesture) {
        guard sheet == nil, !showJump, translationRequest == nil || gesture == .hold else { return }
        let action = gesture.action()
        ViewerGestureFeedback.triggered(action)
        switch action {
        case .bookmark, .favorite: bookmark()
        case .download:
            guard let gallery, !offline, !DownloadStore.shared.isDownloaded(galleryID), !LocalFolders.isWorkID(galleryID) else { return }
            DownloadStore.shared.enqueue(gallery)
            toast = L10n.text("Downloading")
        case .share:
            let address = LocalFolders.isWorkID(galleryID) ? "" : MangaUrls.galleryUrl(for: galleryID)
            if let url = URL(string: address), !address.isEmpty { ViewerGestureFeedback.share(url) }
        case .details, .folder: sheet = .information
        case .previews: sheet = .previews
        case .menu: withAnimation(Self.menuMotion) { menuVisible.toggle() }
        case .translate: translate()
        case .zoom, .none: break
        }
    }
    private func bookmark() {
        saveFeedback = .perform(galleryID: galleryID) { try ContentBookmarkAction.toggle(id: galleryID, gallery: gallery, env: env, images: images, context: discovery) }
        readSaved()
    }
    /// A work kept only in Downloads is not bookmarked.
    private func readSaved() {
        saved = (try? env.database.getWork(galleryId: galleryID)) != nil && (try? env.database.isOnlyInDownloads(galleryId: galleryID)) != true
    }
    /// This work in the preferred language, when the site has it and the banner is on.
    private var versionSuggestion: GalleryVersion? {
        guard versionBanner, openWork != nil, let gallery, closedVersionBanner != gallery.id else { return nil }
        return gallery.suggestedVersion(for: PreferredWorkLanguage.resolved).flatMap { env.hiddenMangaGalleryIDs.contains($0.id) ? nil : $0 }
    }
    private var translationMode: ReaderTranslationMode {
        if translation.isOn { return .ai }
        return translationRequest != nil ? .standard : .off
    }
    /// Translate in the quick menu starts the mode last chosen, AI unless the reader picked the
    /// standard translation, with the switch under the page; while that switch shows, it stops
    /// translating and closes the switch.
    private func translate() {
        menuVisible = false
        if showsTranslationBar || translationMode != .off {
            setTranslationMode(.off)
            showsTranslationBar = false
            return
        }
        if let edition = translationEdition { editionBlock = edition; return }
        showsTranslationBar = true
        setTranslationMode(ReaderTranslationSession.isSupported && ReaderPreferences.continuousTranslation ? .ai : .standard)
    }
    /// The switch under the page; AI or standard becomes what Translate starts next time.
    private func setTranslationMode(_ mode: ReaderTranslationMode) {
        guard mode != translationMode else { return }
        if mode == .off, let id = gallery?.id { declinedAutoTranslation.insert(id) }
        if mode != .off, let edition = translationEdition { editionBlock = edition; return }
        if mode == .ai, CloudTranslator.needsConsent {
            askingCloudConsent = true
            return
        }
        if mode == .ai, needsComicTextModels {
            askingComicTextModels = true
            return
        }
        translation.stop()
        translation.style = ReaderTranslationStyle(background: translationBackground, opacity: translationOpacity)
        translationRequest = nil
        switch mode {
        case .off: break
        case .standard:
            ReaderPreferences.continuousTranslation = false
            translateCurrentPage()
        case .ai:
            ReaderPreferences.continuousTranslation = true
            translation.toggle()
            followTranslation()
        }
    }
    private var translationTarget: String { ReaderTranslationLanguage.resolved(ReaderTranslationLanguage.preference(booru: false)) }
    /// This work in the translation language, when the website lists it: translation is not offered, the edition is.
    private var translationEdition: GalleryVersion? { gallery?.edition(forTranslationTarget: translationTarget) }

    /// A Japanese work others already translated into this reader's language, with no edition in it, opens with AI
    /// translation on and the switch under the page, without a word: shared pages show at once and cost nothing
    /// (cloud-translation.md). Asking sends only the work's number and language. Without consent to AI translation or
    /// the comic text models only the switch shows, and AI in it asks for them.
    /// A Japanese work opens with the translation bar (off). When others translated some of its pages, AI translation
    /// also starts by itself.
    private func showSharedTranslation() async {
        guard let gallery, !opening.needsConfirmation, !translation.isOn, translationRequest == nil, !declinedAutoTranslation.contains(gallery.id),
              ReaderTranslationSession.isSupported, !CloudTranslator.isTesting,
              gallery.language.lowercased() == "japanese", translationEdition == nil,
              Locale.Language(identifier: translationTarget).languageCode?.identifier != "ja" else { return }
        // Claude AI Translation switched off: the bar is offered, and nothing is asked of the server.
        guard CloudTranslationSwitch.isOn else { showsTranslationBar = true; return }
        let shared = await CloudTranslator.shared.sharedPages(work: gallery.id, target: translationTarget, source: gallery.language,
                                                             effects: !ReaderTranslationStyle.keepsEffects(booru: false))
        guard !Task.isCancelled, self.gallery?.id == gallery.id, !translation.isOn, translationRequest == nil else { return }
        // A Japanese work always offers the bar; it starts by itself only when others already translated some pages.
        showsTranslationBar = true
        guard shared > 0 else { return }
        // Without consent (page text goes to the server) or the comic text models the switch waits: AI in it asks for both.
        guard CloudTranslator.hasConsent, ComicTextModelFiles.installed() != nil else { return }
        translation.style = ReaderTranslationStyle(background: translationBackground, opacity: translationOpacity)
        translation.toggle()
        followTranslation()
    }

    private func reportTranslation(_ hash: String, _ kind: CloudTranslationReport) {
        Task {
            switch await translation.report(hash, kind: kind) {
            case .translatedAgain:
                toast = L10n.text("Translated again. Report it again if it’s still wrong.")
                followTranslation()
            case .sent: toast = L10n.text("Thanks. Pages many readers report are translated again.")
            case .pagesUsedUp: toast = L10n.text("Thanks. Your AI translation pages are used up, so the page wasn't translated again.")
            case .failed: toast = L10n.text("The report couldn’t be sent. Try again later.")
            }
        }
    }

    /// AI translation reads every page with the comic text models, so it waits for them (ComicTextReader.needed(ai:)).
    private var needsComicTextModels: Bool { ComicTextReader.missing(ai: true) }
    private func translateCurrentPage() {
        translationRequest = ReaderTranslationRequest(index: currentPage, rect: viewports[currentPage] ?? CGRect(x: 0, y: 0, width: 1, height: 1))
    }
    /// The page Retry Translation reads: in Continuous Scroll the one at the middle of the screen,
    /// not the one whose top edge is still showing.
    private var retryPage: Int {
        guard mode == ReaderMode.continuous.rawValue, let centerPage, let gallery, gallery.pages.indices.contains(centerPage) else { return currentPage }
        return centerPage
    }
    private var isTranslatingRetryPage: Bool {
        guard let gallery, gallery.pages.indices.contains(retryPage) else { return false }
        return translation.isWorking(on: gallery.pages[retryPage].hash)
    }

    private var continuousTranslationSchedule: [Int]? {
        // The strip reports what is on screen only once it rests, so a scroll or zoom in progress
        // does not start, stop and restart translation.
        guard translation.isOn, mode == ReaderMode.continuous.rawValue else { return nil }
        return visibleTranslationSpreads
    }

    private func followTranslation(retryCurrent: Bool = false) {
        guard translation.isOn, let gallery else { return }
        let scrolling = mode == ReaderMode.continuous.rawValue
        let page = retryCurrent ? retryPage : currentPage
        translation.follow(gallery: gallery, index: page, count: scrolling ? ReaderLayout.count(pagesPerSpread) : spreadLength,
                           images: images, rightToLeft: rtl, retryCurrent: retryCurrent,
                           visibleSpreads: scrolling ? visibleTranslationSpreads : [], prepareNext: true,
                           retryArea: retryCurrent ? viewports[page] : nil)
    }
    private func resolveOpening(continuing: Bool) {
        let resolved = opening.resolved(continuing: continuing)
        if let gallery {
            currentPage = ReaderLayout.initialPage(resolved.page, saved: 0, total: gallery.pages.count, count: pagesPerSpread, coverAlone: coverAlone, wide: widePages)
        }
        opening = resolved
    }
    /// Puts the work at the top of Recently Opened Works, with its cover once it loads.
    private func rememberOpened(_ value: NativeGallery) {
        let recents = env.recentWorks
        recents.opened(value, site: ComicSites.active.isEmpty ? nil : ComicSites.active)
        try? env.database.fillPageCount(galleryId: value.id, count: value.displayedPageCount)
        guard recents.entries.first?.id == value.id, !recents.hasCover(value.id), let first = value.pages.first else { return }
        let images = images, id = value.id
        Task(priority: .utility) {
            guard let cover = try? await images.load(first, galleryID: id, thumbnail: true) else { return }
            recents.storeCover(cover, for: id)
        }
    }
    private func loadGallery() async {
        error = nil
        // Even an unavailable gallery must retain a visible way out.
        menuVisible = false
        do {
            let value: NativeGallery
            if let gallery { value = gallery }
            else { value = try await source.gallery(galleryID) }
            try Task.checkCancellation()
            if gallery == nil {
                currentPage = ReaderLayout.initialPage(opening.initialPage, saved: 0, total: value.pages.count, count: pagesPerSpread, coverAlone: coverAlone, wide: ReaderLayout.widePages(value.pages))
                gallery = value
                // Opened straight into the reader, the work information that says so was skipped.
                if let site = (source as? SiteFallbackContent)?.servingSite(for: galleryID) {
                    toast = L10n.text("Opened from %@", site)
                }
            }
            if savesProgress { rememberOpened(value) }
            if opening.needsConfirmation {
                if let first = value.pages.first { _ = try? await images.load(first, galleryID: galleryID) }
                try Task.checkCancellation()
                resumeReady = true
                showResume = true
                return
            }
            // A cached initial page is already in @State and does not trigger onChange.
            if savesProgress { ReaderPreferences.defaults.set(currentPage + 1, forKey: "reader_page_\(galleryID)") }
            if !helpHidden, !guide.hasStarted { guide.start() }
            let database = env.database, context = discovery, recordProgress = savesProgress
            let record = Task.detached(priority: .utility) {
                try Task.checkCancellation()
                try? database.observeTaste(value, context: context)
                try Task.checkCancellation()
                if recordProgress { try? database.markOpened(galleryId: value.id) }
            }
            _ = await withTaskCancellationHandler { await record.result } onCancel: { record.cancel() }
        } catch {
            if !Task.isCancelled { self.error = ContentError.message(error); menuVisible = true }
        }
    }
}

struct ReaderMenuGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.glassEffect(.regular.tint(.black.opacity(0.3)).platformInteractive(), in: .rect(cornerRadius: 24))
                .environment(\.colorScheme, .dark)
        } else {
            content.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))
                .environment(\.colorScheme, .dark)
        }
    }
}

/// The viewers' quick menu, laid out as the Camera app lays out its controls: a glass sheet
/// inset from the screen's edges, its tools as round buttons in three columns with their names
/// underneath. Pulling it down puts it away.
struct ViewerQuickMenuPanel<Navigation: View, Actions: View>: View {
    let close: () -> Void
    @ViewBuilder let navigation: Navigation
    @ViewBuilder let actions: Actions
    @GestureState private var pull: CGFloat = 0

    var body: some View {
        VStack(spacing: 18) {
            navigation
            actions
        }
        .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 28)
        .frame(maxWidth: ReadableWidth.form.rawValue)
        .foregroundStyle(.white).tint(.white).buttonStyle(.plain)
        .modifier(ViewerPanelGlass())
        .offset(y: pull)
        .gesture(DragGesture(minimumDistance: 10)
            .updating($pull) { value, state, _ in state = max(0, value.translation.height) }
            .onEnded { value in if value.translation.height > 70 || value.predictedEndTranslation.height > 180 { close() } })
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: pull == 0)
        .accessibilityAction(named: L10n.text("Close Menu"), close)
    }
}

/// The same clear glass as the Up Next bar, with the device's rounded corners.
struct ViewerPanelGlass: ViewModifier {
    var cornerRadius: CGFloat = 44
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
                .environment(\.colorScheme, .dark)
        } else {
            content.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .environment(\.colorScheme, .dark)
        }
    }
}

/// One tool of the quick menu: a round button with its name underneath.
struct ViewerQuickMenuButton: View {
    let title: String
    let icon: String
    var color: Color? = nil
    var progress: Double? = nil
    let action: () -> Void
    var body: some View {
        Button(action: action) { ViewerQuickMenuLabel(title: title, icon: icon, color: color, progress: progress) }
            .buttonStyle(ViewerQuickMenuButtonStyle())
            .accessibilityLabel(title)
    }
}
struct ViewerQuickMenuLabel: View {
    @Environment(\.isEnabled) private var isEnabled
    let title: String
    let icon: String
    var color: Color? = nil
    var progress: Double? = nil
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 24, weight: .medium))
                .foregroundStyle(color ?? .white)
                .frame(width: 64, height: 64)
                .background(Circle().fill(.white.opacity(0.12)))
                .overlay { if let progress { DownloadProgressRing(progress: progress, lineWidth: 3).padding(1.5) } }
            Text(title).font(.subheadline).foregroundStyle(.white.opacity(0.9))
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .opacity(isEnabled ? 1 : 0.4)
    }
}
/// A download in progress: a ring that keeps turning, its bright arc as long as the share of pages
/// already on the device (a short arc before the first page, so it reads as working).
struct DownloadProgressRing: View {
    let progress: Double
    var lineWidth: CGFloat = 3
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4
            ZStack {
                Circle().stroke(.white.opacity(0.2), lineWidth: lineWidth)
                Circle().trim(from: 0, to: max(0.12, min(1, progress)))
                    .stroke(.white, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(reduceMotion ? -90 : turn * 360 - 90))
                    .animation(.easeOut(duration: 0.3), value: progress)
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}
private struct ViewerQuickMenuButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}
/// A round glass control in the quick menu's top row.
struct ViewerQuickMenuCircle: View {
    let icon: String
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 17, weight: .semibold))
                .frame(width: 44, height: 44)
                .background(Circle().fill(.white.opacity(0.12)))
        }
        .buttonStyle(ViewerQuickMenuButtonStyle())
        .accessibilityLabel(label)
    }
}

@MainActor @Observable final class MangaReaderSequence {
    var ids: [Int64]
    @ObservationIgnored var prepareReturn: ((Int64, Int64) -> Void)?
    init(_ ids: [Int64] = []) { self.ids = ids }
    static func neighbor(_ id: Int64, delta: Int, ids: [Int64]) -> Int64? {
        guard let index = ids.firstIndex(of: id), ids.indices.contains(index + delta) else { return nil }
        return ids[index + delta]
    }
}
private struct MangaReaderSequenceKey: EnvironmentKey { static let defaultValue: MangaReaderSequence? = nil }
extension EnvironmentValues {
    var mangaReaderSequence: MangaReaderSequence? {
        get { self[MangaReaderSequenceKey.self] }
        set { self[MangaReaderSequenceKey.self] = newValue }
    }
}
struct MangaReaderSession: View {
    @Environment(\.mangaReaderSequence) private var sequence
    let initialPage: Int
    let source: any ContentProviding
    let images: PageImageStore
    let savesProgress: Bool
    let resumesProgress: Bool
    let search: (String) -> Void
    let exit: () -> Void
    let willClose: (Int64) -> Void
    private let openedID: Int64
    @State private var selected: Int64
    init(galleryID: Int64, initialPage: Int, source: any ContentProviding, images: PageImageStore, savesProgress: Bool,
         resumesProgress: Bool = true, search: @escaping (String) -> Void, exit: @escaping () -> Void, willClose: @escaping (Int64) -> Void = { _ in }) {
        self.openedID = galleryID; self.willClose = willClose
        _selected = State(initialValue: galleryID); self.initialPage = initialPage; self.source = source; self.images = images
        self.savesProgress = savesProgress; self.resumesProgress = resumesProgress; self.search = search; self.exit = exit
    }
    @State private var switched = false
    /// The work a linked work was opened from, so paging onward still follows the list.
    @State private var position: Int64?
    @State private var keptPage: Int?
    var body: some View {
        // A downloaded work is read from this device, as from Downloads.
        let downloaded = DownloadStore.shared.reader(for: selected, fallback: source)
        NativeReaderView(galleryID: selected, initialPage: keptPage ?? (switched ? 1 : initialPage), source: downloaded?.source ?? source,
                         images: downloaded?.images ?? images, savesProgress: savesProgress, offline: downloaded != nil, resumesProgress: keptPage == nil && resumesProgress, search: { text in prepareClose(); search(text) }, exit: { prepareClose(); exit() }, changeWork: { delta in
            guard let id = MangaReaderSequence.neighbor(position ?? selected, delta: delta, ids: sequence?.ids ?? []) else { return false }
            selected = id; switched = true; keptPage = nil; position = nil; return true
        }, openWork: { id, page in
            position = position ?? selected
            selected = id; switched = true; keptPage = page
        }).id(selected)
    }
    private func prepareClose() {
        sequence?.prepareReturn?(openedID, selected)
        willClose(selected)
    }
}

enum MangaViewerReturn {
    static func targetID<IDs: Sequence>(openedID: Int64?, viewedID: Int64, availableIDs: IDs) -> Int64? where IDs.Element == Int64 {
        guard let openedID, openedID != viewedID, availableIDs.contains(viewedID) else { return nil }
        return viewedID
    }
    /// `line` names the view that shows a work, where several works share one.
    @MainActor static func restore<IDs: Sequence>(openedID: Int64?, viewedID: Int64, availableIDs: IDs, using proxy: ScrollViewProxy,
                                                  line: (Int64) -> Int64 = { $0 }) where IDs.Element == Int64 {
        guard let target = targetID(openedID: openedID, viewedID: viewedID, availableIDs: availableIDs) else { return }
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { proxy.scrollTo(line(target), anchor: .center) }
    }
}
