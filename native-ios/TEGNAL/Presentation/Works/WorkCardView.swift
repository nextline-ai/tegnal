import SwiftUI
import Combine

/// Grid geometry is resolved once per container, not once per thumbnail.
enum WorkGridLayout {
    static func columns(_ count: Int, minimum: CGFloat = 160, spacing: CGFloat = 14) -> [GridItem] {
        if count == 0 { return [GridItem(.adaptive(minimum: minimum), spacing: spacing, alignment: .top)] }
        return Array(repeating: GridItem(.flexible(minimum: 0), spacing: spacing, alignment: .top), count: min(5, max(1, count)))
    }
}

struct ArtworkCellStyle: Equatable {
    var width: CGFloat = 160
    var removesPadding = false
    var showsTitle = true
    var showsArtists = true
    var showsCategory = false
    var columns = 1
    /// The gap between cards in the grid.
    var spacing: CGFloat = 14
    /// A comics list drawn as rows: a small cover with the work's tags beside it.
    var listsTags = false
    /// Saved tags, as `category:name`, which a row puts first.
    var savedTags: Set<String> = []
    /// A card in a sideways strip, which stays a cover card when the list shows rows.
    var stripWidth: CGFloat { listsTags ? ComicsTagRow.stripWidth : width }
    var scale: CGFloat { min(1, max(0.2, width / 160)) }
    func inset(_ value: CGFloat) -> CGFloat { removesPadding ? 0 : value * scale }
    func radius(_ value: CGFloat) -> CGFloat { inset(value) }
    func fontSize(_ value: CGFloat, minimum: CGFloat = 8) -> CGFloat { max(minimum, value * scale) }
}

struct ArtworkGridGeometry: Equatable {
    let count: Int
    let cellWidth: CGFloat
    let spacing: CGFloat
    let margin: CGFloat
    init(width: CGFloat, columns: Int, minimum: CGFloat = 160, removesPadding: Bool, maximumColumns: Int = 5) {
        let width = max(1, width)
        count = columns == 0 ? max(1, Int((width - (removesPadding ? 0 : 32) + 14) / (minimum + 14))) : min(max(1, maximumColumns), max(1, columns))
        let gaps = CGFloat(count - 1)
        // Solve the proportional margins and gaps together with the cell width.
        let proposed = (width - 32 - gaps * 14) / CGFloat(count)
        cellWidth = removesPadding ? width / CGFloat(count) : proposed >= 160 ? proposed : width / (CGFloat(count) + (32 + gaps * 14) / 160)
        let scale = min(1, cellWidth / 160)
        spacing = removesPadding ? 0 : 14 * scale
        margin = removesPadding ? 0 : 16 * scale
    }

    /// The tag list's rows: one on a phone, side by side where each keeps room for its tags.
    static func rows(width: CGFloat, accessibility: Bool) -> ArtworkGridGeometry {
        let margin: CGFloat = 16, spacing: CGFloat = 10
        let count = accessibility ? 1 : max(1, Int((width - margin * 2 + spacing) / (ComicsTagRow.minimumWidth + spacing)))
        let cell = (width - margin * 2 - spacing * CGFloat(count - 1)) / CGFloat(count)
        return ArtworkGridGeometry(count: count, cellWidth: max(1, cell), spacing: spacing, margin: margin)
    }
    private init(count: Int, cellWidth: CGFloat, spacing: CGFloat, margin: CGFloat) {
        self.count = count; self.cellWidth = cellWidth; self.spacing = spacing; self.margin = margin
    }

    /// The narrowest an artwork card may be before Automatic drops a column. Phones and an
    /// iPhone Duo keep 160 pt; wider windows let cards grow a little with the screen, so an iPad
    /// shows three columns upright and four on its side rather than rows of phone-sized cards.
    static func artworkMinimum(width: CGFloat) -> CGFloat { min(300, 160 + max(0, width - 600) * 0.2) }

    /// Wider than any phone or an iPhone Duo on its side.
    static let wideWidth: CGFloat = 602
    /// A chosen column count describes a phone held upright, where Automatic shows two. A wider
    /// window keeps that choice relative to its own Automatic count: four chosen shows twice as
    /// many columns as Automatic there, two the same number, so cards grow with the screen too.
    static func columns(chosen: Int, width: CGFloat, minimum: CGFloat? = nil, phoneAutomatic: Int = 2) -> Int {
        guard chosen > 0, width > wideWidth else { return chosen }
        let automatic = ArtworkGridGeometry(width: width, columns: 0, minimum: minimum ?? artworkMinimum(width: width), removesPadding: false).count
        return min(12, max(1, Int((CGFloat(chosen) * CGFloat(automatic) / CGFloat(phoneAutomatic)).rounded())))
    }

    /// A video's picture is wide where a cover is tall, so one fills a phone's width and takes about
    /// the height of a row of covers; wider windows fit more side by side.
    static let videoMinimum: CGFloat = 300

    /// The narrowest a folder tile in Saved may be before Automatic drops a column: wider on an iPad,
    /// whose folders are fine at that size.
    static func folderMinimum(regular: Bool) -> CGFloat { regular ? 240 : 160 }

    /// Saved's grid in every mode: its folder tiles and whatever else the tab shows take this size.
    static func folders(width: CGFloat, chosen: Int, regular: Bool, accessibility: Bool, removesPadding: Bool) -> ArtworkGridGeometry {
        let minimum = folderMinimum(regular: regular)
        let columns = accessibility ? 1 : Self.columns(chosen: chosen, width: width, minimum: minimum)
        return ArtworkGridGeometry(width: width, columns: columns, minimum: minimum, removesPadding: removesPadding, maximumColumns: 12)
    }

    /// A folder tile is square, as tall as it is wide, its name inside the square.
    var folderTile: CGSize { CGSize(width: cellWidth, height: cellWidth) }
}

private struct ArtworkRowMarkedKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// A mark sits on this row's top corner, so its title leaves room for it.
    var artworkRowMarked: Bool {
        get { self[ArtworkRowMarkedKey.self] }
        set { self[ArtworkRowMarkedKey.self] = newValue }
    }
}

private struct ArtworkCellStyleKey: EnvironmentKey { static let defaultValue = ArtworkCellStyle() }
extension EnvironmentValues {
    var artworkCellStyle: ArtworkCellStyle {
        get { self[ArtworkCellStyleKey.self] }
        set { self[ArtworkCellStyleKey.self] = newValue }
    }
}

/// Online, saved, recommended and downloaded artwork share the same density.
struct ArtworkGrid<Content: View>: View {
    enum Kind { case artwork, folders }
    let mode: AppMode
    var kind: Kind = .artwork
    /// The surrounding section keeps its own controls inset; the grid can reach the edges.
    var surroundingPadding: CGFloat = 0
    var topMarginScale: CGFloat = 1
    /// The content lays out its own rows, each the grid's width, instead of one card per cell.
    var rows = false
    @ViewBuilder let content: (ArtworkCellStyle) -> Content
    @Environment(AppEnvironment.self) private var env
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var width: CGFloat = 390
    private var listsTags: Bool { mode == .manga && kind == .artwork && env.mangaListsTags }
    @State private var savedTags: Set<String> = []

    var body: some View {
        let geometry = resolvedGeometry
        var style = ArtworkCellStyle(width: geometry.cellWidth, removesPadding: env.removesGridPadding(for: mode),
            showsTitle: mode != .manga || env.showsMangaTitles, showsArtists: mode != .manga || env.showsMangaArtists,
            showsCategory: mode == .manga && env.showsMangaCategories, columns: geometry.count, spacing: geometry.spacing)
        style.listsTags = listsTags
        style.savedTags = savedTags
        return Group {
            if rows {
                LazyVStack(alignment: .leading, spacing: geometry.spacing) { content(style) }
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: geometry.spacing, alignment: .top), count: geometry.count), alignment: .leading, spacing: geometry.spacing) {
                    content(style)
                }
            }
        }
        .environment(\.artworkCellStyle, style)
        .padding(.horizontal, geometry.margin)
        .padding(.bottom, geometry.margin)
        .padding(.top, geometry.margin * topMarginScale)
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if abs(width - $0) > 0.5 { width = $0 } }
        .padding(.horizontal, -surroundingPadding)
        .task(id: listsTags) {
            guard listsTags else { return }
            savedTags = ComicsTagRow.savedKeys((try? env.database.listArtists()) ?? [])
        }
    }

    private var resolvedGeometry: ArtworkGridGeometry {
        if kind == .folders {
            return .folders(width: width, chosen: env.folderColumns(for: mode), regular: sizeClass == .regular,
                            accessibility: typeSize.isAccessibilitySize, removesPadding: env.removesGridPadding(for: mode))
        }
        if listsTags { return .rows(width: width, accessibility: typeSize.isAccessibilitySize) }
        let wide = mode == .video
        let minimum = wide ? ArtworkGridGeometry.videoMinimum : ArtworkGridGeometry.artworkMinimum(width: width)
        let columns = typeSize.isAccessibilitySize ? 1 : ArtworkGridGeometry.columns(chosen: env.gridColumns(for: mode), width: width, minimum: minimum, phoneAutomatic: wide ? 1 : 2)
        return ArtworkGridGeometry(width: width, columns: columns, minimum: minimum,
            removesPadding: env.removesGridPadding(for: mode), maximumColumns: 12)
    }
}

/// Shared cover ratio, language badge and typography for local and remote galleries.
struct GalleryCardLayout<Cover: View>: View {
    @Environment(\.artworkCellStyle) private var style
    @Environment(\.artworkRowMarked) private var rowMarked
    @ScaledMetric(relativeTo: .subheadline) private var titleSize: CGFloat = 15
    @ScaledMetric(relativeTo: .caption) private var captionSize: CGFloat = 12
    @ScaledMetric(relativeTo: .caption2) private var badgeSize: CGFloat = 11
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.feedTitleTarget) private var titleTarget
    @State private var titleState = FeedTitleState()
    let title: String
    let artists: String
    let language: String
    var type = ""
    /// Shown before the language, as “13 | korean”.
    var pages: Int? = nil
    var showsLanguage = true
    var recommendationTag: String? = nil
    /// The work's tags, shown only by the tag list.
    var tags: [String] = []
    @ViewBuilder let cover: () -> Cover
    private var category: String { type.isEmpty ? "" : GalleryCategory.title(type) }
    /// Words shrink with a narrow card, except at the larger text sizes someone chose to read them by.
    private func textSize(_ value: CGFloat, minimum: CGFloat = 8) -> CGFloat { typeSize >= .xxLarge ? value : style.fontSize(value, minimum: minimum) }
    var body: some View {
        let chips = style.listsTags ? ComicsTagRow.chips(tags, saved: style.savedTags) : []
        Group {
            if style.listsTags { row(chips) } else { card }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(([shownTitle, artists, category, pageText, language] + chips.map(\.name))
            .filter { !$0.isEmpty }.joined(separator: " · "))
        // Titles translate only while they are shown, and only where the library turned it on.
        .task(id: FeedTitleState.id(title, target: style.showsTitle ? titleTarget : nil)) {
            if let loaded = await FeedTitleState.load(title, target: style.showsTitle ? titleTarget : nil) { titleState = loaded }
        }
    }

    private var shownTitle: String { titleState.shown(title, target: titleTarget) }

    /// Cover on the left, everything that tells works apart beside it.
    private func row(_ chips: [ComicsTagRow.Chip]) -> some View {
        let coverWidth: CGFloat = typeSize.isAccessibilitySize ? 88 : ComicsTagRow.coverWidth
        let details = [pageText, showsLanguage ? language : ""].filter { !$0.isEmpty }.joined(separator: " · ")
        return HStack(alignment: .top, spacing: 12) {
            Color.clear.frame(width: coverWidth, height: (coverWidth / 0.72).rounded())
                .overlay { cover() }.clipped()
            VStack(alignment: .leading, spacing: 4) {
                // Every line keeps its room while the work's details are still on their way, so a row
                // never grows under the reader's eyes and pushes the rows below it down.
                if style.showsTitle {
                    Text(shownTitle).font(.subheadline.weight(.semibold)).lineLimit(2, reservesSpace: true).foregroundStyle(.primary).padding(.trailing, rowMarked ? 26 : 0)
                }
                if style.showsArtists { Text(artists.isEmpty ? " " : artists).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                let badge = style.showsCategory ? category : ""
                // Large text puts the pages and language under the category instead of cutting them off.
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 6))
                ZStack(alignment: .topLeading) {
                    // The category's height, kept before the category is known.
                    if style.showsCategory && badge.isEmpty && !typeSize.isAccessibilitySize { categoryBadge(" ").hidden() }
                    layout {
                        if !badge.isEmpty { categoryBadge(badge) }
                        else if style.showsCategory && typeSize.isAccessibilitySize { categoryBadge(" ").hidden() }
                        Text(details.isEmpty ? " " : details).font(.caption).foregroundStyle(.secondary).lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    }
                }
                if let recommendationTag {
                    Label(recommendationTag, systemImage: "number").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                ComicsTagChips(chips: chips, width: style.width - coverWidth - 22).padding(.top, 2)
            }
            .padding(.vertical, 8).padding(.trailing, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func categoryBadge(_ text: String) -> some View {
        Text(text).font(.caption2.weight(.bold)).foregroundStyle(.white).lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 2).background(GalleryCategory.color(type), in: Capsule())
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: style.inset(6)) {
            ZStack(alignment: .bottom) {
                Color.clear.aspectRatio(0.72, contentMode: .fit).overlay { cover() }.clipped()
                if showsLanguage {
                    // A narrow card keeps the language and lets the category go.
                    ViewThatFits(in: .horizontal) {
                        badges(category: style.showsCategory ? category : "")
                        badges(category: "")
                    }.padding(style.inset(6))
                }
            }.clipShape(RoundedRectangle(cornerRadius: style.radius(12), style: .continuous))
            if style.showsTitle || style.showsArtists || recommendationTag != nil {
                VStack(alignment: .leading, spacing: style.inset(2)) {
                    // One line, so cards side by side are all one height: a two-line title made its
                    // card taller than its neighbours and the covers in a strip no longer matched.
                    if style.showsTitle { Text(shownTitle).font(.system(size: textSize(titleSize, minimum: 10), weight: .medium)).lineLimit(1).foregroundStyle(.primary) }
                    if let recommendationTag {
                        Label(recommendationTag, systemImage: "number").font(.system(size: textSize(captionSize, minimum: 9))).foregroundStyle(.secondary).lineLimit(style.width < 110 ? 1 : 2)
                    }
                    // The artists' line keeps its room before they are known (and for a work that names
                    // none): a card that grew when its details arrived pushed every row under it down
                    // while the list was scrolled, which read as the list jittering.
                    if style.showsArtists { Text(artists.isEmpty ? " " : artists).font(.system(size: textSize(captionSize, minimum: 9))).foregroundStyle(.secondary).lineLimit(1) }
                }.padding(.horizontal, style.inset(2))
            }
        }.frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func badges(category: String) -> some View {
        HStack(spacing: style.inset(4)) {
            if !category.isEmpty {
                badge(category).foregroundStyle(.white).background(GalleryCategory.color(type), in: Capsule())
            }
            Spacer(minLength: 0)
            if pageCount != nil || !language.isEmpty { pagesAndLanguage.background(.ultraThinMaterial, in: Capsule()) }
        }
    }

    private var pageCount: Int? { pages.flatMap { $0 > 0 ? $0 : nil } }
    private var pageText: String { pageCount.map { L10n.text("%@ pages", String($0)) } ?? "" }

    /// The page count and the language share one badge, split by a thin line.
    private var pagesAndLanguage: some View {
        HStack(spacing: style.inset(4)) {
            if let pageCount { Text(String(pageCount)).monospacedDigit() }
            if pageCount != nil && !language.isEmpty {
                Rectangle().fill(.primary.opacity(0.55)).frame(width: 1, height: textSize(badgeSize) * 0.85)
            }
            if !language.isEmpty { Text(language) }
        }
        .font(.system(size: textSize(badgeSize), weight: .bold)).lineLimit(1).fixedSize()
        .padding(.horizontal, style.inset(6)).padding(.vertical, style.inset(2))
    }

    private func badge(_ text: String) -> some View {
        Text(text).font(.system(size: textSize(badgeSize), weight: .bold)).lineLimit(1).fixedSize()
            .padding(.horizontal, style.inset(6)).padding(.vertical, style.inset(2))
    }
}

/// What the tag list's rows measure and choose.
enum ComicsTagRow {
    static let minimumWidth: CGFloat = 340
    static let coverWidth: CGFloat = 116
    static let stripWidth: CGFloat = 130
    static let lines = 3

    struct Chip: Equatable, Identifiable {
        let id: String
        let name: String
        let category: ArtworkTagCategory
        let saved: Bool
        var text: String { (saved ? "★ " : "") + name }
    }

    /// The height the tag chips take at most: `lines` lines of pills 4 points apart.
    static func chipsHeight(lineHeight: CGFloat, lines: Int) -> CGFloat {
        let lines = CGFloat(max(1, lines))
        return lines * (ceil(lineHeight) + 4) + (lines - 1) * 4
    }

    static func key(_ kind: Int, _ name: String) -> String { String(kind) + ":" + SavedCollectionKind.identity(name) }

    static func savedKeys(_ values: [ArtistMemo]) -> Set<String> { Set(values.map { key($0.kind, $0.name) }) }

    /// Saved tags first, then what the work is from and about. Artists, language and type already
    /// have their own places in the row.
    static func chips(_ tags: [String], saved: Set<String>) -> [Chip] {
        guard !tags.isEmpty else { return [] }
        let groups = ArtworkTagGroup.make(tags: tags, mode: .comics)
        let order: [ArtworkTagCategory] = [.series, .character, .female, .male, .general, .group, .metadata]
        let all = order.flatMap { category in groups.first { $0.category == category }?.tags ?? [] }.map { tag in
            let name = tag.query.split(separator: ":", maxSplits: 1).last.map(String.init) ?? tag.query
            let kind = SavedCollectionKind(category: tag.category).mangaKind
            return Chip(id: tag.category.rawValue + ":" + tag.query, name: tag.name, category: tag.category,
                        saved: kind.map { saved.contains(key($0, name)) } ?? false)
        }
        return all.filter(\.saved) + all.filter { !$0.saved }
    }

    /// How many chips of these widths go into `lines` lines, leaving room for the "+N" that
    /// stands for the rest.
    static func shown(widths: [CGFloat], available: CGFloat, spacing: CGFloat, more: CGFloat, lines: Int) -> Int {
        func fits(_ items: [CGFloat]) -> Bool {
            var line = 1, x: CGFloat = 0
            for width in items.map({ min($0, available) }) {
                if x > 0 && x + spacing + width > available { line += 1; x = width }
                else { x += (x > 0 ? spacing : 0) + width }
            }
            return line <= lines
        }
        if fits(widths) { return widths.count }
        var count = 0
        while count < widths.count, fits(Array(widths.prefix(count + 1)) + [more]) { count += 1 }
        return count
    }
}

/// A row's tags: as many as fit, then how many more there are. They are read, not pressed, so
/// a tap anywhere on the row opens the work.
private struct ComicsTagChips: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let chips: [ComicsTagRow.Chip]
    let width: CGFloat

    var body: some View {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
        let font = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits)
        func measure(_ text: String) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) + 14 }
        let available = max(1, width)
        // No row shows more than this, however short its tags.
        let candidates = Array(chips.prefix(30))
        var count = ComicsTagRow.shown(widths: candidates.map { measure($0.text) }, available: available, spacing: 4,
                                       more: measure("+999"), lines: typeSize.isAccessibilitySize ? 2 : ComicsTagRow.lines)
        if chips.count > candidates.count { count = min(count, candidates.count - 1) }
        let lines = typeSize.isAccessibilitySize ? 2 : ComicsTagRow.lines
        return FlowLayout(spacing: 4) {
            ForEach(candidates.prefix(count)) { chip in
                pill(chip.text, color: chip.category == .general ? .secondary : chip.category.color, font: font, saved: chip.saved)
            }
            if chips.count > count { pill("+\(chips.count - count)", color: .secondary, font: font, saved: false) }
        }
        // As tall as its lines can be, tags or not yet: the row keeps one height from the start.
        .frame(width: available, alignment: .topLeading)
        .frame(minHeight: ComicsTagRow.chipsHeight(lineHeight: font.lineHeight, lines: lines), alignment: .topLeading)
    }

    private func pill(_ text: String, color: Color, font: UIFont, saved: Bool) -> some View {
        Text(text).font(Font(font)).lineLimit(1).foregroundStyle(color)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .frame(maxWidth: max(1, width))
            .fixedSize(horizontal: true, vertical: false)
            .background(color.opacity(saved ? 0.28 : 0.12), in: Capsule())
    }
}

/// A mode's list columns, chosen without leaving the list. In comics one column is the tag list.
struct GridColumnsButton: View {
    @Environment(AppEnvironment.self) private var env
    @State private var showsSettings = false
    var body: some View {
        BrowseFilterMenu(title: L10n.text("Grid Columns"), icon: "square.grid.2x2", iconOnly: true) {
            Picker(L10n.text("Grid Columns"), selection: Binding(get: { env.gridColumns }, set: { env.gridColumns = $0 })) {
                Text(L10n.text("Automatic")).tag(0)
                VStack {
                    Text(L10n.text("1 Column"))
                    if env.mode == .manga && !env.mangaUsesLegacySingleColumn { Text(L10n.text("Tag List")) }
                }.tag(1)
                Text(L10n.text("2 Columns")).tag(2)
                Text(L10n.text("3 Columns")).tag(3)
            }
            Divider()
            Button { showsSettings = true } label: { Label(L10n.text("Appearance & Layout"), systemImage: "gearshape") }
                .accessibilityIdentifier("grid.columns.settings")
        }
        .accessibilityIdentifier("grid.columns")
        .appSheet(isPresented: $showsSettings) {
            NavigationStack {
                SettingsCategoryPage(category: .appearance, booru: env.mode != .manga, video: env.mode == .video)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { showsSettings = false } }
                    }
            }
        }
    }
}

extension GalleryCategory {
    /// Distinct hues let a grid be scanned by category at a glance.
    static func color(_ type: String) -> Color {
        switch key(type) {
        case "doujinshi": return Color(red: 0.80, green: 0.24, blue: 0.24)
        case "manga": return Color(red: 0.86, green: 0.45, blue: 0.10)
        case "artistcg": return Color(red: 0.72, green: 0.56, blue: 0.04)
        case "gamecg": return Color(red: 0.20, green: 0.58, blue: 0.30)
        case "imageset": return Color(red: 0.30, green: 0.36, blue: 0.80)
        case "anime": return Color(red: 0.08, green: 0.56, blue: 0.62)
        case "western": return Color(red: 0.45, green: 0.58, blue: 0.10)
        case "non-h": return Color(red: 0.16, green: 0.46, blue: 0.82)
        case "cosplay": return Color(red: 0.56, green: 0.30, blue: 0.76)
        case "photo": return Color(red: 0.80, green: 0.30, blue: 0.56)
        default: return Color(white: 0.42)
        }
    }
}

public struct WorkCardView: View {
    @Environment(\.artworkCellStyle) private var style
    @ScaledMetric(relativeTo: .caption2) private var badgeSize: CGFloat = 11
    @Environment(\.dynamicTypeSize) private var typeSize
    public let work: Work
    public init(work: Work) { self.work = work }
    public var body: some View {
        let downloaded = DownloadStore.shared.isDownloaded(work.galleryId)
        layout
            .overlay(alignment: .topLeading) {
                // A work downloaded to this device opens from it; the mark says so before it is opened.
                if downloaded {
                    // A black check on white, shaped and spaced like the page and language badge at
                    // the bottom so it follows the cover's corner; the corner selection mode's check does not use.
                    let size = typeSize >= .xxLarge ? badgeSize : style.fontSize(badgeSize, minimum: 8)
                    Text(Image(systemName: "checkmark")).font(.system(size: size, weight: .bold)).foregroundStyle(.black)
                        .lineLimit(1).fixedSize()
                        .padding(.horizontal, style.inset(5)).padding(.vertical, style.inset(2))
                        .background(.white, in: Capsule())
                        .padding(style.inset(6))
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .accessibilityValue(downloaded ? L10n.text("Downloaded") : "")
    }
    private var layout: some View {
        GalleryCardLayout(title: work.hasTitle ? work.title ?? "" : String(work.galleryId), artists: work.artists ?? "", language: work.language ?? "", type: work.type ?? "", pages: work.pageCount, tags: work.tags?.components(separatedBy: ", ") ?? []) {
            LocalThumbnailView(path: work.thumbStatus == "ready" ? work.thumbPath : nil, revision: String(work.thumbPage ?? 1)) { image in
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Rectangle().fill(Color.secondary.opacity(0.12)).overlay {
                        VStack(spacing: style.inset(6)) {
                            Image(systemName: work.thumbStatus == "gone" ? "slash.circle" : "photo").font(.system(size: style.fontSize(22)))
                            if style.showsTitle { Text(String(work.galleryId)).font(.system(size: style.fontSize(11))) }
                        }.foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

/// Shown while a card is held, so reading a work's details takes no second tap.
struct WorkContextPreview: View {
    let work: Work
    private var details: String {
        [work.language, work.type].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
    private var tags: [ArtworkTag] {
        let names = (work.tags ?? "").components(separatedBy: ", ")
        return ArtworkTagGroup.make(tags: names, mode: .comics).flatMap(\.tags).filter { $0.category != .language && $0.category != .artist }
    }
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            LocalThumbnailView(path: work.thumbStatus == "ready" ? work.thumbPath : nil, revision: String(work.thumbPage ?? 1)) { image in
                if let image { Image(uiImage: image).resizable().scaledToFill() }
                else { Rectangle().fill(Color.secondary.opacity(0.12)) }
            }.frame(width: 104, height: 148).clipShape(RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 6) {
                Text(work.hasTitle ? work.title ?? "" : String(work.galleryId)).font(.headline).lineLimit(3)
                if let artists = work.artists, !artists.isEmpty { Text(artists).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
                if !details.isEmpty { Text(details).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
                if !tags.isEmpty {
                    Text(tags.prefix(6).map(\.name).joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(14).frame(width: 340, alignment: .topLeading)
    }
}

/// Only visible cells request local files, with cancellation preventing stale
/// results from being assigned when SwiftUI reuses or removes a cell.
struct LocalThumbnailView<Content: View>: View {
    let path: String?
    var revision: String = ""
    @ViewBuilder let content: (UIImage?) -> Content
    @State private var image: UIImage?
    @State private var loadedRequest: Request?
    @State private var cacheRevision = 0

    private struct Request: Equatable {
        let path: String?
        let revision: String
        let cacheRevision: Int
    }

    var body: some View {
        let request = Request(path: path, revision: revision, cacheRevision: cacheRevision)
        // With Censor on, every saved cover and page thumbnail shows only a strong blur.
        CensorVeiled(loadedRequest == request ? image : path.flatMap { LocalThumbnailCache.shared.image(forPath: $0) }) { content($0) }
            .task(id: request) {
                guard let path else { image = nil; loadedRequest = request; return }
                let loadedImage = await LocalThumbnailCache.shared.load(forPath: path)
                guard !Task.isCancelled else { return }
                image = loadedImage
                loadedRequest = request
            }
            .onReceive(NotificationCenter.default.publisher(for: LocalThumbnailCache.didInvalidate).receive(on: DispatchQueue.main)) { notification in
                guard (notification.object as? LocalThumbnailCache) === LocalThumbnailCache.shared else { return }
                guard notification.userInfo?["path"] == nil || notification.userInfo?["path"] as? String == path else { return }
                cacheRevision += 1
            }
    }
}
