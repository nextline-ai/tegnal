import SwiftUI
import GRDB

/// How a folder lists its works: an order, and optionally the works that belong together, by one
/// artist, one story or one series, shown together as one strip. A group sits where its first
/// work in that order would, so with the newest saves first a new work brings its whole group to
/// the top: nobody has to move works out and back in to keep a series together.
///
/// Each folder keeps its own choice in a synced `library_order` row named by the folder's sync
/// identity, so every device shows the folder alike; All has a row of its own.
///
/// Folders often hold thousands of works, so everything here is plain data worked out off the
/// main thread (`WorksLayout.make`), and a group shows a strip of its first works with a page
/// for the rest rather than every card at once.
struct FolderArrangement: Codable, Hashable, Sendable {
    enum Sort: String, Codable, CaseIterable, Identifiable, Sendable {
        /// The newest saves first, as before this choice existed.
        case saved
        case savedOldest
        case artist
        case title
        case recentlyRead
        var id: String { rawValue }
        var title: String {
            switch self {
            case .saved: L10n.text("folder.sort.saved")
            case .savedOldest: L10n.text("folder.sort.savedOldest")
            case .artist: L10n.text("folder.sort.artist")
            case .title: L10n.text("folder.sort.title")
            case .recentlyRead: L10n.text("folder.sort.recentlyRead")
            }
        }
        var icon: String {
            switch self {
            case .saved: "calendar"
            case .savedOldest: "calendar.badge.clock"
            case .artist: "person"
            case .title: "textformat"
            case .recentlyRead: "book"
            }
        }
    }

    enum Grouping: String, Codable, CaseIterable, Identifiable, Sendable {
        /// The default: one artist's works together, or one circle's when a work names no artist
        /// (`folderArtistNames`); a work with neither stays loose.
        case auto
        case none
        /// The artist alone, never the circle (`artistOnlyNames`); works by nobody named make one
        /// Unknown Artist group.
        case artist
        /// Works whose titles differ only by a number or a part word, by one artist.
        case story
        /// The series tag.
        case series
        var id: String { rawValue }
        var title: String {
            switch self {
            case .auto: L10n.text("folder.group.auto")
            case .none: L10n.text("folder.group.none")
            case .artist: L10n.text("folder.group.artist")
            case .story: L10n.text("folder.group.story")
            case .series: L10n.text("folder.group.series")
            }
        }
        /// The choice's icon in the menu.
        var icon: String {
            switch self {
            case .auto: "wand.and.stars"
            case .none: "square.grid.2x2"
            case .artist: "person.crop.rectangle.stack"
            case .story: "books.vertical"
            case .series: "rectangle.stack"
            }
        }
        /// A group's icon over its strip: an automatic group is one artist's or one circle's works.
        var groupIcon: String { self == .auto ? Self.artist.icon : icon }
    }

    var sort: Sort = .saved
    /// Grouped automatically, by artist or else circle, unless the folder chose otherwise.
    var grouping: Grouping = .auto

    static let keyPrefix = "folder_view."
    static let allKey = "all"

    init(sort: Sort = .saved, grouping: Grouping = .auto) {
        self.sort = sort
        self.grouping = grouping
    }

    /// A value from a newer version that this one does not know reads as the default.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sort = (try? container.decodeIfPresent(String.self, forKey: .sort)).flatMap { $0.flatMap(Sort.init(rawValue:)) } ?? .saved
        grouping = (try? container.decodeIfPresent(String.self, forKey: .grouping)).flatMap { $0.flatMap(Grouping.init(rawValue:)) } ?? .auto
    }

    var isDefault: Bool { self == FolderArrangement() }
    /// The order the library reads, with nothing grouped: nothing to work out.
    var isPlain: Bool { sort == .saved && grouping == .none }

    /// The group of works whose artist nobody named: the comics feed's run of them (`AuthorRuns`),
    /// and a folder's when it groups by artist. Not a name a work can have. Grouped automatically,
    /// a work by nobody named stays loose instead.
    static let unknownArtistKey = "\u{0}unknown"
    static var unknownArtistName: String { L10n.text("folder.group.unknownArtist") }
}

// MARK: - Order and groups

extension FolderArrangement {
    /// A run of loose works, or one group's works.
    enum Line: Identifiable, Equatable, Sendable {
        case loose(id: String, works: [Work])
        case group(Group)
        var id: String {
            switch self {
            case .loose(let id, _): id
            case .group(let group): group.id
            }
        }
        var works: [Work] {
            switch self {
            case .loose(_, let works): works
            case .group(let group): group.works
            }
        }
    }

    struct Group: Identifiable, Equatable, Sendable {
        let id: String
        let grouping: Grouping
        let key: String
        let title: String
        let works: [Work]
        /// When the newest of its works was saved.
        var lastSaved: String { works.lazy.map(\.bookmarkedAt).max() ?? "" }
        var page: GroupPage { GroupPage(grouping: grouping, key: key, title: title) }
    }

    /// One group's own page, opened from its strip: every work of the group in the folder.
    struct GroupPage: Identifiable, Hashable, Sendable {
        let grouping: Grouping
        let key: String
        let title: String
        var id: String { grouping.rawValue + "." + key }
    }

    /// `works` arrive newest save first, as the library reads them.
    func lines(_ works: [Work]) -> [Line] {
        Self.lines(Self.sorted(works, by: sort), grouping: grouping)
    }

    static func sorted(_ works: [Work], by sort: Sort) -> [Work] {
        switch sort {
        case .saved:
            return works
        case .savedOldest:
            return works.reversed()
        case .title:
            // Titles are compared as prepared keys, not one locale-aware comparison per step.
            return ordered(works, by: works.map { naturalKey(displayTitle($0)) })
        case .artist:
            let primary = primaryNames(works, of: \.folderArtistNames)
            let titles = works.map { naturalKey(displayTitle($0)) }
            let artists = primary.map { $0.map { naturalKey($0.name) } }
            return works.indices.sorted { a, b in
                switch (artists[a], artists[b]) {
                case (nil, nil): break
                case (nil, _): return false
                case (_, nil): return true
                case let (x?, y?) where x != y: return x < y
                default: break
                }
                return titles[a] != titles[b] ? titles[a] < titles[b] : a < b
            }.map { works[$0] }
        case .recentlyRead:
            return works.indices.sorted { a, b in
                let x = works[a].lastOpenedAt.flatMap { $0.isEmpty ? nil : $0 }, y = works[b].lastOpenedAt.flatMap { $0.isEmpty ? nil : $0 }
                switch (x, y) {
                case let (x?, y?) where x != y: return x > y
                case (_?, nil): return true
                case (nil, _?): return false
                default: return a < b
                }
            }.map { works[$0] }
        }
    }

    private static func ordered(_ works: [Work], by keys: [String]) -> [Work] {
        works.indices.sorted { keys[$0] != keys[$1] ? keys[$0] < keys[$1] : $0 < $1 }.map { works[$0] }
    }

    /// Lines in the order given. A group takes the place of its first work; works no group takes
    /// stay where they are, between the groups. Only two or more works make a group.
    static func lines(_ works: [Work], grouping: Grouping) -> [Line] {
        guard grouping != .none, !works.isEmpty else { return works.isEmpty ? [] : [.loose(id: "loose.\(works[0].galleryId)", works: works)] }
        let keys = groupKeys(works, grouping: grouping)
        var counts: [String: Int] = [:]
        for key in keys.compactMap({ $0?.key }) { counts[key, default: 0] += 1 }

        enum Slot { case loose([Work]), group(String) }
        var slots: [Slot] = []
        var members: [String: [Work]] = [:]
        var titles: [String: String] = [:]
        for (index, work) in works.enumerated() {
            if let key = keys[index], counts[key.key, default: 0] >= 2 {
                if members[key.key] == nil {
                    slots.append(.group(key.key))
                    titles[key.key] = key.name
                }
                members[key.key, default: []].append(work)
            } else if case .loose(var loose) = slots.last {
                // Ends the slot's hold on its array before appending, so it is not copied each time.
                slots[slots.count - 1] = .loose([])
                loose.append(work)
                slots[slots.count - 1] = .loose(loose)
            } else {
                slots.append(.loose([work]))
            }
        }
        return slots.map { slot in
            switch slot {
            case .loose(let works):
                return .loose(id: "loose.\(works[0].galleryId)", works: works)
            case .group(let key):
                var works = members[key] ?? []
                // A story reads from its first part, whatever order the folder is in.
                if grouping == .story { works = sorted(works, by: .title) }
                return .group(Group(id: "\(grouping.rawValue).\(key)", grouping: grouping, key: key, title: titles[key] ?? key, works: works))
            }
        }
    }

    /// Every work of one group, in the folder's order (a story from its first part).
    static func members(of page: GroupPage, in works: [Work], sort: Sort) -> [Work] {
        let keys = groupKeys(works, grouping: page.grouping)
        let found = works.indices.filter { keys[$0]?.key == page.key }.map { works[$0] }
        return sorted(found, by: page.grouping == .story ? .title : sort)
    }

    struct Key { let key: String; let name: String }

    static func groupKeys(_ works: [Work], grouping: Grouping) -> [Key?] {
        switch grouping {
        case .none:
            return works.map { _ in nil }
        case .auto:
            // A work without an artist groups under its circle (`folderArtistNames`); one with neither
            // stays loose, where it is, rather than in a group of works by nobody named.
            return primaryNames(works, of: \.folderArtistNames).map { $0.map { Key(key: $0.key, name: $0.name) } }
        case .artist:
            // By the artist alone, never the circle; works nobody named an artist for make one
            // group of their own.
            let unknown = unknownArtistName
            return primaryNames(works, of: \.artistOnlyNames).map { Key(key: $0?.key ?? unknownArtistKey, name: $0?.name ?? unknown) }
        case .series:
            return primaryNames(works, of: \.seriesNames).map { $0.map { Key(key: $0.key, name: $0.name) } }
        case .story:
            let artists = primaryNames(works, of: \.folderArtistNames)
            return works.enumerated().map { index, work in
                guard work.hasTitle else { return nil }
                let story = storyTitle(work.title ?? "")
                guard story.count >= 2 else { return nil }
                return Key(key: (artists[index]?.key ?? "") + "\u{0}" + fold(story), name: story)
            }
        }
    }

    /// Each work's name for a list of names, such as its artists: of a work's names, the one most
    /// works in the list share, then the one it lists first.
    static func primaryNames(_ works: [Work], of names: (Work) -> [String]) -> [(key: String, name: String)?] {
        primaryNames(lists: works.map(names))
    }

    /// The same for lists of names already read, as image and video mode give them.
    static func primaryNames(lists names: [[String]]) -> [(key: String, name: String)?] {
        let lists = names.map { names in
            var seen = Set<String>()
            return names.compactMap { name -> (key: String, name: String)? in
                let key = fold(name)
                guard !key.isEmpty, !anonymous.contains(key), seen.insert(key).inserted else { return nil }
                return (key, name)
            }
        }
        var counts: [String: Int] = [:]
        for list in lists { for item in list { counts[item.key, default: 0] += 1 } }
        return lists.map { list in
            guard list.count > 1 else { return list.first }
            return list.enumerated().max { first, second in
                let a = counts[first.element.key, default: 0], b = counts[second.element.key, default: 0]
                return a != b ? a < b : first.offset > second.offset
            }?.element
        }
    }

    /// Names that say nobody in particular never make a group.
    static let anonymous: Set<String> = ["anonymous", "unknown", "unknown artist", "unknown_artist", "artist_request", "original", "various", "n/a"]

    /// Names repeat across a folder (one artist, many works), so each is folded once.
    static func fold(_ text: String) -> String {
        if let known = foldCache.object(forKey: text as NSString) { return known as String }
        let folded = text.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        foldCache.setObject(folded as NSString, forKey: text as NSString)
        return folded
    }

    private static func cache(_ limit: Int) -> NSCache<NSString, NSString> {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = limit
        return cache
    }
    private static let foldCache = cache(50_000)
    private static let naturalCache = cache(50_000)

    private static func displayTitle(_ work: Work) -> String { work.hasTitle ? (work.title ?? "") : String(work.galleryId) }

    /// A key whose plain order is natural order: case and width folded, and every run of digits
    /// padded, so "Part 2" sorts before "Part 10" without a locale-aware compare per step.
    static func naturalKey(_ text: String) -> String {
        if let known = naturalCache.object(forKey: text as NSString) { return known as String }
        var key = ""
        var digits = ""
        func flush() {
            guard !digits.isEmpty else { return }
            let trimmed = digits.drop { $0 == "0" }
            key += String(repeating: "0", count: max(0, 12 - trimmed.count)) + (trimmed.isEmpty ? "" : trimmed)
            digits = ""
        }
        for scalar in fold(text).unicodeScalars {
            // Folding has turned full-width digits into these.
            if ("0"..."9").contains(scalar) {
                digits.unicodeScalars.append(scalar)
            } else {
                flush()
                key.unicodeScalars.append(scalar)
            }
        }
        flush()
        naturalCache.setObject(key as NSString, forKey: text as NSString)
        return key
    }

    // MARK: Story titles

    /// A title without what tells one part of a story from another: notes in brackets, such as a
    /// circle, an event or a translator, an English title after " | ", and a part number or
    /// part word at the end. "Summer Days 2", "Summer Days Vol.3" and "Summer Days 後編" all
    /// read "Summer Days". Remembered, since a folder asks for the same titles again and again.
    static func storyTitle(_ title: String) -> String {
        if let known = storyCache.object(forKey: title as NSString) { return known as String }
        var text = title
        if let bar = text.range(of: " | ") { text = String(text[..<bar.lowerBound]) }
        // Innermost first, so "[Circle (Artist)]" goes whole.
        while text.unicodeScalars.contains(where: openers.contains) {
            let bare = replace(brackets, in: text, with: " ")
            guard bare != text else { break }
            text = bare
        }
        text = trimmed(text)
        // Most titles end in a plain word; only one that could end in a part marker is matched.
        while let last = text.unicodeScalars.last, partFinals.contains(last) {
            var shorter = text
            for pattern in partEndings { shorter = trimmed(replace(pattern, in: shorter, with: "")) }
            guard shorter != text, !shorter.isEmpty else { break }
            text = shorter
        }
        storyCache.setObject(text as NSString, forKey: title as NSString)
        return text
    }

    private static let storyCache = cache(50_000)
    private static let openers = CharacterSet(charactersIn: "[({【（〔")
    /// The last characters a part marker can end with.
    private static let partFinals = CharacterSet.decimalDigits
        .union(CharacterSet(charactersIn: "ivxIVX一二三四五六七八九十百話巻章部編弾幕篇上中下편화권부전nN"))

    private static func replace(_ pattern: NSRegularExpression, in text: String, with template: String) -> String {
        pattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }

    private static func expression(_ pattern: String) -> NSRegularExpression {
        // The patterns are fixed; one that does not compile is a mistake in this file.
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    private static let brackets = expression(#"[\[\(\{【（〔][^\[\(\{【（〔\]\)\}】）〕]*[\]\)\}】）〕]"#)
    private static let separators = #"[\s\-~～:：・,_#]"#
    private static let partEndings = [
        // 2, Vol. 3, Part 4, 第5話, 3권, #6
        separators + #"*(?:(?:vol(?:ume)?|part|chapter|ch|episode|ep|act|no|book|season|第)\.?\s*)?[0-9０-９]+(?:\.[0-9]+)?\s*(?:話|巻|章|部|編|弾|幕|편|화|권|부)?$"#,
        // Roman numerals stand apart from the word before them: "Days II", never "Sex".
        separators + #"+(?:i{1,3}|iv|vi{0,3}|ix|x)$"#,
        // 第三話, その二, " 三"
        #"(?:第[一二三四五六七八九十百]+[話巻章部編幕]?|(?:其の|その|其ノ)[一二三四五六七八九十]+|"# + separators + #"+[一二三四五六七八九十]+)$"#,
        separators + #"*(?:前編|中編|後編|前篇|中篇|後篇|上巻|中巻|下巻|完結編|最終話|総集編|番外編|전편|중편|후편|완결편|외전|zenpen|chuuhen|kouhen|kanketsuhen)$"#,
        // 上 / 中 / 下 only after a gap, so a title ending in the character is kept.
        separators + #"+[上中下]$"#,
    ].map(expression)

    private static let trimmedCharacters = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-~～:：・,_#"))
    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: trimmedCharacters).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

extension Work {
    /// The names the comics feed's runs read: the work's artists, or its groups (circles) when its
    /// artist field is empty.
    var artistNames: [String] {
        let artists = Self.names(artists)
        return artists.isEmpty ? Self.names(groups) : artists
    }
    /// The names a Saved folder groups By Artist: the work's artists alone, never its circle.
    var artistOnlyNames: [String] { Self.names(artists) }
    /// The names a Saved folder groups automatically and sorts by artist with: the work's
    /// artists, or its groups (circles) when it names no artist, or only names that say nobody
    /// in particular. A circle and an artist whose names fold alike are one name, so they share
    /// a group.
    var folderArtistNames: [String] {
        let artists = Self.names(artists)
        let named = artists.contains { name in
            let key = FolderArrangement.fold(name)
            return !key.isEmpty && !FolderArrangement.anonymous.contains(key)
        }
        return named ? artists : Self.names(groups)
    }
    var seriesNames: [String] { Self.names(series) }
    fileprivate static func names(_ value: String?) -> [String] {
        guard let value, !value.isEmpty else { return [] }
        return value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

// MARK: - What a works screen shows

/// Everything the works grid shows, worked out from the works read: the categories, the works in
/// the order shown (the viewer pages through them in that order) and, when grouped, the lines.
struct WorksLayout: Equatable, Sendable {
    var categories: [CategoryCount] = []
    var works: [Work] = []
    var lines: [FolderArrangement.Line] = []

    struct CategoryCount: Equatable, Sendable { let key: String; let count: Int }

    /// Pure, and slow for a large folder, so it runs off the main thread.
    static func make(scope: [Work], category: String, arrangement: FolderArrangement?, page: FolderArrangement.GroupPage?) -> WorksLayout {
        var counts: [String: Int] = [:]
        for work in scope {
            let key = GalleryCategory.key(work.type ?? "")
            if !key.isEmpty { counts[key, default: 0] += 1 }
        }
        let categories = counts.map { CategoryCount(key: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.key < $1.key }
        // A group's page takes its works from the whole folder, as the strip that opened it did.
        var shown = scope
        if let page { shown = FolderArrangement.members(of: page, in: scope, sort: arrangement?.sort ?? .saved) }
        if !category.isEmpty { shown = shown.filter { GalleryCategory.key($0.type ?? "") == category } }
        guard page == nil, let arrangement, !arrangement.isPlain else { return WorksLayout(categories: categories, works: shown) }
        let lines = arrangement.lines(shown)
        return WorksLayout(categories: categories, works: lines.flatMap(\.works), lines: arrangement.grouping == .none ? [] : lines)
    }
}

/// The last works each library screen showed, so going back into a folder shows them at once
/// while they are read again. Arrays are shared with the screens, not copied.
@MainActor enum WorksScreenCache {
    struct Entry { let scope: [Work]; let folders: [Folder]; let arrangement: FolderArrangement; let layout: WorksLayout }
    private static var entries: [String: Entry] = [:]
    private static var recent: [String] = []
    private static let limit = 6

    static func entry(_ key: String) -> Entry? { entries[key] }
    static func store(_ entry: Entry, for key: String) {
        entries[key] = entry
        recent.removeAll { $0 == key }
        recent.append(key)
        while recent.count > limit { entries[recent.removeFirst()] = nil }
    }
}

// MARK: - Storage

extension AppDatabase {
    static func arrangementKey(_ db: Database, folderId: Int64?) throws -> String? {
        guard let folderId else { return FolderArrangement.keyPrefix + FolderArrangement.allKey }
        return try String.fetchOne(db, sql: "SELECT sync_id FROM folders WHERE id = ?", arguments: [folderId]).map { FolderArrangement.keyPrefix + $0 }
    }

    /// Read with the folder's works, so a choice made on another device shows when it syncs.
    static func fetchArrangement(_ db: Database, folderId: Int64?) throws -> FolderArrangement {
        guard let key = try arrangementKey(db, folderId: folderId),
              let data = try Data.fetchOne(db, sql: "SELECT value FROM library_order WHERE key = ?", arguments: [key]) else { return FolderArrangement() }
        return (try? JSONDecoder().decode(FolderArrangement.self, from: data)) ?? FolderArrangement()
    }

    func arrangement(folderId: Int64?) throws -> FolderArrangement {
        try dbWriter.read { try Self.fetchArrangement($0, folderId: folderId) }
    }

    /// The default keeps no row, so a folder nobody arranged syncs nothing.
    func setArrangement(_ arrangement: FolderArrangement, folderId: Int64?) throws {
        try dbWriter.write { db in
            // A folder that has not synced yet gets its identity now, as a smart folder's rule does.
            let key = FolderArrangement.keyPrefix + (try folderId.map { try Self.folderIdentity($0, db: db) } ?? FolderArrangement.allKey)
            if arrangement.isDefault {
                try db.execute(sql: "DELETE FROM library_order WHERE key = ?", arguments: [key])
            } else {
                try db.execute(sql: "INSERT OR REPLACE INTO library_order VALUES (?, ?)", arguments: [key, try JSONEncoder().encode(arrangement)])
            }
        }
    }
}

// MARK: - Views

/// The sort and group menus over a folder's works, beside its category.
struct FolderArrangementMenus: View {
    let arrangement: FolderArrangement
    let change: (FolderArrangement) -> Void

    var body: some View {
        BrowseFilterMenu(title: arrangement.sort.title, icon: "arrow.up.arrow.down") {
            Picker(L10n.text("Sort"), selection: Binding(get: { arrangement.sort }, set: { sort in
                var next = arrangement; next.sort = sort; change(next)
            })) {
                ForEach(FolderArrangement.Sort.allCases) { Label($0.title, systemImage: $0.icon).tag($0) }
            }
        }
        .accessibilityLabel(L10n.text("folder.sort.label", arrangement.sort.title))
        .accessibilityIdentifier("works.sort")
        BrowseFilterMenu(title: arrangement.grouping == .none ? L10n.text("folder.group.menu") : arrangement.grouping.title, icon: arrangement.grouping.icon) {
            Picker(L10n.text("folder.group.menu"), selection: Binding(get: { arrangement.grouping }, set: { grouping in
                var next = arrangement; next.grouping = grouping; change(next)
            })) {
                ForEach(FolderArrangement.Grouping.allCases) { Label($0.title, systemImage: $0.icon).tag($0) }
            }
        }
        .accessibilityLabel(L10n.text("folder.group.label", arrangement.grouping.title))
        .accessibilityIdentifier("works.group")
    }
}

/// One group as the comics feed shows an artist's run: a heading that opens the group's page
/// over a sideways strip of its first works, ending in a More tile when there are more.
struct WorkGroupStrip<Card: View>: View {
    @Environment(\.artworkCellStyle) private var style
    let group: FolderArrangement.Group
    let open: () -> Void
    @ViewBuilder let card: (Work) -> Card

    /// A strip never lays out more than this; the rest are on the group's page.
    static var shownLimit: Int { 20 }

    var body: some View {
        let shown = group.works.prefix(Self.shownLimit)
        AuthorRunCard(artist: group.title, count: group.works.count, openArtist: open, icon: group.grouping.groupIcon, caption: caption,
                      hint: L10n.text("folder.group.openHint"), showsArtists: group.grouping == .series) {
            ForEach(shown) { work in card(work).frame(width: style.stripWidth) }
            if group.works.count > shown.count {
                Button(action: open) {
                    VStack(spacing: 6) {
                        Image(systemName: "chevron.right.circle.fill").font(.title)
                        Text(L10n.text("folder.group.more")).font(.subheadline.weight(.semibold))
                        Text(L10n.text("folder.group.moreCount", (group.works.count - shown.count).formatted())).font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(width: style.stripWidth).frame(maxHeight: .infinity)
                    .aspectRatio(0.72, contentMode: .fit)
                    .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: max(8, style.radius(12)), style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("works.group.more")
            }
        }
    }

    private var caption: String {
        let count = L10n.text("%@ works", group.works.count.formatted())
        guard let date = ISO8601DateFormatter().date(from: group.lastSaved) else { return count }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: L10n.language)
        formatter.unitsStyle = .short
        return count + " · " + L10n.text("folder.group.lastSaved", formatter.localizedString(for: date, relativeTo: Date()))
    }
}

/// Cards in one row of the grid's columns.
struct WorkRows<Card: View>: View {
    @Environment(\.artworkCellStyle) private var style
    let works: [Work]
    let spacing: CGFloat
    @ViewBuilder let card: (Work) -> Card

    var body: some View {
        HStack(alignment: .top, spacing: spacing) {
            ForEach(works) { work in card(work).frame(width: style.width) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Grey cards in the grid's shape while a folder is read, instead of a "No Works" that is not true.
struct WorksSkeleton: View {
    @State private var dim = false
    var body: some View {
        ArtworkGrid(mode: .manga) { _ in
            ForEach(0..<8, id: \.self) { _ in
                GalleryCardLayout(title: "Placeholder title", artists: "Artist", language: "", showsLanguage: false) {
                    Color(uiColor: .secondarySystemFill)
                }
                .redacted(reason: .placeholder)
            }
        }
        .opacity(dim ? 0.55 : 1)
        .animation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: dim)
        .onAppear { dim = true }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text("Loading"))
        .accessibilityIdentifier("works.loading")
    }
}

/// A grouped folder's grid, row by row: loose works cut into rows of the grid's columns, each its
/// own row so a long folder stays lazy, and each group one strip. A row is named by its first
/// work, which is how a work is scrolled to.
struct WorkRow: Identifiable {
    enum Content { case cards([Work]), group(FolderArrangement.Group) }
    let id: Int64
    let content: Content

    func contains(_ galleryID: Int64) -> Bool {
        switch content {
        case .cards(let works): works.contains { $0.galleryId == galleryID }
        case .group(let group): group.works.contains { $0.galleryId == galleryID }
        }
    }

    static func rows(_ lines: [FolderArrangement.Line], columns: Int) -> [WorkRow] {
        let columns = max(1, columns)
        var rows: [WorkRow] = []
        for line in lines {
            switch line {
            case .loose(_, let works):
                for start in stride(from: 0, to: works.count, by: columns) {
                    let cards = Array(works[start..<min(start + columns, works.count)])
                    rows.append(WorkRow(id: cards[0].galleryId, content: .cards(cards)))
                }
            case .group(let group):
                guard let first = group.works.first else { continue }
                rows.append(WorkRow(id: first.galleryId, content: .group(group)))
            }
        }
        return rows
    }
}

/// A grouped grid's rows, cut once per layout and column count rather than on every redraw.
/// Written while the grid lays out, so it is a reference and not state that redraws.
@MainActor final class WorkRowCache {
    private var version = -1
    private var columns = 0
    private var cached: [WorkRow] = []
    private(set) var lastColumns = 2

    /// `version` changes with each new layout; comparing thousands of works would cost what it saves.
    func rows(_ lines: [FolderArrangement.Line], version: Int, columns: Int) -> [WorkRow] {
        lastColumns = columns
        if columns != self.columns || version != self.version {
            self.version = version
            self.columns = columns
            cached = WorkRow.rows(lines, columns: columns)
        }
        return cached
    }
}
