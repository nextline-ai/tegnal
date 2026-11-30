import Foundation

enum TasteSignal: String, Sendable {
    case dismissed, restored
    /// Put in Up Next (the reading list). Older app versions read it as a plain open.
    case queued
}

/// Why a work was chosen, in terms a person can check against their own activity.
enum RecommendationWhy: Hashable, Sendable {
    case taste(String), recent(String), hidden(String), comeback(String), pair(String, String)
    case person(String, RecapPerson.Role, Int), novel(String), similar(String), popular
    var icon: String {
        switch self {
        case .taste: "heart"
        case .recent: "flame"
        case .hidden: "sparkles"
        case .comeback: "arrow.uturn.backward"
        case .pair: "link"
        case .person: "paintpalette"
        case .novel: "safari"
        case .similar: "square.on.square"
        case .popular: "chart.line.uptrend.xyaxis"
        }
    }
    /// A few words that fit under a card.
    var label: String {
        switch self {
        case .taste(let tag), .recent(let tag), .hidden(let tag), .comeback(let tag), .novel(let tag), .similar(let tag): RecapText.tag(tag)
        case .pair(let first, let second): RecapText.tag(first) + " × " + RecapText.tag(second)
        case .person(let name, _, _): RecapText.tag(name).capitalized
        case .popular: L10n.text("Popular now")
        }
    }
    /// The full sentence, drawn only from counted facts.
    var sentence: String {
        switch self {
        case .taste(let tag): L10n.text("You often save works tagged %@.", RecapText.tag(tag))
        case .recent(let tag): L10n.text("You have been saving %@ lately.", RecapText.tag(tag))
        case .hidden(let tag): L10n.text("You keep saving %@ without searching for it.", RecapText.tag(tag))
        case .comeback(let tag): L10n.text("You loved %@ before and haven't visited in a while.", RecapText.tag(tag))
        case .pair(let first, let second): L10n.text("%@ and %@ often appear together in what you save.", RecapText.tag(first), RecapText.tag(second))
        case .person(let name, _, let count): L10n.text("You saved %@ works by %@.", String(count), RecapText.tag(name).capitalized)
        case .novel(let tag): L10n.text("A step outside your usual taste, by way of %@.", RecapText.tag(tag))
        case .similar(let tag): L10n.text("Close to the work you picked, through %@.", RecapText.tag(tag))
        case .popular: L10n.text("Popular on this site while we learn your taste.")
        }
    }
}

extension TasteRecommendation {
    var reachesOut: Bool {
        if novel || reason.discovery { return true }
        if case .comeback = why { return true }
        return false
    }
    /// Three works that can fail independently: something current, something
    /// from long-standing taste and something new, never on one shared reason.
    static func picks(from items: [TasteRecommendation], count: Int = 3) -> [TasteRecommendation] {
        var chosen: [TasteRecommendation] = [], reasons = Set<String>()
        func take(_ matches: (TasteRecommendation) -> Bool) {
            guard chosen.count < count, let item = items.first(where: { candidate in matches(candidate) && !reasons.contains(candidate.reason.name) && !chosen.contains { $0.id == candidate.id } }) else { return }
            chosen.append(item); reasons.insert(item.reason.name)
        }
        take { item in
            switch item.why { case .recent, .person: true; default: false }
        }
        take { !$0.reachesOut }
        take(\.reachesOut)
        while chosen.count < count {
            let before = chosen.count
            take { _ in true }
            if chosen.count == before { reasons.removeAll(); take { _ in true } }
            if chosen.count == before { break }
        }
        return chosen
    }
}

/// Today's picks change once a day. Within a day they stay put; the next day the works picked
/// on recent days step aside, and newer works are favored alongside relevance.
enum TodayPicks {
    /// Picks from the last week stay out of the following days while there is enough else.
    static let memory = 21

    struct Stored: Codable, Equatable, Sendable {
        var day: String
        var ids: [String]
        var earlier: [String] = []
        /// When the day's picks were first chosen; across devices the earliest choice wins.
        var chosenAt: Double? = nil
        /// Work key → the seed it came through, so another device can explain it the same way.
        var reasons: [String: String]? = nil
    }

    /// The day's picks to follow: this device's, unless another device chose today earlier.
    static func adopted(local: Stored?, remote: [Stored], today: String) -> Stored? {
        let candidates = ([local].compactMap { $0 } + remote).filter { $0.day == today && !$0.ids.isEmpty }
        guard let first = candidates.min(by: { ($0.chosenAt ?? .infinity, $0.ids.joined()) < ($1.chosenAt ?? .infinity, $1.ids.joined()) }) else { return local }
        var value = first
        // Keep this device's memory of earlier days so they keep stepping aside.
        if let local { value.earlier = Array(Set(local.earlier).union(first.earlier)).sorted() }
        return value
    }

    static func day(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Chooses from the ranked [items] and returns what to remember for the rest of the day.
    static func choose(from items: [TasteRecommendation], stored: Stored?, today: String, count: Int = 3, now: Double = Date().timeIntervalSince1970) -> (picks: [TasteRecommendation], stored: Stored) {
        let earlier = stored.map { $0.day == today ? $0.earlier : Array(($0.earlier + $0.ids).suffix(memory)) } ?? []
        var kept: [TasteRecommendation] = []
        if let stored, stored.day == today {
            kept = stored.ids.compactMap { id in items.first { $0.id == id } }
            if kept.count >= count { return (Array(kept.prefix(count)), stored) }
        }
        let skipped = Set(earlier).union(kept.map(\.id))
        var pool = items.filter { !skipped.contains($0.id) }
        if pool.count < count * 2 { pool = items.filter { item in !kept.contains { $0.id == item.id } } }
        let picks = kept + TasteRecommendation.picks(from: ordered(pool, day: today), count: count - kept.count)
        let chosenAt = stored.flatMap { $0.day == today ? $0.chosenAt : nil } ?? now
        let reasons = Dictionary(uniqueKeysWithValues: picks.map { ($0.id, $0.reason.name) })
        return (picks, Stored(day: today, ids: picks.map(\.id), earlier: earlier, chosenAt: chosenAt, reasons: reasons))
    }

    /// Relevance (the feed's order), freshness (newer numbers on the same source) and a small
    /// change from day to day.
    static func ordered(_ items: [TasteRecommendation], day: String) -> [TasteRecommendation] {
        let count = Double(max(1, items.count - 1))
        var freshness: [String: Double] = [:]
        for (_, group) in Dictionary(grouping: items, by: \.item.source) {
            let newest = group.sorted { $0.item.id > $1.item.id }
            let span = Double(max(1, newest.count - 1))
            for (rank, item) in newest.enumerated() { freshness[item.id] = 1 - Double(rank) / span }
        }
        func value(_ index: Int, _ item: TasteRecommendation) -> Double {
            0.4 * (1 - Double(index) / count) + 0.45 * (freshness[item.id] ?? 0) + 0.15 * jitter(day + "\n" + item.id)
        }
        return items.enumerated().map { ($0.element, value($0.offset, $0.element)) }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    /// A stable number in 0..<1 for the same text on every launch.
    static func jitter(_ text: String) -> Double {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return Double(hash % 10_000) / 10_000
    }
}

/// One line of the explanation sheet. `strength` is relative within a work.
struct RecommendationFactor: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable { case tag, person, boosted, reduced, fresh }
    var kind: Kind
    var name: String
    var key: String
    var strength: Double
    var id: String { kind.rawValue + key }
}

struct TasteLearnedTag: Identifiable, Hashable, Sendable {
    var source: String
    var name: String
    /// Recency-weighted evidence. Saves count most, then finished and long views.
    var weight: Double
    var saves = 0
    var recent = 0
    var id: String { TasteControl.tagKey(source: source, tag: name) }
}

struct TasteLearnedPerson: Identifiable, Hashable, Sendable {
    var source: String
    var name: String
    var role: RecapPerson.Role
    var weight: Double
    var saves = 0
    var id: String { role.rawValue + TasteControl.tagKey(source: source, tag: name) }
    var query: String {
        let spoken = name.replacingOccurrences(of: " ", with: "_")
        return source == MangaUrls.source ? role.rawValue + ":" + spoken : spoken
    }
    var key: String { TasteControl.tagKey(source: source, tag: query) }
}

/// A named row of the Smart tab. Every shelf states why it exists.
struct TasteShelfPlan: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable { case recent, person, pair, hidden, comeback }
    var kind: Kind
    var source: String
    var seed: TasteTag
    var why: RecommendationWhy
    var id: String { kind.rawValue + seed.id }
    var title: String {
        switch why {
        case .recent(let tag): RecapText.tag(tag)
        case .person(let name, _, _): RecapText.tag(name).capitalized
        case .pair(let first, let second): RecapText.tag(first) + " × " + RecapText.tag(second)
        case .hidden(let tag): RecapText.tag(tag)
        case .comeback(let tag): L10n.text("Back to %@", RecapText.tag(tag))
        default: why.label
        }
    }
}

/// Every weight of the taste model in one place. Flutter's `TasteWeights` holds the same
/// numbers; both apps' tests pin the results. Reasoning: docs/features/taste-algorithm.md.
enum TasteWeights {
    /// A dislike fades more slowly than a like: half its pull after three months.
    static let dislikeHalfLife = 90.0
    /// Not interested lands mostly on who made the work.
    static let artistShare = 0.8
    /// A circle beside named artists; with no artist named, the circle takes `artistShare`.
    static let groupShare = 0.3
    static let seriesShare = 0.15
    static let characterShare = 0.05
    /// Per tag and per *further* artist: the first artist behind a disliked tag adds nothing.
    static let tagShare = 0.15
    /// A comic opened and left on its first page, by an artist never read or saved.
    static let bounce = 0.1
    /// Fewer pages than this was not a read.
    static let readPages = 2
    /// Later readings of a work add this share of a first reading, at most `rereads` times.
    static let reread = 0.35
    static let rereads = 2
    /// Image viewing: only deliberate actions count; a bare view is worth nothing.
    static let actions: [String: Double] = ["zoom": 0.2, "download": 0.5, "share": 0.5]
    static let actionCap = 0.7
    /// How much an everywhere tag is discounted (1 would discount it to nothing).
    static let ubiquity = 0.8
    /// Credits that name nobody in particular.
    static let anonymous: Set<String> = ["anonymous", "unknown", "unknown_artist", "artist_request", "original"]

    // Ideas taken from X's open recommender (2026-12-01): several actions predicted per
    // candidate, the latest actions as their own input, shown-but-ignored fatigue and an
    // author decay down to a floor. The numbers are judgement, not fitted.
    /// Per-author action estimates lean on the mode's average as this many works.
    static let actionPrior = 4.0
    /// Each action's lift over the mode's average: saving, reading through (comics) or acting
    /// on an image, and leaving a comic on its first page.
    static let saveWeight = 1.2
    static let readWeight = 0.8
    static let bounceWeight = 1.0
    /// A comic reading counts as read through when finished or this deep.
    static let readThrough = 0.8
    /// Current interest: the last positive actions, fading by half every three days.
    static let sessionLength = 20
    static let sessionHalfLife = 3.0
    static let sessionWeight = 0.6
    /// Works shown on screen stay out of the feed this many days; at most this many are kept.
    static let shownDays = 7.0
    static let shownLimit = 2000
    /// How long a showing of an artist's work is remembered (half-life, days).
    static let exposureHalfLife = 14.0
    /// Fatigue: showings that cost nothing, showings forgiven per work opened, and the curve.
    static let fatigueFree = 2.0
    static let fatiguePerOpen = 3.0
    static let fatigueScale = 4.0
    static let fatigueWeight = 0.5
    /// Feed order: each earlier pick by the same artist multiplies relevance by `authorDecay`,
    /// never below `authorFloor`.
    static let authorDecay = 0.6
    static let authorFloor = 0.25
    /// A discovery slot leans toward an artist the person has never met.
    static let newAuthorBoost = 0.1
    /// How much the saved library's tag match (the recommender before 2026-12) still counts.
    /// Lowered on purpose so current interest and per-artist actions lead.
    static let libraryMatch = 0.5
    /// Putting a work in the reading list: interest, less than a save.
    static let queueAdd = 0.4
    /// Reading or saving a work after putting it in the reading list: a deliberate return,
    /// added on top of the reading or save itself, once each.
    static let queueReturn = 0.3

    /// A comic reading's worth: zero below two pages, then depth, pace and finishing.
    static func read(_ dwell: TasteDwell) -> Double {
        guard dwell.pages >= readPages else { return 0 }
        let depth = dwell.total.map { min(1, Double(dwell.pages) / Double(max(readPages, $0))) } ?? min(1, Double(dwell.pages) / 24)
        let pace = min(1, dwell.seconds / 45)
        return pace * (0.2 + 0.4 * depth + (dwell.finished ? 0.2 : 0))
    }
    /// An image viewing's worth: only what was done with it.
    static func image(_ dwell: TasteDwell) -> Double {
        min(actionCap, Set(dwell.actions ?? []).sorted().reduce(0) { $0 + (actions[$1] ?? 0) })
    }
}

/// The parts of a work a signal can land on. Credits come from the work's own record
/// (`TasteItem.credits`), the saved library, namespaced comics tags and, on image sites,
/// tags that are known artist names. Everything else is a plain tag.
struct TasteFacets: Sendable {
    var artists: [String] = []
    var groups: [String] = []
    var series: [String] = []
    var characters: [String] = []
    var tags: [String] = []
    /// Who stands behind the work when tag dislikes are corroborated: its artists, else its
    /// circle, else the work itself (an unknown artist is never assumed to be a known one).
    var author: String

    init(key: String, item: TasteItem, tags: [String], library: RecapWorkInfo?, knownArtists: Set<String>) {
        var artists: [String] = [], groups: [String] = [], series: [String] = [], characters: [String] = []
        func add(_ list: inout [String], _ name: String) {
            let value = TasteTagPolicy.normalize(name)
            if !value.isEmpty, !TasteWeights.anonymous.contains(value), !list.contains(value) { list.append(value) }
        }
        for credit in item.credits ?? [] {
            guard let colon = credit.firstIndex(of: ":") else { continue }
            let name = String(credit[credit.index(after: colon)...])
            switch credit[..<colon] {
            case "artist": add(&artists, name)
            case "series": add(&series, name)
            case "character": add(&characters, name)
            case "group": add(&groups, name)
            default: break
            }
        }
        library?.artists.forEach { add(&artists, $0) }
        library?.series.forEach { add(&series, $0) }
        library?.characters.forEach { add(&characters, $0) }
        var plain: [String] = []
        for tag in tags {
            if let colon = tag.firstIndex(of: ":") {
                let name = String(tag[tag.index(after: colon)...])
                switch tag[..<colon] {
                case "artist": add(&artists, name); continue
                case "group": add(&groups, name); continue
                case "series", "parody": add(&series, name); continue
                case "character": add(&characters, name); continue
                default: break
                }
            }
            if knownArtists.contains(tag) { add(&artists, tag); continue }
            plain.append(tag)
        }
        let credited = Set(artists + series + characters + groups)
        self.artists = artists; self.groups = groups; self.series = series; self.characters = characters
        self.tags = plain.filter { !credited.contains($0) }
        author = !artists.isEmpty ? "artist:" + artists.sorted().joined(separator: ",")
            : !groups.isEmpty ? "group:" + groups.sorted().joined(separator: ",") : "work:" + key
    }
    static func key(source: String, role: String, name: String) -> String { TasteControl.tagKey(source: source, tag: role + ":" + name) }
    /// Facet keys: authors (artists and circles), series and characters.
    func keys(source: String) -> (authors: [String], series: [String], characters: [String]) {
        (artists.map { Self.key(source: source, role: "artist", name: $0) } + groups.map { Self.key(source: source, role: "group", name: $0) },
         series.map { Self.key(source: source, role: "series", name: $0) },
         characters.map { Self.key(source: source, role: "character", name: $0) })
    }
}

/// What the Smart feed put on screen, kept in the mode's taste database on this device
/// (never synced). Works shown stay out of the feed for a week; artists shown often and never
/// opened slowly tire.
struct TasteImpressions: Codable, Equatable, Sendable {
    static let key = "impressions"
    var epoch = ""
    /// Work key → when it was last counted as shown.
    var shown: [String: Double] = [:]
    /// Author facet key → showings, decayed to `updated`.
    var exposure: [String: Double] = [:]
    var updated: Double = 0

    private static func fade(_ seconds: Double) -> Double { pow(0.5, max(0, seconds) / 86400 / TasteWeights.exposureHalfLife) }

    /// Counts a work once per `shownDays`, and each of its authors once with it.
    /// Returns false when nothing changed.
    @discardableResult
    mutating func note(_ id: String, authors: [String], at now: Double) -> Bool {
        let window = TasteWeights.shownDays * 86400
        if let last = shown[id], now - last < window { return false }
        let factor = Self.fade(now - updated)
        exposure = exposure.compactMapValues { value in let next = value * factor; return next < 0.05 ? nil : next }
        updated = now
        for author in Set(authors) { exposure[author, default: 0] += 1 }
        shown[id] = now
        shown = shown.filter { now - $0.value < window }
        if shown.count > TasteWeights.shownLimit {
            let kept = shown.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(TasteWeights.shownLimit)
            shown = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
        return true
    }
    func recentlyShown(at now: Double) -> Set<String> {
        Set(shown.filter { now - $0.value < TasteWeights.shownDays * 86400 }.keys)
    }
    func exposure(_ key: String, at now: Double) -> Double { (exposure[key] ?? 0) * Self.fade(now - updated) }

    /// This device's showings joined with other devices' (each device uploads only its own, so
    /// nothing is counted twice). Showings from another analysis epoch are left out.
    static func merged(_ local: Self, _ others: [Self], at now: Double) -> Self {
        var result = local
        let own = fade(now - local.updated)
        result.exposure = local.exposure.mapValues { $0 * own }
        result.updated = now
        for other in others where other.epoch == local.epoch {
            for (key, at) in other.shown { result.shown[key] = max(result.shown[key] ?? 0, at) }
            let factor = fade(now - other.updated)
            for (key, value) in other.exposure { result.exposure[key, default: 0] += value * factor }
        }
        let window = TasteWeights.shownDays * 86400
        result.shown = result.shown.filter { now - $0.value < window }
        if result.shown.count > TasteWeights.shownLimit {
            let kept = result.shown.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(TasteWeights.shownLimit)
            result.shown = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
        result.exposure = result.exposure.filter { $0.value >= 0.05 }
        return result
    }
}

/// One device's feed state in iCloud (`taste-feed-<device>.json`): what its Smart feeds
/// showed and the day's picks, per mode. Other devices merge it; nobody edits another's file.
struct TasteFeedFile: Codable, Equatable, Sendable {
    var version = 1
    var epoch: String
    var device: String
    var impressions: [String: TasteImpressions] = [:]
    var picks: [String: TodayPicks.Stored] = [:]
}

/// Decayed counts of what happened to the works of one author (or, as `baseline`, all works).
struct TasteActionCount: Sendable, Equatable {
    var works = 0.0, saves = 0.0, reads = 0.0, bounces = 0.0
}

/// What the app has learned, rebuilt from history on every refresh. Nothing here
/// is sent anywhere, and every number traces back to events the person can delete.
struct TasteLearning: Sendable {
    /// Taste moves. A save loses half its pull every six weeks.
    static let halfLife = 45.0
    private(set) var tags: [String: TasteLearnedTag] = [:]
    private(set) var people: [TasteLearnedPerson] = []
    private(set) var pairs: [(first: TasteLearnedTag, second: TasteLearnedTag, count: Int)] = []
    private(set) var seen = Set<String>()
    private(set) var dismissed = Set<String>()
    /// Decayed negative evidence by facet key (`TasteFacets.key`).
    private(set) var aversion: [String: Double] = [:]
    /// Decayed positive evidence by the same facet keys, which a dislike is weighed against.
    private(set) var fondness: [String: Double] = [:]
    /// Corroborated tag dislike by tag key.
    private(set) var tagAversion: [String: Double] = [:]
    private var personOf: [String: [TasteLearnedPerson]] = [:]
    private var knownArtists: [String: Set<String>] = [:]
    private var frequency: [String: Int] = [:]
    private var corpus = 0
    private let boosts: [String: Int]
    let level: Int
    private var peak = 1.0
    private var libraryCount = 0
    /// What happened to each author's works (`TasteFacets` author keys) and to all works.
    private(set) var actions: [String: TasteActionCount] = [:]
    private(set) var baseline = TasteActionCount()
    /// Tag key → current interest from the latest positive actions (0...1).
    private(set) var session: [String: Double] = [:]
    private var impressions: TasteImpressions
    private let clock: Double

    var discoverySlots: Int { [1, 3, 5][level] }

    init(index: RecapIndex, control: TasteControl, now: Date = Date(), impressions: TasteImpressions = .init()) {
        boosts = control.tasteBoosts ?? [:]
        level = min(2, max(0, control.discoveryLevel ?? 1))
        let clock = now.timeIntervalSince1970
        self.clock = clock
        // Showings from before a reset of the analysis are forgotten with it.
        self.impressions = impressions.epoch == control.epoch ? impressions : .init()
        func decay(_ at: Double, _ halfLife: Double = Self.halfLife) -> Double { pow(0.5, max(0, clock - at) / 86400 / halfLife) }
        // First pass: who is known as an artist, and how common each tag is among the works met.
        var artists: [String: Set<String>] = [:], works: [String: Set<String>] = [:]
        for (key, info) in index.library {
            guard let hash = key.lastIndex(of: "#") else { continue }
            artists[String(key[..<hash]), default: []].formUnion(info.artists.map(TasteTagPolicy.normalize))
        }
        for entry in index.entries where entry.kind != .search {
            for credit in entry.item.credits ?? [] where credit.hasPrefix("artist:") { artists[entry.item.source, default: []].insert(String(credit.dropFirst(7))) }
            if entry.signal == nil, [.save, .seed, .imported, .open].contains(entry.kind) { works[entry.key, default: []].formUnion(entry.tags) }
        }
        artists = artists.mapValues { $0.subtracting(TasteWeights.anonymous) }
        knownArtists = artists
        for (key, names) in works {
            let source = key.lastIndex(of: "#").map { String(key[..<$0]) } ?? ""
            for name in names { frequency[TasteControl.tagKey(source: source, tag: name), default: 0] += 1 }
        }
        corpus = works.count
        func facets(_ entry: RecapIndex.Entry) -> TasteFacets {
            TasteFacets(key: entry.key, item: entry.item, tags: entry.tags, library: index.library[entry.key], knownArtists: artists[entry.item.source] ?? [])
        }

        var learned: [String: TasteLearnedTag] = [:], persons: [String: TasteLearnedPerson] = [:], liked: [String: Double] = [:]
        var active: [String: RecapIndex.Entry] = [:]
        var together: [String: Int] = [:]
        var savedCredit: [String: (amount: Double, recent: Bool)] = [:]
        var reads: [String: Int] = [:], engaged = Set<String>()
        var dismissals: [String: RecapIndex.Entry] = [:], bounces: [String: RecapIndex.Entry] = [:]
        // Per work: its latest entry and whether it was read through; the latest positive actions.
        var met: [String: RecapIndex.Entry] = [:], readThrough = Set<String>(), positives: [(entry: RecapIndex.Entry, amount: Double)] = []
        // Reading-list adds, and the returns already counted (read, saved) per work.
        var queuedAt: [String: Double] = [:], returned = Set<String>()
        func credit(_ entry: RecapIndex.Entry, _ amount: Double, saved: Bool) {
            for name in entry.tags {
                let key = TasteControl.tagKey(source: entry.item.source, tag: name)
                var tag = learned[key] ?? .init(source: entry.item.source, name: name, weight: 0)
                tag.weight += amount
                if saved { tag.saves += 1; if clock - entry.at < 30 * 86400 { tag.recent += 1 } }
                learned[key] = tag
            }
            let parts = facets(entry).keys(source: entry.item.source)
            for key in parts.authors + parts.series + parts.characters { liked[key, default: 0] += amount }
            guard let info = index.library[entry.key] else { return }
            func credited(_ name: String, _ role: RecapPerson.Role) {
                guard !["anonymous", "unknown", "original"].contains(TasteTagPolicy.normalize(name)) else { return }
                let id = role.rawValue + TasteControl.tagKey(source: entry.item.source, tag: name)
                var person = persons[id] ?? .init(source: entry.item.source, name: name, role: role, weight: 0)
                person.weight += amount
                if saved { person.saves += 1 }
                persons[id] = person
            }
            info.artists.forEach { credited($0, .artist) }
            info.series.forEach { credited($0, .series) }
            info.characters.forEach { credited($0, .character) }
        }
        func returning(_ entry: RecapIndex.Entry, _ kind: String) {
            guard let at = queuedAt[entry.key], entry.at >= at, returned.insert(kind + entry.key).inserted else { return }
            credit(entry, TasteWeights.queueReturn * decay(entry.at), saved: false)
        }
        for entry in index.entries {
            let fade = decay(entry.at)
            switch entry.kind {
            case .save:
                let amount = (entry.context.preferenceAction ? 1 : 0.7) * fade
                credit(entry, amount, saved: true)
                savedCredit[entry.key] = (amount, clock - entry.at < 30 * 86400)
                active[entry.key] = entry; engaged.insert(entry.key); met[entry.key] = entry
                positives.append((entry, 1))
                returning(entry, "save")
                if clock - entry.at < 120 * 86400 {
                    let names = entry.tags.prefix(16)
                    for (offset, first) in names.enumerated() {
                        for second in names.dropFirst(offset + 1) { together[entry.item.source + "\n" + first + "\n" + second, default: 0] += 1 }
                    }
                }
            case .seed, .imported:
                // A library arriving all at once says little about today.
                let amount = 0.2 * max(fade, 0.25)
                credit(entry, amount, saved: true); active[entry.key] = entry; engaged.insert(entry.key)
                savedCredit[entry.key] = (amount, clock - entry.at < 30 * 86400)
                if met[entry.key] == nil { met[entry.key] = entry }
            case .remove:
                // Unsaving takes back exactly what the save gave.
                if let earlier = savedCredit.removeValue(forKey: entry.key) {
                    credit(entry, -earlier.amount, saved: false)
                    for name in entry.tags {
                        let key = TasteControl.tagKey(source: entry.item.source, tag: name)
                        learned[key]?.saves -= 1
                        if earlier.recent { learned[key]?.recent -= 1 }
                    }
                }
                active[entry.key] = nil
            case .open:
                if entry.signal == TasteSignal.dismissed.rawValue {
                    // Only the latest word on a work counts, so an undo takes it back exactly.
                    dismissed.insert(entry.key); dismissals[entry.key] = entry
                } else if entry.signal == TasteSignal.restored.rawValue {
                    dismissed.remove(entry.key); dismissals[entry.key] = nil
                } else if entry.signal == TasteSignal.queued.rawValue {
                    // Interest before reading. It is already in the reading list, so it stays out of
                    // recommendations like an opened work.
                    seen.insert(entry.key)
                    if queuedAt[entry.key] == nil {
                        credit(entry, TasteWeights.queueAdd * fade, saved: false)
                        positives.append((entry, TasteWeights.queueAdd))
                        if met[entry.key] == nil { met[entry.key] = entry }
                    }
                    queuedAt[entry.key] = queuedAt[entry.key] ?? entry.at
                } else {
                    seen.insert(entry.key); met[entry.key] = entry
                    guard let dwell = entry.dwell else { break }
                    if index.mode == .comics {
                        // Fewer than two pages was not a read. A first reading counts fully,
                        // later ones (re-reads, resumed reading) add a smaller share.
                        let value = TasteWeights.read(dwell)
                        guard value > 0 else { if dwell.pages < TasteWeights.readPages { bounces[entry.key] = entry }; break }
                        let count = reads[entry.key, default: 0]; reads[entry.key] = count + 1
                        engaged.insert(entry.key)
                        let share = count == 0 ? 1 : count <= TasteWeights.rereads ? TasteWeights.reread : 0
                        if share > 0 { credit(entry, value * share * fade, saved: false); positives.append((entry, share)); returning(entry, "read") }
                        let depth = dwell.total.map { Double(dwell.pages) / Double(max(1, $0)) } ?? Double(dwell.pages) / 24
                        if dwell.finished || depth >= TasteWeights.readThrough { readThrough.insert(entry.key) }
                    } else {
                        // Having viewed an image is not liking it: only what was done with it counts.
                        let value = TasteWeights.image(dwell)
                        if value > 0 { credit(entry, value * fade, saved: false); engaged.insert(entry.key); readThrough.insert(entry.key); positives.append((entry, 1)) }
                    }
                }
            default: break
            }
        }
        fondness = liked
        var aversion: [String: Double] = [:], votes: [String: [String: Double]] = [:]
        for entry in dismissals.values.sorted(by: { $0.key < $1.key }) {
            let fade = decay(entry.at, TasteWeights.dislikeHalfLife), parts = facets(entry), source = entry.item.source
            func spread(_ names: [String], _ role: String, _ share: Double) {
                for name in names { aversion[TasteFacets.key(source: source, role: role, name: name), default: 0] += share * fade / Double(names.count) }
            }
            if parts.artists.isEmpty { spread(parts.groups, "group", TasteWeights.artistShare) }
            else { spread(parts.artists, "artist", TasteWeights.artistShare); spread(parts.groups, "group", TasteWeights.groupShare) }
            spread(parts.series, "series", TasteWeights.seriesShare)
            spread(parts.characters, "character", TasteWeights.characterShare)
            for name in parts.tags {
                let tag = TasteControl.tagKey(source: source, tag: name)
                votes[tag, default: [:]][parts.author] = max(votes[tag]?[parts.author] ?? 0, fade)
            }
        }
        for (key, entry) in bounces.sorted(by: { $0.key < $1.key }) where !engaged.contains(key) && dismissals[key] == nil {
            let parts = facets(entry), fade = decay(entry.at)
            let names = parts.artists.isEmpty ? parts.groups.map { ("group", $0) } : parts.artists.map { ("artist", $0) }
            for (role, name) in names { aversion[TasteFacets.key(source: entry.item.source, role: role, name: name), default: 0] += TasteWeights.bounce * fade / Double(names.count) }
        }
        self.aversion = aversion
        // Several actions per author, not one affinity: of the works met, how many were saved,
        // read through (or acted on) and left on the first page. Recency-weighted.
        var actions: [String: TasteActionCount] = [:], baseline = TasteActionCount()
        for (key, entry) in met.sorted(by: { $0.key < $1.key }) {
            let fade = decay(entry.at)
            let saved = active[key] != nil ? fade : 0, read = readThrough.contains(key) ? fade : 0
            let bounced = bounces[key] != nil && !engaged.contains(key) ? fade : 0
            baseline.works += fade; baseline.saves += saved; baseline.reads += read; baseline.bounces += bounced
            let authors = facets(entry).keys(source: entry.item.source).authors
            for author in authors {
                var count = actions[author] ?? .init()
                count.works += fade; count.saves += saved; count.reads += read; count.bounces += bounced
                actions[author] = count
            }
        }
        self.actions = actions; self.baseline = baseline
        // Current interest: the latest positive actions, fading by half every few days, so
        // one fresh save is full interest and last month's are none.
        var session: [String: Double] = [:]
        for (entry, amount) in positives.suffix(TasteWeights.sessionLength) {
            let weight = amount * decay(entry.at, TasteWeights.sessionHalfLife)
            for name in entry.tags { session[TasteControl.tagKey(source: entry.item.source, tag: name), default: 0] += weight }
        }
        self.session = session.mapValues { min(1, $0) }.filter { $0.value >= 0.05 }
        for (tag, authors) in votes {
            // The strongest artist behind a tag is set aside: one artist's works say nothing
            // about the tag itself. Each further artist adds a share.
            let total = authors.values.sorted().dropLast().reduce(0, +)
            if total > 0 { tagAversion[tag] = TasteWeights.tagShare * Self.informativeness(frequency[tag] ?? 0, corpus: corpus) * total }
        }
        tags = learned
        peak = max(1, learned.values.map(\.weight).max() ?? 1)
        people = persons.values.filter { $0.saves >= 2 }.sorted { $0.weight == $1.weight ? $0.id < $1.id : $0.weight > $1.weight }
        for person in people {
            personOf[TasteControl.tagKey(source: person.source, tag: TasteTagPolicy.normalize(person.name)), default: []].append(person)
            personOf[TasteControl.tagKey(source: person.source, tag: TasteTagPolicy.normalize(person.query)), default: []].append(person)
        }
        libraryCount = active.count
        let total = max(1, Double(active.count))
        pairs = together.compactMap { key, count -> (TasteLearnedTag, TasteLearnedTag, Int)? in
            let parts = key.components(separatedBy: "\n")
            guard count >= 3, parts.count == 3,
                  let first = learned[TasteControl.tagKey(source: parts[0], tag: parts[1])], let second = learned[TasteControl.tagKey(source: parts[0], tag: parts[2])] else { return nil }
            // A tag on everything pairs with everything; lift keeps the meaningful ones.
            let lift = Double(count) * total / Double(max(1, first.saves) * max(1, second.saves))
            return lift >= 1.2 && max(first.saves, second.saves) * 5 < active.count * 4 + 5 ? (first, second, count) : nil
        }.sorted { $0.2 == $1.2 ? $0.0.id + $0.1.id < $1.0.id + $1.1.id : $0.2 > $1.2 }.map { (first: $0.0, second: $0.1, count: $0.2) }
    }

    /// 1 for a tag met on a single work, falling toward 0.2 for a tag on every work met.
    static func informativeness(_ frequency: Int, corpus: Int) -> Double {
        1 - TasteWeights.ubiquity * Double(max(0, frequency - 1)) / Double(corpus + 3)
    }
    func informativeness(_ key: String) -> Double { Self.informativeness(frequency[key] ?? 0, corpus: corpus) }
    /// A dislike in 0..<1 shrunk toward nothing: one event moves it only part of the way,
    /// and liking the same thing offsets it.
    static func shrunk(_ negative: Double, against positive: Double) -> Double {
        negative <= 0 ? 0 : negative / (negative + max(0, positive) + 1)
    }
    /// How much the person avoids a facet (`TasteFacets.key`).
    func dislike(_ key: String) -> Double { Self.shrunk(aversion[key] ?? 0, against: fondness[key] ?? 0) }
    func artistDislike(source: String, name: String) -> Double { dislike(TasteFacets.key(source: source, role: "artist", name: TasteTagPolicy.normalize(name))) }
    func tagDislike(source: String, tag: String) -> Double {
        let key = TasteControl.tagKey(source: source, tag: tag)
        return Self.shrunk(tagAversion[key] ?? 0, against: tags[key]?.weight ?? 0)
    }
    /// Someone passed on more than enjoyed loses their shelf and their credit in reasons.
    func isAverse(_ person: TasteLearnedPerson) -> Bool {
        dislike(TasteFacets.key(source: person.source, role: person.role.rawValue, name: TasteTagPolicy.normalize(person.name))) >= 0.2
    }
    func facets(_ item: TasteItem, tags names: [String]) -> TasteFacets {
        TasteFacets(key: item.key, item: item, tags: names, library: nil, knownArtists: knownArtists[item.source] ?? [])
    }

    func boost(_ key: String) -> Int { boosts[key] ?? 0 }
    func isMuted(_ tag: TasteTag) -> Bool { boost(tag.id) < 0 }
    /// Current interest moves a tag up the seed order as far as a strong long-term favorite.
    func seedWeight(_ tag: TasteTag) -> Double { (tags[tag.id]?.weight ?? 0) + sessionInterest(tag.id) * 2 * peak + Double(boost(tag.id)) * 2 * peak }
    /// The tag of strongest current interest in a source, if any.
    func currentTag(_ source: String) -> TasteTag? {
        session.filter { $0.value >= 0.3 && boost($0.key) >= 0 }.compactMap { key, value -> (TasteLearnedTag, Double)? in
            guard let learned = tags[key], learned.source == source, personOf[key] == nil else { return nil }
            return (learned, value)
        }.max { $0.1 == $1.1 ? $0.0.id > $1.0.id : $0.1 < $1.1 }.map { TasteTag(source: $0.0.source, name: $0.0.name, general: $0.0.saves) }
    }

    /// The same model seeing other feed showings (tests and previews).
    func withImpressions(_ value: TasteImpressions, epoch: String = TasteControl().epoch) -> TasteLearning {
        var copy = self; copy.impressions = value.epoch == epoch ? value : .init(); return copy
    }
    /// The rates of the mode as a whole: what an unknown artist is expected to get.
    var baselineRates: (save: Double, read: Double, bounce: Double) {
        guard baseline.works > 0 else { return (0, 0, 0) }
        return (baseline.saves / baseline.works, baseline.reads / baseline.works, baseline.bounces / baseline.works)
    }
    /// Expected save, read-through and bounce rates for a work by these authors, each shrunk
    /// toward the mode's rates (`actionPrior` works), from the author with the most evidence.
    func actionRates(_ authors: [String]) -> (save: Double, read: Double, bounce: Double)? {
        guard let count = authors.compactMap({ actions[$0] }).max(by: { $0.works < $1.works }), count.works > 0 else { return nil }
        let base = baselineRates, prior = TasteWeights.actionPrior
        func rate(_ value: Double, _ mean: Double) -> Double { (value + prior * mean) / (count.works + prior) }
        return (rate(count.saves, base.save), rate(count.reads, base.read), rate(count.bounces, base.bounce))
    }
    /// The weighted sum of each action's lift over the mode's average; 0 for an unknown artist.
    func actionLift(_ authors: [String]) -> Double {
        guard let rates = actionRates(authors) else { return 0 }
        let base = baselineRates
        return TasteWeights.saveWeight * (rates.save - base.save) + TasteWeights.readWeight * (rates.read - base.read)
            - TasteWeights.bounceWeight * (rates.bounce - base.bounce)
    }
    /// An artist shown again and again in the feed and never opened tires, up to `fatigueWeight`.
    func fatigue(_ authors: [String]) -> Double {
        authors.map { key -> Double in
            let excess = impressions.exposure(key, at: clock) - TasteWeights.fatigueFree - TasteWeights.fatiguePerOpen * (actions[key]?.works ?? 0)
            return excess > 0 ? TasteWeights.fatigueWeight * excess / (excess + TasteWeights.fatigueScale) : 0
        }.max() ?? 0
    }
    /// Whether none of these authors has been met in this mode.
    func isNewAuthor(_ authors: [String]) -> Bool { !authors.isEmpty && authors.allSatisfy { (actions[$0]?.works ?? 0) == 0 && (fondness[$0] ?? 0) <= 0 } }
    /// Current interest in a tag; none for a tag the person turned down.
    func sessionInterest(_ key: String) -> Double { boost(key) < 0 ? 0 : session[key] ?? 0 }

    /// The artists a person keeps saving and has not turned down: the feed's "following".
    func followedPeople(_ source: String) -> [TasteLearnedPerson] {
        Array(people.filter { $0.source == source && $0.role == .artist && boost($0.key) >= 0 && !isAverse($0) }.prefix(6))
    }
    /// Retrieval from the people a person keeps saving: the feed's "following" source.
    func followedSeeds(_ source: String) -> [TasteTag] {
        followedPeople(source).map { TasteTag(source: $0.source, name: $0.query, general: $0.saves) }
    }
    /// The lenses Smart offers over its feed, strongest evidence first.
    func lenses(_ source: String, discovery: [TasteTag]) -> [(focus: TasteFocus, kind: String)] {
        var result: [(TasteFocus, String)] = []
        if let current = currentTag(source) { result.append((.init(seed: current, why: .recent(current.name)), "recent")) }
        for person in followedPeople(source).prefix(2) {
            result.append((.init(seed: .init(source: source, name: person.query, general: person.saves), why: .person(person.name, person.role, person.saves)), "person"))
        }
        if let pair = pairSeeds(source).first, let found = pairs.first(where: { $0.first.name + " " + $0.second.name == pair.name }) {
            result.append((.init(seed: pair, why: .pair(found.first.name, found.second.name)), "pair"))
        }
        if let reach = (fringe(source) + discovery.filter { $0.source == source }).first {
            result.append((.init(seed: reach, why: .novel(reach.name)), "novel"))
        }
        return result
    }
    /// Retrieval from tags that keep appearing together: small clusters of a person's taste.
    func pairSeeds(_ source: String) -> [TasteTag] {
        pairs.filter { $0.first.source == source && boost($0.first.id) >= 0 && boost($0.second.id) >= 0 }.prefix(6)
            .map { TasteTag(source: source, name: $0.first.name + " " + $0.second.name, general: $0.count) }
    }

    /// Tags known but rarely saved: the near edge of a person's taste.
    func fringe(_ source: String) -> [TasteTag] {
        tags.values.filter { $0.source == source && $0.saves >= 1 && $0.saves <= 3 && boost($0.id) >= 0 }
            .sorted { $0.weight == $1.weight ? $0.id < $1.id : $0.weight > $1.weight }.prefix(6)
            .map { TasteTag(source: $0.source, name: $0.name, general: $0.saves) }
    }

    /// Credits have their own shelf, and a tag on nearly everything says nothing.
    private func isDistinct(_ tag: TasteLearnedTag) -> Bool { personOf[tag.id] == nil && tag.saves * 5 < libraryCount * 4 + 5 }
    var recentTags: [TasteLearnedTag] {
        tags.values.filter { $0.recent >= 2 && boost($0.id) >= 0 && isDistinct($0) }.sorted { first, second in
            let a = Double(first.recent) / Double(max(3, first.saves)), b = Double(second.recent) / Double(max(3, second.saves))
            return a == b ? first.id < second.id : a > b
        }
    }
    var dormantTags: [TasteLearnedTag] {
        tags.values.filter { $0.saves >= 5 && $0.recent == 0 && boost($0.id) >= 0 && isDistinct($0) }
            .sorted { $0.saves == $1.saves ? $0.id < $1.id : $0.saves > $1.saves }
    }
    /// Strongest first, for the tuner and the focus row.
    func ranked(_ source: String? = nil) -> [TasteLearnedTag] {
        tags.values.filter { source == nil || $0.source == source }.filter { $0.weight > 0 && personOf[$0.id] == nil }
            .sorted { $0.weight == $1.weight ? $0.id < $1.id : $0.weight > $1.weight }
    }

    /// Shelves rotate daily so the page has something new without a refresh.
    func shelves(sources: [String], tags snapshot: [TasteTag], offset: Int, limit: Int = 4) -> [TasteShelfPlan] {
        var pool: [[TasteShelfPlan]] = []
        func tag(_ learned: TasteLearnedTag) -> TasteTag { .init(source: learned.source, name: learned.name, general: learned.saves) }
        let allowed = Set(sources)
        pool.append(recentTags.filter { allowed.contains($0.source) }.prefix(4).map { .init(kind: .recent, source: $0.source, seed: tag($0), why: .recent($0.name)) })
        pool.append(people.filter { allowed.contains($0.source) && boost($0.key) >= 0 && !isAverse($0) }.prefix(5).map {
            .init(kind: .person, source: $0.source, seed: .init(source: $0.source, name: $0.query, general: $0.saves), why: .person($0.name, $0.role, $0.saves))
        })
        pool.append(pairs.filter { allowed.contains($0.first.source) }.prefix(4).map {
            .init(kind: .pair, source: $0.first.source, seed: .init(source: $0.first.source, name: $0.first.name + " " + $0.second.name, general: $0.count), why: .pair($0.first.name, $0.second.name))
        })
        pool.append(snapshot.filter { $0.discovery && allowed.contains($0.source) }.prefix(3).map { .init(kind: .hidden, source: $0.source, seed: $0, why: .hidden($0.name)) })
        pool.append(dormantTags.filter { allowed.contains($0.source) }.prefix(4).map { .init(kind: .comeback, source: $0.source, seed: tag($0), why: .comeback($0.name)) })
        var seenSeeds = Set<String>(), result: [TasteShelfPlan] = []
        for family in pool.indices.map({ pool[($0 + max(0, offset)) % pool.count] }) where !family.isEmpty {
            let plan = family[max(0, offset) % family.count]
            if seenSeeds.insert(plan.seed.id).inserted { result.append(plan) }
            if result.count == limit { break }
        }
        return result
    }

    /// Reranks one candidate and records the facts behind its score. The profile
    /// score stays the base, so personal learning sharpens it without replacing it.
    func personalize(_ candidate: TasteRecommendation, why override: RecommendationWhy? = nil) -> TasteRecommendation {
        var result = candidate
        let source = candidate.item.source, names = candidate.rankingTags ?? Set(candidate.item.eligibleTags)
        var factors: [RecommendationFactor] = []
        var affinity = 0.0, penalty = 0.0, known = 0, explicit = 0.0, credited: TasteLearnedPerson?
        for name in names {
            let key = TasteControl.tagKey(source: source, tag: name)
            let learned = tags[key]
            if let learned, learned.weight > 0 {
                // A tag on nearly every work met says little, so it lends less.
                known += 1; affinity += min(learned.weight, peak) * informativeness(key)
                if personOf[key] == nil { factors.append(.init(kind: .tag, name: name, key: key, strength: learned.weight / peak)) }
            }
            if let person = personOf[key]?.first, !isAverse(person) {
                if credited == nil || person.weight > credited!.weight { credited = person }
            }
            let steered = boosts[key] ?? 0
            if steered != 0 {
                explicit += steered > 0 ? 0.3 : -0.6
                factors.append(.init(kind: steered > 0 ? .boosted : .reduced, name: name, key: key, strength: 1))
            }
            penalty += tagDislike(source: source, tag: name)
        }
        // Not interested mostly marks who made a work, so that weighs most.
        let parts = facets(candidate.item, tags: names.sorted()).keys(source: source)
        let author = parts.authors.map(dislike).max() ?? 0
        let series = parts.series.map(dislike).max() ?? 0
        let character = parts.characters.map(dislike).max() ?? 0
        let spread = sqrt(Double(max(1, names.count)))
        // Current interest, the author's action estimates and feed fatigue.
        let current = names.reduce(0.0) { total, name in
            let key = TasteControl.tagKey(source: source, tag: name)
            return total + sessionInterest(key) * informativeness(key)
        }
        let lift = actionLift(parts.authors), tired = fatigue(parts.authors)
        result.freshAuthor = isNewAuthor(parts.authors)
        let novelty = names.isEmpty ? 0 : 1 - Double(known) / Double(names.count)
        result.novel = !names.isEmpty && novelty >= 0.6
        let reach = (Double(level) - 1) * 0.3 * novelty
        result.score = TasteWeights.libraryMatch * candidate.score + 0.6 * affinity / peak / spread + (credited == nil ? 0 : 0.2) + explicit - 0.5 * penalty / spread
            - 1.0 * author - 0.3 * series - 0.1 * character + reach
            + TasteWeights.sessionWeight * current / spread + lift - tired
        if let credited { factors.append(.init(kind: .person, name: credited.name, key: credited.key, strength: min(1, credited.weight / peak))) }
        result.factors = Array(factors.sorted { $0.strength == $1.strength ? $0.id < $1.id : $0.strength > $1.strength }.prefix(6))
        result.why = override ?? explanation(for: candidate, credited: credited, novel: result.novel)
        return result
    }

    private func explanation(for candidate: TasteRecommendation, credited: TasteLearnedPerson?, novel: Bool) -> RecommendationWhy {
        let seed = candidate.reason
        if seed.name.isEmpty { return .popular }
        // Found through an artist the person keeps saving, or a pair of tags they keep together.
        if let credited, seed.id == credited.key { return .person(credited.name, credited.role, credited.saves) }
        if let pair = pairs.first(where: { $0.first.source == seed.source && $0.first.name + " " + $0.second.name == seed.name }) { return .pair(pair.first.name, pair.second.name) }
        if let credited, credited.saves >= 3 { return .person(credited.name, credited.role, credited.saves) }
        if seed.discovery { return .hidden(seed.name) }
        if novel { return .novel(seed.name) }
        if let learned = tags[seed.id], learned.recent >= 2, learned.recent * 3 >= learned.saves { return .recent(seed.name) }
        return .taste(seed.name)
    }
}
