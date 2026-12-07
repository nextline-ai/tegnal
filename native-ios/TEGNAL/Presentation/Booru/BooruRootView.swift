import UniformTypeIdentifiers
import SwiftUI

private struct BooruBrowsingModeKey: EnvironmentKey {
    static let defaultValue = AppMode.booru
}
extension EnvironmentValues {
    var booruBrowsingMode: AppMode {
        get { self[BooruBrowsingModeKey.self] }
        set { self[BooruBrowsingModeKey.self] = newValue }
    }
}

struct BooruRootView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.scenePhase) private var scenePhase
    @Environment(BooruStore.self) private var store
    @Binding var selectedTab: AppTab
    private var source: any BooruProviding {
        #if DEBUG
        if BooruUITestSupport.enabled { return BooruUITestSupport.source }
        #endif
        return BooruClient.shared
    }
    private var startup: LaunchFeedWarmup? {
        #if DEBUG
        if ContentUITestSupport.enabled || ContentUITestSupport.unitTestsEnabled,
           !ProcessInfo.processInfo.arguments.contains("--launch-warmup-test") { return nil }
        #endif
        return env.launchFeeds
    }
    var body: some View {
        AppTabLayout(selection: $selectedTab, mode: .booru,
            saved: NavigationStack {
                Group {
                    if store.servers.isEmpty { BooruSetupView() }
                    else { BooruFavoritesView(source: source) }
                }.appRootHeader("Saved")
            },
            explore: NavigationStack {
                Group {
                    if store.servers.isEmpty { BooruSetupView() }
                    else {
                        Group {
                            if store.selectedServers.isEmpty { BooruNoSelectionView() }
                            else { BooruFeedView(servers: store.selectedServers, source: source, startup: startup, isRoot: true) }
                        }
                            .toolbar { if store.selectedServers.isEmpty { ToolbarItem(placement: .topBarTrailing) { AppToolbarActions { BooruServerMenu(compact: true) } } } }
                    }
                }.appRootHeader("Explore")
            },
            collections: NavigationStack {
                Group {
                    if store.servers.isEmpty { BooruSetupView() }
                    else { BooruSavedServersView(source: source) }
                }.appRootHeader("Tags")
            },
            settings: NavigationStack { BooruMoreView(source: source).appRootHeader("Settings") })
        .environment(\.isDisplayedAppModeActive, env.mode == .booru)
        // Above the tab bar, while a website pauses picture downloads.
        .overlay(alignment: .bottom) { SiteCooldownNotice().padding(.bottom, 96) }
        .onChange(of: store.servers.count) { old, new in
            if env.mode == .booru && old == 0 && new > 0 && (selectedTab == .folders || selectedTab == .works) { selectedTab = .works }
        }
        .onChange(of: env.mode == .booru && scenePhase == .active) { _, active in
            if !active { Task { await BooruThumbnailCache.shared.cancelPrefetch() } }
        }
        .onChange(of: env.chat.handoff?.token) { _, _ in
            if env.chat.handoff != nil, selectedTab != .works { selectedTab = .works }
        }
        .alert(L10n.text("Unable to save. Please try again."), isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button(L10n.text("OK")) { store.error = nil }
        } message: { Text(store.error ?? "") }
    }

}

struct BooruSetupView: View {
    var body: some View { WebsiteSetupView(folderKind: .images) }
}

struct WebsiteSetupView: View {
    var connectionIdentifier = "booru.setupAddress"
    var mangaImportIdentifier = "website.importMangaViewer"
    /// Offers a folder on this device in place of a website.
    var folderKind: LocalFolder.Kind? = nil
    var body: some View {
        ScrollView {
            WebsiteSetupContent(connectionIdentifier: connectionIdentifier, mangaImportIdentifier: mangaImportIdentifier, folderKind: folderKind)
                .padding(24).frame(maxWidth: 560).frame(maxWidth: .infinity)
        }.background(Color(uiColor: .systemGroupedBackground))
    }
}

struct WebsiteSetupContent: View {
    var connectionIdentifier = "booru.setupAddress"
    var mangaImportIdentifier = "website.importMangaViewer"
    var folderKind: LocalFolder.Kind? = nil
    @State private var showConnection = false
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Image(systemName: "link").font(.system(size: 48)).foregroundStyle(.tint)
            Text(L10n.text("Connect a Website")).font(.largeTitle.bold())
            Text(L10n.text("Enter a comics or image website. We’ll detect its type and switch to the right mode."))
                .foregroundStyle(.secondary)
            Button { showConnection = true } label: {
                Label(L10n.text("Enter Website Address"), systemImage: "link")
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
            }.buttonStyle(.borderedProminent).controlSize(.large)
                .accessibilityIdentifier(connectionIdentifier)
            if let folderKind {
                ConnectFolderButton(kind: folderKind, identifier: "setup.connectFolder") {
                    Label(L10n.text("Use a Folder on This Device"), systemImage: "folder")
                        .frame(maxWidth: .infinity).padding(.vertical, 8)
                }.buttonStyle(.bordered).controlSize(.large)
                Text(folderKind == .comics
                     ? L10n.text("Comics you already have: each folder of images is read as one work.")
                     : L10n.text("Images you already have: browse the folder and the folders inside it."))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            WebsiteModeGuide()
            WebsiteImportLinks(mangaImportIdentifier: mangaImportIdentifier)
        }.appSheet(isPresented: $showConnection) { WebsiteConnectionEditor(server: nil) }
    }
}

struct WebsiteImportLinks: View {
    var mangaImportIdentifier = "website.importMangaViewer"
    @State private var showMangaImport = false
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            NavigationLink { AnimeBoxesImportView() } label: {
                Label(L10n.text("Import from Another Image Viewer"), systemImage: "square.and.arrow.down.on.square")
            }.buttonStyle(.plain).foregroundStyle(.tint).accessibilityIdentifier("booru.setupImport")
            Button { showMangaImport = true } label: {
                Label(L10n.text("Import from Another Comics Viewer"), systemImage: "square.and.arrow.down")
            }.buttonStyle(.plain).foregroundStyle(.tint).accessibilityIdentifier(mangaImportIdentifier)
        }.appSheet(isPresented: $showMangaImport) {
            NavigationStack {
                OtherAppImportView()
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { showMangaImport = false } } }
            }
        }
    }
}

/// The server-rack menu at the end of every library screen's bar, in all three modes: which of the
/// connected websites the screen shows, anything the screen adds, and Connect a Website. Image mode's
/// server menu, with the websites and how they are picked given by each mode.
struct LibrarySiteMenu<Extra: View>: View {
    struct Site: Identifiable {
        let id: String
        let name: String
    }
    enum Picking {
        /// Any number at once, each a switch; the menu stays open while they are flipped.
        case several(isOn: (String) -> Bool, set: (String, Bool) -> Void)
        /// One at a time.
        case one(selected: String?, select: (String) -> Void)
    }
    let sites: [Site]
    let picking: Picking
    var compact = true
    /// What VoiceOver reads: the kind of list, then what is chosen.
    let accessibilityLabel: String
    let identifier: String
    /// Offers connecting a folder on this device as one more site of this library.
    var connectFolder: ((URL) throws -> Void)? = nil
    @ViewBuilder var extra: () -> Extra
    @State private var connecting = false
    @State private var choosingFolder = false
    @State private var folderError: String?

    var body: some View {
        Group {
            switch picking {
            case .several(let isOn, let set):
                menu {
                    ForEach(sites) { site in
                        Toggle(site.name, isOn: Binding(get: { isOn(site.id) }, set: { selected in
                            guard selected != isOn(site.id) else { return }
                            set(site.id, selected)
                        }))
                    }
                }.menuActionDismissBehavior(.disabled)
            case .one(let selected, let select):
                menu {
                    Picker(L10n.text("Servers"), selection: Binding(get: { selected ?? "" }, set: { select($0) })) {
                        ForEach(sites) { Text($0.name).tag($0.id) }
                    }
                }
            }
        }
        .appSheet(isPresented: $connecting) { WebsiteConnectionEditor(server: nil) }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            guard case .success(let url) = result, let connectFolder else { return }
            do { try connectFolder(url) } catch { folderError = error.localizedDescription }
        }
        .alert(L10n.text("Couldn’t Connect the Folder"), isPresented: Binding(get: { folderError != nil }, set: { if !$0 { folderError = nil } })) {
            Button(L10n.text("OK"), role: .cancel) {}
        } message: { Text(folderError ?? "") }
        .accessibilityLabel(accessibilityLabel)
        // Voice Control is told the short name before the list of what is chosen.
        .accessibilityInputLabels([accessibilityLabel.components(separatedBy: ":").first ?? accessibilityLabel, accessibilityLabel])
        .accessibilityShowsLargeContentViewer { Label(accessibilityLabel, systemImage: "server.rack") }
        .accessibilityIdentifier(identifier)
    }

    private func menu<Choices: View>(@ViewBuilder _ choices: () -> Choices) -> some View {
        Menu {
            choices()
            Divider()
            extra()
            Button(L10n.text("Connect a Website"), systemImage: "plus") { connecting = true }
            if connectFolder != nil {
                Button(L10n.text("Connect a Folder"), systemImage: "folder.badge.plus") { choosingFolder = true }
                    .accessibilityIdentifier(identifier + ".connectFolder")
            }
        } label: {
            // The same mark in every library: which websites this screen shows.
            Image(systemName: "server.rack").font(.system(size: 17, weight: .medium))
                .frame(width: compact ? nil : 36, height: compact ? nil : 44)
        }
    }
}

extension LibrarySiteMenu where Extra == EmptyView {
    init(sites: [Site], picking: Picking, compact: Bool = true, accessibilityLabel: String, identifier: String,
         connectFolder: ((URL) throws -> Void)? = nil) {
        self.init(sites: sites, picking: picking, compact: compact, accessibilityLabel: accessibilityLabel, identifier: identifier,
                  connectFolder: connectFolder) { EmptyView() }
    }
}

/// The search a character's task waits for (`BooruFeedView.requestKey`), and the shorter ones left to try.
struct BooruHandoffOpening: Equatable {
    var key: String
    var rest: [String]
}

struct BooruServerMenu: View {
    var compact = false
    @Environment(BooruStore.self) private var store
    var body: some View {
        // Safe Mode offers Safebooru alone.
        LibrarySiteMenu(sites: store.selectableServers.map { .init(id: $0.id, name: $0.displayName) },
                        picking: .several(isOn: { store.selectedServerIDs.contains($0) }, set: { id, _ in
                            guard let server = store.selectableServers.first(where: { $0.id == id }) else { return }
                            store.perform { try store.toggleServer(server) }
                        }), compact: compact,
                        accessibilityLabel: L10n.text("Servers") + ": " + (store.selectedServerIDs.isEmpty ? L10n.text("None") : store.selectedServers.map(\.displayName).joined(separator: ", ")),
                        identifier: "booru.server", connectFolder: { try store.connectFolder($0) })
    }
}

@MainActor @Observable
final class BooruFeedLoader {
    private(set) var posts: [BooruPost] = []
    private(set) var visiblePosts: [BooruPost] = []
    private(set) var loading = false
    private(set) var didLoad = false
    private(set) var contentID: String?
    private(set) var unsupportedSort = false
    private(set) var errors: [String: String] = [:]
    var error: String? { errors.values.first }
    var hasMore: Bool { remaining.contains { errors[$0] == nil } }
    private var pages: [String: Int] = [:]
    /// The page the list starts on: 1, or the page a jump went to.
    private(set) var firstPage = 1
    /// The last page shown so far, of the server that has shown the most.
    var lastLoadedPage: Int { max(firstPage, pages.values.max() ?? firstPage) }
    private var pageFingerprints: [String: [Int64]] = [:]
    private var remaining = Set<String>()
    private var generation = UUID()
    @ObservationIgnored private var blacklistText: [String: String] = [:]
    @ObservationIgnored private var blacklists: [String: BooruBlacklist] = [:]
    @ObservationIgnored private var excludedPostIDs = Set<String>()

    func setExcludedPostIDs(_ ids: Set<String>) {
        guard ids != excludedPostIDs else { return }
        excludedPostIDs = ids
        updateVisiblePosts()
    }

    func setBlacklists(_ text: [String: String]) {
        guard text != blacklistText else { return }
        blacklistText = text
        blacklists = text.mapValues(BooruBlacklist.init)
        updateVisiblePosts()
    }

    private func publish(_ values: [BooruPost]) {
        guard posts != values else { return }
        posts = values
        updateVisiblePosts()
    }

    private func updateVisiblePosts() {
        visiblePosts = blacklists.values.allSatisfy { $0.rules.isEmpty } && excludedPostIDs.isEmpty ? posts
            : posts.filter { !excludedPostIDs.contains($0.id) && !(blacklists[$0.serverID]?.contains($0) ?? false) }
    }

    func load(server: BooruServer, source: any BooruProviding, query: String, poolID: Int64? = nil, reset: Bool) async {
        await load(servers: [server], source: source, query: query, poolID: poolID, reset: reset)
    }

    /// `startPage` opens the list on that page: each server is asked for that page alone, with the
    /// page number its own pager sends.
    func load(servers: [BooruServer], source: any BooruProviding, query: String, poolID: Int64? = nil, sort: BooruSort = .latest, reset: Bool, startPage: Int = 1, contentID: String? = nil, startup: LaunchFeedWarmup? = nil, useLaunchPage: Bool = false, onGoldRestricted: ((String, [Int64]) -> Void)? = nil) async {
        if !reset && (loading || !hasMore) { return }
        if reset { generation = UUID() }
        let token = generation
        unsupportedSort = false
        let startPage = poolID == nil ? max(1, startPage) : 1
        if reset { firstPage = startPage }
        var nextPages = reset ? Dictionary(servers.map { ($0.id, startPage - 1) }, uniquingKeysWith: { first, _ in first }) : pages
        var nextFingerprints = reset ? [:] : pageFingerprints
        var nextPosts = reset ? [] : posts
        var seen = Set(nextPosts.map(\.id))
        var nextErrors = reset ? [:] : errors
        var nextRemaining = reset ? Set(servers.map(\.id)) : remaining
        let requests = servers.filter { nextRemaining.contains($0.id) && nextErrors[$0.id] == nil }.map { ($0, nextPages[$0.id] ?? 0) }
        loading = true
        defer { if token == generation { loading = false } }
        await withTaskGroup(of: (String, BooruBatch?, String?).self) { group in
            for (server, page) in requests {
                group.addTask {
                    do {
                        let batch: BooruBatch
                        if let poolID { batch = try await source.poolPosts(server: server, poolID: poolID, page: page) }
                        else if reset, useLaunchPage, startPage == 1, let startup {
                            batch = try await startup.booruPage(server: server, query: query, sort: sort, initialConsumer: true)
                        } else {
                            if reset, let startup { await startup.invalidateBooru(server: server, query: query, sort: sort) }
                            try Task.checkCancellation()
                            batch = try await BooruSortValidation.posts(source: source, server: server, query: query, page: page, sort: sort)
                        }
                        return (server.id, batch, nil)
                    } catch is UnsupportedBooruSort { return (server.id, nil, "unsupported-sort") }
                    catch { return (server.id, nil, BooruConnectionMessage.describe(error)) }
                }
            }
            for await (id, batch, error) in group {
                guard !Task.isCancelled, token == generation else { group.cancelAll(); return }
                if error == "unsupported-sort" { unsupportedSort = true; continue }
                if let batch {
                    if !batch.goldRestrictedIDs.isEmpty { onGoldRestricted?(id, batch.goldRestrictedIDs) }
                    let incoming = batch.posts.filter { seen.insert($0.id).inserted }
                    nextPosts += incoming
                    if poolID == nil, !nextPosts.isEmpty, nextPosts.allSatisfy({ sort.metric($0) != nil }) {
                        nextPosts.sort { sort.metric($0) == sort.metric($1) ? $0.id < $1.id : sort.metric($0)! > sort.metric($1)! }
                    }
                    nextPages[id, default: 0] += 1
                    let fingerprint = (batch.posts.map(\.postID) + batch.goldRestrictedIDs).sorted()
                    if !batch.hasMore || batch.sourcePostCount == 0 || nextFingerprints[id] == fingerprint
                        || !reset && incoming.isEmpty && batch.goldRestrictedIDs.isEmpty { nextRemaining.remove(id) }
                    nextFingerprints[id] = fingerprint
                } else { nextErrors[id] = error }
                // Publish each server as it finishes so slow hosts do not delay the first images.
                // Popular sorting stays atomic until every server validates the requested sort.
                if sort == .latest && !unsupportedSort && !nextPosts.isEmpty {
                    publish(nextPosts); pages = nextPages; pageFingerprints = nextFingerprints; errors = nextErrors; remaining = nextRemaining
                    self.contentID = contentID; didLoad = true
                    if reset && useLaunchPage, batch != nil, let server = servers.first(where: { $0.id == id }) {
                        startup?.didPublishBooru(server: server, query: query, sort: sort)
                    }
                }
            }
        }
        // A cancelled refresh must never replace a populated feed with an empty one.
        guard !Task.isCancelled, token == generation else { return }
        guard !unsupportedSort else { return }
        publish(nextPosts); pages = nextPages; pageFingerprints = nextFingerprints; errors = nextErrors; remaining = nextRemaining
        self.contentID = contentID; didLoad = true
        if reset && useLaunchPage {
            for server in servers where nextPages[server.id] != nil {
                startup?.didPublishBooru(server: server, query: query, sort: sort)
            }
        }
    }
}

struct BooruFeedView: View {
    @Environment(\.booruBrowsingMode) private var browsingMode
    let servers: [BooruServer]
    let source: any BooruProviding
    private let startup: LaunchFeedWarmup?
    var pool: BooruPool?
    var challenge: ChallengeSessionController?
    var header: AnyView?
    /// Explore's own list, whose bar ends in the server menu.
    var isRoot = false
    @State private var challengeBrowser = false
    @Environment(BooruStore.self) private var store
    @Environment(AppEnvironment.self) private var env
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.discoveryContext) private var inheritedContext
    @State private var tasteSession = UUID().uuidString
    @State private var submitted = false
    private var discovery: DiscoveryContext {
        if let challenge { return DiscoveryContext(origin: .external, session: "challenge:" + challenge.session.definition.id) }
        return DiscoveryContext(origin: !submitted && inheritedContext.origin == .recommendation ? .recommendation : query.isEmpty ? .feed : .search, query: query, session: tasteSession)
    }
    @State private var loader = BooruFeedLoader()
    @State private var searchText: String
    @State private var query: String
    @State private var suggestions: [BooruTag] = []
    @State private var suggesting = false
    @State private var suggestionError: String?
    @State private var retry = 0
    /// Read folders again with the list, so a connected folder's tiles follow a refresh.
    @State private var folderRevision = 0
    @State private var validating: BooruServer?
    @State private var accountServer: BooruServer?
    @State private var browserServerID: String?
    @State private var sort: BooruSort = .latest
    @State private var acceptedSort: BooruSort = .latest
    @State private var sortMessage: String?
    @State private var isSearchBarVisible = true
    @State private var searchScroll = ScrollSearchVisibility()
    /// The page a jump went to, for the list it was made in; any other list starts on page 1.
    @State private var jumped: PageJumpTarget?
    @State private var choosingPage = false
    @State private var scrollPosition = BooruFeedScrollPosition()
    @State private var searchViewportHeight: CGFloat = 0
    @State private var searchSlotPinned = false
    @State private var paginationFooterVisible = false
    @State private var loadedRequest: String?
    @SwiftUI.AppStorage("booru.useEmbeddedBrowser", store: ReaderPreferences.booruDefaults) private var useEmbeddedBrowser = false
    @State private var selectedPost: BooruPost?
    /// The handoff token already searched, so appearing again does not search the same tags twice.
    @State private var appliedHandoff = 0
    /// A character's task waits for its search to show a picture, then opens the first one in the viewer.
    @State private var handoffOpening: BooruHandoffOpening?
    @State private var viewerPosition: BooruPost?
    @State private var viewerReturn: ((String?, BooruPost) -> Void)?
    @State private var saveFeedback: WorkSaveFeedback?
    @FocusState private var searchFocused: Bool
    @State private var confirmingHistoryClear = false
    @SwiftUI.AppStorage("booru.rememberHistory", store: ReaderPreferences.booruDefaults) private var rememberHistory = true
    /// Settings › Explore & Search › Group Works by Artist: off, Explore is rows of images only.
    @SwiftUI.AppStorage(AuthorRuns.booruPreferenceKey, store: ReaderPreferences.booruDefaults) private var groupsArtistRuns = true

    init(server: BooruServer, source: any BooruProviding, initialQuery: String = "", pool: BooruPool? = nil) {
        self.init(servers: [server], source: source, initialQuery: initialQuery, pool: pool)
    }
    init(servers: [BooruServer], source: any BooruProviding, initialQuery: String = "", pool: BooruPool? = nil, challenge: ChallengeSessionController? = nil, header: AnyView? = nil, startup: LaunchFeedWarmup? = nil, isRoot: Bool = false) {
        self.servers = servers; self.source = source; self.pool = pool; self.isRoot = isRoot
        self.startup = startup
        self.challenge = challenge; self.header = header
        _searchText = State(initialValue: initialQuery); _query = State(initialValue: initialQuery)
    }
    private func openBrowser(_ id: String? = nil) {
        browserServerID = id
        if challenge == nil { useEmbeddedBrowser = true } else { challengeBrowser = true }
    }
    private var visiblePosts: [BooruPost] { loader.visiblePosts }
    @State private var gridColumns = GridColumnsMemo()
    /// The viewer steps through the images in the order the list shows them, a strip's images together.
    private var viewerPosts: [BooruPost] {
        groupsArtists ? BooruPostGrid.displayOrder(visiblePosts, columns: gridColumns.value, unknown: AuthorRuns.groupsUnknown(booru: true)) : visiblePosts
    }
    /// As the comics feed does, one artist's images close together become one strip, except in a
    /// pool, a challenge, or a search for one artist, whose images are all theirs, and with Group
    /// Works by Artist off.
    private var groupsArtists: Bool {
        AuthorRuns.groups(enabled: groupsArtistRuns, oneArtist: pool != nil || challenge != nil, query: query, artists: visiblePosts.prefix(24).map(\.artists))
    }
    private var hasAccessiblePosts: Bool { loader.posts.contains(where: store.isVisible) }
    private var isActive: Bool { (challenge != nil || env.mode == browsingMode) && scenePhase == .active }
    private func updateBlacklists() {
        loader.setBlacklists(Dictionary(uniqueKeysWithValues: servers.map { ($0.id, store.filteringBlacklist(serverID: $0.id)) }))
        loader.setExcludedPostIDs(store.confirmedGoldRestrictedIDs)
    }
    private func updateFooterVisibility() {
        let visible = scrollPosition.footerFrame.map { $0.maxY > 0 && $0.minY < scrollPosition.viewportHeight } ?? false
        if paginationFooterVisible != visible { paginationFooterVisible = visible }
    }
    var body: some View {
        ScrollViewReader { scrollProxy in
        Group {
            if useEmbeddedBrowser && challenge == nil && env.chat.run?.resident != true {
                BooruEmbeddedBrowserView(servers: servers, query: effectiveQuery, poolID: pool?.id, sort: sort, preferredServerID: browserServerID)
            } else { nativeFeed }
        }
        .workSaveFeedback($saveFeedback, identifier: "booru.saveStatus")
        .navigationTitle(challenge?.session.definition.title ?? pool?.name.replacingOccurrences(of: "_", with: " ") ?? L10n.text("Explore"))
        .navigationBarTitleDisplayMode(.inline)
        .appSheet(item: $validating) { server in
            BooruValidationView(server: server, initialURL: server.browsingURL(query: sort.query(effectiveQuery, engine: server.engine), poolID: pool?.id))
        }
        .appSheet(isPresented: $challengeBrowser) {
            NavigationStack {
                BooruEmbeddedBrowserView(servers: servers, query: effectiveQuery, poolID: pool?.id, sort: sort, preferredServerID: browserServerID)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { challengeBrowser = false } } }
            }.tint(.purple)
        }
        .appSheet(item: $accountServer) { WebsiteConnectionEditor(server: $0) }
        .toolbar {
            if pool == nil && challenge == nil {
                ToolbarItem(placement: .topBarTrailing) {
                    AppToolbarActions {
                        ExploreJumpMenu(jump: pageJump, firstPage: loader.firstPage, identifier: "booru.jump",
                                        top: { searchFocused = false; scrollProxy.scrollTo("booru.top", anchor: .top) },
                                        choosePage: { searchFocused = false; choosingPage = true }, first: { jump(to: 1) })
                        if isRoot { BooruServerMenu(compact: true) }
                    }
                }
            }
        }
        .onAppear {
            let loader = loader
            viewerReturn = { [weak loader] opened, viewed in
                guard let loader else { return }
                BooruViewerReturn.restore(openedID: opened, viewedID: viewed.id, availableIDs: loader.visiblePosts.lazy.map(\.id), using: scrollProxy)
            }
            applyHandoff()
        }
        .onChange(of: env.chat.handoff?.token) { _, _ in applyHandoff() }
        .onChange(of: handoffSignal) { _, _ in openHandoffResult() }
        }
        .appFullScreenCover(item: $selectedPost) { post in
            if let server = store.servers.first(where: { $0.id == post.serverID }) { BooruPostView(post: viewerPosition ?? post, posts: viewerPosts, server: server, source: source, loadMore: {
                for _ in 0..<3 {
                    guard !Task.isCancelled, UIApplication.shared.applicationState == .active else { break }
                    let count = visiblePosts.count
                    await load(reset: false)
                    if visiblePosts.count > count || !loader.hasMore { break }
                }
                return BooruViewerBatch(posts: viewerPosts, hasMore: loader.hasMore, failure: loader.error)
            }, positionChanged: { viewerPosition = $0; challenge?.select($0) }, willClose: { viewed in
                viewerReturn?(selectedPost?.id, viewed)
            }, challenge: challenge).environment(\.discoveryContext, discovery).id(post.id) }
        }
    }
    private var nativeFeed: some View {
        Group {
            if header == nil {
                // The shared search field above the list, as in every library; a pool lists without one.
                SearchScrollView(text: $searchText, focused: $searchFocused, prompt: L10n.text("Search tags"), identifier: "booru.search", showsField: pool == nil, topID: "booru.top", submit: { submit(searchText) }) {
                    searchPanel
                } controls: {
                    if pool == nil { filters.padding(.horizontal, 16).padding(.top, 8) }
                } content: {
                    feedContent
                }
                .coordinateSpace(name: "booru.feedViewport")
                .clearTopScrollEdge()
                .scrollDismissesKeyboard(.interactively)
                .refreshable { await refresh() }
                .searchHistoryClearAlert(isPresented: $confirmingHistoryClear) {
                    store.perform { for server in servers { try store.clearHistory(serverID: server.id) } }
                }
            } else { headedFeed }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { height in
            scrollPosition.viewportHeight = height
            searchViewportHeight = height
            updateFooterVisibility()
        }
        .task(id: "\(paginationFooterVisible):\(loader.loading):\(loader.posts.count):\(requestKey):\(isActive)") {
            guard paginationFooterVisible, isActive, !loader.loading, loader.hasMore, !visiblePosts.isEmpty, selectedPost == nil else { return }
            // Let appended rows lay out before deciding whether the same footer
            // still reaches the viewport after a refresh or page completion.
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
            guard paginationFooterVisible, isActive, !loader.loading, loader.hasMore, !visiblePosts.isEmpty, selectedPost == nil else { return }
            // Loading changes this task's identity. The request owns its lifetime
            // just like the grid's existing pagination action.
            Task { await load(reset: false) }
        }
        .onChange(of: servers) { _, _ in
            updateBlacklists()
            if !sortOptions.contains(sort) { sort = .latest; acceptedSort = .latest }
        }
        .onChange(of: store.revision) { _, _ in updateBlacklists() }
        .onChange(of: store.confirmedGoldRestrictedIDs) { _, ids in loader.setExcludedPostIDs(ids) }
        .task(id: requestKey + ":\(isActive)") {
            guard isActive else { return }
            updateBlacklists()
            guard loadedRequest != requestKey else { return }
            let key = requestKey
            // A scene cancellation may leave a successfully published partial
            // first page. Preserve that page and its cursor when returning.
            if loader.didLoad && loader.contentID == key { loadedRequest = key; return }
            await load(reset: true, useLaunchPage: env.booruSearchRevision == 0 && loadedRequest == nil && !loader.didLoad && retry == 0 && query.isEmpty && sort == .latest)
            if !Task.isCancelled && !loader.unsupportedSort { loadedRequest = key }
        }
        .onReceive(NotificationCenter.default.publisher(for: .booruClientValidated)) { if let id = $0.object as? String, servers.contains(where: { $0.id == id }) { retry += 1 } }
        .transientMessage($sortMessage)
        .task(id: "\(searchFocused):\(searchText):\(requestKey)") { await complete() }
        .pageJumpPrompt(isPresented: $choosingPage, jump: pageJump, suggested: loader.lastLoadedPage + 1) { jump(to: $0) }
    }

    private var feedContent: some View {
              VStack(spacing: 0) {
                GeometryReader { proxy in
                    Color.clear.preference(key: BooruFeedOffsetKey.self, value: proxy.frame(in: .named("booru.feedViewport")).minY)
                }.frame(height: 0)
                LazyVStack(spacing: pool == nil ? 8 : 16) {
                    if let header {
                        header
                        Group {
                            if !searchSlotPinned { searchControls }
                            else { Color.clear.frame(height: 56) }
                        }.padding(.horizontal, -16).background {
                            GeometryReader { proxy in
                                Color.clear.preference(key: BooruSearchSlotKey.self, value: proxy.frame(in: .named("booru.feedViewport")).minY)
                            }
                        }
                    }
                    // Under a challenge's introduction the sort stays in the list; elsewhere it sits under the search field.
                    if pool == nil && header != nil { filters.id("booru.top") }
                    if loader.firstPage > 1 && pool == nil {
                        ExplorePageHeader(page: loader.firstPage, identifier: "booru.page", previous: { jump(to: loader.firstPage - 1) }, first: { jump(to: 1) })
                    }
                    // A connected folder's own folders, to step into, above its images.
                    if query.isEmpty && header == nil && loader.firstPage <= 1 {
                        ForEach(servers.filter { $0.isLocalFolder && (pool == nil || servers.count == 1) }) { server in
                            LocalFolderTiles(server: server, pool: pool, source: source, revision: retry + folderRevision)
                        }
                    }
                    BooruPostGrid(posts: visiblePosts, showsFavoriteIndicator: true, surroundingPadding: 16, topMarginScale: pool == nil ? 0.5 : 1, prefetch: {
                        if loader.hasMore && !loader.loading { Task { await load(reset: false) } }
                    }, feedback: { saveFeedback = $0 }, openArtist: groupsArtists ? { artist in searchText = artist; submit(artist) } : nil, columnsMemo: gridColumns) { viewerPosition = $0; selectedPost = $0; challenge?.select($0) }.environment(\.discoveryContext, discovery)
                    if loader.loading { ProgressView(L10n.text("Loading")).padding(24) }
                    ForEach(servers.filter { loader.errors[$0.id] != nil }) { server in
                        VStack(alignment: .leading, spacing: 12) {
                            Label(server.displayName, systemImage: "server.rack").font(.headline)
                            Text(loader.errors[server.id] ?? "").font(.subheadline).foregroundStyle(.secondary)
                            DisclosureGroup(L10n.text("Search Tags")) {
                                Text(sort.query(query, engine: server.engine))
                                    .font(.caption).textSelection(.enabled)
                            }
                            if server.engine == .danbooru && query.split(whereSeparator: \.isWhitespace).count >= 2 {
                                Text(L10n.text("Danbooru limits searches by account level. Regular accounts usually allow up to two tags. For more tags, upgrade on the website and enter your username and API key here. Gelbooru does not have this two-tag limit. Connection errors can have other causes."))
                                    .font(.footnote).foregroundStyle(.secondary)
                                Button(L10n.text("Account Settings"), systemImage: "person.crop.circle") { accountServer = server }
                                    .accessibilityIdentifier("booru.accountSettings")
                            }
                            HStack {
                                Button(L10n.text("Validate Client"), systemImage: "checkmark.shield") { validating = server }
                                    .buttonStyle(.borderedProminent).accessibilityIdentifier("booru.validate")
                                Button(L10n.text("Try Again")) { retry += 1 }.buttonStyle(.bordered).accessibilityIdentifier("content.retry")
                            }
                            Button(L10n.text("Use Embedded Browser"), systemImage: "globe") { openBrowser(server.id) }
                                .accessibilityIdentifier("booru.openBrowser")
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 18))
                    }
                    if loader.didLoad && !loader.loading && loader.errors.isEmpty && visiblePosts.isEmpty && (!loader.hasMore || hasAccessiblePosts)
                        && !(query.isEmpty && servers.contains { LocalFolderTiles.Shown.shared.count(server: $0, pool: pool) > 0 }) {
                        if !servers.isEmpty && servers.allSatisfy(\.isLocalFolder) && query.isEmpty && hasAccessiblePosts == false {
                            ContentUnavailableView(L10n.text("No Images"), systemImage: "folder", description: Text(L10n.text("This folder has no images yet. Add some in the Files app, then pull to refresh.")))
                        } else {
                            ContentUnavailableView(L10n.text(!hasAccessiblePosts ? (pool == nil ? "No Posts" : "No Available Posts") : "Posts Hidden"), systemImage: "photo.on.rectangle", description: Text(L10n.text(!hasAccessiblePosts ? (pool == nil ? "Try different tags or another server." : "This website returned no posts for this pool. It may be empty or its posts may no longer be available.") : "These posts match your blacklist. You can load the next page.")))
                        }
                        if pool != nil && !servers.allSatisfy(\.isLocalFolder) {
                            Button(L10n.text("Open in Browser"), systemImage: "globe") { openBrowser() }
                        }
                    }
                    if loader.hasMore {
                        Button(L10n.text("Load More")) { Task { await load(reset: false) } }
                            .buttonStyle(.bordered).accessibilityIdentifier("booru.more")
                            .disabled(loader.loading)
                            .onGeometryChange(for: CGRect.self) { proxy in
                                proxy.frame(in: .named("booru.feedViewport"))
                            } action: { frame in
                                scrollPosition.footerFrame = frame
                                updateFooterVisibility()
                            }
                    }
                }.padding(.horizontal, 16).padding(.bottom, 16).padding(.top, pool == nil ? 8 : 16)
              }
    }

    /// A challenge's feed: its introduction on top and the search field under it, pinned once scrolled past.
    private var headedFeed: some View {
        ZStack(alignment: .top) {
            ScrollView { feedContent }
            .coordinateSpace(name: "booru.feedViewport")
            .clearTopScrollEdge()
            .scrollDismissesKeyboard(.interactively)
            .trackScrollGeometry { oldY, newY in
                if let visible = searchScroll.update(oldY: oldY, newY: newY, focused: searchFocused) { isSearchBarVisible = visible }
            }
            .onPreferenceChange(BooruFeedOffsetKey.self) { value in
                if #available(iOS 18.0, *) { return }
                guard let value else { return }
                let newY = -value
                if let visible = searchScroll.update(oldY: scrollPosition.y, newY: newY, focused: searchFocused) { isSearchBarVisible = visible }
                scrollPosition.y = newY
            }
            .onPreferenceChange(BooruSearchSlotKey.self) { value in
                if let value {
                    let pinned = value <= 0
                    if pinned != searchSlotPinned { searchSlotPinned = pinned }
                }
            }
            .refreshable { await refresh() }
            if pool == nil && searchSlotPinned {
                searchControls
                    .offset(y: isSearchBarVisible ? 0 : -60).opacity(isSearchBarVisible ? 1 : 0)
                    .allowsHitTesting(isSearchBarVisible).accessibilityHidden(!isSearchBarVisible)
            }
        }
        .animation(isSearchBarVisible ? .spring(response: 0.35, dampingFraction: 0.86) : .easeInOut(duration: 0.32), value: isSearchBarVisible)
        .onChange(of: searchFocused) { _, focused in if focused { isSearchBarVisible = true } }
    }

    private func refresh() async {
        folderRevision += 1
        let value = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if query != value { query = value }
        else {
            // SwiftUI can cancel its refresh action while the scroll view updates.
            // Keep this user-requested refresh alive until the result is committed.
            await Task { await load(reset: true) }.value
        }
    }
    @ViewBuilder private var searchPanel: some View {
        if (searchFocused || confirmingHistoryClear) && (searchText.isEmpty && (!searchHistory.isEmpty || !savedSearches.isEmpty) || !suggestions.isEmpty || suggestionError != nil || suggesting) {
            searchSuggestions.searchResultsPanel(height: searchText.isEmpty ? SearchHistoryPanel.height(availableHeight: searchViewportHeight) : max(60, min(280, CGFloat(suggestions.count) * 47)))
        }
    }
    private var searchControls: some View {
        VStack(spacing: 0) {
            ScrollSearchBar(text: $searchText, focused: $searchFocused, prompt: L10n.text("Search tags"), identifier: "booru.search") { submit(searchText) }
            searchPanel
        }
        .searchHistoryClearAlert(isPresented: $confirmingHistoryClear) {
            store.perform { for server in servers { try store.clearHistory(serverID: server.id) } }
        }
    }
    private var effectiveQuery: String { query }
    private var requestKey: String { effectiveQuery + "|\(sort.rawValue)|\(retry)|\(env.booruSearchRevision)|" + servers.map { $0.id + $0.canonicalAddress + $0.engine.rawValue }.joined(separator: ",") }
    private var sortOptions: [BooruSort] { BooruSort.options(for: servers, local: challenge?.session.sourceKind == "folder") }
    private var filters: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout())
        return layout {
            if !typeSize.isAccessibilitySize { Spacer() }
            BrowseFilterMenu(title: sort.title, icon: "arrow.up.arrow.down") {
                Picker(L10n.text("Sort"), selection: $sort) { ForEach(sortOptions) { Text($0.title).tag($0) } }
            }.accessibilityIdentifier("booru.sort")
            GridColumnsButton()
        }
    }
    @ViewBuilder private var searchSuggestions: some View {
        VStack(alignment: .leading, spacing: 0) {
            if searchText.isEmpty {
                SearchHistoryPanel(history: searchHistory, saved: savedSearches, open: { searchText = $0; submit($0) }, star: { query in
                    let allSaved = servers.allSatisfy { store.savedTags(serverID: $0.id, kind: "search").contains(query) }
                    store.perform { for server in servers where allSaved || !store.savedTags(serverID: server.id, kind: "search").contains(query) { try store.toggleTag(query, serverID: server.id, kind: "search") } }
                }, remove: { query in store.perform { for server in servers { try store.deleteSearch(query, serverID: server.id) } } }, confirmingClear: $confirmingHistoryClear)

            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(suggestions) { tag in
                            Button {
                                if let completion = BooruCompletion(searchText) { searchText = completion.inserting(tag.name) }
                                else if let completion = AddonSearchCompletion(searchText) { searchText = completion.inserting(tag.name) }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: tag.isArtist ? "person" : "number").foregroundStyle(.secondary)
                                    if let words = AddonRuntime.shared.translation(tag.name, mode: .images) {
                                        Text(words).font(.subheadline).foregroundStyle(.primary).lineLimit(1)
                                        Text(tag.name.replacingOccurrences(of: "_", with: " ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    } else {
                                        Text(tag.name).font(.subheadline).foregroundStyle(.primary).lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                    if tag.count > 0 { Text(tag.count.formatted()).font(.caption).foregroundStyle(.secondary) }
                                }.searchSuggestionRow()
                            }.accessibilityIdentifier("booru.suggestion.\(tag.name)")
                            if tag.id != suggestions.last?.id { Divider() }
                        }
                        if suggesting { ProgressView().padding(16).accessibilityLabel(L10n.text("Finding tags")) }
                        if let suggestionError { Text(suggestionError).font(.caption).foregroundStyle(.secondary).padding(12) }
                    }
                }

            }
        }.buttonStyle(.plain)
    }
    private var savedSearches: [String] { servers.flatMap { store.savedTags(serverID: $0.id, kind: "search") } }
    private var searchHistory: [String] {
        var seen = Set<String>()
        return servers.flatMap { store.history(serverID: $0.id) }.filter { seen.insert($0).inserted }
    }
    /// A character's task: leave the open picture, search the tags she chose, and open the first picture found. A search that
    /// finds nothing, or fails, tries one tag fewer from the end, as the chat's own references do (§4).
    private func applyHandoff() {
        guard let handoff = env.chat.handoff, handoff.token != appliedHandoff else { return }
        appliedHandoff = handoff.token
        selectedPost = nil
        let tags = handoff.query.split(separator: " ").map(String.init)
        let queries = ChatTags.attempts(tags).map { $0.joined(separator: " ") }.filter { !$0.isEmpty }
        searchHandoff(queries.isEmpty ? [handoff.query] : queries)
    }

    private func searchHandoff(_ queries: [String]) {
        guard let first = queries.first else { handoffOpening = nil; return }
        searchText = first
        submit(first)
        handoffOpening = BooruHandoffOpening(key: requestKey, rest: Array(queries.dropFirst()))
    }

    /// Changes as the waited-for search shows its pictures or ends.
    private var handoffSignal: String { "\(loader.contentID ?? ""):\(loader.loading):\(visiblePosts.first?.id ?? ""):\(loader.errors.count)" }

    private func openHandoffResult() {
        guard let opening = handoffOpening, loader.contentID == opening.key else { return }
        if let first = visiblePosts.first {
            handoffOpening = nil
            // A viewer closed for this search is still leaving; the new one is presented once it has gone.
            Task {
                try? await Task.sleep(for: .milliseconds(350))
                guard selectedPost == nil, env.chat.run?.resident == true || env.chat.playThread != nil else { return }
                viewerPosition = first
                selectedPost = first
            }
        } else if !loader.loading {
            // An error is tried with one tag fewer too: Danbooru refuses more tags than the account allows (two for most).
            searchHandoff(opening.rest)
        }
    }

    private func submit(_ text: String) {
        searchFocused = false
        suggestions = []
        submitted = true; tasteSession = UUID().uuidString
        // Names typed in a translation add-on's words are searched as their tags.
        let value = AddonRuntime.shared.effects.searchQuery(text.trimmingCharacters(in: .whitespacesAndNewlines), mode: .images)
        if value != text.trimmingCharacters(in: .whitespacesAndNewlines) { searchText = value }
        if challenge == nil, !value.isEmpty { UsageRecorder.shared.add(.searches, .image) }
        if rememberHistory && challenge == nil { store.perform {
            for server in servers { try store.recordSearch(value, serverID: server.id) }
            try store.recordTasteSearch(DiscoveryContext(origin: .search, query: value, session: tasteSession), servers: servers)
        } }
        if query == value { retry += 1 } else { query = value }
    }
    /// The list a jump is kept for: what is searched, its order and the servers asked.
    private var pageKey: String { effectiveQuery + "|\(sort.rawValue)|" + servers.map(\.id).joined(separator: ",") }
    private var startPage: Int { jumped?.key == pageKey ? jumped?.page ?? 1 : 1 }
    private var pageJump: PageJump { challenge == nil ? PageJump.booru(engines: servers.map(\.engine), pool: pool != nil) : .unavailable }
    /// Goes straight to a page: each server is asked for that one page.
    private func jump(to page: Int) {
        guard let page = pageJump.page(page) else { return }
        jumped = PageJumpTarget(key: pageKey, page: page)
        Task { await load(reset: true) }
    }
    private func load(reset: Bool, useLaunchPage: Bool = false) async {
        guard isActive else { return }
        let requested = sort
        await loader.load(servers: servers, source: source, query: effectiveQuery, poolID: pool?.id, sort: requested, reset: reset, startPage: startPage,
                          contentID: requestKey, startup: startup, useLaunchPage: useLaunchPage && startPage == 1,
                          onGoldRestricted: { store.recordGoldRestrictions(serverID: $0, postIDs: $1) })
        guard !Task.isCancelled, sort == requested else { return }
        if loader.unsupportedSort {
            sort = acceptedSort
            loadedRequest = requestKey
            sortMessage = L10n.text("This server does not support that sort. Your previous sort has been restored.")
        } else if loader.errors.isEmpty { acceptedSort = requested }
    }
    private func complete() async {
        suggestions = []; suggestionError = nil; suggesting = false
        guard searchFocused else { return }
        let translated = AddonSearchCompletion(searchText)?.suggestions(mode: .images).map { BooruTag(name: $0.tag, count: 0, category: 0) } ?? []
        suggestions = translated
        guard let completion = BooruCompletion(searchText), completion.token.allSatisfy(\.isASCII) else { return }
        suggesting = true
        defer { if !Task.isCancelled { suggesting = false } }
        do {
            try await Task.sleep(for: .milliseconds(300))
            let result = await BooruTagSuggestionSearch.load(servers: servers, source: source, token: completion.token)
            try Task.checkCancellation()
            guard searchFocused, BooruCompletion(searchText) == completion else { return }
            for response in result.responses {
                let metadata = response.tags.filter(\.isMetadata).map(\.name)
                if !metadata.isEmpty {
                    try? store.tasteStore.record(.taxonomy, item: .init(source: response.server.canonicalAddress, id: 0, tags: [], metadata: metadata), context: .unknown)
                }
            }
            var seen = Set(translated.map(\.name))
            suggestions = translated + result.tags.filter { seen.insert($0.name).inserted }
            suggestionError = result.error
        } catch { if !Task.isCancelled { suggestionError = error.localizedDescription } }
    }
}

/// The columns a grid last laid out, read where the grid's order is needed outside it. A
/// reference written while the grid draws, so writing it redraws nothing.
@MainActor final class GridColumnsMemo { var value = 2 }

struct BooruPostGrid: View {
    @Environment(\.booruBrowsingMode) private var browsingMode
    @Environment(\.discoveryContext) private var discovery
    let posts: [BooruPost]
    var server: BooruServer? = nil
    var showsFavoriteIndicator = false
    var surroundingPadding: CGFloat = 0
    var topMarginScale: CGFloat = 1
    var selection: Binding<Set<String>>? = nil
    var prefetch: (() -> Void)? = nil
    var feedback: (WorkSaveFeedback) -> Void = { _ in }
    /// A Saved folder's groups, each one strip; nil lists the images as they come.
    var lines: [MediaLine<BooruPost>]? = nil
    var openGroup: (MediaGroupPage) -> Void = { _ in }
    /// Explore puts one artist's images close together into one strip, as the comics feed does;
    /// the strip's heading searches the artist. Nil never groups.
    var openArtist: ((String) -> Void)? = nil
    /// Told the columns the grid lays out, so the viewer can step through the images as shown.
    var columnsMemo: GridColumnsMemo? = nil
    let open: (BooruPost) -> Void
    @Environment(BooruStore.self) private var store
    @Environment(AppEnvironment.self) private var env
    @Environment(\.scenePhase) private var scenePhase
    @State private var filing: BooruPost?
    @State private var similarity: VisualSimilaritySeed?
    @SwiftUI.AppStorage(ThumbnailGesture.doubleTap.key(booru: true), store: ReaderPreferences.booruDefaults) private var doubleTapAction = ThumbnailGesture.doubleTap.standard(booru: true).rawValue
    /// Settings › Explore & Search › Group Unknown Artists Together: off, images naming no artist stay cards.
    @SwiftUI.AppStorage(AuthorRuns.booruUnknownPreferenceKey, store: ReaderPreferences.booruDefaults) private var groupsUnknownArtists = false
    var body: some View {
        let favorites = store.favoriteIDs
        let serversByID = Dictionary(uniqueKeysWithValues: store.servers.map { ($0.id, $0) })
        let context = CellContext(favorites: favorites, serversByID: serversByID, prefetchThresholdIndex: max(0, posts.count - 8))
        return Group {
            if let lines, !lines.isEmpty {
                ArtworkGrid(mode: browsingMode, surroundingPadding: surroundingPadding, topMarginScale: topMarginScale, rows: true) { style in
                    let _ = (columnsMemo?.value = style.columns)
                    let positions = positionsByID
                    ForEach(MediaRow.rows(lines, columns: style.columns)) { row in
                        Group {
                            switch row {
                            case .cards(let cards):
                                HStack(alignment: .top, spacing: style.spacing) {
                                    ForEach(cards) { post in cell(post, index: positions[post.id] ?? 0, context: context).frame(width: style.width) }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            case .group(let group):
                                MediaGroupStrip(group: group, library: .images, ratio: 0.78, open: { openGroup(group.page) }) { post in
                                    cell(post, index: positions[post.id] ?? 0, context: context)
                                }
                            }
                        }.id(row.id)
                    }
                }
            } else if let openArtist {
                ArtworkGrid(mode: browsingMode, surroundingPadding: surroundingPadding, topMarginScale: topMarginScale, rows: true) { style in
                    let _ = (columnsMemo?.value = style.columns)
                    let runs = AuthorRuns.runs(artists: posts.map(\.runArtists), columns: style.columns, unknown: groupsUnknownArtists)
                    let rows = AuthorRuns.rows(count: posts.count, runs: runs, columns: style.columns).map { (id: posts[$0.first].id, row: $0) }
                    ForEach(rows, id: \.id) { line in
                        let row = line.row
                        Group {
                            switch row {
                            case .works(let positions):
                                HStack(alignment: .top, spacing: style.spacing) {
                                    ForEach(positions, id: \.self) { index in cell(posts[index], index: index, context: context).frame(width: style.width) }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            case .run(let run):
                                AuthorRunCard(artist: BooruPost.readable(run.artist), count: run.members.count,
                                              openArtist: run.unknown ? nil : { openArtist(run.artist) }) {
                                    ForEach(run.members, id: \.self) { index in cell(posts[index], index: index, context: context).frame(width: style.stripWidth) }
                                }.accessibilityElement(children: .contain).accessibilityIdentifier("booru.authorRun.\(posts[run.members[0]].postID)")
                            }
                        }.id(line.id)
                    }
                }
            } else {
                ArtworkGrid(mode: browsingMode, surroundingPadding: surroundingPadding, topMarginScale: topMarginScale) { _ in
                    ForEach(Array(posts.enumerated()), id: \.element.id) { index, post in
                        cell(post, index: index, context: context)
                    }
                }
            }
        }.appSheet(item: $similarity) { VisualSimilarityView(seed: $0) }
        .appSheet(item: $filing) { BooruFolderPicker(post: $0).environment(\.discoveryContext, discovery) }
    }

    /// The images in the order Explore shows them: a run's images together where its strip is.
    static func displayOrder(_ posts: [BooruPost], columns: Int, unknown: Bool = false) -> [BooruPost] {
        let runs = AuthorRuns.runs(artists: posts.map(\.runArtists), columns: columns, unknown: unknown)
        return AuthorRuns.rows(count: posts.count, runs: runs, columns: columns).flatMap(\.positions).map { posts[$0] }
    }

    private var positionsByID: [String: Int] {
        Dictionary(posts.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
    }

    private struct CellContext {
        let favorites: Set<String>
        let serversByID: [String: BooruServer]
        let prefetchThresholdIndex: Int
    }

    @ViewBuilder private func cell(_ post: BooruPost, index: Int, context: CellContext) -> some View {
        let favorites = context.favorites, serversByID = context.serversByID, prefetchThresholdIndex = context.prefetchThresholdIndex
    if let server = serversByID[post.serverID] ?? server {
        Group {
            if let selection {
                Button {
                    if selection.wrappedValue.contains(post.id) { selection.wrappedValue.remove(post.id) }
                    else { selection.wrappedValue.insert(post.id) }
                } label: {
                    thumbnail(post, server: server, isFavorite: favorites.contains(post.id)).overlay(alignment: .topTrailing) {
                        Image(systemName: selection.wrappedValue.contains(post.id) ? "checkmark.circle.fill" : "circle")
                            .font(.title2).foregroundStyle(.white, .blue).padding(10)
                    }
                }.buttonStyle(.plain)
            } else if showsFavoriteIndicator {
                // Tap gestures rather than a Button, so each gesture does what Settings
                // chose for image mode.
                thumbnail(post, server: server, isFavorite: favorites.contains(post.id))
                    .contentShape(Rectangle())
                    .modifier(ThumbnailTaps(tap: { perform(.tap, post) },
                                            doubleTap: ThumbnailAction(rawValue: doubleTapAction) == ThumbnailAction.none ? nil : { perform(.doubleTap, post) }))
                    .hoverEffect(.highlight)
                    .holdToSave { perform(.hold, post) }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { perform(.tap, post) }
                    .accessibilityAction(named: L10n.text(favorites.contains(post.id) ? "Remove Favorite" : "Add Favorite")) { save(post) }
                    .accessibilityAction(named: L10n.text("Save to Folder")) { filing = post }
            } else {
                Button { open(post) } label: { thumbnail(post, server: server, isFavorite: favorites.contains(post.id)) }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if store.isFavorite(post) { Button(L10n.text("Find works with a similar art style"), systemImage: "photo.on.rectangle.angled") { similarity = .init(post: post) } }
                        Button(L10n.text(store.isFavorite(post) ? "Remove Favorite" : "Add Favorite"), systemImage: "heart") { save(post) }
                        Button(L10n.text("Save to Folder"), systemImage: "folder") { filing = post }
                        ShareLink(item: server.pageURL(post: post))
                    }
            }
        }
        .id(post.id)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(server.displayName + " · " + String(post.postID))
        .accessibilityIdentifier("booru.post.\(post.postID)")
        .accessibilityValue(selection.map { $0.wrappedValue.contains(post.id) ? L10n.text("Selected") : "" } ?? (showsFavoriteIndicator ? WorkSaveResult.accessibilityValue(saved: favorites.contains(post.id), mode: .booru) : ""))
        .onAppear {
            guard env.mode == browsingMode, scenePhase == .active else { return }
            if index >= prefetchThresholdIndex {
                prefetch?()
            }
            guard index.isMultiple(of: 4) else { return }
            let lookaheadEnd = min(posts.count, index + 9)
            if index + 1 < lookaheadEnd {
                let upcoming = Array(posts[(index + 1)..<lookaheadEnd])
                let quality = BooruImageQuality.thumbnail
                let targets = upcoming.compactMap { p -> (URL, BooruServer)? in
                    guard let url = p.thumbnailURL(quality) else { return nil }
                    let s = serversByID[p.serverID] ?? server
                    return (url, s)
                }
                BooruThumbnailCache.shared.prefetch(targets)
            }
        }
    }
    }

    private func thumbnail(_ post: BooruPost, server: BooruServer, isFavorite: Bool) -> some View {
        BooruPostThumbnailCard(post: post, server: server, showsFavoriteIndicator: showsFavoriteIndicator, isFavorite: isFavorite)
            .equatable()
    }

    private func save(_ post: BooruPost) {
        feedback(.perform(post: post) { try BooruFavoriteAction.toggle(post, store: store, context: discovery) })
    }
    /// Runs what Settings assigns to the gesture in image mode.
    private func perform(_ gesture: ThumbnailGesture, _ post: BooruPost) {
        switch gesture.action(booru: true) {
        case .open: open(post)
        case .favorite: save(post)
        case .folder: filing = post
        case .details, .bookmark, .upNext, .none: break
        }
    }
}

struct BooruPostThumbnailCard: View, Equatable {
    let post: BooruPost
    let server: BooruServer
    var showsFavoriteIndicator = false
    var isFavorite = false
    var body: some View {
        BooruThumbnailCardLayout(post: post, showsFavoriteIndicator: showsFavoriteIndicator, isFavorite: isFavorite) {
            BooruThumbnail(post: post, server: server)
        }
    }
}

/// Shared geometry and badges for online and downloaded image cards.
struct BooruThumbnailCardLayout<Cover: View>: View {
    @Environment(\.artworkCellStyle) private var style
    @ScaledMetric(relativeTo: .caption2) private var badgeSize: CGFloat = 10
    let post: BooruPost
    var showsFavoriteIndicator = false
    var isFavorite = false
    @ViewBuilder let cover: () -> Cover
    var body: some View {
        cover()
            .frame(maxWidth: .infinity).aspectRatio(0.78, contentMode: .fit).clipped()
            .overlay(alignment: .topTrailing) {
                if post.isVideo || post.isAnimated {
                    Image(systemName: post.isVideo ? "play.fill" : "sparkles")
                        .font(.system(size: style.fontSize(badgeSize), weight: .bold)).padding(style.inset(6)).background(.ultraThinMaterial, in: Capsule()).padding(style.inset(8))
                }
            }
            .overlay(alignment: .topLeading) {
                let downloaded = DownloadStore.shared.isDownloaded(post)
                HStack(alignment: .center, spacing: style.inset(4)) {
                    if showsFavoriteIndicator && isFavorite {
                        Image(systemName: "heart.fill").font(.system(size: style.fontSize(badgeSize + 3))).foregroundStyle(.pink).padding(style.inset(8))
                            .background(.ultraThinMaterial, in: Circle())
                            .accessibilityIdentifier("booru.favoriteBadge.\(post.postID)")
                    }
                    // An image downloaded to this device opens from it; the mark says so before it is
                    // opened. A black check on white, shaped and spaced like the video badge opposite.
                    if downloaded {
                        Image(systemName: "checkmark").font(.system(size: style.fontSize(badgeSize), weight: .bold)).foregroundStyle(.black)
                            .padding(style.inset(6)).background(.white, in: Capsule())
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }.padding(style.inset(8))
            }
            .accessibilityValue(DownloadStore.shared.isDownloaded(post) ? L10n.text("Downloaded") : "")
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: style.radius(16)))
            .clipShape(RoundedRectangle(cornerRadius: style.radius(16)))
            .contentShape(Rectangle())
    }
}


struct BooruNoSelectionView: View {
    var body: some View {
        ContentUnavailableView(L10n.text("No servers selected"), systemImage: "server.rack",
            description: Text(L10n.text("Choose servers using the server button above. Your saved works are kept.")))
            .accessibilityIdentifier("booru.noSelection")
    }
}


struct PageJumpTarget: Equatable {
    let key: String
    let page: Int
}

private final class BooruFeedScrollPosition {
    var y: CGFloat = 0
    var footerFrame: CGRect?
    var viewportHeight: CGFloat = 0
}
private struct BooruFeedOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) { value = nextValue() ?? value }
}
private struct BooruSearchSlotKey: PreferenceKey {
    static var defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) { value = nextValue() ?? value }
}

enum BooruViewerReturn {
    static func targetID<IDs: Sequence>(openedID: String?, viewedID: String, availableIDs: IDs) -> String? where IDs.Element == String {
        guard let openedID, viewedID != openedID, availableIDs.contains(viewedID) else { return nil }
        return viewedID
    }
    @MainActor static func scroll(to id: String, using proxy: ScrollViewProxy) {
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { proxy.scrollTo(id, anchor: .center) }
    }
    @MainActor static func restore<IDs: Sequence>(openedID: String?, viewedID: String, availableIDs: IDs, using proxy: ScrollViewProxy) where IDs.Element == String {
        guard let target = targetID(openedID: openedID, viewedID: viewedID, availableIDs: availableIDs) else { return }
        scroll(to: target, using: proxy)
    }
}
