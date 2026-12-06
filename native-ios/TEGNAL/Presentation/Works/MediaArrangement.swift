import SwiftUI

/// How image and video mode's Saved folders list what they hold, as comics folders do
/// (`FolderArrangement`): an order, and the items that belong together, by one artist or
/// uploader, one series or one story, shown as one strip that sits where its first item would.
///
/// Each folder keeps its own choice on this device, by the folder's identifier.
struct MediaArrangement: Codable, Hashable, Sendable {
    enum Library: String, Sendable {
        case images, videos
        var sorts: [Sort] {
            switch self {
            case .images: [.saved, .savedOldest, .artist, .score]
            case .videos: [.saved, .savedOldest, .artist, .title, .longest]
            }
        }
        var groupings: [Grouping] {
            switch self {
            case .images: [.auto, .none, .artist, .series]
            case .videos: [.auto, .none, .artist, .story]
            }
        }
        fileprivate var defaults: UserDefaults {
            switch self {
            case .images: ReaderPreferences.booruDefaults
            case .videos: ContentPreferences.defaults
            }
        }
    }

    enum Sort: String, Codable, CaseIterable, Identifiable, Sendable {
        case saved, savedOldest, artist, title, score, longest
        var id: String { rawValue }
        func title(_ library: Library) -> String {
            switch self {
            case .saved: L10n.text("folder.sort.saved")
            case .savedOldest: L10n.text("folder.sort.savedOldest")
            case .artist: L10n.text(library == .videos ? "folder.sort.uploader" : "folder.sort.artist")
            case .title: L10n.text("folder.sort.title")
            case .score: L10n.text("folder.sort.score")
            case .longest: L10n.text("folder.sort.longest")
            }
        }
        var icon: String {
            switch self {
            case .saved: "calendar"
            case .savedOldest: "calendar.badge.clock"
            case .artist: "person"
            case .title: "textformat"
            case .score: "star"
            case .longest: "timer"
            }
        }
    }

    enum Grouping: String, Codable, CaseIterable, Identifiable, Sendable {
        /// The default: one artist's or uploader's items together; an item by nobody named stays
        /// loose. Images and videos name no circle to fall back on, so this is By Artist without
        /// its Unknown Artist group.
        case auto
        case none
        /// The artist or uploader; items by nobody named make one Unknown Artist group.
        case artist
        case series, story
        var id: String { rawValue }
        func title(_ library: Library) -> String {
            switch self {
            case .auto: L10n.text("folder.group.auto")
            case .none: L10n.text("folder.group.none")
            case .artist: L10n.text(library == .videos ? "folder.group.uploader" : "folder.group.artist")
            case .series: L10n.text("folder.group.series")
            case .story: L10n.text("folder.group.story")
            }
        }
        /// The choice's icon in the menu.
        var icon: String {
            switch self {
            case .auto: "wand.and.stars"
            case .none: "square.grid.2x2"
            case .artist: "person.crop.rectangle.stack"
            case .series: "rectangle.stack"
            case .story: "books.vertical"
            }
        }
        /// A group's icon over its strip: an automatic group is one artist's or uploader's items.
        var groupIcon: String { self == .auto ? Self.artist.icon : icon }
    }

    var sort: Sort = .saved
    /// Grouped automatically, by artist or uploader, unless the folder chose otherwise.
    var grouping: Grouping = .auto

    init(sort: Sort = .saved, grouping: Grouping = .auto) {
        self.sort = sort
        self.grouping = grouping
    }

    /// A value this version does not know reads as the default.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sort = (try? container.decodeIfPresent(String.self, forKey: .sort)).flatMap { $0.flatMap(Sort.init(rawValue:)) } ?? .saved
        grouping = (try? container.decodeIfPresent(String.self, forKey: .grouping)).flatMap { $0.flatMap(Grouping.init(rawValue:)) } ?? .auto
    }

    /// Only choices the library offers; another reads as its default.
    func fitted(to library: Library) -> MediaArrangement {
        MediaArrangement(sort: library.sorts.contains(sort) ? sort : .saved, grouping: library.groupings.contains(grouping) ? grouping : .auto)
    }

    // MARK: Storage

    private static func key(_ library: Library, folder: String?) -> String { "\(library.rawValue).folder_view.\(folder ?? "all")" }

    static func stored(_ library: Library, folder: String?) -> MediaArrangement {
        guard let data = library.defaults.data(forKey: key(library, folder: folder)),
              let value = try? JSONDecoder().decode(MediaArrangement.self, from: data) else { return MediaArrangement() }
        return value.fitted(to: library)
    }

    static func store(_ arrangement: MediaArrangement, _ library: Library, folder: String?) {
        let key = key(library, folder: folder)
        if arrangement == MediaArrangement() { library.defaults.removeObject(forKey: key) }
        else if let data = try? JSONEncoder().encode(arrangement) { library.defaults.set(data, forKey: key) }
    }
}

// MARK: - Order and groups

/// What an image or a video gives to be ordered and grouped.
struct MediaFacts: Sendable {
    var artists: [String]
    /// Whether its artists are known at all: an image from a website that does not say has none
    /// listed without being by nobody.
    var artistsKnown = true
    var series: [String] = []
    var title = ""
    var score = 0
    var duration = 0
}

/// One group's own page, opened from its strip.
struct MediaGroupPage: Identifiable, Hashable, Sendable {
    let grouping: MediaArrangement.Grouping
    let key: String
    let title: String
    var id: String { grouping.rawValue + "." + key }
}

struct MediaGroup<Item: Identifiable & Sendable>: Identifiable, Sendable where Item.ID == String {
    let grouping: MediaArrangement.Grouping
    let key: String
    let title: String
    let items: [Item]
    var id: String { grouping.rawValue + "." + key }
    var page: MediaGroupPage { MediaGroupPage(grouping: grouping, key: key, title: title) }
}

/// A run of loose items, or one group.
enum MediaLine<Item: Identifiable & Sendable>: Identifiable, Sendable where Item.ID == String {
    case loose([Item])
    case group(MediaGroup<Item>)
    var id: String {
        switch self {
        case .loose(let items): "loose." + (items.first?.id ?? "")
        case .group(let group): group.id
        }
    }
    var items: [Item] {
        switch self {
        case .loose(let items): items
        case .group(let group): group.items
        }
    }
}

/// A grouped grid's rows: loose items cut into rows of the grid's columns, each group one strip.
enum MediaRow<Item: Identifiable & Sendable>: Identifiable, Sendable where Item.ID == String {
    case cards([Item])
    case group(MediaGroup<Item>)
    /// Named by its first item, so scrolling to that item finds the row.
    var id: String {
        switch self {
        case .cards(let items): items.first?.id ?? ""
        case .group(let group): group.items.first?.id ?? group.id
        }
    }

    static func rows(_ lines: [MediaLine<Item>], columns: Int) -> [MediaRow<Item>] {
        let columns = max(1, columns)
        var rows: [MediaRow<Item>] = []
        for line in lines {
            switch line {
            case .loose(let items):
                for start in stride(from: 0, to: items.count, by: columns) {
                    rows.append(.cards(Array(items[start..<min(start + columns, items.count)])))
                }
            case .group(let group):
                if !group.items.isEmpty { rows.append(.group(group)) }
            }
        }
        return rows
    }
}

/// A place in a grouped list while it is laid out: positions of loose items, or a group's key.
private enum MediaSlot { case loose([Int]), group(String) }

extension MediaArrangement {
    /// `items` arrive newest save first. Returns the items in the order shown (the viewer pages
    /// through them so) and, when grouped, the lines.
    func arrange<Item: Identifiable & Sendable>(_ items: [Item], facts: (Item) -> MediaFacts) -> (items: [Item], lines: [MediaLine<Item>]) where Item.ID == String {
        let known = items.map(facts)
        let order = Self.order(known, by: sort)
        let sorted = order.map { items[$0] }
        guard grouping != .none, !sorted.isEmpty else { return (sorted, []) }
        let lines = Self.lines(sorted, facts: order.map { known[$0] }, grouping: grouping)
        return (lines.flatMap(\.items), lines)
    }

    /// Every item of one group, in the folder's order (a story from its first part).
    func members<Item: Identifiable & Sendable>(of page: MediaGroupPage, in items: [Item], facts: (Item) -> MediaFacts) -> [Item] where Item.ID == String {
        let known = items.map(facts)
        let keys = Self.groupKeys(known, grouping: page.grouping)
        let found = items.indices.filter { keys[$0]?.key == page.key }
        let order = Self.order(found.map { known[$0] }, by: page.grouping == .story ? .title : sort)
        return order.map { items[found[$0]] }
    }

    /// Positions in the order shown.
    static func order(_ facts: [MediaFacts], by sort: Sort) -> [Int] {
        let indices = Array(facts.indices)
        switch sort {
        case .saved:
            return indices
        case .savedOldest:
            return indices.reversed()
        case .title:
            let titles = facts.map { FolderArrangement.naturalKey($0.title) }
            return indices.sorted { titles[$0] != titles[$1] ? titles[$0] < titles[$1] : $0 < $1 }
        case .score:
            return indices.sorted { facts[$0].score != facts[$1].score ? facts[$0].score > facts[$1].score : $0 < $1 }
        case .longest:
            return indices.sorted { facts[$0].duration != facts[$1].duration ? facts[$0].duration > facts[$1].duration : $0 < $1 }
        case .artist:
            // Items by nobody named go last, in the order saved.
            let artists = FolderArrangement.primaryNames(lists: facts.map(\.artists)).map { $0.map { FolderArrangement.naturalKey($0.name) } }
            return indices.sorted { a, b in
                switch (artists[a], artists[b]) {
                case (nil, nil): return a < b
                case (nil, _): return false
                case (_, nil): return true
                case let (x?, y?): return x != y ? x < y : a < b
                }
            }
        }
    }

    static func groupKeys(_ facts: [MediaFacts], grouping: Grouping) -> [FolderArrangement.Key?] {
        switch grouping {
        case .none:
            return facts.map { _ in nil }
        case .auto:
            // Items whose artist nobody named stay loose, where they are, as comics works do.
            return FolderArrangement.primaryNames(lists: facts.map(\.artists)).map { $0.map { FolderArrangement.Key(key: $0.key, name: $0.name) } }
        case .artist:
            // Items whose artist nobody named make one group of their own.
            let unknown = FolderArrangement.unknownArtistName
            return FolderArrangement.primaryNames(lists: facts.map(\.artists)).map {
                FolderArrangement.Key(key: $0?.key ?? FolderArrangement.unknownArtistKey, name: $0?.name ?? unknown)
            }
        case .series:
            return FolderArrangement.primaryNames(lists: facts.map(\.series)).map { $0.map { FolderArrangement.Key(key: $0.key, name: $0.name) } }
        case .story:
            let artists = FolderArrangement.primaryNames(lists: facts.map(\.artists))
            return facts.enumerated().map { index, fact in
                let story = FolderArrangement.storyTitle(fact.title)
                guard story.count >= 2 else { return nil }
                return FolderArrangement.Key(key: (artists[index]?.key ?? "") + "\u{0}" + FolderArrangement.fold(story), name: story)
            }
        }
    }

    /// Lines in the order given. A group takes the place of its first item; items no group takes
    /// stay where they are, between the groups. Only two or more items make a group.
    static func lines<Item: Identifiable & Sendable>(_ items: [Item], facts: [MediaFacts], grouping: Grouping) -> [MediaLine<Item>] where Item.ID == String {
        let keys = groupKeys(facts, grouping: grouping)
        var counts: [String: Int] = [:]
        for key in keys.compactMap({ $0?.key }) { counts[key, default: 0] += 1 }

        var slots: [MediaSlot] = []
        var members: [String: [Int]] = [:]
        var titles: [String: String] = [:]
        for index in items.indices {
            if let key = keys[index], counts[key.key, default: 0] >= 2 {
                if members[key.key] == nil {
                    slots.append(.group(key.key))
                    titles[key.key] = key.name
                }
                members[key.key, default: []].append(index)
            } else if case .loose(var loose) = slots.last {
                slots[slots.count - 1] = .loose([])
                loose.append(index)
                slots[slots.count - 1] = .loose(loose)
            } else {
                slots.append(.loose([index]))
            }
        }
        return slots.map { slot in
            switch slot {
            case .loose(let positions):
                return .loose(positions.map { items[$0] })
            case .group(let key):
                var positions = members[key] ?? []
                // A story plays from its first part, whatever order the folder is in.
                if grouping == .story { positions = order(positions.map { facts[$0] }, by: .title).map { positions[$0] } }
                return .group(MediaGroup(grouping: grouping, key: key, title: titles[key] ?? key, items: positions.map { items[$0] }))
            }
        }
    }
}

// MARK: - Facts

extension BooruPost {
    var arrangementFacts: MediaFacts {
        let categories = tagCategories ?? [:]
        let series = tags.filter { categories[$0] == 3 }
        return MediaFacts(artists: artists.map(Self.readable), artistsKnown: !artists.isEmpty || tagCategories != nil,
                          series: series.map(Self.readable), title: "", score: score, duration: 0)
    }

    /// Artist tags as an Explore run groups them: nil while the website has not said who drew it.
    var runArtists: [String]? { !artists.isEmpty || tagCategories != nil ? artists : nil }

    /// A tag as a heading shows it: "some_artist" reads "some artist".
    static func readable(_ tag: String) -> String { tag.replacingOccurrences(of: "_", with: " ") }
}

extension VideoItem {
    var arrangementFacts: MediaFacts {
        let uploader = uploader?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return MediaFacts(artists: uploader.isEmpty ? [] : [uploader], title: title, duration: duration)
    }
}

// MARK: - Views

/// The sort and group menus over an image or video folder, as comics folders show them.
struct MediaArrangementMenus: View {
    let library: MediaArrangement.Library
    let arrangement: MediaArrangement
    let change: (MediaArrangement) -> Void

    var body: some View {
        HStack(spacing: 8) {
            BrowseFilterMenu(title: arrangement.sort.title(library), icon: "arrow.up.arrow.down") {
                Picker(L10n.text("Sort"), selection: Binding(get: { arrangement.sort }, set: { sort in
                    var next = arrangement; next.sort = sort; change(next)
                })) {
                    ForEach(library.sorts) { Label($0.title(library), systemImage: $0.icon).tag($0) }
                }
            }
            .accessibilityLabel(L10n.text("folder.sort.label", arrangement.sort.title(library)))
            .accessibilityIdentifier("\(library.rawValue).sort")
            BrowseFilterMenu(title: arrangement.grouping == .none ? L10n.text("folder.group.menu") : arrangement.grouping.title(library), icon: arrangement.grouping.icon) {
                Picker(L10n.text("folder.group.menu"), selection: Binding(get: { arrangement.grouping }, set: { grouping in
                    var next = arrangement; next.grouping = grouping; change(next)
                })) {
                    ForEach(library.groupings) { Label($0.title(library), systemImage: $0.icon).tag($0) }
                }
            }
            .accessibilityLabel(L10n.text("folder.group.label", arrangement.grouping.title(library)))
            .accessibilityIdentifier("\(library.rawValue).group")
            Spacer(minLength: 0)
        }
    }
}

/// One image or video group as a comics folder shows one: a heading that opens the group's page
/// over a sideways strip of its first items, ending in a More tile when there are more.
struct MediaGroupStrip<Item: Identifiable & Sendable, Card: View>: View where Item.ID == String {
    @Environment(\.artworkCellStyle) private var style
    let group: MediaGroup<Item>
    let library: MediaArrangement.Library
    /// The card ratio of the library's thumbnails, for the More tile.
    let ratio: CGFloat
    let open: () -> Void
    @ViewBuilder let card: (Item) -> Card

    var body: some View {
        let shown = group.items.prefix(WorkGroupStrip<EmptyView>.shownLimit)
        // A single column of wide video cards leaves the next card peeking in, so the strip reads as one.
        let width = style.columns == 1 ? style.stripWidth * 0.78 : style.stripWidth
        let noun = L10n.text(library == .videos ? "%@ videos" : "%@ images", group.items.count.formatted())
        AuthorRunCard(artist: group.title, count: group.items.count, openArtist: open, icon: group.grouping.groupIcon, caption: noun,
                      hint: L10n.text("folder.group.openHint"), showsArtists: false) {
            ForEach(shown) { item in card(item).frame(width: width) }
            if group.items.count > shown.count {
                Button(action: open) {
                    VStack(spacing: 6) {
                        Image(systemName: "chevron.right.circle.fill").font(.title)
                        Text(L10n.text("folder.group.more")).font(.subheadline.weight(.semibold))
                        Text(L10n.text("folder.group.moreCount", (group.items.count - shown.count).formatted())).font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(width: width).frame(maxHeight: .infinity)
                    .aspectRatio(ratio, contentMode: .fit)
                    .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: max(8, style.radius(12)), style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("\(library.rawValue).group.more")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("\(library.rawValue).group.\(group.key)")
    }
}

/// The last arrangement worked out for a screen, so the many reads of one redraw (the grid, the
/// selection, the viewer) order and group a large folder once. A reference, written while the
/// screen draws, so it is not state that redraws.
@MainActor final class MediaArrangedCache<Item: Identifiable & Sendable> where Item.ID == String {
    private var ids: [String] = []
    private var arrangement: MediaArrangement?
    private var page: MediaGroupPage?
    private var cached: (items: [Item], lines: [MediaLine<Item>]) = ([], [])

    func value(_ items: [Item], arrangement: MediaArrangement, page: MediaGroupPage?, facts: (Item) -> MediaFacts) -> (items: [Item], lines: [MediaLine<Item>]) {
        let ids = items.map(\.id)
        if ids == self.ids, arrangement == self.arrangement, page == self.page { return cached }
        self.ids = ids; self.arrangement = arrangement; self.page = page
        if let page { cached = (arrangement.members(of: page, in: items, facts: facts), []) }
        else { cached = arrangement.arrange(items, facts: facts) }
        return cached
    }
}
