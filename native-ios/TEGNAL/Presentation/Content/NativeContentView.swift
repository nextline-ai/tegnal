import SwiftUI
import GRDB

/// One entry point for library links and Explore, including the website fallback.
struct ContentEntryView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    var initialUrl: String = MangaUrls.home
    var embedded = false
    var siblingIDs: [Int64] = []
    var willCloseManga: (Int64) -> Void = { _ in }
    var body: some View {
        if !env.isSiteVerified {
            NavigationStack {
                ComicsSetupView()
                    .toolbar {
                        if !embedded {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button(L10n.text("Close"), systemImage: "xmark") { dismiss() }
                                    .labelStyle(.iconOnly).accessibilityIdentifier("content.close")
                            }
                        }
                    }
            }
        } else if env.useEmbeddedBrowser && !LocalFolders.isSite(env.mangaSiteAddress) {
            if embedded {
                NavigationStack { InAppMangaBrowserView(initialUrl: initialUrl, embedded: true).appRootHeader("Explore") }
            } else { InAppMangaBrowserView(initialUrl: initialUrl, embedded: false) }
        } else {
            #if DEBUG
            if ContentUITestSupport.enabled {
                NativeContentView(initialUrl: initialUrl, source: ContentUITestSupport.source, savesProgress: false, embedded: embedded,
                                  images: env.launchFeeds.images, readerIDs: siblingIDs, willCloseManga: willCloseManga, startup: ProcessInfo.processInfo.arguments.contains("--launch-warmup-test") ? env.launchFeeds : nil)
            } else {
                NativeContentView(initialUrl: initialUrl, source: env.launchFeeds.manga, embedded: embedded,
                                  images: env.launchFeeds.images, readerIDs: siblingIDs, willCloseManga: willCloseManga, startup: env.launchFeeds)
            }
            #else
            NativeContentView(initialUrl: initialUrl, source: env.launchFeeds.manga, embedded: embedded,
                              images: env.launchFeeds.images, readerIDs: siblingIDs, willCloseManga: willCloseManga, startup: env.launchFeeds)
            #endif
        }
    }

}

/// The native content view. It renders data directly and never creates a web view.
public struct NativeContentView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppEnvironment.self) private var env
    private let embedded: Bool
    private let initialRoute: ContentRoute?
    private let source: any ContentProviding
    private let savesProgress: Bool
    private let startup: LaunchFeedWarmup?
    private let willCloseManga: (Int64) -> Void
    @State private var readerSequence: MangaReaderSequence
    @State private var images: PageImageStore
    @State private var path: [ContentRoute] = []
    @State private var presentedGallery: GalleryDestination?
    private struct GalleryDestination: Identifiable {
        let id: Int64
        let context: DiscoveryContext
    }
    @State private var presentedReader: ReaderDestination?
    @State private var readerSearch: String?
    private struct ReaderDestination: Identifiable {
        let id: Int64
        let page: Int
        let context: DiscoveryContext
        let resumesProgress: Bool
    }
    private func openReader(_ id: Int64, _ page: Int, _ context: DiscoveryContext, _ resumesProgress: Bool = true) {
        presentedReader = ReaderDestination(id: id, page: page, context: context, resumesProgress: resumesProgress)
    }
    private func navigate(_ route: ContentRoute) {
        switch route {
        case .gallery(let id): presentedGallery = GalleryDestination(id: id, context: .unknown)
        case .discoveredGallery(let id, let context): presentedGallery = GalleryDestination(id: id, context: context)
        case .reader(let id, let page): openReader(id, page, .unknown)
        case .discoveredReader(let id, let page, let context): openReader(id, page, context)
        default: path.append(route)
        }
    }
    /// A work linked from another work stacks on it, so going back returns there.
    private func follow(_ route: ContentRoute) {
        if case .discoveredReader(let id, let page, let context) = route { openReader(id, page, context) }
        else { path.append(route) }
    }

    public init(initialUrl: String = MangaUrls.home, embedded: Bool = false) {
        self.init(initialUrl: initialUrl, source: MangaContentSource.shared, embedded: embedded)
    }

    init(initialUrl: String = MangaUrls.home, source: any ContentProviding, savesProgress: Bool = true, embedded: Bool = false, initialQuery: String? = nil, images: PageImageStore? = nil, readerIDs: [Int64] = [], sequence: MangaReaderSequence? = nil, willCloseManga: @escaping (Int64) -> Void = { _ in }, startup: LaunchFeedWarmup? = nil) {
        self.embedded = embedded
        _readerSequence = State(initialValue: sequence ?? MangaReaderSequence(readerIDs))
        initialRoute = initialQuery.map(ContentRoute.query) ?? ContentRoute.initial(initialUrl)
        self.source = source
        self.savesProgress = savesProgress
        self.startup = startup
        self.willCloseManga = willCloseManga
        _images = State(initialValue: images ?? PageImageStore(source: source))
    }

    public var body: some View {
        NavigationStack(path: $path) {
            root
                .modifier(EmbeddedQueueClearance(embedded: embedded))
                .navigationDestination(for: ContentRoute.self) { route in destination(route).modifier(EmbeddedQueueClearance(embedded: embedded)) }
                .toolbar {
                    if embedded { ToolbarItem(placement: .principal) { AppModeSwitch() } }
                    if !embedded { ToolbarItem(placement: .topBarTrailing) {
                        Button(L10n.text("Close"), systemImage: "xmark") { dismiss() }
                            .labelStyle(.iconOnly)
                            .accessibilityIdentifier("content.close")
                    } }
                }
        }
        // Work information in a sheet closes with a swipe to the right, as a page goes back. Only
        // on its first page: once something is pushed, the system's back swipe, which also starts
        // mid-screen, goes back a page as before.
        .modifier(SheetSwipeBack(enabled: !embedded && path.isEmpty && opensInformation, close: { dismiss() }))
        .appSheet(item: $presentedGallery) { gallery in
            NativeContentView(initialUrl: MangaUrls.galleryUrl(for: gallery.id), source: source,
                              savesProgress: savesProgress, images: images, readerIDs: readerSequence.ids, sequence: readerSequence, willCloseManga: willCloseManga)
                .environment(\.discoveryContext, gallery.context)
                .presentationDetents([.large]).presentationDragIndicator(.visible)
                .workInformationSizing()
        }
        .appFullScreenCover(item: $presentedReader, onDismiss: {
            if let readerSearch { self.readerSearch = nil; path.append(.query(readerSearch)) }
        }) { reader in
            MangaReaderSession(galleryID: reader.id, initialPage: reader.page, source: source, images: images,
                             savesProgress: savesProgress, resumesProgress: reader.resumesProgress, search: { text in readerSearch = text; presentedReader = nil },
                             exit: { presentedReader = nil }, willClose: willCloseManga)
                .environment(\.discoveryContext, reader.context)
                .environment(\.mangaReaderSequence, readerSequence)
        }
        .presentationDragIndicator(.visible)
        .environment(\.mangaReaderSequence, readerSequence)
    }

    private var opensInformation: Bool {
        switch initialRoute {
        case .gallery, .discoveredGallery: true
        default: false
        }
    }

    @ViewBuilder private var root: some View {
        if embedded && savesProgress && !env.isSiteVerified {
            ContentUnavailableView(L10n.text("Connect a Website"), systemImage: "globe", description: Text(L10n.text("Connect the website address in Settings.")))
                .navigationTitle("").navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(.hidden, for: .navigationBar)
                .toolbar { ToolbarItem(placement: .topBarLeading) { LiquidGlassTitleCapsule(L10n.text("Explore")) } }
        } else if let initialRoute { destination(initialRoute) }
        else { GalleryFeedView(source: source, images: images, startup: startup, navigate: navigate) }
    }

    @ViewBuilder private func destination(_ route: ContentRoute) -> some View {
        switch route {
        case .discoveredGallery(let id, let context):
            RemoteGalleryView(galleryID: id, source: source, images: images, read: openReader, follow: follow).environment(\.discoveryContext, context)
        case .discoveredReader(let id, let page, let context):
            MangaReaderSession(galleryID: id, initialPage: page, source: source, images: images, savesProgress: savesProgress, search: { text in
                if !path.isEmpty { path.removeLast() }; path.append(.query(text))
            }, exit: { if path.isEmpty { dismiss() } else { path.removeLast() } }, willClose: willCloseManga).environment(\.discoveryContext, context)
        case .reader(let id, let page):
            MangaReaderSession(galleryID: id, initialPage: page, source: source, images: images, savesProgress: savesProgress, search: { text in
                if !path.isEmpty { path.removeLast() }
                path.append(.query(text))
            }, exit: { if path.isEmpty { dismiss() } else { path.removeLast() } }, willClose: willCloseManga)
        case .gallery(let id):
            RemoteGalleryView(galleryID: id, source: source, images: images, read: openReader, follow: follow)
        case .artist(let name):
            GalleryFeedView(artist: name, source: source, images: images, navigate: navigate)
        case .query(let text):
            GalleryFeedView(initialQuery: text, source: source, images: images, navigate: navigate)
        }
    }
}

/// Picks the connected comics websites Explore lists together, as image mode picks servers.
struct ComicSiteMenu: View {
    @Environment(AppEnvironment.self) private var env
    /// Saved offers adding a work by its number here, so its bar keeps two icons as the other libraries' do.
    var addWork: (() -> Void)? = nil
    var body: some View {
        let listed = env.listedComicSites
        // Image mode's server menu, listing the connected comics websites.
        LibrarySiteMenu(sites: env.comicSites.map { .init(id: $0, name: LocalFolders.displayName(forSite: $0)) },
                        picking: .several(isOn: { env.listedComicSites.contains($0) }, set: { site, _ in env.toggleListedComicSite(site) }),
                        accessibilityLabel: L10n.text("Website") + ": " + (listed.isEmpty ? L10n.text("No websites selected") : listed.map(LocalFolders.displayName(forSite:)).joined(separator: ", ")),
                        identifier: "content.siteMenu", connectFolder: { try env.connectComicsFolder($0) }) {
            if let addWork { Button(L10n.text("Add Work Number"), systemImage: "number", action: addWork).accessibilityIdentifier("manga.addWork") }
        }
    }
}

/// Explore with every website unpicked, as image mode shows no servers.
struct ComicNoSiteSelectionView: View {
    var body: some View {
        ContentUnavailableView(L10n.text("No websites selected"), systemImage: "globe",
            description: Text(L10n.text("Choose websites using the website button above. Your saved works are kept.")))
            .accessibilityIdentifier("content.noSiteSelection")
    }
}

struct ContentFailureView: View {
    let message: String
    let retry: () -> Void
    /// The mode whose Strong Network Security switch sits under the connection help, when the help
    /// shows: it says to turn a bypass off if it's on and on if it's off, and this is one.
    var networkSwitch: NetworkBypass.Mode? = nil
    /// Optional because failures also show in screens hosted outside the app's environment.
    @Environment(AppEnvironment.self) private var env: AppEnvironment?
    @State private var signingIn = false
    @State private var pastingCookies = false
    @State private var verifying = false
    /// A website that shows nothing until someone signs in gets its sign-in right here.
    private var asksForSignIn: Bool {
        env != nil && message == ContentError.signInRequired.localizedDescription
    }
    /// A website that signed the account in but hasn't let it in can hand out access afresh.
    private var refusesAccount: Bool {
        env != nil && message == ContentError.accessDenied.localizedDescription
    }
    /// Other websites' accounts this one can use, as two websites of one forum share theirs.
    private var accountSources: [String] {
        guard asksForSignIn, !MangaUrls.usesSiteSession else { return [] }
        return SiteAccount.accountSources(excluding: MangaUrls.configuredHost)
    }
    /// A website whose bot check stopped the app gets the check right here.
    private var asksForCheck: Bool {
        env != nil && message == ContentError.verificationRequired.localizedDescription && !MangaUrls.configuredHost.isEmpty
    }
    /// Another connected website may carry what this one does not: works have the same number on each.
    private var sibling: String? {
        guard let env, env.isSiteVerified else { return nil }
        let blocked = [ContentError.signInRequired, .accessDenied, .galleryNotFound, .unavailable(403), .unavailable(404), .unavailable(410)].map(\.localizedDescription)
        guard blocked.contains(message) else { return nil }
        _ = env.comicSitesRevision
        return ComicSites.siblings(of: env.mangaSiteAddress).first
    }
    var body: some View {
        ContentUnavailableView {
            Label(L10n.text(asksForSignIn ? "Sign In Required" : refusesAccount ? "No Access Yet" : "Unable to Load"),
                  systemImage: asksForSignIn ? "person.crop.circle" : refusesAccount ? "person.crop.circle.badge.exclamationmark" : "wifi.exclamationmark")
        } description: {
            Text(message)
        } actions: {
            if let mode = networkSwitch, message.contains(ContentError.initialConnectionHelp) {
                let on = NetworkBypass.isOn(mode)
                Button(L10n.text(on ? "network.secure.off" : "network.secure.on", L10n.text(mode.titleKey))) {
                    NetworkBypass.set(!on, for: mode)
                    retry()
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("content.networkSwitch")
            }
            if asksForCheck {
                Button(L10n.text("Validate Client")) { verifying = true }.buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("content.validate")
                Button(L10n.text("Try Again"), action: retry).accessibilityIdentifier("content.retry")
            } else if refusesAccount {
                Button(L10n.text("Refresh Website Access")) {
                    SiteAccount.forget(SiteAccount.accessCookie, host: MangaUrls.configuredHost)
                    env?.siteSignInFinished()
                    retry()
                }.buttonStyle(.borderedProminent).accessibilityIdentifier("content.refreshAccess")
                Button(L10n.text("Try Again"), action: retry).accessibilityIdentifier("content.retry")
            } else if asksForSignIn {
                if MangaUrls.signInURL != nil {
                    Button(L10n.text("Sign In to Website")) { signingIn = true }.buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("content.signIn")
                }
                ForEach(accountSources, id: \.self) { source in
                    Button(L10n.text("Use the Account from %@", source)) {
                        guard SiteAccount.useAccount(from: source, on: MangaUrls.configuredHost) else { return }
                        MangaUrls.markUsesAccount(site: MangaUrls.home)
                        env?.siteSignInFinished()
                        retry()
                    }.accessibilityIdentifier("content.useAccountFrom")
                }
                if !MangaUrls.usesSiteSession {
                    Button(L10n.text("Sign In with Cookies")) { pastingCookies = true }
                        .accessibilityIdentifier("content.signInCookies")
                }
                Button(L10n.text("Try Again"), action: retry).accessibilityIdentifier("content.retry")
            } else {
                Button(L10n.text("Try Again"), action: retry).buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("content.retry")
            }
            if let sibling, let env {
                Button(L10n.text("Open on %@", sibling)) { env.switchComicsSite(to: sibling); retry() }
                    .accessibilityIdentifier("content.openOnSibling")
            }
        }
        .appSheet(isPresented: $signingIn) {
            SiteSignInView { env?.siteSignInFinished(); retry() }
        }
        .appSheet(isPresented: $pastingCookies) {
            SiteCookieSignInView { retry() }
        }
        .appSheet(isPresented: $verifying) {
            SiteVerificationView(host: MangaUrls.configuredHost) { retry() }
        }
    }
}

/// A notice the website pins above its pages; opens it, with a button to connect the website it points to.
private struct SiteNoticeBanner: View {
    let notice: PagedCatalogSource.Notice
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            HStack(spacing: 10) {
                Image(systemName: "megaphone.fill").foregroundStyle(.tint)
                Text(notice.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    .lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("content.siteNotice")
        .appSheet(isPresented: $showing) { SiteNoticeSheet(notice: notice) }
    }
}

private struct SiteNoticeSheet: View {
    let notice: PagedCatalogSource.Notice
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(notice.title).font(.title3.bold())
                    Text(notice.text).font(.body).textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    if env.verifySite(input: notice.link.absoluteString) {
                        env.mode = .manga
                        dismiss()
                    }
                } label: {
                    Text(L10n.text("Add %@ Now", notice.host)).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
                .padding(.horizontal, 20).padding(.bottom, 12)
                .accessibilityIdentifier("content.siteNotice.add")
            }
            .navigationTitle(L10n.text("Website Notice"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Close")) { dismiss() } } }
        }
    }
}

private struct ContentBookmark: Identifiable {
    let id: Int64
}

/// A pull at the top of a feed either refreshes it or, in a sheet, closes the sheet.
extension EnvironmentValues {
    @Entry var feedClosesOnPull = false
}

private struct FeedRefresh: ViewModifier {
    let enabled: Bool
    let action: () async -> Void
    func body(content: Content) -> some View {
        if enabled { content.refreshable { await action() } } else { content }
    }
}

private struct GalleryFeedView: View {
    @Environment(\.mangaReaderSequence) private var readerSequence
    @Environment(\.feedClosesOnPull) private var closesOnPull
    @Environment(\.scenePhase) private var scenePhase
    @State private var isVisible = false
    @Environment(\.discoveryContext) private var inheritedContext
    @State private var tasteSession = UUID().uuidString
    @State private var submitted = false
    private var discovery: DiscoveryContext {
        DiscoveryContext(origin: !submitted && inheritedContext.origin == .recommendation ? .recommendation : query.text.isEmpty ? .feed : .search, query: query.text, defaults: env.defaultTags + " " + env.defaultExcludedTags, session: tasteSession)
    }
    @Environment(AppEnvironment.self) private var env
    @State private var toast: String?
    @State private var saveFeedback: WorkSaveFeedback?
    let artist: String?
    private let browsesArtist: Bool
    private let browsesTag: Bool
    /// The tag the feed opened on; its language is remembered only while it still shows that tag.
    private let initialText: String
    let source: any ContentProviding
    let images: PageImageStore
    let navigate: (ContentRoute) -> Void
    @State private var query: GalleryQuery
    @State private var searchText: String
    @FocusState private var isSearchFocused: Bool
    @State private var confirmingHistoryClear = false
    @State private var choosingPage = false
    @State private var suggestions: [TagSuggestion] = []
    @State private var suggesting = false
    @State private var paginationViewport = GalleryPaginationViewport()
    /// The notice the connected website pins above its pages, pointing to another website.
    @State private var siteNotice: PagedCatalogSource.Notice?
    @State private var searchViewportHeight: CGFloat = 0
    @State private var footerVisible = false
    @State private var bookmarkedIDs = Set<Int64>()
    @State private var history: [String] = []
    @State private var savedSearches: [String] = []
    @State private var loadedQuery: GalleryQuery?
    @State private var openedCategory = ""
    private let isMainFeed: Bool
    @State private var loadedSite: String?
    private struct InitialRequest: Hashable { let query: GalleryQuery; let site: String }
    @State private var loader: GalleryFeedLoader
    /// Which line shows each work, for scrolling back to a work after reading.
    @State private var lineAnchors = FeedLineAnchors()
    /// The page header a trim brings waits until the trim's line is back in place: the scroll view
    /// keeps what is on screen still when the header comes in on its own, but not in the same
    /// update as the trim.
    @State private var holdsPageHeader = false
    /// Bumped when arriving artists change the lines (`relayOutForArtists`); the lines read artists
    /// without observing each work's details.
    @State private var linesRevision = 0
    /// Settings › Explore & Search › Group Works by Artist: off, the feed is rows of cards only.
    @SwiftUI.AppStorage(AuthorRuns.preferenceKey, store: ReaderPreferences.defaults) private var groupsArtists = true
    /// Settings › Explore & Search › Group Unknown Artists Together: off, works naming no artist stay cards.
    @SwiftUI.AppStorage(AuthorRuns.unknownPreferenceKey, store: ReaderPreferences.defaults) private var groupsUnknownArtists = false
    /// Whether the list is at rest, and its scroll view, for the trim.
    @State private var feedScroll = FeedScrollState()

    init(artist: String? = nil, initialQuery: String = "", source: any ContentProviding, images: PageImageStore, startup: LaunchFeedWarmup? = nil, navigate: @escaping (ContentRoute) -> Void) {
        self.artist = artist
        self.source = source
        self.images = images
        _loader = State(initialValue: GalleryFeedLoader(source: source, images: images, startup: startup))
        self.navigate = navigate
        let browsesArtist = artist != nil || ArtistBrowsing.matches(initialQuery)
        self.browsesArtist = browsesArtist
        let browsesTag = !browsesArtist && TagBrowsing.matches(initialQuery)
        self.browsesTag = browsesTag
        self.initialText = initialQuery
        isMainFeed = artist == nil && initialQuery.isEmpty
        // The main feed opens on the reader's language and Japanese, Popular (each website's best popular list): the list
        // most readers share, so AI
        // translations made for one reach the next. With Claude AI Translation off it opens as the reader last left it.
        // A website without the sort in that language opens on its nearest ranking, else the latest works.
        let opening = ExploreOpening.current()
        let language = browsesArtist ? ArtistBrowsing.language : browsesTag ? TagBrowsing.language : initialQuery.isEmpty ? opening.language : "all"
        _query = State(initialValue: GalleryQuery(language: language, artist: artist, text: initialQuery,
                                                  sort: artist == nil && initialQuery.isEmpty ? opening.sort : .latest))
        _searchText = State(initialValue: initialQuery)
    }

    private var effectiveQuery: GalleryQuery { effectiveQuery(category: category.wrappedValue) }

    private func effectiveQuery(category: String) -> GalleryQuery {
        var result = query.filtered(to: category).applyingDefaults(tags: env.searchDefaultTags, excluded: env.searchExcludedTags)
        result.allowsLanguageExceptions = env.allowsMangaLanguageExceptions
        // An order this website lacks in this language (chosen on another website, or before signing out) becomes its
        // nearest one, as the sort menu shows.
        result.sort = result.sort.resolved(language: result.language)
        return result
    }

    /// The main feed remembers its category; a feed opened from a tag or artist starts with all.
    private var category: Binding<String> {
        isMainFeed ? Binding(get: { env.mangaBrowseCategory }, set: { env.mangaBrowseCategory = $0 }) : $openedCategory
    }

    private var languageMenu: some View {
        BrowseFilterMenu(title: query.language == GalleryQuery.recommended ? L10n.text("language.recommended") : L10n.text(query.language.capitalized), icon: "globe") {
            Picker(L10n.text("Language"), selection: $query.language) {
                Text(L10n.text("language.recommended")).tag(GalleryQuery.recommended)
                Text(L10n.text("Korean")).tag("korean")
                Text(L10n.text("Japanese")).tag("japanese")
                Text(L10n.text("English")).tag("english")
                Text(L10n.text("All")).tag("all")
            }
        }.accessibilityIdentifier("content.language")
    }

    private var categoryMenu: some View {
        let selected = GalleryCategory.available.contains(category.wrappedValue) ? category.wrappedValue : ""
        return BrowseFilterMenu(title: selected.isEmpty ? L10n.text("Category") : GalleryCategory.title(selected), icon: "square.stack") {
            Picker(L10n.text("Category"), selection: Binding(get: { selected }, set: { category.wrappedValue = $0 })) {
                Text(L10n.text("All Categories")).tag("")
                ForEach(GalleryCategory.available, id: \.self) { Text(GalleryCategory.title($0)).tag($0) }
            }
        }.accessibilityIdentifier("content.category")
    }

    private var sortMenu: some View {
        let sorts = GallerySort.available(language: query.language)
        let selected = query.sort.resolved(in: sorts)
        return BrowseFilterMenu(title: selected.title, icon: "arrow.up.arrow.down") {
            Picker(L10n.text("Sort"), selection: Binding(get: { selected }, set: { query.sort = $0 })) {
                ForEach(sorts) { Text($0.title).tag($0) }
            }
        }.accessibilityIdentifier("content.sort")
    }

    private var isActive: Bool { env.mode == .manga && scenePhase == .active }

    var body: some View {
        ScrollViewReader { scrollProxy in
        SearchScrollView(text: $searchText, focused: $isSearchFocused, prompt: L10n.text("Search, number, or link"), identifier: "content.search", topID: "content.top", submit: submitSearch) {
            searchPanel
        } controls: {
            // A connected folder has no languages, categories or website orders: its works are newest first.
            if listsOnlyFolders { ExploreFilterLayout { GridColumnsButton() }.padding(.horizontal, 16).padding(.top, 8) }
            else { ExploreFilterLayout { languageMenu; categoryMenu; sortMenu; GridColumnsButton() }
                .padding(.horizontal, 16).padding(.top, 8) }
        } content: {
            LazyVStack(spacing: 8) {
                if let siteNotice, !picksNoSite { SiteNoticeBanner(notice: siteNotice) }
                if (loader.firstPage > 1 || loader.startsMidPage) && !picksNoSite && !holdsPageHeader {
                    ExplorePageHeader(page: loader.firstPage, identifier: "content.page", previous: { jump(to: loader.previousPage) }, first: { jump(to: 1) })
                }
                if picksNoSite {
                    ComicNoSiteSelectionView().padding(.top, 40)
                } else {
                ArtworkGrid(mode: .manga, surroundingPadding: 16, topMarginScale: 0.5, rows: true) { style in
                    // Read here rather than by the whole screen: a page coming in lays out the list,
                    // not the search field, menus and everything around it.
                    let visibleEntries = loader.items.enumerated().filter { !env.hiddenMangaGalleryIDs.contains($0.element.id) }
                    let prefetchColumns = style.columns
                    let lookahead = prefetchColumns * 6
                    // Read once for the grid: each lazy cell reading the loader would observe it again.
                    let previews = loader.previews
                    let _ = linesRevision
                    let lines = feedLines(visibleEntries, previews: previews, columns: style.columns)
                    // The reader steps through works in the order shown: a run's works together where its row is.
                    let shown = lines.flatMap { $0.row.positions.map { visibleEntries[$0] } }
                    let _ = (lineAnchors.columns = style.columns, lineAnchors.spacing = style.spacing, lineAnchors.order = shown.map(\.element))
                    let marks = CardMarks(several: env.listsSeveralComicSites, checked: env.mangaSiteAddress)
                    ForEach(lines) { line in
                        let works = line.row.positions.map { visibleEntries[$0].element }
                        // Lays out again only when what the line shows changes: a page coming in, or a
                        // work's details or artists arriving, no longer lays out every line already made.
                        FeedLineView(key: FeedLineKey(works: works, run: line.row.run.map { ($0.artist, $0.unknown) }, style: style, context: discovery,
                                                      previews: works.map { previews[$0].map(ObjectIdentifier.init) },
                                                      bookmarked: works.map { bookmarkedIDs.contains($0.id) }, marked: works.map { marks.marks($0) })) {
                            Group {
                                if let run = line.row.run {
                                    AuthorRunCard(artist: run.artist, count: works.count, openArtist: run.unknown ? nil : { navigate(.artist(run.artist)) }) {
                                        ForEach(works, id: \.self) { item in
                                            card(item, preview: previews[item], marks: marks).frame(width: style.stripWidth)
                                        }
                                    }.accessibilityElement(children: .contain).accessibilityIdentifier("content.authorRun.\(line.id.id)")
                                } else {
                                    HStack(alignment: .top, spacing: style.spacing) {
                                        ForEach(works, id: \.self) { item in
                                            card(item, preview: previews[item], marks: marks).frame(width: style.width)
                                        }
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .onGeometryChange(for: FeedLineGeometry.self) {
                                FeedLineGeometry(screen: $0.frame(in: .named("gallery.feedViewport")), content: $0.frame(in: .named("gallery.feedContent")).minY)
                            } action: { lineMoved(line, works: works, to: $0) }
                            .onDisappear { [lineAnchors] in
                                lineAnchors.shown.remove(line.id.id); lineAnchors.frames[line.id.id] = nil; lineAnchors.contents[line.id.id] = nil
                            }
                            .onAppear {
                                lineAnchors.shown.insert(line.id.id)
                                // Read as the list is now: the line may have been made before pages came in.
                                let indices = works.compactMap { loader.items.firstIndex(of: $0) }
                                if let first = indices.min() {
                                    loader.prioritizeCovers(startingAt: first, count: lookahead, columns: prefetchColumns)
                                }
                                if let last = indices.max(), last >= max(0, loader.ids.count - lookahead) && loader.hasMore && !loader.loading && loader.error == nil {
                                    loader.load(effectiveQuery, reset: false)
                                }
                            }
                        }
                        .equatable()
                        .id(line.id.id)
                    }
                }.accessibilityIdentifier("content.grid")
                // Keep one lazy footer alive across loading changes. Recreating
                // a non-lazy button here starts another page as soon as each request ends.
                // It watches the loader on its own: a page starting or ending lays out only the footer.
                ObservingView { VStack {
                    if loader.loading { ProgressView(L10n.text("Loading")).accessibilityIdentifier("content.loading") }
                    else if let error = loader.error { ContentFailureView(message: error) { loader.retry(effectiveQuery) } }
                    else if loader.ids.isEmpty, browsesArtist, query.language != "all" {
                        ContentUnavailableView {
                            Label(L10n.text("No Works in This Language"), systemImage: "globe")
                        } actions: {
                            Button(L10n.text("Show All Languages")) { query.language = "all" }.accessibilityIdentifier("content.allLanguages")
                        }
                    }
                    else if loader.ids.isEmpty, effectiveQuery != effectiveQuery(category: "") {
                        ContentUnavailableView {
                            Label(L10n.text("No Works in This Category"), systemImage: "square.stack")
                        } actions: {
                            Button(L10n.text("Show All Categories")) { category.wrappedValue = "" }.accessibilityIdentifier("content.allCategories")
                        }
                    }
                    else if loader.ids.isEmpty { ContentUnavailableView.search(text: query.text) }
                    else if loader.hasMore {
                        Button(L10n.text("Load More")) { loader.load(effectiveQuery, reset: false) }
                            .frame(maxWidth: .infinity).accessibilityIdentifier("content.more")
                    }
                } }.onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .named("gallery.feedViewport"))
                } action: { frame in
                    paginationViewport.footer = frame
                    updateFooterVisibility()
                }
                }
            }
            .coordinateSpace(name: "gallery.feedContent")
            .background(FeedScrollViewFinder(state: feedScroll))
            .padding(.horizontal, 16).padding(.bottom, 16).padding(.top, 8)
        }
        .coordinateSpace(name: "gallery.feedViewport")
        .modifier(FeedScrollPhase { idle in
            feedScroll.idle = idle
            if idle, feedScroll.trimWaiting { trim(keeping: scrollProxy) }
        })
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            paginationViewport.height = height
            searchViewportHeight = height
            updateFooterVisibility()
        }
        .scrollDismissesKeyboard(.interactively)
        .searchHistoryClearAlert(isPresented: $confirmingHistoryClear) {
            do { try env.database.clearSearchHistory(); reloadSearches() } catch { toast = error.localizedDescription }
        }
        .pageJumpPrompt(isPresented: $choosingPage, jump: loader.pageJump, suggested: loader.lastLoadedPage + 1) { jump(to: $0) }
        .background {
            FeedLoadTrigger(loader: loader, key: "\(footerVisible):\(isActive):\(isVisible)", load: { await loadAtFooter() },
                            itemsChanged: { trim(keeping: scrollProxy) })
        }
        .onChange(of: isSearchFocused) { _, focused in if focused { reloadSearches() } }
        .typeErased()
        .onChange(of: query.language) { _, language in
            if browsesArtist { ArtistBrowsing.language = language }
            else if browsesTag && query.text == initialText { TagBrowsing.language = language }
            else if isMainFeed { ExploreOpening.language = language }
        }
        .onChange(of: query.sort) { _, sort in if isMainFeed { ExploreOpening.sort = sort } }
        // A link dropped from another app (Safari, Notes, a Split View neighbour) opens like one typed in the field.
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: { ContentRoute.initial($0.absoluteString) != nil }) else { return false }
            searchText = url.absoluteString
            submitSearch()
            return true
        }
        .onChange(of: [groupsArtists, groupsUnknownArtists]) { keepTopWork(using: scrollProxy) }
        .task(id: "\(isSearchFocused):\(searchText)") {
            suggestions = []; suggesting = false
            guard isSearchFocused else { return }
            // Names from a translation add-on are suggested at once, so a tag can be searched by the words it is shown in.
            let translated = AddonSearchCompletion(searchText)?.suggestions(mode: .comics).map { match -> TagSuggestion in
                let parts = match.tag.split(separator: ":", maxSplits: 1).map(String.init)
                return TagSuggestion(namespace: parts.count == 2 ? parts[0] : "tag", name: (parts.last ?? match.tag).replacingOccurrences(of: "_", with: " "),
                                     count: nil, words: match.words)
            } ?? []
            suggestions = translated
            guard let context = TagCompletionContext(searchText), context.token.allSatisfy(\.isASCII) else { return }
            do {
                try await Task.sleep(for: .milliseconds(300))
                if translated.isEmpty { suggesting = true }
                let result = try await source.suggestions(for: context.token)
                try Task.checkCancellation()
                var seen = Set(translated.map(\.token))
                suggestions = Array((translated + result.filter { seen.insert($0.token).inserted }).prefix(8)); suggesting = false
            } catch { if !Task.isCancelled { suggesting = false } }
        }
        .overlay(alignment: .bottom) {
            if let toast { Text(toast).font(.subheadline.bold()).padding(14).background(.regularMaterial, in: Capsule()).padding().accessibilityIdentifier("content.toast") }
        }
        .workSaveFeedback($saveFeedback, identifier: "content.toast")
        .announcesNotice(toast)
        .task(id: toast) {
            guard toast != nil else { return }
            do { try await Task.sleep(for: .seconds(2)); toast = nil } catch {}
        }
        .navigationTitle("")
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                LiquidGlassTitleCapsule(artist ?? (query.text.isEmpty ? L10n.text("Explore") : L10n.text("Search Results")))
            }
            ToolbarItem(placement: .topBarTrailing) {
                AppToolbarActions {
                    ExploreJumpMenu(jump: picksNoSite || env.listsSeveralComicSites ? .unavailable : loader.pageJump,
                                    firstPage: loader.startsMidPage ? max(2, loader.firstPage) : loader.firstPage, identifier: "content.jump",
                                    top: { isSearchFocused = false; scrollProxy.scrollTo("content.top", anchor: .top) },
                                    choosePage: { isSearchFocused = false; choosingPage = true }, first: { jump(to: 1) })
                    ComicSiteMenu()
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task(id: isActive) {
            guard isActive else { return }
            do {
                let observation = ValueObservation.tracking { db in
                    Set(try Int64.fetchAll(db, sql: "SELECT gallery_id FROM works"))
                }
                for try await ids in observation.values(in: env.database.dbWriter) { bookmarkedIDs = ids }
            } catch { /* Preserve the last known bookmark state if observation is interrupted. */ }
        }
        .task(id: "\(feedSite)|\(env.mangaSiteAddress)|\(loader.didLoad)") {
            // Only the main feed showing the connected website, once reading it has learned its kind;
            // the feed reads the websites through their fallback wrapper.
            guard loader.didLoad, artist == nil, !browsesTag, !env.mangaSiteAddress.isEmpty, !LocalFolders.isSite(env.mangaSiteAddress),
                  env.listedComicSites.contains(env.mangaSiteAddress),
                  source as AnyObject === SiteFallbackContent.shared || source as AnyObject === MangaContentSource.shared
            else { siteNotice = nil; return }
            siteNotice = await MangaContentSource.shared.siteNotice()
        }
        .typeErased()
        .task(id: InitialRequest(query: effectiveQuery, site: feedSite)) { await loadRequested() }
        .onAppear {
            isVisible = true
            loader.artistsArrived = { relayOutForArtists() }
            if lineAnchors.keptTop != nil { keepTopWork(using: scrollProxy) }
            if isActive { resumeFeed() } else { loader.suspend() }
        }
        .onDisappear { isVisible = false; loader.suspend() }
        .onChange(of: isActive) { _, active in
            guard isVisible else { return }
            if active { resumeFeed() } else { loader.suspend() }
        }
        .modifier(FeedRefresh(enabled: !closesOnPull) {
            let text = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            if query.text != text { query.text = text }
            else { await reload().value }
        })
        .onAppear {
            let loader = loader, environment = env, anchors = lineAnchors
            readerSequence?.prepareReturn = { [weak loader, weak environment] opened, viewed in
                guard let loader else { return }
                MangaViewerReturn.restore(openedID: opened, viewedID: viewed,
                    availableIDs: loader.ids.lazy.filter { !(environment?.hiddenMangaGalleryIDs.contains($0) ?? false) }, using: scrollProxy) { anchors.ids[$0] ?? $0 }
            }
        }
        }

    }

    /// What shows under the search field while it has focus: history, or tags matching what is typed.
    @ViewBuilder private var searchPanel: some View {
            if (isSearchFocused || confirmingHistoryClear) && searchText.isEmpty {
                SearchHistoryPanel(history: history, saved: savedSearches, open: { searchText = $0; submitSearch() }, star: { query in
                    do { try env.database.toggleSavedSearch(query); reloadSearches() } catch { toast = error.localizedDescription }
                }, remove: { query in
                    do { try env.database.deleteSearch(query); reloadSearches() } catch { toast = error.localizedDescription }
                }, confirmingClear: $confirmingHistoryClear).searchResultsPanel(height: SearchHistoryPanel.height(availableHeight: searchViewportHeight))
            } else if isSearchFocused, !suggestions.isEmpty {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(suggestions) { item in
                            Button {
                                if let context = TagCompletionContext(searchText) { searchText = context.inserting(item) }
                                else if let context = AddonSearchCompletion(searchText) { searchText = context.inserting(item.token) }
                                suggestions = []
                            } label: {
                                HStack(spacing: 8) {
                                    Text(item.namespace).font(.caption).foregroundStyle(.secondary)
                                    // A translation add-on's words come first, with the tag itself beside them.
                                    if let words = item.words ?? AddonRuntime.shared.translation(item.token, mode: .comics) {
                                        Text(words).font(.subheadline).foregroundStyle(.primary).lineLimit(1)
                                        Text(item.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    } else {
                                        Text(item.name).font(.subheadline).foregroundStyle(.primary).lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                    if let count = item.count { Text(count.formatted()).font(.caption).foregroundStyle(.secondary) }
                                }.searchSuggestionRow()
                            }.buttonStyle(.plain).accessibilityIdentifier("content.suggestion.\(item.token)")
                            if item.id != suggestions.last?.id { Divider() }
                        }
                    }
                }.searchResultsPanel(height: min(280, CGFloat(suggestions.count) * 47))
            } else if isSearchFocused && suggesting {
                ProgressView().frame(maxWidth: .infinity).searchResultsPanel(height: 60)
                    .accessibilityLabel(L10n.text("Finding tags"))
            }
    }

    /// Goes straight to a page with the one request that page takes.
    private func jump(to page: Int) {
        guard !picksNoSite, !env.listsSeveralComicSites, let page = loader.pageJump.page(page) else { return }
        loader.load(effectiveQuery, reset: true, site: env.mangaSiteAddress, startPage: page)
    }

    /// A list grown past what it keeps lets go of its first works. It cuts where every line after
    /// stays as it is and puts the line at the top of the screen back where it was, so nothing moves.
    private func trim(keeping scrollProxy: ScrollViewProxy) {
        // The trim waits until the list is at rest: its scroll phase (iOS 18), and the scroll view's
        // own state, which covers iOS 17 and the last points of a deceleration.
        let moving = feedScroll.view.map { $0.isTracking || $0.isDragging || $0.isDecelerating } ?? false
        feedScroll.trimWaiting = !feedScroll.idle || moving
        // A trim still putting its line back reads lines that have not laid out again yet.
        guard !feedScroll.trimWaiting, lineAnchors.restoring == nil else { return }
        guard loader.canTrim, !picksNoSite, lineAnchors.columns > 0,
              let anchor = lineAnchors.frames.filter({ $0.value.maxY > 0 && lineAnchors.shown.contains($0.key) }).min(by: { $0.value.minY < $1.value.minY }) else { return }
        let entries = loader.items.enumerated().filter { !env.hiddenMangaGalleryIDs.contains($0.element.id) }
        // Half of what the list keeps stays above the screen, to scroll back through.
        guard let kept = entries.firstIndex(where: { $0.element.id == anchor.key }),
              kept - GalleryFeedLoader.keptAbove >= GalleryFeedLoader.pageSize else { return }
        let previews = loader.previews
        let named = entries.map { previews[$0.element]?.artistNames }
        let cards = loader.keptAsCards
        let artists = AuthorRuns.artists(named) { cards.contains(entries[$0].element) }
        let columns = lineAnchors.columns
        let groups = groupsRuns(artists: named)
        let rows = AuthorRuns.rows(count: entries.count, runs: groups ? AuthorRuns.runs(artists: artists, columns: columns, unknown: groupsUnknownArtists) : [], columns: columns)
        guard let cut = AuthorRuns.cut(rows: rows, artists: artists, columns: columns, groups: groups, unknown: groupsUnknownArtists, atLeast: kept - GalleryFeedLoader.keptAbove),
              cut <= kept else { return }
        var transaction = Transaction(); transaction.disablesAnimations = true
        // The room of the lines let go of, each as tall as when it was last on screen; the list
        // waits for another trim if one of them never showed.
        var removed: CGFloat = 0
        for row in rows where row.first < cut {
            guard let height = lineAnchors.heights[entries[row.first].element.id] else { return }
            removed += height + lineAnchors.spacing
        }
        guard let scroll = feedScroll.view else {
            // Where the line sits on screen, as the point of it that lines up with the same point of the screen.
            let room = paginationViewport.height - anchor.value.height
            let point = UnitPoint(x: 0.5, y: room > 1 ? anchor.value.minY / room : 0)
            withTransaction(transaction) {
                loader.trimLeading(entries[cut].offset)
                scrollProxy.scrollTo(anchor.key, anchor: point)
            }
            return
        }
        // `scrollTo` cannot reach the line: once the room above is gone the line is far above the
        // screen, and the grid's lazy stack has let go of it. The scroll view moves up by that
        // room instead, and the line, back on screen, is lined up again once it lays out
        // (`lineMoved`), which also takes in the page header the trim brings.
        let token = (lineAnchors.restoring?.token ?? 0) + 1
        lineAnchors.restoring = (anchor.key, anchor.value.minY, lineAnchors.contents[anchor.key], token)
        withTransaction(transaction) {
            if loader.firstPage == 1 && !loader.startsMidPage { holdsPageHeader = true }
            loader.trimLeading(entries[cut].offset)
        }
        scroll.contentOffset.y -= removed
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [lineAnchors] in
            guard lineAnchors.restoring?.token == token else { return }
            lineAnchors.restoring = nil
            holdsPageHeader = false
        }
    }

    private func lineMoved(_ line: FeedLine, works: [FeedItem], to new: FeedLineGeometry) {
        let id = line.id.id
        let old = lineAnchors.frames[id].flatMap { frame in lineAnchors.contents[id].map { FeedLineGeometry(screen: frame, content: $0) } }
        lineAnchors.frames[id] = new.screen
        lineAnchors.contents[id] = new.content
        lineAnchors.heights[id] = new.screen.height
        // The line at the top of the screen, for Group Works by Artist to keep in place (`keepTopWork`).
        if new.screen.maxY > 0 && (new.screen.minY <= 0 || lineAnchors.top?.work == id) {
            lineAnchors.top = (id, new.screen.minY, new.screen.height)
        }
        // The line a trim put back, laid out in the shortened list: what is left to move is the page
        // header above it and any line that changed height since it was last on screen.
        if let restoring = lineAnchors.restoring, restoring.id == id, let content = restoring.content,
           abs(new.content - content) > 0.5, abs(new.screen.minY - restoring.minY) < paginationViewport.height / 2 {
            lineAnchors.restoring = nil
            let off = new.screen.minY - restoring.minY
            // Moved in the same layout, before the frame is drawn.
            if abs(off) > 0.5, let scroll = feedScroll.view { scroll.contentOffset.y += off }
            if holdsPageHeader { DispatchQueue.main.async { holdsPageHeader = false } }
            return
        }
        // Scrolled with: the row's works stay cards (`GalleryFeedLoader.keptAsCards`).
        if line.row.run == nil, let old, new.scrolled(from: old) {
            loader.keepAsCards(works)
        }
    }

    /// A work's artists arrived: the lines are laid out again only if they change, as when a run
    /// forms. Every work's details arriving used to lay out the whole list again.
    private func relayOutForArtists() {
        // Without runs, artists never change the lines.
        guard groupsArtists, lineAnchors.columns > 0 else { return }
        let rows = lineAnchors.rows
        let entries = loader.items.enumerated().filter { !env.hiddenMangaGalleryIDs.contains($0.element.id) }
        if feedLines(entries, previews: loader.previews, columns: lineAnchors.columns).map(\.row) != rows { linesRevision &+= 1 }
    }

    /// An artist's feed, or a search for one artist, lists their works as cards, not as one run;
    /// so does every feed with Group Works by Artist off.
    private func groupsRuns(artists: [[String]?]) -> Bool {
        AuthorRuns.groups(enabled: groupsArtists, oneArtist: browsesArtist || query.artist != nil, query: query.text, artists: artists)
    }

    /// Group Works by Artist or Group Unknown Artists Together was switched: the lines are laid out again with or without runs, and
    /// the work at the top of the screen goes back where it was. With Explore behind Settings, that
    /// waits until it shows again.
    private func keepTopWork(using scrollProxy: ScrollViewProxy) {
        // Taken as the switch changes, before the new lines move it.
        if lineAnchors.keptTop == nil { lineAnchors.keptTop = lineAnchors.top }
        guard isVisible, let top = lineAnchors.keptTop else { return }
        lineAnchors.keptTop = nil
        // After the lines are laid out again, which names the line the work is in now.
        DispatchQueue.main.async { [lineAnchors] in
            let line = lineAnchors.ids[top.work] ?? top.work
            let room = paginationViewport.height - (lineAnchors.heights[line] ?? top.height)
            var transaction = Transaction(); transaction.disablesAnimations = true
            withTransaction(transaction) { scrollProxy.scrollTo(line, anchor: UnitPoint(x: 0.5, y: room > 1 ? top.minY / room : 0)) }
        }
    }

    private struct FeedLine: Identifiable {
        /// The first work the line shows.
        let id: FeedItem
        let row: AuthorRuns.Row
    }

    /// Which cards name their website: in a list of several, those from a website other than the
    /// checked one. Read once for the list rather than for every card.
    struct CardMarks {
        let several: Bool
        let checked: String?
        func marks(_ item: FeedItem) -> Bool { several && item.site != checked }
    }

    /// The feed's lines: rows of cards, with an artist's run of works as one line. A feed of one
    /// artist's works lists them all as cards.
    private func feedLines(_ entries: [(offset: Int, element: FeedItem)], previews: [FeedItem: GalleryFeedPreview], columns: Int) -> [FeedLine] {
        let named = entries.map { previews[$0.element]?.artistNames }
        let cards = loader.keptAsCards
        let runs = groupsRuns(artists: named)
            ? AuthorRuns.runs(artists: AuthorRuns.artists(named) { cards.contains(entries[$0].element) }, columns: columns, unknown: groupsUnknownArtists) : []
        let lines = AuthorRuns.rows(count: entries.count, runs: runs, columns: columns).map { FeedLine(id: entries[$0.first].element, row: $0) }
        var anchors: [Int64: Int64] = [:]
        for line in lines { for position in line.row.positions { anchors[entries[position].element.id] = line.id.id } }
        lineAnchors.rows = lines.map(\.row)
        lineAnchors.ids = anchors
        return lines
    }

    /// A work's card. It lays out again only when what it shows changes (`GalleryGridCard.==`):
    /// a work's details arriving used to lay out every card on screen again, and with details
    /// coming in as the list moved down, frames were dropped. Its actions read the list as it is
    /// when tapped (`FeedLineAnchors.order`), not as it was when the card was made.
    private func card(_ item: FeedItem, preview: GalleryFeedPreview?, marks: CardMarks) -> some View {
        let id = item.id
        let itemImages = loader.images(for: item) ?? images
        let lineAnchors = lineAnchors
        return GalleryGridCard(id: id, preview: preview, isBookmarked: bookmarkedIDs.contains(id), source: loader.source(for: item), images: itemImages, site: item.site,
                               marksSite: marks.marks(item), actionContext: discovery,
                               details: { showing(item) { navigate(MangaThumbnailOpening.information.route(for: id, context: discovery)) } },
                               open: { showing(item) {
                                   // The reader steps through works of the website it reads.
                                   readerSequence?.ids = lineAnchors.order.filter { $0.site == item.site }.map(\.id)
                                   navigate(MangaThumbnailOpening.stored().route(for: id, context: discovery))
                               } }) { gallery in
            saveFeedback = .perform(galleryID: id) { try ContentBookmarkAction.toggle(id: id, gallery: gallery, env: env, images: itemImages, context: discovery, site: item.site) }
        }.equatable()
    }

    /// Reads the list asked for, unless it is already shown.
    private func loadRequested() async {
        guard isActive else { return }
        loader.resume()
        guard loadedQuery != effectiveQuery || loadedSite != feedSite || (!loader.didLoad && !loader.loading) else { return }
        let initial = isInitialLoad
        loadedQuery = effectiveQuery
        loadedSite = feedSite
        await reload(useLaunchPage: initial).value
    }

    private var footerCanLoad: Bool {
        guard footerVisible, isActive, isVisible, !picksNoSite else { return false }
        return !loader.loading && loader.hasMore && loader.error == nil
    }

    /// Reads the next page while the footer shows.
    private func loadAtFooter() async {
        guard footerCanLoad else { return }
        // Give appended rows time to move the footer below the viewport.
        // Recheck after refresh/resume even when the first IDs stay unchanged.
        do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
        guard footerCanLoad else { return }
        loader.load(effectiveQuery, reset: false)
    }

    /// The first load of this list, of what it was opened on: it may use the page read at launch.
    private var isInitialLoad: Bool {
        guard !loader.didLoad else { return false }
        let sameQuery = loadedQuery == nil || loadedQuery == effectiveQuery
        let sameSite = loadedSite == nil || loadedSite == feedSite
        return sameQuery && sameSite
    }

    private func resumeFeed() {
        loader.resume()
        if (loadedQuery != effectiveQuery || loadedSite != feedSite || !loader.didLoad) && !loader.loading {
            let initial = isInitialLoad
            loadedQuery = effectiveQuery
            loadedSite = feedSite
            reload(useLaunchPage: initial)
        }
    }

    /// What the list shows: the checked website, the picked ones together, or none.
    private var feedSite: String { picksNoSite || env.listsSeveralComicSites ? "*" + env.listedComicSites.joined(separator: ",") : env.mangaSiteAddress }

    /// Every listed site is a connected folder.
    private var listsOnlyFolders: Bool { !env.listedComicSites.isEmpty && env.listedComicSites.allSatisfy(LocalFolders.isSite) }

    /// Every connected website unpicked in the website menu.
    private var picksNoSite: Bool { env.listedComicSites.isEmpty && !env.comicSites.isEmpty }

    @discardableResult private func reload(useLaunchPage: Bool = false) -> Task<Void, Never> {
        if picksNoSite { return Task {} }
        if env.listsSeveralComicSites { return loader.load(effectiveQuery, reset: true, combinedSites: env.listedComicSites) }
        return loader.load(effectiveQuery, reset: true, useLaunchPage: useLaunchPage, site: env.mangaSiteAddress)
    }

    /// A work from another website in a combined list opens with that website checked, which
    /// leaves the combined list as it is.
    private func showing(_ item: FeedItem, _ action: () -> Void) {
        if env.listsSeveralComicSites, item.site != env.mangaSiteAddress { env.switchComicsSite(to: item.site) }
        action()
    }

    private func updateFooterVisibility() {
        let visible = paginationViewport.footer.map { $0.maxY > 0 && $0.minY < paginationViewport.height } ?? false
        if footerVisible != visible { footerVisible = visible }
    }

    private func submitSearch() {
        isSearchFocused = false
        suggestions = []
        submitted = true; tasteSession = UUID().uuidString
        // Names typed in a translation add-on's words are searched as their tags, and the field shows the tags searched.
        let text = AddonRuntime.shared.effects.searchQuery(searchText.trimmingCharacters(in: .whitespacesAndNewlines), mode: .comics)
        if text != searchText.trimmingCharacters(in: .whitespacesAndNewlines) { searchText = text }
        if !text.isEmpty { UsageRecorder.shared.add(.searches, .comics) }
        if ReaderPreferences.defaults.object(forKey: "search.rememberHistory") as? Bool ?? true {
            try? env.database.recordSearch(text)
            try? env.database.recordTasteSearch(DiscoveryContext(origin: .search, query: text, defaults: env.defaultTags + " " + env.defaultExcludedTags, session: tasteSession))
        }
        reloadSearches()
        if let route = ContentRoute.initial(text) { navigate(route) }
        else if !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }), let id = Int64(text), id > 0 { navigate(.gallery(id)) }
        else {
            if query.text == text { reload() }
            else { query.text = text }
        }
    }
    private func reloadSearches() {
        history = (try? env.database.searchHistory()) ?? []
        savedSearches = (try? env.database.savedSearches()) ?? []
    }

}

/// Only the Explore tab sits over the Up Next bar; a work opened over it in a sheet does not.
private struct EmbeddedQueueClearance: ViewModifier {
    let embedded: Bool
    func body(content: Content) -> some View {
        if embedded { content.readingQueueClearance() } else { content.environment(\.readingQueueInset, 0) }
    }
}

/// Follows a rightward swipe across the sheet and closes it once the swipe goes far or fast enough.
private struct SheetSwipeBack: ViewModifier {
    let enabled: Bool
    let close: () -> Void
    @State private var offset: CGFloat = 0
    func body(content: Content) -> some View {
        content
            .offset(x: offset)
            .background(SwipeBackHost(enabled: enabled) { phase, translation, velocity in
                switch phase {
                case .changed: offset = max(0, translation)
                case .ended:
                    if translation > 110 || velocity > 700 {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.easeOut(duration: 0.18)) { offset = 420 }
                        close()
                    } else { withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { offset = 0 } }
                case .cancelled: withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { offset = 0 }
                }
            })
    }
}

enum SwipeBackPhase { case changed, ended, cancelled }

/// Puts the swipe on the sheet's own view in UIKit, beside SwiftUI's gestures rather than under
/// them, so a swipe that starts on a title, a tag or a button still goes back.
private struct SwipeBackHost: UIViewRepresentable {
    let enabled: Bool
    let update: (SwipeBackPhase, CGFloat, CGFloat) -> Void
    func makeUIView(context: Context) -> HostView { HostView() }
    func updateUIView(_ view: HostView, context: Context) {
        view.recognizer.isEnabled = enabled
        view.update = update
    }
    static func dismantleUIView(_ view: HostView, coordinator: ()) {
        view.recognizer.view?.removeGestureRecognizer(view.recognizer)
    }

    final class HostView: UIView {
        let recognizer = RightSwipeRecognizer()
        var update: (SwipeBackPhase, CGFloat, CGFloat) -> Void = { _, _, _ in }
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            recognizer.addTarget(self, action: #selector(changed))
        }
        required init?(coder: NSCoder) { fatalError() }

        /// Attaches to the presented controller's view, so it covers this sheet and nothing over it.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            var current = superview
            while let view = current {
                if let controller = Self.controller(owning: view), controller.presentingViewController != nil {
                    if recognizer.view !== view { recognizer.view?.removeGestureRecognizer(recognizer); view.addGestureRecognizer(recognizer) }
                    return
                }
                current = view.superview
            }
        }

        /// The controller whose view this is. SwiftUI puts responders of its own between the two.
        private static func controller(owning view: UIView) -> UIViewController? {
            var responder = view.next
            while let current = responder, !(current is UIView) {
                if let controller = current as? UIViewController { return controller.view === view ? controller : nil }
                responder = current.next
            }
            return nil
        }

        @objc private func changed() {
            switch recognizer.state {
            case .began, .changed: update(.changed, recognizer.translation, recognizer.velocity)
            case .ended: update(.ended, recognizer.translation, recognizer.velocity)
            case .cancelled, .failed: update(.cancelled, 0, 0)
            default: break
            }
        }
    }
}

/// Recognizes a one-finger swipe that clearly heads right. It gives way to anything under the
/// finger that can still scroll back to the left, and vertical scrolling waits only the few points
/// it takes to tell the directions apart.
final class RightSwipeRecognizer: UIGestureRecognizer {
    private var start: CGPoint = .zero
    private var last: (point: CGPoint, time: TimeInterval) = (.zero, 0)
    private(set) var translation: CGFloat = 0
    private(set) var velocity: CGFloat = 0
    private var blocked = false

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard touches.count == 1, (event.allTouches?.count ?? 1) == 1, let touch = touches.first else { state = .failed; return }
        start = touch.location(in: nil)
        last = (start, touch.timestamp)
        translation = 0; velocity = 0
        blocked = Self.scrollsBack(from: touch.view)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first else { return }
        let point = touch.location(in: nil)
        let dx = point.x - start.x, dy = point.y - start.y
        if state == .possible {
            guard hypot(dx, dy) >= 10 else { return }
            state = !blocked && dx > 0 && abs(dx) > abs(dy) * 1.5 ? .began : .failed
            if state == .failed { return }
        } else {
            state = .changed
        }
        let elapsed = touch.timestamp - last.time
        if elapsed > 0 { velocity = (point.x - last.point.x) / elapsed }
        last = (point, touch.timestamp)
        translation = dx
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        state = state == .began || state == .changed ? .ended : .failed
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = state == .began || state == .changed ? .cancelled : .failed
    }

    /// A button or tag under the finger takes the touch as it lands; a swipe that heads right
    /// afterwards still goes back.
    override func canBePrevented(by preventing: UIGestureRecognizer) -> Bool {
        !(preventing.view?.isDescendant(of: view ?? UIView()) ?? false) || preventing is UIPanGestureRecognizer
    }

    /// Scrolling views below wait to see whether this is a swipe back.
    override func shouldBeRequiredToFail(by other: UIGestureRecognizer) -> Bool {
        other is UIPanGestureRecognizer && other.view is UIScrollView
    }

    /// Whether a view under the finger scrolls sideways and is not at its leading edge.
    private static func scrollsBack(from view: UIView?) -> Bool {
        var current = view
        while let candidate = current {
            if let scroll = candidate as? UIScrollView, scroll.contentSize.width > scroll.bounds.width + 1,
               scroll.contentOffset.x > -scroll.adjustedContentInset.left + 0.5 { return true }
            current = candidate.superview
        }
        return false
    }
}

/// A tap, and a double tap only when one is set. Two taps close together are the double tap; a
/// lone tap acts once the moment for a second one has passed. Timed here: paired tap gestures
/// on the card let the first tap act at once, so the double tap never arrived.
struct ThumbnailTaps: ViewModifier {
    let tap: () -> Void
    let doubleTap: (() -> Void)?
    @State private var waiting: Task<Void, Never>?
    static let interval: Duration = .milliseconds(300)

    func body(content: Content) -> some View {
        content
            .onTapGesture {
                guard let doubleTap else { tap(); return }
                if let first = waiting {
                    first.cancel()
                    waiting = nil
                    doubleTap()
                    return
                }
                waiting = Task { @MainActor in
                    try? await Task.sleep(for: Self.interval)
                    guard !Task.isCancelled else { return }
                    waiting = nil
                    tap()
                }
            }
            .onDisappear { waiting?.cancel(); waiting = nil }
            // Every card opened by a tap answers a pointer the same way (iPad trackpad, Mac).
            .hoverEffect(.highlight)
    }
}

/// Written while the feed lays out its lines, read when the reader closes; never drawn from.
private final class FeedLineAnchors {
    var ids: [Int64: Int64] = [:]
    /// Where each line on screen is, by the work that names it, and the columns they were laid in.
    var frames: [Int64: CGRect] = [:]
    /// The lines on screen. A line laid out only for a moment, as when a trim's layout runs before
    /// the scroll view has moved, gets a frame but never appears, and its frame goes stale.
    var shown: Set<Int64> = []
    /// How far down the list's content each line on screen starts.
    var contents: [Int64: CGFloat] = [:]
    /// How tall each line was when last on screen, kept after it leaves: a trim adds up the room
    /// of the lines it lets go of.
    var heights: [Int64: CGFloat] = [:]
    var columns = 0
    var spacing: CGFloat = 0
    /// The works in the order the lines show them, for the reader to step through.
    var order: [FeedItem] = []
    /// The lines as last laid out.
    var rows: [AuthorRuns.Row] = []
    /// The line at the top of the screen, by the work that names it, where it is and how tall.
    var top: (work: Int64, minY: CGFloat, height: CGFloat)?
    /// The top line as it was when Group Works by Artist was switched, until it is put back.
    var keptTop: (work: Int64, minY: CGFloat, height: CGFloat)?
    /// The line a trim put back, and where on screen it has to be, until it shows there.
    var restoring: (id: Int64, minY: CGFloat, content: CGFloat?, token: Int)?
}

/// Where a feed line is on screen, and how far down the list's content it starts.
struct FeedLineGeometry: Equatable {
    var screen: CGRect
    var content: CGFloat

    /// Moved on screen while staying where it is in the list: the list was scrolled. A line that
    /// moved because something above it changed moved in the list too.
    func scrolled(from old: FeedLineGeometry) -> Bool {
        abs(screen.minY - old.screen.minY) > 0.5 && abs(content - old.content) < 0.5
    }
}

/// Not observed: read by the trim, written as the list starts and stops moving.
private final class FeedScrollState {
    var idle = true
    var trimWaiting = false
    /// The list's own scroll view: a trim moves it by the room it took away (`trim(keeping:)`).
    weak var view: UIScrollView?
}

/// Finds the scroll view the feed is in.
private struct FeedScrollViewFinder: UIViewRepresentable {
    let state: FeedScrollState
    func makeUIView(context: Context) -> Finder { Finder(state: state) }
    func updateUIView(_ view: Finder, context: Context) { view.state = state; view.find() }

    final class Finder: UIView {
        var state: FeedScrollState
        init(state: FeedScrollState) {
            self.state = state
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func didMoveToWindow() { super.didMoveToWindow(); find() }
        func find() {
            var view = superview
            while let current = view, !(current is UIScrollView) { view = current.superview }
            if let scroll = view as? UIScrollView { state.view = scroll }
        }
    }
}

/// Explore's choices under the search field: language and category on the left, sort and columns
/// on the right, in one row when they fit, or with the category on a line of its own under the
/// language when they do not. A layout rather than `ViewThatFits`: the header floats over the list,
/// and `ViewThatFits` made its menus anew each time the feed redrew while it was scrolled, which
/// stalled the list (on the simulator, 11 frames over 16 ms in a 14-second scroll, against 1 without,
/// as in 1.6.0, where the menus scrolled away with the list).
/// The first two views go on the left, the rest on the right.
private struct ExploreFilterLayout: Layout {
    private static let rowSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, arrange(width: bounds.width, subviews: subviews).frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(width proposed: CGFloat?, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        let width = proposed.flatMap { $0.isFinite ? $0 : nil }
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let leading = Array(subviews.indices.prefix(2)), trailing = Array(subviews.indices.dropFirst(2))
        func gap(_ a: Int, _ b: Int) -> CGFloat { subviews[a].spacing.distance(to: subviews[b].spacing, along: .horizontal) }
        func length(_ indices: [Int]) -> CGFloat {
            zip(indices, indices.dropFirst()).reduce(indices.reduce(0) { $0 + sizes[$1].width }) { $0 + gap($1.0, $1.1) }
        }
        let trailingWidth = length(trailing)
        let between = (leading.last.flatMap { last in trailing.first.map { gap(last, $0) } }) ?? 0
        let oneRow = length(leading) + between + trailingWidth
        let available = width ?? oneRow
        var frames = Array(repeating: CGRect.zero, count: subviews.count)
        // Lays a row out from x, centred on its height, and gives that height.
        func row(_ indices: [Int], from x: CGFloat, y: CGFloat, height: CGFloat) {
            var x = x
            for (offset, index) in indices.enumerated() {
                if offset > 0 { x += gap(indices[offset - 1], index) }
                frames[index] = CGRect(x: x, y: y + (height - sizes[index].height) / 2, width: sizes[index].width, height: sizes[index].height)
                x += sizes[index].width
            }
        }
        if oneRow <= available || leading.count < 2 {
            let height = sizes.map(\.height).max() ?? 0
            row(leading, from: 0, y: 0, height: height)
            row(trailing, from: max(0, available - trailingWidth), y: 0, height: height)
            return (CGSize(width: width ?? oneRow, height: height), frames)
        }
        let first = [leading[0]], second = [leading[1]]
        let firstHeight = (first + trailing).map { sizes[$0].height }.max() ?? 0
        row(first, from: 0, y: 0, height: firstHeight)
        row(trailing, from: max(0, available - trailingWidth), y: 0, height: firstHeight)
        let secondHeight = sizes[second[0]].height
        row(second, from: 0, y: firstHeight + Self.rowSpacing, height: secondHeight)
        return (CGSize(width: available, height: firstHeight + Self.rowSpacing + secondHeight), frames)
    }
}

/// Tells whether the list is at rest. Before iOS 18 nothing says so, and the list counts as at rest.
private struct FeedScrollPhase: ViewModifier {
    let changed: (Bool) -> Void
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollPhaseChange { _, phase in changed(phase == .idle) }
        } else { content }
    }
}

private final class GalleryPaginationViewport {
    var footer: CGRect?
    var height: CGFloat = 0
}
private struct GalleryGridCard: View, Equatable {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.artworkCellStyle) private var style
    @Environment(\.isDisplayedAppModeActive) private var modeActive
    @Environment(\.scenePhase) private var scenePhase
    private struct LoadKey: Hashable { let preview: ObjectIdentifier?; let active: Bool }
    let id: Int64
    let isBookmarked: Bool
    /// The website the work is listed from, when a list shows several.
    let site: String?
    /// Whether the card names its website: in a list of several, for works from a website other
    /// than the checked one.
    let marksSite: Bool
    let open: () -> Void
    /// Work information, for a gesture set to show it; opening is the fallback.
    let details: () -> Void
    let bookmark: (NativeGallery?) -> Void
    private let suppliedPreview: GalleryFeedPreview?
    /// What the card's actions read besides its own work, when it can skip laying out again while
    /// that and what it shows stay the same; nil lays it out with every change around it.
    private let actionContext: AnyHashable?

    /// Its actions are closures, which never compare equal: a card that would show the same lays
    /// out again only when its context changes. What it reads from its preview it observes itself.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        MainActor.assumeIsolated {
            guard let context = lhs.actionContext, context == rhs.actionContext else { return false }
            return lhs.id == rhs.id && lhs.isBookmarked == rhs.isBookmarked && lhs.site == rhs.site && lhs.marksSite == rhs.marksSite
                && lhs.suppliedPreview === rhs.suppliedPreview
        }
    }
    @SwiftUI.AppStorage(ThumbnailGesture.doubleTap.key(), store: ReaderPreferences.defaults) private var doubleTapAction = ThumbnailGesture.doubleTap.standard().rawValue
    @State private var preview: GalleryFeedPreview
    private var gallery: NativeGallery? { preview.gallery }
    private var image: UIImage? { preview.displayImage }
    private var isQueued: Bool { env.readingQueue.contains(id) }
    private var queueItem: ReadingQueueItem {
        ReadingQueueItem(gallery: gallery, id: id, title: preview.display?.title, artists: preview.display?.artists,
                         language: preview.display?.language, type: preview.display?.type, site: site ?? (ComicSites.active.isEmpty ? nil : ComicSites.active))
    }
    /// Runs what Settings assigns to the gesture.
    private func perform(_ gesture: ThumbnailGesture) {
        switch gesture.action() {
        case .open: open()
        case .details: details()
        case .bookmark: bookmark(gallery)
        case .upNext:
            if isQueued { env.readingQueue.remove(id); UISelectionFeedbackGenerator().selectionChanged() } else { addToQueue() }
        case .favorite, .folder, .none: break
        }
    }
    private func addToQueue() {
        if env.readingQueue.add(queueItem, cover: image) { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    }
    /// A website's address without its leading `www.` and its last label, short enough for a card.
    static func shortName(_ site: String) -> String {
        var labels = site.lowercased().split(separator: ".").map(String.init)
        if labels.first == "www" { labels.removeFirst() }
        if labels.count > 1 { labels.removeLast() }
        return labels.joined(separator: ".")
    }

    init(id: Int64, preview: GalleryFeedPreview?, isBookmarked: Bool, source: any ContentProviding, images: PageImageStore, site: String? = nil,
         marksSite: Bool = false, actionContext: AnyHashable? = nil, details: (() -> Void)? = nil, open: @escaping () -> Void,
         bookmark: @escaping (NativeGallery?) -> Void) {
        self.id = id
        self.actionContext = actionContext
        self.site = site
        self.marksSite = marksSite
        self.isBookmarked = isBookmarked
        self.suppliedPreview = preview
        self.open = open
        self.details = details ?? open
        self.bookmark = bookmark
        _preview = State(initialValue: preview ?? GalleryFeedPreview(id: id, source: source, images: images))
    }

    var body: some View {
        GalleryCardLayout(title: preview.display?.title ?? L10n.text("Work %@", String(describing: id)), artists: preview.display?.artists ?? "", language: preview.display?.language ?? "", type: preview.display?.type ?? "", pages: preview.display?.pages, tags: preview.display?.tags ?? []) {
            CensorVeiled(image) { image in
                if let image { Image(uiImage: image).resizable().scaledToFill() }
                else { Rectangle().fill(Color.secondary.opacity(0.12)).overlay { Image(systemName: AppMode.manga.icon).foregroundStyle(.secondary) } }
            }
        }
        .environment(\.artworkRowMarked, isQueued)
        .overlay(alignment: .topLeading) {
            // Made only for a card that shows a mark: most cards show none.
            if isBookmarked || (marksSite && site != nil) {
                HStack(spacing: style.inset(4)) {
                    if isBookmarked {
                        Image(systemName: "bookmark.fill").font(.system(size: style.fontSize(14), weight: .semibold))
                            .foregroundStyle(.yellow).padding(style.inset(8)).background(.black.opacity(0.72), in: Circle())
                    }
                    if marksSite, let site {
                        Text(Self.shortName(site)).font(.system(size: style.fontSize(11), weight: .semibold)).lineLimit(1)
                            .foregroundStyle(.white).padding(.horizontal, style.inset(8)).padding(.vertical, style.inset(5))
                            .background(.black.opacity(0.72), in: Capsule())
                    }
                }
                .padding(style.inset(7)).accessibilityHidden(true).allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topTrailing) {
            if isQueued {
                Image(systemName: "text.line.last.and.arrowtriangle.forward").font(.system(size: style.fontSize(12), weight: .semibold))
                    .foregroundStyle(.white).padding(style.inset(8)).background(.black.opacity(0.72), in: Circle())
                    .padding(style.inset(7)).accessibilityHidden(true).allowsHitTesting(false)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.7), value: isQueued)
        .contentShape(Rectangle())
        .modifier(ThumbnailTaps(tap: { perform(.tap) }, doubleTap: ThumbnailAction(rawValue: doubleTapAction) == ThumbnailAction.none ? nil : { perform(.doubleTap) }))
        // Held and let go, the hold's chosen action runs; moved after the hold, the work is carried
        // down to the Up Next panel.
        .workHold(env.readingQueue, item: { queueItem }, cover: { image }, bookmark: { perform(.hold) })
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("content.gallery.\(id)")
        .accessibilityValue(isBookmarked ? L10n.text("Bookmarked") : L10n.text("Not bookmarked"))
        .accessibilityAction { perform(.tap) }
        .accessibilityAction(named: WorkSaveResult.actionTitle(saved: isBookmarked, mode: .comics)) { bookmark(gallery) }
        .accessibilityAction(named: L10n.text(isQueued ? "Remove from Up Next" : "Add to Up Next")) {
            if isQueued { env.readingQueue.remove(id) } else { addToQueue() }
        }
        .onAppear { preview.restoreCachedContent() }
        .task(id: LoadKey(preview: suppliedPreview.map(ObjectIdentifier.init), active: modeActive && scenePhase == .active)) {
            guard modeActive, scenePhase == .active else { return }
            if let suppliedPreview { preview = suppliedPreview }
            await preview.load()
        }
        .onDisappear {
            // Shared previews belong to the loader's bounded viewport window.
            // A lazy cell disappearing must not erase a prepared nearby cover.
            if suppliedPreview == nil { preview.discardDisplayContent() }
        }
    }
}

private struct RemoteGalleryView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.discoveryContext) private var discovery
    let galleryID: Int64
    let source: any ContentProviding
    let images: PageImageStore
    @State private var gallery: NativeGallery?
    @State private var cover: UIImage?
    @State private var coverFinished = false
    @State private var error: String?
    @State private var retry = 0
    /// The connected website the work opened on when the checked one no longer carries it.
    @State private var servedFrom: String?
    var read: (Int64, Int, DiscoveryContext, Bool) -> Void
    var follow: (ContentRoute) -> Void

    private var links: GalleryWorkLinks {
        GalleryWorkLinks(source: source,
            openVersion: { follow(.discoveredGallery($0, discovery)) },
            // A related work wasn't searched for, so it must not count as a match for this search.
            openRelated: { follow(MangaThumbnailOpening.stored().route(for: $0, context: DiscoveryContext(origin: .feed, session: discovery.session))) })
    }

    var body: some View {
        Group {
            if let gallery {
                GalleryWorkInformation(gallery: gallery, images: images, cover: cover, coverFinished: coverFinished,
                    read: { read(galleryID, 1, discovery, true) },
                    selectPage: { read(galleryID, $0 + 1, discovery, false) }, links: links)
            } else if let error { ContentFailureView(message: error) { retry += 1 } }
            else { ProgressView(L10n.text("Loading work details")) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom) {
            if let servedFrom, gallery != nil {
                Label(L10n.text("Opened from %@", servedFrom), systemImage: "arrow.triangle.branch")
                    .font(.footnote.weight(.medium))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .glassCapsule()
                    .padding(.bottom, 8)
                    .accessibilityIdentifier("content.servedFrom")
            }
        }
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
        .toolbar(.visible, for: .navigationBar)
        .navigationTitle(L10n.text("Work Details"))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: retry) {
            error = nil
            do {
                let value = try await source.gallery(galleryID)
                try Task.checkCancellation()
                gallery = value
                servedFrom = (source as? SiteFallbackContent)?.servingSite(for: galleryID)
                try? env.database.fillPageCount(galleryId: galleryID, count: value.displayedPageCount)
                try? env.database.observeTaste(value, context: discovery)
                if let page = value.pages.first {
                    let loaded = try? await images.load(page, galleryID: galleryID, thumbnail: true)
                    try Task.checkCancellation()
                    cover = loaded
                }
                coverFinished = true
            } catch { if !Task.isCancelled { self.error = ContentError.message(error) } }
        }
    }
}

/// Where a work's other languages and related works lead. Offline reading has none.
struct GalleryWorkLinks {
    let source: any ContentProviding
    let openVersion: (Int64) -> Void
    let openRelated: (Int64) -> Void
}

/// Explore, saved works and the viewer use the same work information sections.
/// The viewer omits only the cover and the action that would open another reader.
struct GalleryWorkInformation: View {
    @Environment(\.discoveryContext) private var discovery
    @Environment(AppEnvironment.self) private var env
    let gallery: NativeGallery
    let images: PageImageStore
    var cover: UIImage? = nil
    var coverFinished = true
    var showsCover = true
    var read: (() -> Void)? = nil
    let selectPage: (Int) -> Void
    var search: ((String) -> Void)? = nil
    var links: GalleryWorkLinks? = nil
    @State private var previewsEnabled = false
    @State private var bookmark: ContentBookmark?
    @State private var savedIDs = Set<Int64>()
    @State private var saveFeedback: WorkSaveFeedback?
    /// Room the information is given: in a sheet that is the sheet's width, not the window's.
    @State private var width: CGFloat = 0
    /// Wide enough for the cover and its actions in a column of their own, beside the rest.
    private var splits: Bool { showsCover && width >= Self.splitWidth }
    static let splitWidth: CGFloat = 760

    var body: some View {
        Group {
            if splits { columns } else { single }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .workSaveFeedback($saveFeedback, identifier: "content.toast")
        .appSheet(item: $bookmark) { target in
            AddWorkSheet(initialText: String(target.id)).environment(\.discoveryContext, discovery)
        }
        .task {
            guard links != nil else { return }
            do {
                let observation = ValueObservation.tracking { db in
                    Set(try Int64.fetchAll(db, sql: "SELECT gallery_id FROM works"))
                }
                for try await ids in observation.values(in: env.database.dbWriter) { savedIDs = ids }
            } catch { /* Saved marks are a hint, so a dropped observation keeps the last ones. */ }
        }
    }

    /// Width of the cover column; the rest of the window holds tags, pages and related works.
    private var leadWidth: CGFloat { width >= 1100 ? 420 : 360 }

    private var columns: some View {
        GeometryReader { viewport in
            HStack(alignment: .top, spacing: 0) {
                ScrollView {
                    GalleryInformation(gallery: gallery, cover: cover, coverFinished: coverFinished,
                        showsCover: true, read: read,
                        bookmark: { bookmark = ContentBookmark(id: gallery.id) }, search: search,
                        openVersion: links?.openVersion, savedIDs: savedIDs, parts: .lead,
                        coverHeight: min(viewport.size.height * 0.6, (leadWidth - 40) / 0.72))
                        .padding(20)
                }
                .scrollIndicators(.hidden)
                .frame(width: leadWidth)
                .accessibilityIdentifier("content.detail.lead")
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        GalleryInformation(gallery: gallery, cover: nil, coverFinished: true, showsCover: false, read: read,
                            bookmark: { bookmark = ContentBookmark(id: gallery.id) }, search: search,
                            openVersion: links?.openVersion, savedIDs: savedIDs, parts: .details)
                        if let source = links?.source { WorkExtrasSection(galleryID: gallery.id, source: source) }
                        GalleryDetailPreviews(gallery: gallery, images: images, enabled: previewsEnabled, select: selectPage)
                            .frame(minHeight: previewsEnabled ? nil : viewport.size.height, alignment: .topLeading)
                            // Beside the cover the pages are in view without scrolling, so they load once
                            // their place shows, as they would after a scroll on a phone.
                            .onGeometryChange(for: Bool.self) { geometry in
                                geometry.frame(in: .named("gallery.detailViewport")).minY < viewport.size.height - 44
                            } action: { if $0 { previewsEnabled = true } }
                        if let links, previewsEnabled, gallery.relatedIDs?.isEmpty == false {
                            GalleryRelatedWorks(gallery: gallery, images: images, links: links, savedIDs: savedIDs, feedback: $saveFeedback)
                        }
                        MangaContentControls(gallery: gallery)
                    }.padding(.vertical, 20).padding(.trailing, 20).padding(.leading, 8)
                }
                .coordinateSpace(name: "gallery.detailViewport")
                .accessibilityIdentifier("content.detail.scroll")
            }
        }
    }

    private var single: some View {
        GeometryReader { viewport in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    GalleryInformation(gallery: gallery, cover: cover, coverFinished: coverFinished,
                        showsCover: showsCover, read: read,
                        bookmark: { bookmark = ContentBookmark(id: gallery.id) }, search: search,
                        openVersion: links?.openVersion, savedIDs: savedIDs)
                        .onGeometryChange(for: Bool.self) { geometry in
                            GalleryPreviewLoading.shouldLoad(metadata: geometry.frame(in: .named("gallery.detailViewport")),
                                                             viewportHeight: viewport.size.height)
                        } action: { if $0 { previewsEnabled = true } }
                    if let source = links?.source { WorkExtrasSection(galleryID: gallery.id, source: source) }
                    GalleryDetailPreviews(gallery: gallery, images: images, enabled: previewsEnabled, select: selectPage)
                        .frame(minHeight: previewsEnabled ? nil : viewport.size.height, alignment: .topLeading)
                    if let links, previewsEnabled, gallery.relatedIDs?.isEmpty == false {
                        GalleryRelatedWorks(gallery: gallery, images: images, links: links, savedIDs: savedIDs, feedback: $saveFeedback)
                    }
                    MangaContentControls(gallery: gallery)
                }.padding(20)
            }
            .coordinateSpace(name: "gallery.detailViewport")
            .accessibilityIdentifier("content.detail.scroll")
        }
    }
}

/// Five or so works sit better in a rail than in a grid set for browsing a whole feed.
private struct GalleryRelatedWorks: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.discoveryContext) private var discovery
    @ScaledMetric(relativeTo: .body) private var cardWidth: CGFloat = 132
    let gallery: NativeGallery
    let images: PageImageStore
    let links: GalleryWorkLinks
    let savedIDs: Set<Int64>
    @Binding var feedback: WorkSaveFeedback?
    @State private var ids: [Int64]?

    private var style: ArtworkCellStyle {
        ArtworkCellStyle(width: cardWidth, showsTitle: env.showsMangaTitles, showsArtists: env.showsMangaArtists, showsCategory: env.showsMangaCategories)
    }

    var body: some View {
        let visible = ids?.filter { !env.hiddenMangaGalleryIDs.contains($0) }
        Group {
            if visible?.isEmpty != true {
                VStack(alignment: .leading, spacing: 16) {
                    Divider()
                    Text(L10n.text("Related Works")).font(.headline).padding(.leading, GalleryDetailInset.label)
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 12) {
                            if let visible {
                                ForEach(visible, id: \.self) { id in
                                    GalleryGridCard(id: id, preview: nil, isBookmarked: savedIDs.contains(id), source: links.source, images: images, open: { links.openRelated(id) }) { work in
                                        feedback = .perform(galleryID: id) { try ContentBookmarkAction.toggle(id: id, gallery: work, env: env, images: images, context: discovery) }
                                    }.frame(width: cardWidth)
                                }
                            } else {
                                ForEach(0..<3, id: \.self) { _ in
                                    RoundedRectangle(cornerRadius: style.radius(12), style: .continuous).fill(Color.secondary.opacity(0.12))
                                        .aspectRatio(0.72, contentMode: .fit).frame(width: cardWidth)
                                }.accessibilityHidden(true)
                            }
                        }.scrollTargetLayout()
                    }
                    .scrollIndicators(.hidden).scrollTargetBehavior(.viewAligned)
                    .contentMargins(.horizontal, 20, for: .scrollContent).padding(.horizontal, -20)
                    .environment(\.artworkCellStyle, style)
                    .accessibilityIdentifier("content.detail.related")
                }
            }
        }
        .task(id: gallery.id) {
            let found = await RelatedWorks.load(for: gallery, source: links.source, hidden: env.hiddenMangaGalleryIDs, excluded: env.searchExcludedTags)
            if !Task.isCancelled { ids = found }
        }
    }
}

/// Reading in your own language is usually the point of having versions at all.
private struct GalleryVersionSuggestion: View {
    let version: GalleryVersion
    let open: () -> Void
    var body: some View {
        let color = ArtworkTagCategory.language.color
        Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: "globe")
                Text(L10n.text("View in %@", version.displayName)).font(.subheadline.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.caption.bold()).opacity(0.6)
            }
            .foregroundStyle(color).padding(.horizontal, GalleryDetailInset.text).padding(.vertical, 11)
            // A capsule like the buttons it sits under.
            .background(color.opacity(0.12), in: Capsule())
        }.buttonStyle(.plain).accessibilityIdentifier("content.detail.versionSuggestion")
    }
}

struct ReaderWorkInformationView: View {
    @Environment(\.dismiss) private var dismiss
    let gallery: NativeGallery
    let images: PageImageStore
    @Binding var current: Int
    let search: (String) -> Void
    var links: GalleryWorkLinks? = nil
    var body: some View {
        NavigationStack {
            GalleryWorkInformation(gallery: gallery, images: images, showsCover: false,
                selectPage: { current = $0; dismiss() }, search: search, links: links)
                .navigationTitle(L10n.text("Work Details")).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } } }
        }
        // Like work information over Explore, a swipe to the right closes it.
        .modifier(SheetSwipeBack(enabled: true, close: { dismiss() }))
        .presentationDetents([.large]).presentationDragIndicator(.visible)
    }
}

extension NativeGallery {
    /// Language, kind and page count; a work the website gives no language or kind leaves that part out.
    var headingMetadata: String {
        let pages = String(pages.count)
        guard !language.isEmpty, !type.isEmpty else {
            return ([language, type].filter { !$0.isEmpty } + [L10n.text("%@ pages", pages)]).joined(separator: " · ")
        }
        return L10n.text("%@ · %@ · %@ pages", language, type, pages)
    }
}

private struct GalleryInformation: View {
    let gallery: NativeGallery
    let cover: UIImage?
    let coverFinished: Bool
    let showsCover: Bool
    let read: (() -> Void)?
    let bookmark: () -> Void
    let search: ((String) -> Void)?
    let openVersion: ((Int64) -> Void)?
    let savedIDs: Set<Int64>
    /// Which part to show: all of it, or on a wide window the cover column (`lead`) and the rest (`details`) apart.
    var parts: Parts = .all
    var coverHeight: CGFloat = WorkDetailCover.standardHeight
    enum Parts { case all, lead, details }
    @Environment(AppEnvironment.self) private var env
    private var suggestion: GalleryVersion? {
        gallery.suggestedVersion(for: PreferredWorkLanguage.resolved).flatMap { env.hiddenMangaGalleryIDs.contains($0.id) ? nil : $0 }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if parts != .details {
                if showsCover { WorkDetailCover(image: cover, loading: !coverFinished, height: coverHeight) }
                GalleryDetailHeading(title: gallery.title, metadata: gallery.headingMetadata)
                    .padding(.horizontal, GalleryDetailInset.label)
                VStack(spacing: 11) {
                    GalleryDetailActions(read: read, bookmark: bookmark)
                    if let openVersion, let suggestion {
                        GalleryVersionSuggestion(version: suggestion) { openVersion(suggestion.id) }
                    }
                }
            }
            if parts != .lead {
                GalleryDetailMetadata(gallery: gallery, search: search, openVersion: openVersion, savedIDs: savedIDs)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct GalleryDetailMetadata: View {
    @Environment(AppEnvironment.self) private var env
    let gallery: NativeGallery
    let search: ((String) -> Void)?
    let openVersion: ((Int64) -> Void)?
    let savedIDs: Set<Int64>
    @State private var favoriteArtists = Set<String>()
    @State private var favoriteError: String?
    @State private var savedTagQueries = Set<String>()
    /// Who made the work, what it comes from and who appears in it, each under its own heading
    /// before the language; the descriptive tags follow together, set apart by color.
    static let creditCategories: [ArtworkTagCategory] = [.group, .series, .character]
    static let tagCategories: [ArtworkTagCategory] = [.female, .male, .general, .metadata, .type]
    /// A work with many tags shows this many until "more" is pressed, so the page below stays near.
    static let foldedTags = 16
    private var tagGroups: [ArtworkTagGroup] { ArtworkTagGroup.make(tags: gallery.tags, mode: .comics) }
    private var credits: [ArtworkTagGroup] {
        let groups = tagGroups
        return Self.creditCategories.compactMap { category in groups.first { $0.category == category } }
    }
    private var tags: ArtworkTagGroup {
        let groups = tagGroups
        return .init(category: .general, tags: Self.tagCategories.flatMap { category in groups.first { $0.category == category }?.tags ?? [] })
    }
    private var artists: [String] {
        var seen = Set<String>()
        let tagged = ArtworkTagGroup.make(tags: gallery.tags, mode: .comics).first { $0.category == .artist }?.tags.map { String($0.query.dropFirst("artist:".count)) } ?? []
        return (gallery.artists + tagged).filter { !MangaArtistFavorite.key($0).isEmpty && seen.insert(MangaArtistFavorite.key($0)).inserted }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.text("Artists")).font(.headline).padding(.leading, GalleryDetailInset.label)
                if artists.isEmpty { MetadataPlaceholder() }
                else {
                    FlowLayout(spacing: 6) {
                        ForEach(artists, id: \.self) { name in
                            MangaArtistTag(name: name, favorite: isFavorite(name), search: search,
                                           excluded: excludedQueries.contains(AppEnvironment.excludedTagRule("artist:" + name).lowercased()),
                                           exclude: { exclude("artist:" + name) }) { saveTag(name, kind: .artist) }
                        }
                    }
                }
            }
            ForEach(credits) { group in
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.text(group.category.title)).font(.headline).padding(.leading, GalleryDetailInset.label)
                    ArtworkTagCloud(groups: [group], headingStyle: .hidden,
                        destination: search == nil ? { .query($0.query.replacingOccurrences(of: " ", with: "_")) } : nil,
                        action: { search?($0.query.replacingOccurrences(of: " ", with: "_")) },
                        savedQueries: savedTagQueries,
                        save: { saveTag($0.query, kind: SavedCollectionKind(category: $0.category)) },
                        excludedQueries: excludedQueries, exclude: { exclude($0.query) })
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.text("Language")).font(.headline).padding(.leading, GalleryDetailInset.label)
                if gallery.language.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { MetadataPlaceholder() }
                else if let search {
                    Button { search("language:" + gallery.language.replacingOccurrences(of: " ", with: "_")) } label: { languageTag }
                        .buttonStyle(.plain).accessibilityIdentifier("content.detail.language")
                        .contextMenu { languageMenu }
                } else {
                    NavigationLink(value: ContentRoute.query("language:" + gallery.language)) { languageTag }
                        .buttonStyle(.plain).accessibilityIdentifier("content.detail.language")
                        .contextMenu { languageMenu }
                }
                // Other versions belong with the language, a step below it.
                if let openVersion, !versions.isEmpty {
                    Text(L10n.text("Other Languages")).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 6)
                        .padding(.leading, GalleryDetailInset.label)
                    FlowLayout(spacing: 6) {
                        ForEach(versions) { version in
                            Button { openVersion(version.id) } label: { versionTag(version) }
                                .buttonStyle(.plain)
                                .accessibilityLabel(L10n.text("Open the %@ version", version.displayName))
                                .accessibilityValue(savedIDs.contains(version.id) ? L10n.text("Bookmarked") : L10n.text("Not bookmarked"))
                                .accessibilityIdentifier("content.detail.version.\(version.id)")
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                SettingsHelpLabel("Tags", help: "Hold an artist or tag to add it to your favorites, copy it or leave it out of searches.").font(.headline)
                    .padding(.leading, GalleryDetailInset.label)
                ArtworkTagCloud(groups: [tags], headingStyle: .hidden,
                    destination: search == nil ? { .query($0.query.replacingOccurrences(of: " ", with: "_")) } : nil,
                    action: { search?($0.query.replacingOccurrences(of: " ", with: "_")) },
                    savedQueries: savedTagQueries,
                    save: { saveTag($0.query, kind: SavedCollectionKind(category: $0.category)) },
                    excludedQueries: excludedQueries, exclude: { exclude($0.query) }, collapsesAfter: Self.foldedTags)
                    .id(gallery.id)
            }
            // Who put the work up, where the website says so. Searches for it differ from site to site, so it copies like the number.
            if let uploader = gallery.uploader?.trimmingCharacters(in: .whitespacesAndNewlines), !uploader.isEmpty {
                GalleryCopyValue(title: "Uploader", value: uploader, identifier: "content.detail.uploader")
            }
            GalleryWorkNumber(number: gallery.id)
        }.frame(maxWidth: .infinity, alignment: .leading)
        .task { reloadSavedTags() }
        .alert(L10n.text("Unable to Save"), isPresented: Binding(get: { favoriteError != nil }, set: { if !$0 { favoriteError = nil } })) {
            Button(L10n.text("Done"), role: .cancel) { favoriteError = nil }
        } message: { Text(favoriteError ?? "") }
    }
    private var versions: [GalleryVersion] {
        gallery.otherVersions(preferring: L10n.contentLanguage).filter { !env.hiddenMangaGalleryIDs.contains($0.id) }
    }
    /// The chevron sets these apart from the language above, which searches instead of opening a work.
    private func versionTag(_ version: GalleryVersion) -> some View {
        HStack(spacing: 4) {
            if savedIDs.contains(version.id) { Image(systemName: "bookmark.fill").font(.caption).foregroundStyle(.yellow) }
            Text(version.displayName)
            Image(systemName: "chevron.right").font(.caption2.bold()).opacity(0.6)
        }.foregroundStyle(ArtworkTagCategory.language.color).modifier(ArtworkTagPill(color: ArtworkTagCategory.language.color))
    }
    private var languageSaved: Bool { savedTagQueries.contains(SavedCollectionKind.language.query(gallery.language, manga: true)) }
    private var languageMenu: some View {
        ArtworkTagMenu(copy: AppEnvironment.excludedTagRule("language:" + gallery.language), saved: languageSaved) { saveTag(gallery.language, kind: .language) }
    }
    /// Default Excluded Tags as the tags' menus compare them: lowercased, without a minus sign.
    private var excludedQueries: Set<String> {
        Set(env.defaultExcludedTags.split(whereSeparator: \.isWhitespace).map { term in
            let term = term.lowercased()
            return term.hasPrefix("-") ? String(term.dropFirst()) : term
        })
    }
    private func exclude(_ tag: String) {
        SavedTagFeedback.notifyExcluded(env.toggleExcludedMangaTag(tag))
    }
    private var languageTag: some View {
        HStack(spacing: 4) {
            if languageSaved { SavedTagStar(font: .body) }
            Text(gallery.language)
        }.foregroundStyle(ArtworkTagCategory.language.color).modifier(ArtworkTagPill(color: ArtworkTagCategory.language.color))
            .modifier(SavedTagResponse(saved: languageSaved))
    }
    private func isFavorite(_ name: String) -> Bool {
        favoriteArtists.contains { MangaArtistFavorite.key($0) == MangaArtistFavorite.key(name) }
    }
    private func reloadSavedTags() {
        let values = (try? env.database.listArtists()) ?? []
        favoriteArtists = Set(values.filter { $0.kind == 0 }.map(\.name))
        savedTagQueries = Set(values.compactMap { value in
            SavedCollectionKind.allCases.first { $0.mangaKind == value.kind }?.query(value.name, manga: true)
        })
    }
    private func saveTag(_ name: String, kind: SavedCollectionKind) {
        do {
            let saved = try env.database.toggleCollectionTag(name, kind: kind)
            reloadSavedTags(); SavedTagFeedback.notify(saved: saved)
        }
        catch { favoriteError = error.localizedDescription }
    }

}

enum MangaArtistFavorite {
    static func toggle(_ name: String, in database: AppDatabase) throws -> Set<String> {
        let artists = Set(try database.listArtists().filter { $0.kind == 0 }.map(\.name))
        let matching = artists.filter { key($0) == key(name) }
        if matching.isEmpty { _ = try database.addFavoriteArtist(name: name) }
        else { for artist in matching { try database.removeFavoriteArtist(name: artist, kind: 0) } }
        return Set(try database.listArtists().filter { $0.kind == 0 }.map(\.name))
    }
    static func key(_ name: String) -> String {
        SavedCollectionKind.identity(name)
    }
}

struct MetadataPlaceholder: View {
    @ScaledMetric(relativeTo: .body) private var lineHeight = 22
    var body: some View {
        Color.clear.frame(width: lineHeight, height: lineHeight).accessibilityHidden(true)
    }
}

struct GalleryWorkNumber: View {
    let number: Int64
    var body: some View {
        GalleryCopyValue(title: "Number", value: String(number), identifier: "content.detail.workNumber")
    }
}

/// A value under its own heading that copies itself when tapped or held, such as the work's number or its uploader.
struct GalleryCopyValue: View {
    let title: String
    let value: String
    let identifier: String
    var color = ArtworkTagCategory.general.color
    @State private var copied = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L10n.text(title)).font(.headline).padding(.leading, GalleryDetailInset.label)
            HStack {
                Button(action: copy) {
                    Text(value).foregroundStyle(color)
                        .modifier(ArtworkTagPill(color: color))
                }.buttonStyle(.plain)
                    .highPriorityGesture(LongPressGesture(minimumDuration: 0.55).onEnded { _ in copy() })
                    .accessibilityIdentifier(identifier)
                    .accessibilityHint(L10n.text("Hold to copy"))
                    .accessibilityAction(named: L10n.text("Copy"), copy)
                if copied { Label(L10n.text("Copied"), systemImage: "checkmark").font(.caption).foregroundStyle(.secondary) }
            }

        }
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(2)); copied = false } catch {}
        }
    }
    private func copy() {
        UIPasteboard.general.string = value; copied = true
        WorkSaveFeedback.haptic(.added(.comics))
    }
}

private struct MangaArtistTag: View {
    let name: String
    let favorite: Bool
    let search: ((String) -> Void)?
    let excluded: Bool
    let exclude: () -> Void
    let saveFavorite: () -> Void
    @ScaledMetric(relativeTo: .body) private var starRoom: CGFloat = 26
    var body: some View {
        link
            .buttonStyle(.plain)
            .layoutValue(key: FlowReservedWidth.self, value: favorite ? 0 : starRoom)
            .contextMenu {
                ArtworkTagMenu(copy: AppEnvironment.excludedTagRule("artist:" + name), saved: favorite,
                               saveTitle: "Add to Artists", removeTitle: "Remove from Artists", save: saveFavorite,
                               excluded: excluded, exclude: exclude)
            }
            .accessibilityValue(L10n.text(favorite ? "Favorite Artist" : "Not a Favorite Artist"))
            .accessibilityAction(named: L10n.text(favorite ? "Remove from Artists" : "Add to Artists"), saveFavorite)
            .accessibilityIdentifier("content.detail.artist." + name)
    }
    @ViewBuilder private var link: some View {
        if let search {
            Button { search("artist:" + name.replacingOccurrences(of: " ", with: "_")) } label: { tag }
        } else { NavigationLink(value: ContentRoute.artist(name)) { tag } }
    }
    private var tag: some View {
        HStack(spacing: 4) {
            if favorite { SavedTagStar(font: .body) }
            Text(name.replacingOccurrences(of: "_", with: " "))
        }.foregroundStyle(ArtworkTagCategory.artist.color)
            .modifier(ArtworkTagPill(color: ArtworkTagCategory.artist.color))
            .modifier(SavedTagResponse(saved: favorite))
    }
}

/// With list titles translated, the translation shows first and a tap shows the original (a tap again,
/// the translation); the full title is then in the button's menu. Without one, a tap shows the full title.
struct GalleryDetailHeading: View {
    let title: String
    let metadata: String
    @State private var showTitle = false
    @State private var showsOriginal = false
    @State private var titleState = FeedTitleState()
    @Environment(\.feedTitleTarget) private var titleTarget
    private var translated: String? {
        let text = titleState.shown(title, target: titleTarget)
        return text == title ? nil : text
    }
    private var shown: String { showsOriginal ? title : translated ?? title }
    var body: some View {
        ZStack(alignment: .topLeading) {
            // Reserve the same total height while keeping metadata immediately
            // below the actual title, including when it occupies just one line.
            VStack(alignment: .leading, spacing: 0) {
                Text(shown).font(.title2.bold()).lineLimit(2, reservesSpace: true)
                Text(metadata).font(.subheadline)
            }.hidden().accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    if translated != nil { showsOriginal.toggle() } else { showTitle = true }
                } label: {
                    Text(shown).font(.title2.bold()).lineLimit(2).truncationMode(.tail)
                        .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.plain).accessibilityIdentifier("content.detail.title")
                    .accessibilityHint(L10n.text(translated == nil ? "Show Full Title" : showsOriginal ? "Show Translated Title" : "Show Original Title"))
                    .contextMenu {
                        if translated != nil {
                            Button(L10n.text("Show Full Title"), systemImage: "text.alignleft") { showTitle = true }
                        }
                    }
                Text(metadata).font(.subheadline).foregroundStyle(.secondary)
                    .accessibilityIdentifier("content.detail.metadata")
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
        .appSheet(isPresented: $showTitle) { GalleryFullTitle(title: title, translation: translated) }
        .onChange(of: title) { _, _ in showsOriginal = false }
        .task(id: FeedTitleState.id(title, target: titleTarget)) {
            if let loaded = await FeedTitleState.load(title, target: titleTarget) { titleState = loaded }
        }
    }
}

private struct GalleryFullTitle: View {
    let title: String
    var translation: String? = nil
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(title).font(.title2.bold()).textSelection(.enabled)
                    // The translation under the original, as the details showed it.
                    if let translation { Text(translation).font(.title3).foregroundStyle(.secondary).textSelection(.enabled) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }
                .navigationTitle(L10n.text("Title")).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } } }
        }.presentationDetents([.medium, .large])
    }
}

private struct GalleryDetailActions: View {
    let read: (() -> Void)?
    let bookmark: () -> Void
    @ScaledMetric(relativeTo: .headline) private var fontSize = 19.5
    var body: some View {
        VStack(spacing: 11) {
            if let read { GalleryActionHeight {
                Button(action: read) {
                    Label(L10n.text("Read"), systemImage: AppMode.manga.icon).font(.system(size: fontSize, weight: .bold)).imageScale(.medium)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(.vertical, 8)
                }.buttonStyle(.borderedProminent).accessibilityIdentifier("content.read")
            } }
            GalleryActionHeight {
                Button(action: bookmark) {
                    Label(L10n.text("Save to Library"), systemImage: "bookmark").font(.system(size: fontSize, weight: .bold)).imageScale(.medium)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(.vertical, 8)
                }.buttonStyle(.bordered).accessibilityIdentifier("content.bookmark")
            }
        }
    }
}

/// Scale each system button's natural height, including its style and text size.
struct GalleryActionHeight: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let button = subviews.first else { return .zero }
        let size = button.sizeThatFits(.init(width: proposal.width, height: nil))
        return CGSize(width: size.width, height: size.height * 1.25)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: .init(bounds.size))
    }
}

/// Drawn as the image viewer's Details list draws its Content Controls section, an inset grouped
/// list: the work information is a scroll view, so the list's look is drawn here.
private struct MangaContentControls: View {
    let gallery: NativeGallery
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    /// An inset grouped list's row: icons in a column, titles after it.
    private static let iconColumn = GalleryDetailInset.iconColumn
    private func row(_ title: String, icon: String, color: Color = .accentColor, chevron: Bool = false) -> some View {
        HStack(spacing: 0) {
            Image(systemName: icon).foregroundStyle(Color.accentColor).frame(width: Self.iconColumn)
            Text(title).foregroundStyle(color).multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            if chevron {
                Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(Color(uiColor: .tertiaryLabel))
            }
        }
        .padding(.trailing, GalleryDetailInset.text).frame(minHeight: GalleryDetailInset.rowHeight).contentShape(Rectangle())
    }
    private var divider: some View { Divider().padding(.leading, Self.iconColumn).padding(.trailing, GalleryDetailInset.text) }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.text("Content Controls")).foregroundStyle(.secondary).padding(.horizontal, GalleryDetailInset.text)
            VStack(spacing: 0) {
                if !LocalFolders.isWorkID(gallery.id), let page = URL(string: MangaUrls.galleryUrl(for: gallery.id)) {
                    NavigationLink { ContentReportView(page: page) } label: {
                        row(L10n.text("Report Content"), icon: "flag", color: .primary, chevron: true)
                    }.accessibilityIdentifier("content.report")
                    divider
                }
                Button {
                    env.setMangaGalleryHidden(gallery.id, hidden: !env.hiddenMangaGalleryIDs.contains(gallery.id))
                    dismiss()
                } label: {
                    row(L10n.text(env.hiddenMangaGalleryIDs.contains(gallery.id) ? "Show This Work" : "Hide This Work"), icon: "eye.slash")
                }.accessibilityIdentifier("content.hideWork")
                if !gallery.artists.isEmpty {
                    divider
                    Menu {
                        ForEach(gallery.artists, id: \.self) { artist in
                            Button(artist) { env.blockMangaArtist(artist); dismiss() }
                        }
                    } label: {
                        row(L10n.text("Block Artist"), icon: "person.crop.circle.badge.xmark")
                    }.accessibilityIdentifier("content.blockArtist")
                }
            }.buttonStyle(.plain)
                .background(Color(uiColor: .secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: GalleryDetailInset.boxRadius, style: .continuous))
        }.accessibilityIdentifier("content.controls")
    }
}

/// One observable cover per card: prefetch and visible cells share the same request and updates.
@MainActor @Observable
final class GalleryFeedPreview {
    struct Display: Equatable {
        let title: String
        let artists: String
        let language: String
        let type: String
        let pages: Int?
        /// Each artist on their own, for telling works by one artist apart.
        let artistNames: [String]
        let tags: [String]
        init(_ gallery: NativeGallery) {
            title = gallery.title
            artistNames = gallery.artists
            tags = gallery.tags
            artists = gallery.artists.joined(separator: ", ")
            language = gallery.language
            type = gallery.type
            pages = gallery.displayedPageCount
        }
    }
    let id: Int64
    private(set) var gallery: NativeGallery?
    private(set) var image: UIImage?
    private(set) var display: Display?
    @ObservationIgnored private let source: any ContentProviding
    @ObservationIgnored private let images: PageImageStore
    @ObservationIgnored private var request: Task<Void, Never>?
    @ObservationIgnored private var requestID = UUID()
    @ObservationIgnored private var waiters = Set<UUID>()
    @ObservationIgnored private var cancelled = false
    @ObservationIgnored private var coverHash: String?

    init(id: Int64, source: any ContentProviding, images: PageImageStore) {
        self.id = id
        self.source = source
        self.images = images
        gallery = source.cachedPreview(id)
        display = gallery.map(Display.init)
        artistNames = display?.artistNames
        coverHash = gallery?.pages.first?.hash
        image = gallery?.pages.first.flatMap { images.cachedImage(hash: $0.hash, thumbnail: true) }
    }

    /// The work's artists, as `display` has them, read without observing: the feed lays its lines
    /// out again only when an arrival changes them (`GalleryFeedLoader.artistsArrived`), not for
    /// every work's details.
    @ObservationIgnored private(set) var artistNames: [String]?
    /// Called when the artists become known or change.
    @ObservationIgnored var artistsArrived: (() -> Void)?

    var displayImage: UIImage? {
        guard !cancelled else { return nil }
        return image ?? coverHash.flatMap { images.cachedImage(hash: $0, thumbnail: true) }
    }

    /// Reappearing rows can display an already decoded cover before an async
    /// task runs. Text layout survives even when both bounded caches evict it.
    func restoreCachedContent() {
        guard !cancelled else { return }
        if gallery == nil, let cached = source.cachedPreview(id) { setGallery(cached) }
        if image == nil, let coverHash { image = images.cachedImage(hash: coverHash, thumbnail: true) }
    }

    private func setGallery(_ gallery: NativeGallery) {
        self.gallery = gallery
        let display = Display(gallery)
        if self.display != display {
            self.display = display
            if artistNames != display.artistNames { artistNames = display.artistNames; artistsArrived?() }
        }
        coverHash = gallery.pages.first?.hash
    }

    func load() async {
        guard !cancelled, !Task.isCancelled else { return }
        restoreCachedContent()
        guard image == nil || gallery == nil else { return }
        let waiter = UUID()
        waiters.insert(waiter)
        let request = request ?? makeRequest()
        await withTaskCancellationHandler {
            defer { release(waiter) }
            await request.value
        } onCancel: {
            Task { @MainActor [weak self] in self?.release(waiter) }
        }
    }

    private func makeRequest() -> Task<Void, Never> {
        let token = UUID()
        requestID = token
        let request = Task { [weak self] in
            guard let self else { return }
            defer { if self.requestID == token { self.request = nil } }
            do {
                let gallery: NativeGallery
                if let cached = self.gallery { gallery = cached }
                else { gallery = try await source.preview(id) }
                try Task.checkCancellation()
                self.setGallery(gallery)
                if let page = gallery.pages.first {
                    let image = try await images.load(page, galleryID: id, thumbnail: true)
                    try Task.checkCancellation()
                    self.image = image
                }
            } catch { /* Keep metadata usable when a cover fails; detail provides an explicit retry. */ }
        }
        self.request = request
        return request
    }

    private func release(_ waiter: UUID) {
        guard waiters.remove(waiter) != nil else { return }
        // A visible cell and speculative lookahead can share a request. Stop it
        // only after both have left, including when SwiftUI cancels a lazy cell.
        if waiters.isEmpty { pause() }
    }

    func pause() {
        request?.cancel(); request = nil; requestID = UUID()
        waiters.removeAll()
    }

    func discardDisplayContent() {
        pause()
        // Release heavy content, but keep the small text projection so a row
        // above the viewport never collapses and grows when scrolling back.
        image = nil
        gallery = nil
    }

    func cancel() { cancelled = true; pause() }
}

/// Pagination completes as soon as IDs arrive. Cover prefetch never holds up the next page.
@MainActor @Observable
final class GalleryFeedLoader {
    private let source: any ContentProviding
    private let images: PageImageStore?
    private let startup: LaunchFeedWarmup?
    private var task: Task<Void, Never>?
    private(set) var previews: [FeedItem: GalleryFeedPreview] = [:]
    private struct CoverFlight { let token: UUID; let task: Task<Void, Never> }
    @ObservationIgnored private var prefetchTasks: [FeedItem: CoverFlight] = [:]
    @ObservationIgnored private var prefetchQueue: [FeedItem] = []
    @ObservationIgnored private var prefetchWindow: [FeedItem] = []
    @ObservationIgnored private var previousCoverIndex: Int?
    @ObservationIgnored private var retainedCoverIDs = Set<FeedItem>()
    @ObservationIgnored private var suspended = false
    /// The websites a combined list shows; nil while it shows the checked one.
    @ObservationIgnored private(set) var combinedSites: [String]?
    @ObservationIgnored private let combined: CombinedCatalog
    private var generation = UUID()
    /// Not observed: only the page jump prompt reads it, through `lastLoadedPage`, when it opens.
    @ObservationIgnored private var nextOffset = 0
    private var currentQuery: GalleryQuery?
    private var currentSite: String?
    private var lastReset = true
    /// Works a page, as the list asks the website for them.
    static let pageSize = 24
    /// The page the list starts on: 1, or the page a jump went to.
    private(set) var firstPage = 1
    /// Whether works of `firstPage` before the first one shown were let go of (see `trimLeading`).
    private(set) var startsMidPage = false
    /// A long list keeps this many works at most. Every work kept costs each update of the list,
    /// so a list scrolled through tens of thousands of works stalled the scroll; beyond this the
    /// works at the top are let go of a stretch at a time, and the list starts on a later page.
    static var keptWorks = 480
    /// The works a trim leaves above the screen, to scroll back through.
    static var keptAbove: Int { keptWorks / 2 }
    /// Where each loaded page starts in `items`, and its offset in the website's list.
    @ObservationIgnored private var pageStarts: [(index: Int, offset: Int)] = []
    /// Whether the list can go straight to a page, and how far.
    private(set) var pageJump: PageJump = .unavailable
    /// The last page shown so far.
    var lastLoadedPage: Int { max(firstPage, PageJump.page(offset: nextOffset - 1, pageSize: Self.pageSize)) }
    private(set) var items: [FeedItem] = []
    var ids: [Int64] { items.map(\.id) }
    private(set) var didLoad = false
    private(set) var loading = false
    private(set) var hasMore = false
    private(set) var error: String?

    init(source: any ContentProviding, images: PageImageStore? = nil, startup: LaunchFeedWarmup? = nil, combined: CombinedCatalog = CombinedCatalog()) {
        self.source = source
        self.images = images
        self.startup = startup
        self.combined = combined
    }

    private static var siteImages: [String: PageImageStore] = [:]

    /// The preview of a number in a list of one website, where a number names one work.
    func preview(_ id: Int64) -> GalleryFeedPreview? { previews.first { $0.key.id == id }?.value }

    /// The reader of a work's website: in a combined list, that website's own.
    func source(for item: FeedItem) -> any ContentProviding { combinedSites == nil ? source : ComicSource.for(item.site) }

    func images(for item: FeedItem) -> PageImageStore? {
        guard combinedSites != nil, images != nil else { return images }
        if let store = Self.siteImages[item.site] { return store }
        let store = PageImageStore(source: ComicSource.for(item.site))
        Self.siteImages[item.site] = store
        return store
    }

    /// Only the rows near the viewport merit speculation. Never drain a whole
    /// page of full gallery documents and covers just because its IDs arrived.
    func prioritizeCovers(startingAt index: Int, count: Int, columns: Int = 1) {
        guard !suspended, items.indices.contains(index), count > 0 else { return }
        let returning = previousCoverIndex.map { index < $0 } ?? false
        previousCoverIndex = index
        retainCovers(around: index, in: items)
        let end = index + min(returning ? max(1, min(columns, count)) : count, items.count - index)
        let start = returning ? max(0, end - count) : index
        prefetchWindow = returning ? Array(items[start..<end].reversed()) : Array(items[start..<end])
        for id in prefetchWindow { previews[id]?.restoreCachedContent() }
        let priority = Set(prefetchWindow)
        for (id, flight) in prefetchTasks where !priority.contains(id) { flight.task.cancel() }
        prefetchQueue = prefetchWindow.filter { previews[$0]?.image == nil && previews[$0] != nil }
        startPrefetch()
    }

    private func retainCovers(around index: Int, in items: [FeedItem]) {
        // Keep a bounded neighborhood above and below the viewport, independent
        // of the pagination cursor or current scroll direction.
        let start = min(max(0, index - 36), max(0, items.count - 72))
        let end = min(items.count, start + 72)
        let retained = Set(items[start..<end])
        for id in retainedCoverIDs.subtracting(retained) { previews[id]?.discardDisplayContent() }
        retainedCoverIDs = retained
    }

    private func startPrefetch() {
        guard !suspended, CoverQueuePolicy.allowsBackfill else { return }
        while prefetchTasks.count < 2,
              let index = prefetchQueue.firstIndex(where: { prefetchTasks[$0] == nil }) {
            let id = prefetchQueue.remove(at: index)
            guard let preview = previews[id], preview.image == nil else { continue }
            let token = UUID()
            let task = Task(priority: .utility) { [weak self] in
                await preview.load()
                guard let self, self.prefetchTasks[id]?.token == token else { return }
                self.prefetchTasks.removeValue(forKey: id)
                self.startPrefetch()
            }
            prefetchTasks[id] = CoverFlight(token: token, task: task)
        }
    }

    private func stopPrefetch(cancelCovers: Bool) {
        // Canceled work retains its slot until it actually finishes.
        for flight in prefetchTasks.values { flight.task.cancel() }
        prefetchQueue.removeAll()
        if cancelCovers { for preview in previews.values { preview.cancel() } }
    }

    /// `combinedSites` lists those websites together instead of the checked one. Without
    /// either it or `site`, the list goes on as it is.
    /// `startPage` opens the list on that page with the one request its page takes; a changed
    /// search or website starts from page 1, a refresh stays on the page it started on.
    @discardableResult func load(_ query: GalleryQuery, reset: Bool, useLaunchPage: Bool = false, site: String? = nil, combinedSites: [String]? = nil, startPage: Int? = nil) -> Task<Void, Never> {
        guard !suspended else { return Task {} }
        let combinedSites = (combinedSites == nil && site == nil ? self.combinedSites : combinedSites).flatMap { $0.count > 1 ? $0 : nil }
        let site = combinedSites.map { "*" + $0.joined(separator: ",") } ?? site ?? currentSite ?? MangaUrls.configuredHost
        if !reset, loading, currentQuery == query, let task { return task }
        task?.cancel()
        let changedQuery = currentQuery != query || currentSite != site
        if changedQuery {
            stopPrefetch(cancelCovers: true)
            prefetchWindow.removeAll()
            previousCoverIndex = nil
            retainedCoverIDs.removeAll(); keptAsCards.removeAll()
            items = []; nextOffset = 0; hasMore = false; previews.removeAll(); didLoad = false
            if startPage == nil { firstPage = 1; startsMidPage = false }
        }
        if let startPage {
            // A jump replaces what the list shows with the page it went to.
            if !changedQuery {
                stopPrefetch(cancelCovers: true)
                prefetchWindow.removeAll(); previousCoverIndex = nil; retainedCoverIDs.removeAll(); keptAsCards.removeAll()
                items = []; previews.removeAll(); hasMore = false
            }
            firstPage = max(1, startPage)
            startsMidPage = false
            nextOffset = PageJump.offset(page: firstPage, pageSize: Self.pageSize)
        }
        currentQuery = query
        currentSite = site
        self.combinedSites = combinedSites
        let reset = reset || changedQuery
        lastReset = reset
        let token = UUID()
        generation = token
        if !loading { loading = true }
        if error != nil { error = nil }
        let offset = reset ? PageJump.offset(page: firstPage, pageSize: Self.pageSize) : nextOffset
        let source = source
        let startup = combinedSites == nil && firstPage == 1 ? startup : nil
        let pageSize = Self.pageSize
        let combined = combined
        let request = Task { [weak self] in
            do {
                let batch: CombinedBatch
                // Several websites merged into one list have no shared page numbers.
                var jump = PageJump.unavailable
                if let combinedSites {
                    batch = try await combined.list(query, sites: combinedSites, offset: offset, count: pageSize)
                } else {
                    let single: GalleryBatch
                    if reset, useLaunchPage, let startup {
                        single = try await startup.mangaPage(query: query, site: site, initialConsumer: true)
                    } else {
                        if reset, let startup { await startup.invalidateManga(query: query, site: site) }
                        try Task.checkCancellation()
                        single = try await source.list(query, offset: offset, count: pageSize)
                    }
                    batch = CombinedBatch(items: single.ids.map { FeedItem(id: $0, site: site) }, hasMore: single.hasMore)
                    if reset { jump = await source.pageJump(for: query, pageSize: pageSize).limited(toTotal: single.total, pageSize: pageSize) }
                }
                try Task.checkCancellation()
                guard let self, self.generation == token else { return }
                var seen = Set(reset ? [] : self.items)
                let incoming = batch.items.filter { seen.insert($0).inserted }
                let updated = (reset ? [] : self.items) + incoming
                if reset { self.stopPrefetch(cancelCovers: false) }
                // Keep identities/text for loaded rows and decoded covers near
                // the viewport, rather than only near the pagination cursor.
                if reset { self.previews = [:]; self.retainedCoverIDs.removeAll(); self.previousCoverIndex = nil; self.keptAsCards.removeAll() }
                self.retainCovers(around: self.previousCoverIndex ?? max(0, updated.count - 1), in: updated)
                if self.images != nil {
                    for item in incoming {
                        if let images = self.images(for: item) {
                            let preview = GalleryFeedPreview(id: item.id, source: self.source(for: item), images: images)
                            preview.artistsArrived = { [weak self] in self?.artistsArrived?() }
                            self.previews[item] = preview
                        }
                    }
                }
                if reset { self.pageStarts = [(0, offset)]; self.startsMidPage = false }
                else { self.pageStarts.append((self.items.count, offset)) }
                self.items = updated
                if !self.didLoad { self.didLoad = true }
                if reset { self.pageJump = jump }
                if reset && useLaunchPage { startup?.didPublishManga(query: query, site: site) }
                self.nextOffset = offset + batch.items.count
                let hasMore = batch.hasMore && !batch.items.isEmpty && (reset || !incoming.isEmpty)
                if self.hasMore != hasMore { self.hasMore = hasMore }
                self.prefetchQueue = self.prefetchQueue.filter { self.retainedCoverIDs.contains($0) }
                self.startPrefetch()
            } catch {
                if !Task.isCancelled, let self, self.generation == token { self.error = ContentError.message(error) }
            }
            if let self, self.generation == token { self.loading = false }
        }
        task = request
        return request
    }

    /// Works shown as cards in a row the list has been scrolled with. A work's artists are often
    /// known only after its row is on screen; pulling it into an artist's run then changed the rows
    /// on and above the screen while it was scrolled, so it stays a card (`AuthorRuns.artists`).
    /// Not observed: the list's next layout reads it. A new list starts without any.
    @ObservationIgnored private(set) var keptAsCards = Set<FeedItem>()

    /// Called when a work's artists arrive, which may change the list's author runs.
    @ObservationIgnored var artistsArrived: (() -> Void)?

    func keepAsCards(_ works: [FeedItem]) {
        keptAsCards.formUnion(works)
    }

    /// Whether the list has grown past what it keeps and can start on a later page instead: only
    /// a list of one website whose pages can be gone to, so the works let go of stay reachable.
    var canTrim: Bool { combinedSites == nil && pageJump.isAvailable && !loading && items.count > Self.keptWorks }

    /// The page "Previous Page" goes to: the start of the first page, when part of it was let go of.
    var previousPage: Int { startsMidPage ? firstPage : firstPage - 1 }

    /// Lets go of the first `count` works. The list then starts on the page of the first work left.
    func trimLeading(_ count: Int) {
        guard count > 0, count < items.count, let page = pageStarts.lastIndex(where: { $0.index <= count }) else { return }
        let removed = items[..<count]
        var kept = previews
        for item in removed {
            prefetchTasks[item]?.task.cancel()
            kept.removeValue(forKey: item)?.cancel()
        }
        let start = pageStarts[page]
        startsMidPage = start.index < count
        firstPage = PageJump.page(offset: start.offset, pageSize: Self.pageSize)
        pageStarts = [(0, start.offset)] + pageStarts[(page + 1)...].map { ($0.index - count, $0.offset) }
        let dropped = Set(removed)
        retainedCoverIDs.subtract(dropped)
        keptAsCards.subtract(dropped)
        prefetchWindow.removeAll { dropped.contains($0) }
        prefetchQueue.removeAll { dropped.contains($0) }
        previousCoverIndex = previousCoverIndex.map { max(0, $0 - count) }
        previews = kept
        items.removeFirst(count)
    }

    @discardableResult func retry(_ query: GalleryQuery) -> Task<Void, Never> { load(query, reset: lastReset, combinedSites: combinedSites) }

    /// Hidden tabs keep their results, but stop downloading and decoding covers.
    func suspend() {
        suspended = true
        task?.cancel(); generation = UUID(); loading = false
        stopPrefetch(cancelCovers: false)
        for preview in previews.values { preview.pause() }
    }

    func resume() {
        guard suspended else { return }
        suspended = false
        // Restore the small viewport window, never all retained pages.
        prefetchQueue = prefetchWindow.filter { previews[$0] != nil && previews[$0]?.image == nil }
        startPrefetch()
    }

    func cancel() {
        task?.cancel(); generation = UUID(); loading = false
        stopPrefetch(cancelCovers: true)
    }
}

/// How Explore's main feed opens (cloud-translation.md, Explore default). While Claude AI Translation is on, everyone
/// opens on Recommended and Popular (each website's best popular list), so translations made for one reader serve the
/// next; with it off, the feed opens on the language and sort the reader last chose there (Popular until they choose).
/// The launch warmup asks for the same. A stored sort this version does not know opens on Popular.
enum ExploreOpening {
    static let languageKey = "explore.mainLanguage"
    static let sortKey = "explore.mainSort"

    static func current(defaults: UserDefaults = ReaderPreferences.defaults,
                        cloudTranslation: Bool = CloudTranslationSwitch.isOn) -> (language: String, sort: GallerySort) {
        guard !cloudTranslation else { return (GalleryQuery.recommended, .popular) }
        return (defaults.string(forKey: languageKey) ?? GalleryQuery.recommended,
                defaults.string(forKey: sortKey).flatMap(GallerySort.init(rawValue:)) ?? .popular)
    }

    /// The reader's last choices in the main feed, kept whether or not they open it yet.
    static var language: String {
        get { ReaderPreferences.defaults.string(forKey: languageKey) ?? GalleryQuery.recommended }
        set { ReaderPreferences.defaults.set(newValue, forKey: languageKey) }
    }
    static var sort: GallerySort {
        get { ReaderPreferences.defaults.string(forKey: sortKey).flatMap(GallerySort.init(rawValue:)) ?? .popular }
        set { ReaderPreferences.defaults.set(newValue.rawValue, forKey: sortKey) }
    }
}

/// Its content, which reads observed values in this view's own update: a change to them lays out
/// this part only, not the view that holds it.
private struct ObservingView<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
}

/// Loads the next page when the footer shows or a page ends, and trims a long list, watching the
/// loader on its own: the feed screen around the list is not laid out again for every page.
private struct FeedLoadTrigger: View {
    let loader: GalleryFeedLoader
    /// What else decides whether to load: the footer showing, the mode and the screen being shown.
    let key: String
    let load: () async -> Void
    let itemsChanged: () -> Void

    var body: some View {
        Color.clear
            .task(id: "\(key):\(loader.loading):\(loader.items.count)") { await load() }
            .onChange(of: loader.items.count) { itemsChanged() }
            .accessibilityHidden(true)
    }
}

/// What a line of the comics feed shows. Its actions read the list as it is when they run, so a
/// line that shows the same skips laying out again (`FeedLineView`).
struct FeedLineKey: Equatable {
    let works: [FeedItem]
    /// An artist's run: the artist, and whether the works name none.
    let run: (artist: String, unknown: Bool)?
    let style: ArtworkCellStyle
    let context: AnyHashable
    /// Each work's preview, by identity: a new one is a work loaded again.
    let previews: [ObjectIdentifier?]
    let bookmarked: [Bool]
    let marked: [Bool]

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.works == rhs.works && lhs.run?.artist == rhs.run?.artist && lhs.run?.unknown == rhs.run?.unknown
            && lhs.previews == rhs.previews && lhs.bookmarked == rhs.bookmarked && lhs.marked == rhs.marked
            && lhs.context == rhs.context && lhs.style == rhs.style
    }
}

/// A line of the comics feed, laid out again only when its key changes.
struct FeedLineView<Content: View>: View, Equatable {
    let key: FeedLineKey
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { MainActor.assumeIsolated { lhs.key == rhs.key } }
}

extension View {
    /// On an iPad or Mac window, work information opens as a page-sized sheet, wide enough for its cover column
    /// and the rest side by side (docs/plans/large-screen.md); a phone keeps its full-height sheet.
    @ViewBuilder func workInformationSizing() -> some View {
        if #available(iOS 18.0, *) { presentationSizing(.page) } else { self }
    }
}
