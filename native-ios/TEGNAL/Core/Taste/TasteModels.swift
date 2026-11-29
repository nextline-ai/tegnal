import Foundation
import CryptoKit
import SwiftUI

public struct DiscoveryContext: Codable, Hashable, Sendable {
    enum Origin: String, Codable, Sendable { case search, feed, recommendation, library, external }
    var origin: Origin
    var session: String
    var included: Set<String>
    var constraints: Set<String>
    var recommendationTags: Set<String>?
    init(origin: Origin = .external, query: String = "", defaults: String = "", session: String = UUID().uuidString) {
        self.origin = origin; self.session = session
        included = Set(query.split(whereSeparator: \.isWhitespace).map(String.init).filter { !$0.hasPrefix("-") }.map(TasteTagPolicy.normalize))
        constraints = Set(defaults.split(whereSeparator: \.isWhitespace).map { TasteTagPolicy.normalize(String($0).trimmingCharacters(in: CharacterSet(charactersIn: "-"))) })
        constraints.formUnion(query.split(whereSeparator: \.isWhitespace).filter { $0.hasPrefix("-") }.map { TasteTagPolicy.normalize(String($0.dropFirst())) })
    }
    enum CodingKeys: String, CodingKey { case origin, session, included, constraints, recommendationTags }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(origin, forKey: .origin); try container.encode(session, forKey: .session)
        try container.encode(included.sorted(), forKey: .included); try container.encode(constraints.sorted(), forKey: .constraints)
        try container.encodeIfPresent(recommendationTags?.sorted(), forKey: .recommendationTags)
    }
    static let unknown = DiscoveryContext(origin: .external, session: "unknown")
    static func recommended(_ tag: String, session: String) -> Self {
        var value = Self(origin: .recommendation, session: session)
        value.recommendationTags = [TasteTagPolicy.normalize(tag)]
        return value
    }
    // A deliberate save from recommendations is evidence, but never a search.
    var preferenceAction: Bool { organic || (origin == .recommendation && recommendationTags != nil) }
    var chosenTags: Set<String> { Set((origin == .recommendation ? recommendationTags ?? [] : included).map(TasteTagPolicy.normalize)) }
    var organic: Bool { origin == .search || origin == .feed }
}

private struct DiscoveryContextKey: EnvironmentKey { static let defaultValue = DiscoveryContext.unknown }
extension EnvironmentValues {
    var discoveryContext: DiscoveryContext {
        get { self[DiscoveryContextKey.self] }
        set { self[DiscoveryContextKey.self] = newValue }
    }
}

enum TasteTagPolicy {
    static let version = 2
    // Exact matches only. Unknown and artistic categories remain eligible.
    static let technical: Set<String> = [
        "jpg", "jpeg", "png", "gif", "webp", "avif", "apng", "bmp", "tiff", "svg", "mp4", "webm", "mov", "flash", "video", "animated", "animated_gif", "animated_png", "sound", "audio", "no_sound",
        "highres", "absurdres", "incredibly_absurdres", "lowres", "huge_filesize", "big_filesize", "small_filesize", "wide_image", "tall_image", "jpeg_artifacts", "compression_artifacts",
        "tagme", "translation_request", "translated", "partially_translated", "check_translation", "commentary_request", "commentary", "translated_commentary", "source_request", "bad_id", "bad_link", "bad_pixiv_id", "bad_twitter_id", "duplicate", "revision", "resized", "upscaled", "md5_mismatch", "corrupted_file"
    ]
    static let operators: Set<String> = ["rating", "order", "sort", "score", "id", "width", "height", "mpixels", "filesize", "filetype", "status", "date", "age", "pool", "limit", "page", "language", "type"]
    static func normalize(_ tag: String) -> String { tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: " ", with: "_") }
    static func eligible(_ tag: String, metadata: Set<String> = []) -> Bool {
        let tag = normalize(tag)
        guard !tag.isEmpty, !technical.contains(tag), !metadata.contains(tag), !tag.hasPrefix("-") else { return false }
        if let colon = tag.firstIndex(of: ":"), operators.contains(String(tag[..<colon])) { return false }
        return !tag.contains("*") && !tag.contains("~") && !tag.contains("{") && !tag.contains("}")
    }
    static func filter(_ tags: [String], metadata: [String] = []) -> [String] {
        let blocked = Set(metadata.map(normalize))
        return Set(tags.map(normalize).filter { eligible($0, metadata: blocked) }).sorted()
    }
}

enum TasteMode: String, Codable, Sendable { case booru, comics }
struct TasteItem: Codable, Hashable, Sendable {
    var source: String
    var id: Int64
    var tags: [String]
    var metadata: [String] = []
    /// Who made the work, as `artist:name`, plus `series:`/`character:` where a site keeps
    /// them apart from its tags. Optional: older events and peers leave it out, and the
    /// learner then reads credits from the tags and the library instead.
    var credits: [String]? = nil
    var key: String { source + "#" + String(id) }
    var eligibleTags: [String] { TasteTagPolicy.filter(tags, metadata: metadata) }
    static func comic(_ id: Int64, tags: String? = nil) -> Self {
        .init(source: MangaUrls.source, id: id, tags: (tags ?? "").components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) })
    }
    /// Credits from a work's artists and an image site's tag categories (1 artist, 3 series, 4 character).
    static func credits(artists: [String], categories: [String: Int]? = nil) -> [String]? {
        var values: [String] = []
        func add(_ role: String, _ name: String) {
            let value = role + ":" + TasteTagPolicy.normalize(name)
            if !name.trimmingCharacters(in: .whitespaces).isEmpty, !values.contains(value) { values.append(value) }
        }
        artists.forEach { add("artist", $0) }
        for (name, category) in (categories ?? [:]).sorted(by: { $0.key < $1.key }) {
            switch category { case 1: add("artist", name); case 3: add("series", name); case 4: add("character", name); default: break }
        }
        return values.isEmpty ? nil : values
    }
}

/// Foreground time on one work. Old peers ignore it and still decode the event.
struct TasteDwell: Codable, Hashable, Sendable {
    var seconds: Double
    var pages = 1
    var finished = false
    /// Pages the work has, so depth can be read as a share. Older events leave it out.
    var total: Int? = nil
    /// Deliberate actions during the viewing (`TasteViewingAction`). Older events leave it out.
    var actions: [String]? = nil
}

/// What a person did with an image beyond looking at it. Only these make a viewing positive.
enum TasteViewingAction: String, Sendable, CaseIterable { case zoom, download, share }

struct TasteEvent: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case save, remove, open, search, seed, imported, metadata, taxonomy }
    var id: String = UUID().uuidString
    var epoch: String = "initial"
    var generation: String = "initial"
    var device: String = ""
    var at: Double = Date().timeIntervalSince1970
    var kind: Kind
    var item: TasteItem
    var context: DiscoveryContext = .unknown
    var dwell: TasteDwell? = nil
    /// Set on feedback carried by an open event. Older peers still decode it as a
    /// non-organic open, so it never reaches their preference evidence.
    var signal: String? = nil
    /// The app launch that recorded a save, removal or open. Older peers leave it out.
    var launch: String? = nil
    static func ordered(_ a: Self, _ b: Self) -> Bool { a.at == b.at ? a.id < b.id : a.at < b.at }

    /// Identifies this launch of the app.
    static let currentLaunch = UUID().uuidString

    /// A save taken back in the same launch was a slip: the save, its removal and that
    /// launch's opens of the work leave no trace, so the work weighs nothing and can be
    /// recommended again. A save kept past the launch is a real choice and stays.
    static func withoutUndoneSaves(_ events: [Self]) -> [Self] {
        var slips = Set<String>()
        var saves: [String: String] = [:]
        for event in events.sorted(by: ordered) {
            guard let launch = event.launch else { continue }
            let key = event.item.key
            switch event.kind {
            case .save: saves[key] = launch
            case .remove:
                if saves.removeValue(forKey: key) == launch { slips.insert(launch + "\n" + key) }
            default: break
            }
        }
        guard !slips.isEmpty else { return events }
        return events.filter { event in
            guard [.save, .remove, .open].contains(event.kind), event.signal == nil, let launch = event.launch else { return true }
            return !slips.contains(launch + "\n" + event.item.key)
        }
    }
}

enum RecommendationSort: String, Codable, CaseIterable, Identifiable, Sendable {
    case recommended, latest, today, week, month, year
    case trending, mostFavorited, mostUpvoted, mostDiscussed, popularWeek, popularMonth
    var id: String { rawValue }
    var title: String { self == .recommended ? L10n.text("Recommended") : GallerySort(rawValue: rawValue)?.title ?? booruSort?.title ?? L10n.text("Popular") }
    // Existing image recommendation preferences stored Popular as `week`.
    var booruSort: BooruSort? { self == .week ? .popular : BooruSort(rawValue: rawValue) }
    static func options(_ mode: TasteMode, engine: BooruEngine? = nil) -> [Self] {
        if mode == .comics { return [.recommended, .latest, .today, .week, .month, .year] }
        return [.recommended] + (engine.map { BooruSort.options(for: $0) } ?? [.latest, .popular]).compactMap {
            $0 == .popular ? .week : Self(rawValue: $0.rawValue)
        }
    }
    func title(_ mode: TasteMode) -> String { mode == .booru ? booruSort?.title ?? title : title }
}

struct RecommendationPreferences: Codable, Equatable, Sendable {
    var includedTags: [String] = []
    var language = "all"
    var sort = RecommendationSort.recommended
}

struct TasteControl: Codable, Equatable, Sendable {
    var version = 1
    var timestamp: Double = 0
    var author: String = ""
    var epoch = "initial"
    var generation = "initial"
    var enabled = true
    var enabledTimestamp: Double = 0
    var enabledAuthor = ""
    var resetTimestamp: Double = 0
    var resetAuthor = ""
    var cloudEnabled = true
    var timeZone = TimeZone.current.identifier
    var excluded: Set<String> = []
    // Optional for backward-compatible decoding of existing local and iCloud controls.
    var analysisExclusions: [String: [String]]?
    var sourceAnalysisExclusions: [String: [String]]?
    var recommendationPreferences: [String: RecommendationPreferences]?
    /// Explicit steering of the learned profile, by tag key: +1 more, -1 less.
    var tasteBoosts: [String: Int]?
    /// 0 stays close to known taste, 1 is balanced, 2 reaches further out.
    var discoveryLevel: Int?
    func boost(_ key: String) -> Int { tasteBoosts?[key] ?? 0 }
    mutating func setBoost(_ value: Int, key: String) {
        if tasteBoosts == nil { tasteBoosts = [:] }
        tasteBoosts?[key] = value == 0 ? nil : value
    }
    func preferences(source: String) -> RecommendationPreferences { recommendationPreferences?[source] ?? .init() }
    mutating func setPreferences(_ value: RecommendationPreferences, source: String) {
        if recommendationPreferences == nil { recommendationPreferences = [:] }
        recommendationPreferences?[source] = value
    }
    func analysisExcluded(_ mode: TasteMode, source: String) -> Set<String> {
        if let saved = sourceAnalysisExclusions?[source] { return Set(saved.map { Self.normalizeAnalysisExclusion($0, mode: mode) }) }
        return analysisExcluded(mode)
    }
    mutating func setAnalysisExcluded(_ tags: Set<String>, mode: TasteMode, source: String) {
        if sourceAnalysisExclusions == nil { sourceAnalysisExclusions = [:] }
        sourceAnalysisExclusions?[source] = Set(tags.map { Self.normalizeAnalysisExclusion($0, mode: mode) }).sorted()
    }
    // Wire-only retirement flags keep older app versions able to decode controls.
    // No model, generation preference, or runtime AI behavior remains.
    private enum RetiredKeys: String, CodingKey { case aiEnabled }
    func encode(to encoder: Encoder) throws {
        var legacy = encoder.container(keyedBy: RetiredKeys.self)
        try legacy.encode(false, forKey: .aiEnabled)
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(version, forKey: .version)
        try values.encode(timestamp, forKey: .timestamp)
        try values.encode(author, forKey: .author)
        try values.encode(epoch, forKey: .epoch)
        try values.encode(generation, forKey: .generation)
        try values.encode(enabled, forKey: .enabled)
        try values.encode(enabledTimestamp, forKey: .enabledTimestamp)
        try values.encode(enabledAuthor, forKey: .enabledAuthor)
        try values.encode(resetTimestamp, forKey: .resetTimestamp)
        try values.encode(resetAuthor, forKey: .resetAuthor)
        try values.encode(cloudEnabled, forKey: .cloudEnabled)
        try values.encode(timeZone, forKey: .timeZone)
        try values.encode(excluded.sorted(), forKey: .excluded)
        try values.encodeIfPresent(analysisExclusions, forKey: .analysisExclusions)
        try values.encodeIfPresent(sourceAnalysisExclusions, forKey: .sourceAnalysisExclusions)
        try values.encodeIfPresent(recommendationPreferences, forKey: .recommendationPreferences)
        try values.encodeIfPresent(tasteBoosts, forKey: .tasteBoosts)
        try values.encodeIfPresent(discoveryLevel, forKey: .discoveryLevel)
    }
    func analysisExcluded(_ mode: TasteMode) -> Set<String> {
        if let saved = analysisExclusions?[mode.rawValue] { return Set(saved.map { Self.normalizeAnalysisExclusion($0, mode: mode) }) }
        return mode == .comics ? ["female:sole_female", "male:sole_male", "tag:digital", "tag:group"] : ["1girl", "1boy", "solo"]
    }
    mutating func setAnalysisExcluded(_ tags: Set<String>, mode: TasteMode) {
        if analysisExclusions == nil { analysisExclusions = [:] }
        analysisExclusions?[mode.rawValue] = Set(tags.map { Self.normalizeAnalysisExclusion($0, mode: mode) }.filter { !$0.isEmpty }).sorted()
    }
    static func normalizeExclusion(_ value: String) -> String {
        value.components(separatedBy: ":").map { part in
            part.lowercased().split(whereSeparator: { $0.isWhitespace || $0 == "_" }).joined(separator: "_")
        }.joined(separator: ":")
    }
    // Repair the original default spelling at the exclusion boundary only.
    // Keep stored artwork tags, search queries and statistical identities unchanged.
    static func normalizeAnalysisExclusion(_ value: String, mode: TasteMode) -> String {
        let normalized = normalizeExclusion(value)
        guard mode == .comics else { return normalized }
        switch normalized {
        case "female:solo_female": return "female:sole_female"
        case "male:solo_male": return "male:sole_male"
        case "solo_female": return "sole_female"
        case "solo_male": return "sole_male"
        default: return normalized
        }
    }
    func allows(_ tag: String, source: String, mode: TasteMode) -> Bool {
        let normalized = Self.normalizeAnalysisExclusion(tag, mode: mode)
        func matches(_ exclusion: String) -> Bool {
            let blocked = Self.normalizeAnalysisExclusion(exclusion, mode: mode)
            if normalized == blocked { return true }
            // Older metadata/imports stored tag values without namespaces.
            // Match those exact legacy values, never a different explicit namespace.
            guard mode == .comics, !normalized.contains(":"),
                  let colon = blocked.firstIndex(of: ":"),
                  ["female", "male", "tag"].contains(String(blocked[..<colon])) else { return false }
            return normalized == String(blocked[blocked.index(after: colon)...])
        }
        return !analysisExcluded(mode, source: source).contains(where: matches) && !excluded.contains(where: { key in
            let parts = key.components(separatedBy: "\n")
            return parts.count == 2 && parts[0] == source && matches(parts[1])
        })
    }
    func analysisKey(_ mode: TasteMode) -> String {
        let values = [epoch, timeZone, String(enabled)] + analysisExcluded(mode).sorted() + excluded.sorted()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return tasteDigest(((try? encoder.encode(values)) ?? Data()) + ((try? encoder.encode(sourceAnalysisExclusions)) ?? Data()))
    }
    func newer(than other: Self) -> Bool { timestamp == other.timestamp ? author > other.author : timestamp > other.timestamp }
    func merged(with other: Self) -> Self {
        var result = other.newer(than: self) ? other : self
        let reset = other.resetTimestamp > resetTimestamp || (other.resetTimestamp == resetTimestamp && other.resetAuthor > resetAuthor) ? other : self
        result.epoch = reset.epoch; result.resetTimestamp = reset.resetTimestamp; result.resetAuthor = reset.resetAuthor
        let permission = other.enabledTimestamp > enabledTimestamp || (other.enabledTimestamp == enabledTimestamp && other.enabledAuthor > enabledAuthor) ? other : self
        result.enabled = permission.enabled; result.enabledTimestamp = permission.enabledTimestamp; result.enabledAuthor = permission.enabledAuthor; result.generation = permission.generation
        return result
    }
    var validCloudControl: Bool { version == 1 && (epoch == "initial" || UUID(uuidString: epoch) != nil) && TimeZone(identifier: timeZone) != nil }
    static func tagKey(source: String, tag: String) -> String { source + "\n" + tag }
}

struct TasteTag: Identifiable, Hashable, Sendable {
    var source: String
    var name: String
    var confirmed = 0
    var hidden = 0
    var general = 0
    var searches = 0
    var opened = 0
    var sessions: Set<String> = []
    var works: [TasteItem] = []
    var lift: Double?
    var previouslySearched = false
    var id: String { TasteControl.tagKey(source: source, tag: name) }
    var discovery: Bool { !previouslySearched && hidden >= 5 && sessions.count >= 3 && (lift.map { $0 > 1 } ?? true) }
    var count: Int { confirmed + hidden + general }
    var weight: Double { log1p(Double(count)) * (lift.map { min(3, max(0.25, $0)) } ?? 1) }
}

struct TasteSnapshot: Sendable {
    var tags: [TasteTag]
    var saves: Int
    var opens: Int
    var searches: Int
    var activity: [Date: Int]
    var digest: String
    var period: DateInterval?
    var previousSaves: Int?
    var previousTagCounts: [String: Int] = [:]
}

enum TastePeriod: String, CaseIterable, Identifiable { case recommendations, week, month, year
    var id: String { rawValue }
    var title: String { switch self { case .recommendations: L10n.text("Recommendations"); case .week: L10n.text("Weekly"); case .month: L10n.text("Monthly"); case .year: L10n.text("Yearly") } }
    func interval(offset: Int, now: Date, timeZone: String) -> DateInterval? {
        guard self != .recommendations else { return nil }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: timeZone) ?? .gmt
        calendar.firstWeekday = 2; calendar.minimumDaysInFirstWeek = 4
        let unit: Calendar.Component = self == .week ? .weekOfYear : self == .year ? .year : .month
        guard let date = calendar.date(byAdding: unit, value: offset, to: now) else { return nil }
        return calendar.dateInterval(of: unit, for: date)
    }
}

func tasteDigest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
