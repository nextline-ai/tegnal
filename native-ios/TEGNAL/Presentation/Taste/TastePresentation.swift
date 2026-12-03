import SwiftUI

/// Shared presentation values keep raw tags intact for queries and evidence.
enum TastePresentation {
    static let accent = Color.indigo
    /// Taste screens always belong to the mode on screen, so its add-ons name the tags.
    static func name(_ tag: String) -> String {
        AddonRuntime.shared.displayedMode.flatMap { AddonRuntime.shared.translation(tag, mode: $0) } ?? tag.replacingOccurrences(of: "_", with: " ")
    }
    static func host(_ source: String) -> String { URL(string: source)?.host ?? source }
    static func category(_ tag: TasteTag) -> String {
        L10n.text(tag.count == 0 ? "Searched tags" : tag.discovery ? "Hidden taste candidate" : tag.confirmed > 0 ? "Confirmed preference" : "Often saved together")
    }
    static func explanation(_ insight: TasteInsight, tag: TasteTag, snapshot: TasteSnapshot) -> String {
        switch insight.pattern {
        case .confirmed: return L10n.text("You chose and saved %@ works associated with this tag.", String(tag.confirmed))
        case .discovery: return L10n.text("You saved %@ works with this tag without searching for it, across %@ sessions.", String(tag.hidden), String(tag.sessions.count))
        case .frequent: return L10n.text("This tag appears in %@ of your saved works.", String(tag.count))
        case .rising: return L10n.text("Saved works with this tag increased from %@ to %@.", String(snapshot.previousTagCounts[tag.id, default: 0]), String(tag.count))
        case .association: return L10n.text("This tag often appears together with %@ in your saved works.", snapshot.tags.first { $0.id == insight.relatedKey }?.name ?? "")
        }
    }
}

enum TasteSources {
    static var booru: any BooruProviding {
        #if DEBUG
        if BooruUITestSupport.enabled { return BooruUITestSupport.source }
        #endif
        return BooruClient.shared
    }
    static var comic: any ContentProviding {
        #if DEBUG
        if ContentUITestSupport.enabled { return ContentUITestSupport.source }
        #endif
        return MangaContentSource.shared
    }
    static let images = PageImageStore(source: comic)
}

struct TasteSurface<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content.padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
    }
}

struct TasteSectionHeading: View {
    let title: String
    var subtitle: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L10n.text(title)).font(.title3.bold()).foregroundStyle(.primary)
            if let subtitle { Text(subtitle).font(.subheadline).foregroundStyle(.secondary) }
        }.accessibilityAddTraits(.isHeader)
    }
}

struct TasteTagRow: View {
    let tag: TasteTag
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: tag.discovery ? "sparkles" : "number")
                .font(.headline).foregroundStyle(TastePresentation.accent)
                .frame(width: 38, height: 38).background(TastePresentation.accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 4) {
                Text(TastePresentation.name(tag.name)).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                Text(TastePresentation.category(tag)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 3) {
                Text(String(tag.count == 0 ? tag.searches : tag.count)).font(.headline).foregroundStyle(.primary)
                Text(L10n.text(tag.count == 0 ? "Searches" : "Saved works")).font(.caption2).foregroundStyle(.secondary)
            }
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }.padding(.vertical, 8).contentShape(Rectangle())
    }
}

struct TasteArtwork: View {
    var post: BooruPost? = nil
    var gallery: NativeGallery? = nil
    @Environment(AppEnvironment.self) private var env
    @Environment(\.isDisplayedAppModeActive) private var modeActive
    @Environment(\.displayedAppMode) private var displayedMode
    @Environment(\.scenePhase) private var scenePhase
    @State private var cover: UIImage?
    @State private var loadedHash: String?
    private var loads: Bool { modeActive && displayedMode != .booru && scenePhase == .active }
    @State private var failed = false

    init(post: BooruPost? = nil, gallery: NativeGallery? = nil) {
        self.post = post
        self.gallery = gallery
        if let gallery, let page = gallery.pages.first {
            let image = TasteSources.images.cachedImage(hash: page.hash, thumbnail: true)
            _cover = State(initialValue: image)
            _loadedHash = State(initialValue: image == nil ? nil : page.hash)
        }
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color(uiColor: .tertiarySystemFill)
                if let post, let server = env.booru.servers.first(where: { $0.id == post.serverID }) {
                    BooruThumbnail(post: post, server: server)
                } else if let cover {
                    CensorVeiled(cover) { cover in
                        if let cover { Image(uiImage: cover).resizable().scaledToFill().frame(width: geometry.size.width, height: geometry.size.height).clipped() }
                    }
                } else if gallery != nil && !failed { ProgressView() }
                else { Image(systemName: AppMode.manga.icon).font(.largeTitle).foregroundStyle(.secondary) }
            }
        }
        .accessibilityHidden(true)
        .task(id: "\(gallery?.id ?? 0):\(loads)") {
            guard loads, let gallery, let page = gallery.pages.first else { return }
            guard cover == nil || loadedHash != page.hash else { return }
            if loadedHash != page.hash { cover = nil }
            failed = false
            do {
                let image = try await TasteSources.images.load(page, galleryID: gallery.id, thumbnail: true)
                try Task.checkCancellation()
                cover = image; loadedHash = page.hash
            }
            catch { if !Task.isCancelled { failed = true } }
        }
        .onDisappear { cover = nil; loadedHash = nil }
    }
}

struct TasteRecommendationCard: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.artworkCellStyle) private var style
    @ScaledMetric(relativeTo: .caption) private var captionSize: CGFloat = 12
    let item: TasteRecommendation
    let open: () -> Void
    let toggle: () -> Void
    var isBookmarked = false
    var feedback: RecommendationFeedback? = nil
    /// The grid reads the shared stores once and passes each card its values, so cards
    /// scrolling in and out do not each observe the long-lived booru and taste stores.
    var server: BooruServer? = nil
    var isFavorite = false
    var control = TasteControl()
    var body: some View {
        // A tap gesture rather than a Button, so a hold can bookmark or carry the work.
        VStack(alignment: .leading, spacing: style.inset(6)) {
                if let post = item.post, let server {
                    BooruPostThumbnailCard(post: post, server: server, showsFavoriteIndicator: true, isFavorite: isFavorite)
                        .overlay(alignment: .bottom) { imageTags(language: nil) }
                } else if item.post != nil {
                    Color.secondary.opacity(0.12).aspectRatio(0.78, contentMode: .fit)
                        .overlay { Image(systemName: "photo").foregroundStyle(.secondary) }.clipShape(RoundedRectangle(cornerRadius: style.radius(16)))
                } else if let gallery = item.gallery {
                    GalleryCardLayout(title: gallery.title, artists: gallery.artists.joined(separator: ", "), language: gallery.language, showsLanguage: false, tags: gallery.tags) {
                        TasteArtwork(gallery: gallery).overlay(alignment: .bottom) { imageTags(language: gallery.language) }
                    }.overlay(alignment: .topLeading) {
                        if isBookmarked {
                            Image(systemName: "bookmark.fill").font(.system(size: style.fontSize(14), weight: .semibold)).foregroundStyle(.yellow)
                                .padding(style.inset(8)).background(.black.opacity(0.72), in: Circle()).padding(style.inset(7)).accessibilityHidden(true)
                        }
                    }
                }
            }.contentShape(Rectangle())
            .onTapGesture(perform: open)
            .hoverEffect(.highlight)
            .accessibilityAddTraits(.isButton).accessibilityAction { open() }
            .smartHold(item, queue: env.readingQueue, toggle: toggle)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("taste.work.\(item.item.id)")
            .accessibilityValue(WorkSaveResult.accessibilityValue(saved: saved, mode: item.post == nil ? .comics : .booru))
            .accessibilityAction(named: WorkSaveResult.actionTitle(saved: saved, mode: item.post == nil ? .comics : .booru), toggle)
            .environment(\.artworkRowMarked, feedback != nil)
            .overlay(alignment: .topTrailing) { if let feedback { RecommendationMenu(item: item, feedback: feedback, compact: true) } }
    }
    /// The one reason a card has room for, with the kind of reason as its icon (current
    /// interest, an artist, usual taste, something new). An exclusion removes it at once.
    private var reason: (text: String, icon: String)? {
        guard feedback != nil, let why = item.why, control.allows(item.reason.name, source: item.reason.source, mode: item.post == nil ? .comics : .booru) else { return nil }
        if item.freshAuthor, item.reachesOut { return (L10n.text("New artists"), "safari") }
        return (why.label, why.icon)
    }
    /// The reason gives way first when both tags cannot fit on a narrow card.
    private func imageTags(language: String?) -> some View {
        HStack(spacing: 4) {
            if let reason { imageTag(reason.text, icon: reason.icon) }
            Spacer(minLength: 0)
            if let language, !language.isEmpty { imageTag(language).layoutPriority(1) }
        }.padding(6).allowsHitTesting(false)
    }
    private func imageTag(_ text: String, icon: String? = nil) -> some View {
        HStack(spacing: 3) {
            if let icon { Image(systemName: icon).font(.system(size: style.fontSize(captionSize, minimum: 9) - 1, weight: .bold)) }
            Text(text).font(.system(size: style.fontSize(captionSize, minimum: 9), weight: .semibold)).lineLimit(1)
        }
        .foregroundStyle(.white).padding(.horizontal, 7).padding(.vertical, 3).background(.black.opacity(0.58), in: Capsule())
    }
    private var saved: Bool {
        item.post == nil ? isBookmarked : isFavorite
    }
}

struct TasteOpenedWork: View {
    let item: TasteRecommendation
    var feed: TasteFeedState? = nil
    @Binding var viewerPosition: BooruPost?
    var context = DiscoveryContext(origin: .recommendation)
    var willClose: (BooruPost) -> Void = { _ in }
    var willCloseManga: (Int64) -> Void = { _ in }
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        if let post = item.post, let server = env.booru.servers.first(where: { $0.canonicalAddress == item.item.source }) {
            BooruPostView(post: viewerPosition ?? post, posts: feed?.visibleItems(in: env.booru).compactMap(\.post) ?? [post].filter(env.booru.isVisible), server: server, source: TasteSources.booru,
                loadMore: feed.map { feed in {
                    await feed.loadMore(mode: .booru, env: env, language: "all")
                    return BooruViewerBatch(posts: feed.visibleItems(in: env.booru).compactMap(\.post), hasMore: feed.results.cursor.hasMore && feed.results.failures.isEmpty, failure: feed.results.failures.isEmpty ? nil : L10n.text("Unable to Load"))
                } }, positionChanged: { viewerPosition = $0 }, willClose: willClose, contextForPost: { post in
                    guard let feed, let recommendation = feed.results.items.first(where: { $0.post?.id == post.id }) else { return context }
                    return .recommended(recommendation.reason.name, session: feed.discoverySession)
                })
                .environment(env.booru).environment(\.discoveryContext, context)
        } else if item.item.source == MangaUrls.source {
            ContentEntryView(initialUrl: MangaThumbnailOpening.stored().url(for: item.item.id), siblingIDs: feed?.results.items.filter { $0.item.source == MangaUrls.source }.map { $0.item.id } ?? [item.item.id], willCloseManga: willCloseManga)
                .environment(\.discoveryContext, context)
        } else {
            NavigationStack {
                ContentUnavailableView(L10n.text("Media Unavailable"), systemImage: "photo", description: Text(L10n.text("Connect this source in Settings to explore this tag.")))
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(L10n.text("Done")) { dismiss() } } }
            }
        }
    }
}


private struct TasteWorkPresentation: ViewModifier {
    @Binding var item: TasteRecommendation?
    @State private var viewerPosition: BooruPost?
    var feed: TasteFeedState?
    var context: (TasteRecommendation) -> DiscoveryContext
    var willClose: (BooruPost) -> Void
    var willCloseManga: (Int64) -> Void
    @SwiftUI.AppStorage(MangaThumbnailOpening.preferenceKey, store: ReaderPreferences.defaults) private var showsInformationBeforeReading = false
    private func usesInformationSheet(_ value: TasteRecommendation) -> Bool {
        value.item.source == MangaUrls.source && showsInformationBeforeReading
    }
    private func selection(information: Bool) -> Binding<TasteRecommendation?> {
        Binding(get: {
            guard let item, usesInformationSheet(item) == information else { return nil }
            return item
        }, set: { next in
            if next != nil || item.map({ usesInformationSheet($0) == information }) == true { item = next }
        })
    }
    func body(content: Content) -> some View {
        content
            .onChange(of: item?.id) { _, _ in viewerPosition = nil }
            .appSheet(item: selection(information: true)) { item in
                TasteOpenedWork(item: item, feed: feed, viewerPosition: $viewerPosition, context: context(item), willClose: willClose, willCloseManga: willCloseManga)
                    .presentationDetents([.large]).presentationDragIndicator(.visible)
            }
            .appFullScreenCover(item: selection(information: false)) { item in
                TasteOpenedWork(item: item, feed: feed, viewerPosition: $viewerPosition, context: context(item), willClose: willClose, willCloseManga: willCloseManga)
            }
    }
}
extension View {
    func tasteWorkPresentation(_ item: Binding<TasteRecommendation?>, feed: TasteFeedState? = nil, willClose: @escaping (BooruPost) -> Void = { _ in }, willCloseManga: @escaping (Int64) -> Void = { _ in },
                               context: @escaping (TasteRecommendation) -> DiscoveryContext = { _ in .init(origin: .recommendation) }) -> some View {
        modifier(TasteWorkPresentation(item: item, feed: feed, context: context, willClose: willClose, willCloseManga: willCloseManga))
    }
}
