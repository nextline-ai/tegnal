import SwiftUI

/// A comics feed sometimes lists many works by one artist at once, which pushes everything else
/// down. Three or more works by one artist, each within a few works of the one before, are
/// shown as one row with the artist's name instead of a card each.
enum AuthorRuns {
    /// Works by one artist that make a run: three, and always more than a row holds, so a run
    /// never replaces what would fit in a single row anyway (four in three columns).
    static func minimum(columns: Int) -> Int { max(3, columns + 1) }
    /// Other works allowed between two of the artist's works in one run.
    static let allowedGap = 5

    /// Settings › Explore & Search › Group Works by Artist, on unless a person turned it off. Comics
    /// mode keeps it in its preferences (`ReaderPreferences.defaults`), image mode in its own
    /// (`ReaderPreferences.booruDefaults`), as their other Explore switches are kept.
    static let preferenceKey = "explore.groupsArtists"
    static let booruPreferenceKey = "booru.groupsArtists"
    static func isOn(booru: Bool) -> Bool {
        let store = booru ? ReaderPreferences.booruDefaults : ReaderPreferences.defaults
        return store.object(forKey: booru ? booruPreferenceKey : preferenceKey) as? Bool ?? true
    }

    /// Settings › Explore & Search › Group Unknown Artists Together, off unless a person turned it
    /// on: works that name no artist are mostly by different people, so they stay cards. Kept per
    /// mode beside Group Works by Artist, and only read while that is on.
    static let unknownPreferenceKey = "explore.groupsUnknownArtists"
    static let booruUnknownPreferenceKey = "booru.groupsUnknownArtists"
    static func groupsUnknown(booru: Bool) -> Bool {
        let store = booru ? ReaderPreferences.booruDefaults : ReaderPreferences.defaults
        return store.object(forKey: booru ? booruUnknownPreferenceKey : unknownPreferenceKey) as? Bool ?? false
    }

    /// Whether a feed folds one artist's works into runs: only with the switch on, and never in a
    /// feed that is one artist's own (their page, or a search for them), whose works are all theirs.
    static func groups(enabled: Bool, oneArtist: Bool = false, query: String, artists: [[String]?]) -> Bool {
        guard enabled, !oneArtist else { return false }
        return !searchesOneArtist(query, artists: artists)
    }

    /// One artist's works close together, as positions in the list.
    struct Run: Equatable {
        let artist: String
        let members: [Int]
        /// Works whose artist nobody named: their run has no artist page to open.
        var unknown = false
    }

    /// A line of the feed: a row of cards, or one artist's run.
    enum Row: Equatable {
        case works([Int])
        case run(Run)

        /// The first position the line shows, which names it in the list.
        var first: Int {
            switch self {
            case .works(let positions): positions[0]
            case .run(let run): run.members[0]
            }
        }

        /// The run the line shows, if it is one.
        var run: Run? {
            if case .run(let run) = self { return run }
            return nil
        }

        /// Every position the line shows.
        var positions: [Int] {
            switch self {
            case .works(let positions): positions
            case .run(let run): run.members
            }
        }

        func shifted(by amount: Int) -> Row {
            switch self {
            case .works(let positions): .works(positions.map { $0 + amount })
            case .run(let run): .run(Run(artist: run.artist, members: run.members.map { $0 + amount }, unknown: run.unknown))
            }
        }
    }

    /// Runs among works whose artists are known; nil is a work not loaded yet, which never
    /// joins a run but counts as a work between two of one. A loaded work that names no artist, or
    /// only a name that says nobody in particular ("anonymous", "original", "n/a":
    /// `FolderArrangement.anonymous`), stays a card, counting as a work between, unless `unknown`
    /// lets it run with the others like it (Group Unknown Artists Together): such works are mostly
    /// by different people. A work by several artists can join a run for any of them, and joins
    /// one run at most: the longer one wins, then the earlier.
    static func runs(artists: [[String]?], columns: Int = 2, unknown: Bool = false) -> [Run] {
        let least = minimum(columns: columns)
        var positions: [String: [Int]] = [:]
        var names: [String: String] = [:]
        let unknownKey = FolderArrangement.unknownArtistKey
        for (index, artists) in artists.enumerated() {
            guard let artists else { continue }
            var seen = Set<String>()
            var named = false
            for name in artists {
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                let key = trimmed.lowercased()
                guard !key.isEmpty, !FolderArrangement.anonymous.contains(key) else { continue }
                named = true
                guard seen.insert(key).inserted else { continue }
                positions[key, default: []].append(index)
                if names[key] == nil { names[key] = trimmed }
            }
            if !named && unknown { positions[unknownKey, default: []].append(index) }
        }
        var candidates: [(key: String, members: [Int])] = []
        for (key, list) in positions {
            for chain in chains(list, minimum: least) { candidates.append((key: key, members: chain)) }
        }
        candidates.sort { first, second in
            if first.members.count != second.members.count { return first.members.count > second.members.count }
            if first.members[0] != second.members[0] { return first.members[0] < second.members[0] }
            return first.key < second.key
        }
        var taken = Set<Int>()
        var accepted: [Run] = []
        for candidate in candidates {
            for chain in chains(candidate.members.filter { !taken.contains($0) }, minimum: least) {
                taken.formUnion(chain)
                let unknown = candidate.key == unknownKey
                accepted.append(Run(artist: unknown ? FolderArrangement.unknownArtistName : names[candidate.key] ?? candidate.key, members: chain, unknown: unknown))
            }
        }
        return accepted.sorted { $0.members[0] < $1.members[0] }
    }

    /// The artists runs are made from, with each work kept as a card standing as one not loaded
    /// yet: it counts as a work between two of a run but joins none. A work stays a card once its
    /// row has been scrolled with; a run taking it later moved the rows on screen, and every row
    /// above the screen, while the list was scrolled.
    static func artists(_ artists: [[String]?], keptAsCards: (Int) -> Bool) -> [[String]?] {
        artists.indices.map { keptAsCards($0) ? nil : artists[$0] }
    }

    /// A search for one artist lists that artist's works, which are never folded into a run of
    /// theirs: an `artist:` term, or words that are the name of an artist of the first works found
    /// ("Some Artist", "some_artist" and "artist:some_artist" all count).
    static func searchesOneArtist(_ text: String, artists: [[String]?]) -> Bool {
        let terms = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return false }
        if terms.filter({ $0.lowercased().hasPrefix("artist:") }).count == 1 { return true }
        // Other namespaced terms (a language, a tag) narrow the search; the free words must name the artist.
        let words = terms.filter { !$0.contains(":") }
        guard !words.isEmpty else { return false }
        let wanted = name(words.joined(separator: " "))
        return artists.prefix(24).contains { $0?.contains { name($0) == wanted } ?? false }
    }

    private static func name(_ text: String) -> String {
        text.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")).lowercased()
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Ascending positions split where too many works lie between two, keeping long enough parts.
    private static func chains(_ list: [Int], minimum: Int) -> [[Int]] {
        var result: [[Int]] = []
        var current: [Int] = []
        for position in list {
            if let last = current.last, position - last > allowedGap + 1 {
                if current.count >= minimum { result.append(current) }
                current = []
            }
            current.append(position)
        }
        if current.count >= minimum { result.append(current) }
        return result
    }

    /// Lines for `count` works in `columns` columns. A run takes the place of its first work;
    /// one that starts partway through a row comes after that row, so no row is left short.
    static func rows(count: Int, runs: [Run], columns: Int) -> [Row] {
        let columns = max(1, columns)
        var starts: [Int: Run] = [:]
        var grouped = Set<Int>()
        for run in runs {
            starts[run.members[0]] = run
            grouped.formUnion(run.members)
        }
        var rows: [Row] = []
        var row: [Int] = []
        var waiting: [Run] = []
        for index in 0..<max(0, count) {
            if let run = starts[index] {
                if row.isEmpty { rows.append(.run(run)) } else { waiting.append(run) }
                continue
            }
            guard !grouped.contains(index) else { continue }
            row.append(index)
            if row.count == columns {
                rows.append(.works(row)); row = []
                rows += waiting.map(Row.run); waiting = []
            }
        }
        if !row.isEmpty { rows.append(.works(row)) }
        rows += waiting.map(Row.run)
        return rows
    }

    /// Where a long list can drop the works before it without moving a single line after it:
    /// the first position of a line at or after `target` from which the rest lays out exactly as
    /// it does now. Nil when no such line is found among the next few.
    static func cut(rows: [Row], artists: [[String]?], columns: Int, groups: Bool, unknown: Bool = false, atLeast target: Int) -> Int? {
        var tries = 0
        for (index, row) in rows.enumerated() where row.first >= target {
            let start = row.first
            let rest = Array(artists[start...])
            let laid = Self.rows(count: rest.count, runs: groups ? runs(artists: rest, columns: columns, unknown: unknown) : [], columns: columns)
            if laid == rows[index...].map({ $0.shifted(by: -start) }) { return start }
            tries += 1
            if tries == 8 { return nil }
        }
        return nil
    }

}

/// One artist's run: their name, which opens their works, over a strip of the works' cards.
struct AuthorRunCard<Card: View>: View {
    @Environment(\.artworkCellStyle) private var style
    let artist: String
    let count: Int
    /// Nil for a run of works without an artist: there is no page of theirs to open.
    let openArtist: (() -> Void)?
    /// A folder's groups use the same card for a story or a series, with their own icon and words.
    var icon = "person.crop.rectangle.stack"
    var caption: String? = nil
    var hint: String? = nil
    var showsArtists = false
    @ViewBuilder let cards: () -> Card

    private var heading: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.body.weight(.semibold)).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(artist).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                Text(caption ?? L10n.text("%@ works in a row", String(count))).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if openArtist != nil {
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
        }.contentShape(Rectangle())
    }

    var body: some View {
        // Strip cards are the grid's cards, sized and lettered alike; the header names the
        // artist, so each card repeating it is noise.
        var strip = style
        strip.showsArtists = showsArtists
        strip.width = style.stripWidth
        strip.listsTags = false
        return VStack(alignment: .leading, spacing: 10) {
            Group {
                if let openArtist {
                    Button(action: openArtist) { heading }.buttonStyle(.plain)
                        .accessibilityHint(hint ?? L10n.text("Shows all works by this artist"))
                } else {
                    heading
                }
            }
            .padding(.horizontal, 12)
            .accessibilityElement(children: .combine)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: style.spacing) { cards() }
                    .padding(.horizontal, 12)
            }
            .environment(\.artworkCellStyle, strip)
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: max(12, style.radius(14)), style: .continuous))
    }
}
