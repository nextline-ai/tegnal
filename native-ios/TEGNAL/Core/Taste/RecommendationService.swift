import Foundation
import GRDB

struct TasteRecommendation: Identifiable, Sendable {
    let item: TasteItem
    let post: BooruPost?
    let gallery: NativeGallery?
    let reason: TasteTag
    var score: Double
    var rankingTags: Set<String>? = nil
    var why: RecommendationWhy? = nil
    var factors: [RecommendationFactor] = []
    var novel = false
    /// By an artist never met in this mode; discovery slots lean toward these.
    var freshAuthor = false
    var id: String { item.key }
}
struct RecommendationCursor: Sendable {
    var pages: [String: Int] = [:]
    var finished: Set<String> = []
    var fingerprints: [String: String] = [:]
    var pendingPosts: [String: [BooruPost]] = [:]
    var hasMore = true
}
struct TasteRecommendations: Sendable {
    var items: [TasteRecommendation] = []
    var failures: [String] = []
    var unsupportedSort = false
    var unsupportedSources: Set<String> = []
    var cursor = RecommendationCursor()
}

/// Saved works, matched by number and also as the same work under another number: a
/// version the site lists in another language, or the same original title by a shared artist.
struct SavedWorkIndex {
    private let ids: Set<Int64>
    private let titles: Set<String>

    init(database: AppDatabase) throws {
        var ids = Set<Int64>(), titles = Set<String>()
        try database.dbWriter.read { db in
            for row in try Row.fetchAll(db, sql: "SELECT gallery_id, title, artists FROM works") {
                ids.insert(row["gallery_id"])
                let title = Self.baseTitle((row["title"] as String?) ?? "")
                guard !title.isEmpty else { continue }
                for artist in Self.names((row["artists"] as String? ?? "").components(separatedBy: ",")) { titles.insert(artist + "\u{0}" + title) }
            }
        }
        self.ids = ids; self.titles = titles
    }

    func contains(_ gallery: NativeGallery) -> Bool {
        if ids.contains(gallery.id) || (gallery.versions ?? []).contains(where: { ids.contains($0.id) }) { return true }
        let title = Self.baseTitle(gallery.title)
        return !title.isEmpty && Self.names(gallery.artists).contains { titles.contains($0 + "\u{0}" + title) }
    }

    /// The original title: before a translated title after " | ", without bracketed notes
    /// such as the event, translator or language, and with only letters and digits kept.
    static func baseTitle(_ title: String) -> String {
        var text = title.components(separatedBy: " | ").first ?? title
        text = text.replacingOccurrences(of: #"\[[^\]]*\]|\([^)]*\)|\{[^}]*\}|【[^】]*】|（[^）]*）"#, with: " ", options: .regularExpression)
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        let words = folded.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        let joined = words.joined(separator: " ")
        // Very short titles name too many different works.
        return joined.count >= 4 ? joined : ""
    }

    static func names(_ values: [String]) -> [String] {
        values.map { $0.lowercased().replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

struct RecommendationService {
    /// The library-wide evidence and denominator are constant for every
    /// candidate from a source. Build them once for each requested page.
    struct ScoringProfile: Sendable {
        private struct WeightedTag: Sendable { let name: String; let weight: Double }
        private let source: String
        private let tags: [WeightedTag]
        private let positions: [String: [Int]]
        private let norm: Double

        init(source: String, tags: [TasteTag]) {
            self.source = source
            let matching = tags.filter { $0.source == source }
            let profile = matching.filter { $0.count > 0 }
            let libraryCount = max(1, Set(profile.flatMap { $0.works.map(\.key) }).count)
            func importance(_ tag: TasteTag) -> Double {
                let confidence = Double(tag.count) / Double(tag.count + 4)
                let rarity = 1 + log(1 + Double(libraryCount) / Double(1 + tag.works.count))
                return tag.weight * confidence * rarity
            }
            norm = sqrt(profile.reduce(0) { $0 + pow(importance($1), 2) })
            // Preserve the original tag order, including duplicate names, so
            // floating-point sums and tie-breaking do not change.
            self.tags = matching.map { WeightedTag(name: $0.name, weight: importance($0)) }
            positions = Dictionary(grouping: matching.indices, by: { matching[$0].name })
        }

        func score(_ item: TasteItem, ignoring: Set<String> = []) -> Double {
            guard item.source == source else { return 0 }
            let eligible = Set(item.eligibleTags.filter { !ignoring.contains(TasteControl.normalizeExclusion($0)) })
            return score(eligibleTags: eligible)
        }

        func score(eligibleTags: Set<String>) -> Double {
            // Only visit matched tags while preserving the original profile's
            // summation order, including duplicate names and floating-point ties.
            let matched = eligibleTags.flatMap { positions[$0] ?? [] }.sorted().reduce(0.0) { $0 + tags[$1].weight }
            return matched / max(1, norm * sqrt(Double(max(1, eligibleTags.count))))
        }
    }

    static func score(_ item: TasteItem, tags: [TasteTag], ignoring: Set<String> = []) -> Double {
        ScoringProfile(source: item.source, tags: tags).score(item, ignoring: ignoring)
    }
    static func mix(_ candidates: [TasteRecommendation], limit: Int = 20, shuffled: Bool = false, discoverySlots: Int = 3) -> [TasteRecommendation] {
        let sorted = candidates.sorted { $0.score == $1.score ? $0.id < $1.id : $0.score > $1.score }
        var seen = Set<String>()
        let unique = sorted.filter { seen.insert($0.id).inserted }
        // Maximal marginal relevance discourages near-duplicate tag combinations.
        // Small jitter varies equally useful choices without discarding relevance.
        let rankingTags = Dictionary(uniqueKeysWithValues: unique.map { ($0.id, $0.rankingTags ?? Set($0.item.eligibleTags)) })
        // One artist should not take over a page: each earlier pick by the same artist lowers
        // relevance by a factor, down to a floor. Series join tags in the similarity.
        let authors = Dictionary(uniqueKeysWithValues: unique.map { ($0.id, Set(($0.item.credits ?? []).filter { $0.hasPrefix("artist:") })) })
        let series = Dictionary(uniqueKeysWithValues: unique.map { ($0.id, Set(($0.item.credits ?? []).filter { $0.hasPrefix("series:") })) })
        var picked: [String: Int] = [:]
        var remaining = unique
        let jitter = Dictionary(uniqueKeysWithValues: unique.map { ($0.id, shuffled ? Double.random(in: 0.9...1.1) : 1) })
        var result: [TasteRecommendation] = []
        let maximum = max(0.001, unique.map(\.score).max() ?? 1)
        while !remaining.isEmpty && result.count < limit {
            if Task.isCancelled { break }
            let wantDiscovery = result.count % 10 >= 10 - discoverySlots
            let eligible = remaining.filter { ($0.reason.discovery || $0.novel) == wantDiscovery }
            let pool = eligible.isEmpty ? remaining : eligible
            func utility(_ candidate: TasteRecommendation) -> Double {
                let tags = rankingTags[candidate.id] ?? []
                var overlap = 0.0
                let artists = authors[candidate.id] ?? [], sequel = series[candidate.id] ?? []
                for other in result.suffix(8) where other.item.source == candidate.item.source {
                    let theirs = rankingTags[other.id] ?? []
                    let intersection = tags.reduce(0) { $0 + (theirs.contains($1) ? 1 : 0) }
                    overlap = max(overlap, Double(intersection) / Double(max(1, tags.count + theirs.count - intersection)))
                    if !sequel.isEmpty, !sequel.isDisjoint(with: series[other.id] ?? []) { overlap = max(overlap, 0.5) }
                }
                let repeats = artists.map { picked[candidate.item.source + "\n" + $0] ?? 0 }.max() ?? 0
                let factor = max(TasteWeights.authorFloor, pow(TasteWeights.authorDecay, Double(repeats)))
                let relevance = candidate.score / maximum * jitter[candidate.id, default: 1]
                let decayed = relevance >= 0 ? relevance * factor : relevance / factor
                let reach = wantDiscovery && candidate.freshAuthor ? TasteWeights.newAuthorBoost : 0
                return 0.8 * decayed - 0.2 * overlap + reach
            }
            // Compute each utility once; max(by:) otherwise recomputes both
            // sides (and their tag intersections) for every comparison.
            guard let next = pool.map({ (item: $0, utility: utility($0)) }).max(by: { $0.utility < $1.utility })?.item else { break }
            result.append(next); remaining.removeAll { $0.id == next.id }
            for artist in authors[next.id] ?? [] { picked[next.item.source + "\n" + artist, default: 0] += 1 }
        }
        return result
    }
    @MainActor
    static func load(mode: TasteMode, snapshot: TasteSnapshot, report: TasteReport?, env: AppEnvironment, language: String,
                     booruSource: any BooruProviding = BooruClient.shared, comicSource: any ContentProviding = MangaContentSource.shared, sourceAddress: String? = nil, sourceAddresses: [String]? = nil, preferencesOverride: [String: RecommendationPreferences]? = nil, cursor: RecommendationCursor = .init(), excluding: Set<String> = [], shuffled: Bool = false, seedOffset: Int = 0, requestTimeout: TimeInterval = 35, learning: TasteLearning? = nil, seedOverride: [String: [TasteTag]]? = nil, whyOverride: RecommendationWhy? = nil) async throws -> TasteRecommendations {
        try Task.checkCancellation()
        guard env.taste.control.enabled else { return .init() }
        func settings(for source: String) -> RecommendationPreferences {
            if let value = preferencesOverride?[source] { return value }
            return env.taste.control.preferences(source: source)
        }
        var output = TasteRecommendations(); output.cursor = cursor
        var activeSeeds = Set<String>()
        let highlighted = Set(report?.insights.map(\.tagKey) ?? [])
        let tags = snapshot.tags.filter { $0.count > 0 && TasteTagPolicy.eligible($0.name) && env.taste.control.allows($0.name, source: $0.source, mode: mode) }.sorted {
            if highlighted.contains($0.id) != highlighted.contains($1.id) { return highlighted.contains($0.id) }
            if let learning {
                let first = learning.seedWeight($0), second = learning.seedWeight($1)
                if first != second { return first > second }
            }
            return $0.weight == $1.weight ? $0.id < $1.id : $0.weight > $1.weight
        }
        let scoringProfiles = Dictionary(grouping: tags, by: \.source).mapValues {
            ScoringProfile(source: $0[0].source, tags: $0)
        }
        let dismissed = learning?.dismissed ?? []
        func seeds(_ source: String) -> [TasteTag] {
            if let seedOverride { return seedOverride[source] ?? [] }
            let matching = tags.filter { $0.source == source && (learning?.isMuted($0) ?? false) == false }
            func rotate(_ values: [TasteTag], count: Int) -> [TasteTag] {
                let pool = Array(values.prefix(8))
                guard !pool.isEmpty else { return [] }
                return (0..<min(count, pool.count)).map { pool[(max(0, seedOffset) + $0) % pool.count] }
            }
            if settings(for: source).sort != .recommended { return Array(matching.prefix(1)) }
            // The discovery dial decides how much of each page reaches past known favorites.
            let level = learning?.level ?? 1
            var familiar = rotate(matching.filter { !$0.discovery }, count: level == 2 ? 1 : level == 0 ? 3 : 2)
            // Several retrieval sources share the same number of requests: the tag of current
            // interest leads, then an artist the person keeps saving (a tag pair they keep
            // together when there is none, and both on the familiar setting), then reach.
            if let learning, !familiar.isEmpty {
                let offset = max(0, seedOffset)
                if let current = learning.currentTag(source), !learning.isMuted(current) {
                    familiar.removeAll { $0.id == current.id }
                    familiar.insert(current, at: 0); familiar.removeLast(max(0, familiar.count - (level == 2 ? 1 : level == 0 ? 3 : 2)))
                }
                if level < 2 {
                    let followed = learning.followedSeeds(source), pairs = learning.pairSeeds(source)
                    func pick(_ values: [TasteTag]) -> TasteTag? { values.isEmpty ? nil : values[offset % values.count] }
                    var extra = [pick(followed), pick(pairs)].compactMap { $0 }.filter { seed in !familiar.contains { $0.id == seed.id } }
                    if level == 1 { extra = Array(extra.prefix(1)) }
                    for (index, seed) in extra.enumerated() {
                        let slot = index + 1
                        if slot < familiar.count { familiar[slot] = seed } else { familiar.append(seed) }
                    }
                    familiar = Array(familiar.prefix(level == 0 ? 3 : 2))
                }
            }
            return familiar
                + rotate(matching.filter(\.discovery) + (level == 2 ? (learning?.fringe(source) ?? []) : []), count: level == 0 ? 0 : level == 2 ? 2 : 1)
        }
        if mode == .booru {
            let saved = env.booru.favoriteIDs
            // Each server owns its seed selection, cursor, filtering and timeout.
            // HTML-backed engines fetch fewer seeds because detail requests serialize in WebKit.
            let control = env.taste.control
            let addresses = sourceAddresses ?? sourceAddress.map { [$0] } ?? env.booru.selectedServers.map(\.canonicalAddress)
            let servers = env.booru.servers.filter { addresses.contains($0.canonicalAddress) }
            let plans = servers.map { server in
                let available = seeds(server.canonicalAddress)
                let htmlSeed = max(0, seedOffset) % 3 == 2 ? available.first(where: \.discovery) ?? available.first : available.first
                let selected = server.engine.usesGelbooruPages ? htmlSeed.map { [$0] } ?? [] : available
                return (server, selected, BooruBlacklist(env.booru.filteringBlacklist(serverID: server.id)))
            }
            await withTaskGroup(of: TasteRecommendations.self) { group in
                for (server, selected, blacklist) in plans {
                    let preferences = settings(for: server.canonicalAddress)
                    let scoped = selected.map { (seed: $0, key: server.id + "|" + server.engine.rawValue + "|" + $0.id) }
                    activeSeeds.formUnion(scoped.map(\.key))
                    group.addTask { @MainActor in
                        var result = TasteRecommendations(); result.cursor = cursor
                        result.cursor.pendingPosts = cursor.pendingPosts.filter { $0.key.hasPrefix(server.id + "|") }
                        var detailFailures = false
                        let started = Date()
                        do {
                            for (seed, key) in scoped where !cursor.finished.contains(key) || !(cursor.pendingPosts[key] ?? []).isEmpty {
                                try Task.checkCancellation()
                                var candidates = cursor.pendingPosts[key] ?? []
                                if candidates.isEmpty {
                                    let page = cursor.pages[key, default: 0]
                                    let query = ([seed.name] + preferences.includedTags).filter { !$0.isEmpty }.joined(separator: " ")
                                    let sort: BooruSort = preferences.sort.booruSort ?? .latest
                                    // Give each listing the same document-loading allowance as Explore.
                                    // A slow detail page must not discard a successful listing.
                                    let batch = try await RecommendationDeadline.run(seconds: requestTimeout) {
                                        try await BooruSortValidation.posts(source: booruSource, server: server, query: query, page: page, sort: sort)
                                    }
                                    try Task.checkCancellation()
                                    env.booru.recordGoldRestrictions(serverID: server.id, postIDs: batch.goldRestrictedIDs)
                                    let fingerprint = (batch.posts.map(\.id) + batch.goldRestrictedIDs.sorted().map { "gold:\($0)" }).joined(separator: ",")
                                    if !batch.hasMore || batch.sourcePostCount == 0 || cursor.fingerprints[key] == fingerprint { result.cursor.finished.insert(key) }
                                    result.cursor.fingerprints[key] = fingerprint
                                    result.cursor.pages[key] = page + 1
                                    candidates = batch.posts
                                }
                                var deferred: [BooruPost] = []
                                let detailStart = Date(), detailBudget = min(12, requestTimeout)
                                var hydrated = 0
                                for var post in candidates where !saved.contains(post.id) {
                                    try Task.checkCancellation()
                                    let candidateKey = server.canonicalAddress + "#" + String(post.postID)
                                    guard env.booru.isVisible(post), !excluding.contains(candidateKey), !dismissed.contains(candidateKey) else { continue }
                                    var names = Set(post.tags.map(TasteTagPolicy.normalize))
                                    let terms = seed.name.split(separator: " ").map(String.init)
                                    let needsDetails = !terms.allSatisfy(names.contains) || !preferences.includedTags.allSatisfy(names.contains)
                                    if server.engine.usesGelbooruPages && needsDetails {
                                        let remaining = detailBudget - Date().timeIntervalSince(detailStart)
                                        guard hydrated < 4, remaining > 0 else { deferred.append(post); continue }
                                        hydrated += 1
                                        let unresolved = post
                                        do {
                                            post = try await RecommendationDeadline.run(seconds: min(6, remaining)) {
                                                try await booruSource.details(server: server, post: unresolved)
                                            }
                                            names = Set(post.tags.map(TasteTagPolicy.normalize))
                                        } catch is CancellationError { throw CancellationError() }
                                        catch BooruPostAccessError.goldRequired { env.booru.recordGoldRestriction(unresolved); continue }
                                        catch { detailFailures = true; continue }
                                    }
                                    guard env.booru.isVisible(post), !blacklist.contains(post) else { continue }
                                    let item = TasteItem(source: server.canonicalAddress, id: post.postID, tags: post.tags, metadata: post.metadataTags ?? [], credits: TasteItem.credits(artists: post.artists, categories: post.tagCategories))
                                    let eligible = Set(item.eligibleTags)
                                    guard terms.allSatisfy(eligible.contains), preferences.includedTags.allSatisfy(names.contains) else { continue }
                                    let rankingTags = eligible.filter { control.allows($0, source: item.source, mode: mode) }
                                    result.items.append(.init(item: item, post: post, gallery: nil, reason: seed, score: scoringProfiles[item.source]?.score(eligibleTags: rankingTags) ?? 0, rankingTags: rankingTags))
                                }
                                // Resume unresolved candidates before fetching another page, even
                                // when this was the website's last page. Never silently skip them.
                                result.cursor.pendingPosts[key] = deferred
                                if Date().timeIntervalSince(started) >= requestTimeout { break }
                            }
                            if detailFailures && result.items.isEmpty { result.failures = [server.displayName] }
                        } catch is UnsupportedBooruSort { result.unsupportedSort = true; result.unsupportedSources.insert(server.canonicalAddress) }
                        catch { result.failures = [server.displayName] }
                        return result
                    }
                }
                for await result in group {
                    output.unsupportedSort = output.unsupportedSort || result.unsupportedSort
                    output.unsupportedSources.formUnion(result.unsupportedSources)
                    output.items += result.items
                    output.failures += result.failures
                    // Only each task's changed keys are merged; unrelated cursors remain intact.
                    for (key, page) in result.cursor.pages where page != cursor.pages[key] { output.cursor.pages[key] = page }
                    for (key, value) in result.cursor.fingerprints where value != cursor.fingerprints[key] { output.cursor.fingerprints[key] = value }
                    for (key, posts) in result.cursor.pendingPosts { output.cursor.pendingPosts[key] = posts }
                    output.cursor.finished.formUnion(result.cursor.finished)
                }
            }

        } else if env.isSiteVerified {
            let preferences = settings(for: MangaUrls.source)
            var fetched = Set<Int64>()
            // Other language versions and re-uploads of saved works count as saved too.
            let savedWorks = try SavedWorkIndex(database: env.database)
            for seed in seeds(MangaUrls.source) {
                activeSeeds.insert(seed.id)
                guard !cursor.finished.contains(seed.id) else { continue }
                let page = cursor.pages[seed.id, default: 0]
                try Task.checkCancellation()
                guard env.taste.control.enabled else { return .init() }
                do {
                    let query = GalleryQuery(language: preferences.language, text: seed.name, sort: GallerySort(rawValue: preferences.sort.rawValue) ?? .latest, allowsLanguageExceptions: env.allowsMangaLanguageExceptions).applyingDefaults(tags: preferences.includedTags.joined(separator: " "), excluded: env.searchExcludedTags)
                    let batch = try await comicSource.list(query, offset: page * 24, count: 24)
                    let fingerprint = batch.ids.map(String.init).joined(separator: ",")
                    let candidates = batch.ids.filter { fetched.insert($0).inserted && !excluding.contains(MangaUrls.source + "#" + String($0)) }
                    let saved = try savedComicIDs(candidates, database: env.database)
                    let ids = candidates.filter { !saved.contains($0) }
                    let pendingIDs = ids
                    let galleries = try await RecommendationDeadline.run(seconds: requestTimeout) {
                        try await loadGalleries(pendingIDs, source: comicSource)
                    }
                    if !ids.isEmpty && galleries.isEmpty { throw ContentError.invalidResponse }
                    // Recheck after metadata awaits so saving a work while the
                    // request runs still excludes it, using one indexed query.
                    let savedAfterLoading = try savedComicIDs(galleries.map(\.id), database: env.database)
                    for gallery in galleries {
                        let id = gallery.id
                        try Task.checkCancellation()
                        // Another language version of a work marked not interested stays away too.
                        guard !savedAfterLoading.contains(id), !savedWorks.contains(gallery),
                              !(gallery.versions ?? []).contains(where: { dismissed.contains(MangaUrls.source + "#" + String($0.id)) }) else { continue }
                        let item = TasteItem(source: MangaUrls.source, id: id, tags: gallery.tags, credits: TasteItem.credits(artists: gallery.artists))
                        let eligible = Set(item.eligibleTags)
                        // The site's artist search already matched; galleries credit people apart from tags.
                        let credited = seed.name.isEmpty || ["artist:", "series:", "character:"].contains(where: seed.name.hasPrefix)
                        guard credited || seed.name.split(separator: " ").allSatisfy({ eligible.contains(String($0)) }), !excluding.contains(item.key), !dismissed.contains(item.key) else { continue }
                        let rankingTags = eligible.filter { env.taste.control.allows($0, source: item.source, mode: mode) }
                        output.items.append(.init(item: item, post: nil, gallery: gallery, reason: seed, score: scoringProfiles[item.source]?.score(eligibleTags: rankingTags) ?? 0, rankingTags: rankingTags))
                    }
                    if !batch.hasMore || batch.ids.isEmpty || cursor.fingerprints[seed.id] == fingerprint { output.cursor.finished.insert(seed.id) }
                    output.cursor.fingerprints[seed.id] = fingerprint
                    output.cursor.pages[seed.id] = page + 1
                } catch is CancellationError { throw CancellationError() }
                catch { if !output.failures.contains(MangaUrls.configuredHost) { output.failures.append(MangaUrls.configuredHost) } }
            }
        }
        output.cursor.hasMore = activeSeeds.contains { !output.cursor.finished.contains($0) || !(output.cursor.pendingPosts[$0] ?? []).isEmpty }
        let items = output.items.filter { $0.post.map(env.booru.isVisible) ?? true }
        let preferences = Dictionary(uniqueKeysWithValues: Set(items.map { $0.item.source }).map { ($0, settings(for: $0)) })
        let ranking = Task.detached(priority: .userInitiated) {
            rank(learning.map { model in items.map { model.personalize($0, why: whyOverride) } } ?? items, preferences: preferences, mode: mode, shuffled: shuffled, discoverySlots: learning?.discoverySlots ?? 3)
        }
        output.items = await withTaskCancellationHandler { await ranking.value } onCancel: { ranking.cancel() }
        try Task.checkCancellation()
        guard env.taste.control.enabled else { return .init() }
        output.items.removeAll { $0.post.map { !env.booru.isVisible($0) } ?? false }
        return output
    }

    private static func savedComicIDs(_ ids: [Int64], database: AppDatabase) throws -> Set<Int64> {
        guard !ids.isEmpty else { return [] }
        return try database.dbWriter.read { db in
            let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
            return Set(try Int64.fetchAll(db, sql: "SELECT gallery_id FROM works WHERE gallery_id IN (\(placeholders))", arguments: StatementArguments(ids)))
        }
    }

    private static func rank(_ candidates: [TasteRecommendation], preferences: [String: RecommendationPreferences], mode: TasteMode, shuffled: Bool, discoverySlots: Int) -> [TasteRecommendation] {
        let grouped = Dictionary(grouping: candidates, by: { $0.item.source })
        // Interleave independent server decks; never compare unrelated tag profiles.
        let decks = grouped.keys.sorted().map { address -> [TasteRecommendation] in
            var items = grouped[address] ?? []
            let preference = preferences[address] ?? .init()
            if preference.sort == .recommended { return mix(items, limit: items.count, shuffled: shuffled, discoverySlots: discoverySlots) }
            if preference.sort == .latest { items.sort { $0.item.id > $1.item.id } }
            else if mode == .booru, let sort = preference.sort.booruSort,
                    items.allSatisfy({ $0.post.flatMap { sort.metric($0) } != nil }) {
                items.sort { ($0.post.flatMap { sort.metric($0) } ?? 0) > ($1.post.flatMap { sort.metric($0) } ?? 0) }
            }
            var seen = Set<String>(); return items.filter { seen.insert($0.id).inserted }
        }
        return (0..<(decks.map(\.count).max() ?? 0)).flatMap { index in decks.compactMap { $0.indices.contains(index) ? $0[index] : nil } }
    }
    static func loadGalleries(_ ids: [Int64], source: any ContentProviding) async throws -> [NativeGallery] {
        try await withThrowingTaskGroup(of: (Int, NativeGallery?).self) { group in
            var next = 0, results: [Int: NativeGallery] = [:]
            func enqueue(_ index: Int) { group.addTask { (index, try? await source.gallery(ids[index])) } }
            for _ in 0..<min(4, ids.count) { enqueue(next); next += 1 }
            for try await (index, gallery) in group {
                try Task.checkCancellation()
                if let gallery { results[index] = gallery }
                if next < ids.count { enqueue(next); next += 1 }
            }
            return results.keys.sorted().compactMap { results[$0] }
        }
    }

}

/// A deadline must return even when a WebKit callback ignores task cancellation.
/// The losing request is cancelled and its late result cannot mutate the feed.
@MainActor
final class RecommendationDeadline<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, Error>?
    private var operation: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var cancelled = false
    private func resolve(_ result: Result<Value, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        operation?.cancel(); timer?.cancel(); operation = nil; timer = nil
        continuation.resume(with: result)
    }
    static func run(seconds: TimeInterval, operation: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let deadline = RecommendationDeadline()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                deadline.continuation = continuation
                if deadline.cancelled { deadline.resolve(.failure(CancellationError())); return }
                deadline.operation = Task {
                    do { deadline.resolve(.success(try await operation())) }
                    catch { deadline.resolve(.failure(error)) }
                }
                deadline.timer = Task {
                    do { try await Task.sleep(for: .seconds(seconds)); deadline.resolve(.failure(URLError(.timedOut))) }
                    catch { }
                }
            }
        } onCancel: {
            Task { @MainActor in deadline.cancelled = true; deadline.resolve(.failure(CancellationError())) }
        }
    }
}
