import Foundation
import Observation

struct TasteShelf: Identifiable, Sendable {
    var plan: TasteShelfPlan
    var items: [TasteRecommendation]
    var id: String { plan.id }
}

/// A temporary lens over the feed. It never changes what the profile has learned.
struct TasteFocus: Equatable, Sendable {
    var seed: TasteTag
    var why: RecommendationWhy
}

/// Owned by the app, independently of tab/view lifetimes. Only explicit refresh
/// replaces an existing feed; pagination appends without changing its order.
@MainActor @Observable
final class TasteFeedState {
    private(set) var discoverySession = UUID().uuidString
    private(set) var initialized = false
    private(set) var loading = false
    private(set) var loadingMore = false
    private(set) var snapshot: TasteSnapshot?
    private(set) var report: TasteReport?
    private(set) var results = TasteRecommendations()
    private(set) var error: String?
    var sortMessage: String?
    private(set) var pageVersion = 0
    private(set) var learning: TasteLearning?
    private(set) var shelves: [TasteShelf] = []
    private(set) var focus: TasteFocus?
    private(set) var starter = false
    private(set) var lastDismissed: TasteRecommendation?
    @ObservationIgnored private var shelfWork: Task<Void, Never>?
    @ObservationIgnored private var dismissedPosition: (deck: Int?, shelf: String?, index: Int)?
    private var appliedFocus: TasteFocus?
    private var activeSeeds: [String: [TasteTag]]?
    private var activePreferences: [String: RecommendationPreferences]?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var paginationWork: Task<Void, Never>?
    private var generation = UUID()
    private var shown: [String] = []
    private var seedOffset = -1
    let source: String?
    let sourceAddresses: [String]?
    private var appliedPreferences: [String: RecommendationPreferences]?
    private var previousSorts: [String: RecommendationSort] = [:]
    private func remember(_ items: [TasteRecommendation]) {
        let ids = Set(items.map(\.id))
        shown.removeAll { ids.contains($0) }
        shown += items.map(\.id)
        if shown.count > 2000 { shown.removeFirst(shown.count - 2000) }
    }
    /// This device's showings, persisted a moment after scrolling settles.
    @ObservationIgnored private var impressions: TasteImpressions?
    @ObservationIgnored private var impressionSave: Task<Void, Never>?
    /// Works shown in the last week on this device or any other signed in to the same iCloud.
    private func shownRecently(mode: TasteMode, env: AppEnvironment) -> Set<String> {
        let now = Date().timeIntervalSince1970
        let local = impressions.flatMap { $0.epoch == env.taste.control.epoch ? $0 : nil } ?? env.taste.localImpressions(mode)
        impressions = local
        let others = env.taste.remoteFeeds().values.compactMap { $0.impressions[mode.rawValue] }
        return TasteImpressions.merged(local, others, at: now).recentlyShown(at: now)
    }
    /// A card reached the screen. Each work counts once a week; its artists gain a showing,
    /// which tires an artist the person keeps scrolling past.
    func noteShown(_ item: TasteRecommendation, mode: TasteMode, env: AppEnvironment, now: Date = Date()) {
        guard env.taste.control.enabled else { return }
        var value = impressions.flatMap { $0.epoch == env.taste.control.epoch ? $0 : nil } ?? env.taste.localImpressions(mode)
        let names = (item.rankingTags ?? Set(item.item.eligibleTags)).sorted()
        let authors = learning?.facets(item.item, tags: names).keys(source: item.item.source).authors
            ?? TasteFacets(key: item.id, item: item.item, tags: names, library: nil, knownArtists: []).keys(source: item.item.source).authors
        guard value.note(item.id, authors: authors, at: now.timeIntervalSince1970) else { return }
        impressions = value
        impressionSave?.cancel()
        impressionSave = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, let value = self.impressions else { return }
            env.taste.saveImpressions(value, mode: mode)
        }
    }
    func flushImpressions(mode: TasteMode, env: AppEnvironment) {
        impressionSave?.cancel(); impressionSave = nil
        if let impressions { env.taste.saveImpressions(impressions, mode: mode) }
    }

    // MARK: Today's picks, shared across devices

    /// Picks another device chose today that this feed did not load, fetched by number.
    private(set) var fetchedPicks: [String: TasteRecommendation] = [:]
    @ObservationIgnored private var pickFetchDay: String?
    /// Picks once shown stay available all day, even after a refresh replaces the feed.
    @ObservationIgnored private var pickCache: [String: TasteRecommendation] = [:]
    @ObservationIgnored private var pickFetch: Task<Void, Never>?
    /// The day's three picks from [items]. The device that chose first today decides; a pick
    /// missing here is fetched once (at most three requests a day) before the gap is filled.
    func todayPicks(from items: [TasteRecommendation], mode: TasteMode, env: AppEnvironment, now: Date = Date()) -> [TasteRecommendation] {
        let today = TodayPicks.day(now)
        let local = env.taste.localPicks(mode)
        let stored = TodayPicks.adopted(local: local, remote: env.taste.remotePicks(mode), today: today)
        let extra = Array(fetchedPicks.values) + pickCache.values.filter { fetchedPicks[$0.id] == nil }
        let pool = items + extra.filter { kept in !items.contains { $0.id == kept.id } }
        let missing = (stored?.day == today ? stored?.ids ?? [] : []).filter { id in !pool.contains { $0.id == id } }
        if !missing.isEmpty, pickFetchDay != today {
            pickFetchDay = today
            fetchPicks(missing, reasons: stored?.reasons ?? [:], mode: mode, env: env)
        }
        if !missing.isEmpty, pickFetch != nil {
            // Wait for the fetch rather than filling the slot with something else.
            return (stored?.ids ?? []).compactMap { id in pool.first { $0.id == id } }
        }
        let chosen = TodayPicks.choose(from: pool, stored: stored, today: today, now: now.timeIntervalSince1970)
        if chosen.stored != local { env.taste.savePicks(chosen.stored, mode: mode) }
        for pick in chosen.picks { pickCache[pick.id] = pick }
        return chosen.picks
    }
    private func fetchPicks(_ ids: [String], reasons: [String: String], mode: TasteMode, env: AppEnvironment) {
        pickFetch?.cancel()
        let comics = comicSource, booru = booruSource, model = learning
        pickFetch = Task { [weak self] in
            var found: [TasteRecommendation] = []
            for key in ids.prefix(3) {
                guard !Task.isCancelled, let hash = key.lastIndex(of: "#"), let number = Int64(key[key.index(after: hash)...]) else { continue }
                let source = String(key[..<hash])
                let reason = TasteTag(source: source, name: reasons[key] ?? "")
                if mode == .comics {
                    guard let gallery = try? await RecommendationDeadline.run(seconds: 15, operation: { try await comics.gallery(number) }) else { continue }
                    let item = TasteItem(source: source, id: gallery.id, tags: gallery.tags, credits: TasteItem.credits(artists: gallery.artists))
                    found.append(.init(item: item, post: nil, gallery: gallery, reason: reason, score: 0, rankingTags: Set(item.eligibleTags)))
                } else {
                    guard let server = env.booru.servers.first(where: { $0.canonicalAddress == source }),
                          let batch = try? await RecommendationDeadline.run(seconds: 15, operation: { try await booru.posts(server: server, query: "id:\(number)", page: 0) }),
                          let post = batch.posts.first(where: { $0.postID == number }), env.booru.isVisible(post) else { continue }
                    let item = TasteItem(source: source, id: post.postID, tags: post.tags, metadata: post.metadataTags ?? [], credits: TasteItem.credits(artists: post.artists, categories: post.tagCategories))
                    found.append(.init(item: item, post: post, gallery: nil, reason: reason, score: 0, rankingTags: Set(item.eligibleTags)))
                }
            }
            guard !Task.isCancelled, let self else { return }
            for item in found { self.fetchedPicks[item.id] = model?.personalize(item) ?? item }
            self.pickFetch = nil
            self.pageVersion += 1
        }
    }
    @ObservationIgnored private let booruSource: any BooruProviding
    @ObservationIgnored private let comicSource: any ContentProviding
    init(source: String? = nil, sources: [String]? = nil, booruSource: any BooruProviding = TasteSources.booru, comicSource: any ContentProviding = TasteSources.comic) {
        self.source = source
        self.sourceAddresses = sources ?? source.map { [$0] }
        self.booruSource = booruSource; self.comicSource = comicSource
    }

    /// Project session access changes without replacing the recommendation
    /// deck, pagination cursor, or persisted taste evidence.
    func visibleItems(in store: BooruStore) -> [TasteRecommendation] {
        let hidden = store.confirmedGoldRestrictedIDs
        return hidden.isEmpty ? results.items : results.items.filter { $0.post.map { !hidden.contains($0.id) } ?? true }
    }
    func visibleShelves(in store: BooruStore) -> [TasteShelf] {
        let hidden = store.confirmedGoldRestrictedIDs
        return hidden.isEmpty ? shelves : shelves.map { shelf in
            var value = shelf; value.items.removeAll { $0.post.map { hidden.contains($0.id) } ?? false }
            return value
        }
    }

    /// "Not interested" leaves at once and teaches the next refresh; undo is exact.
    func dismiss(_ item: TasteRecommendation, mode: TasteMode, env: AppEnvironment) {
        try? env.taste.store(mode).record(signal: .dismissed, item: item.item)
        lastDismissed = item
        dismissedPosition = (results.items.firstIndex { $0.id == item.id }, nil, 0)
        results.items.removeAll { $0.id == item.id }
        for index in shelves.indices {
            if let position = shelves[index].items.firstIndex(where: { $0.id == item.id }) {
                dismissedPosition?.shelf = shelves[index].id; dismissedPosition?.index = position
                shelves[index].items.remove(at: position)
            }
        }
        pageVersion += 1
    }
    func undoDismiss(mode: TasteMode, env: AppEnvironment) {
        guard let item = lastDismissed else { return }
        try? env.taste.store(mode).record(signal: .restored, item: item.item)
        if let deck = dismissedPosition?.deck { results.items.insert(item, at: min(deck, results.items.count)) }
        if let shelf = dismissedPosition?.shelf, let index = shelves.firstIndex(where: { $0.id == shelf }) {
            shelves[index].items.insert(item, at: min(dismissedPosition?.index ?? 0, shelves[index].items.count))
        }
        lastDismissed = nil; dismissedPosition = nil; pageVersion += 1
    }
    func clearUndo() { lastDismissed = nil; dismissedPosition = nil }

    func setFocus(_ value: TasteFocus?, mode: TasteMode, env: AppEnvironment, language: String) {
        guard value != focus else { return }
        focus = value
        refresh(mode: mode, env: env, language: language)
    }

    func ensureLoaded(mode: TasteMode, env: AppEnvironment, language: String) {
        guard !initialized, env.taste.control.enabled else { return }
        refresh(mode: mode, env: env, language: language)
    }
    func clear() {
        cancelLoading()
        snapshot = nil; report = nil; results = .init(); error = nil; sortMessage = nil; appliedPreferences = nil; previousSorts = [:]
        learning = nil; shelves = []; focus = nil; appliedFocus = nil; activeSeeds = nil; activePreferences = nil; starter = false; lastDismissed = nil
        loading = false; loadingMore = false; initialized = false; shown = []; seedOffset = -1
        impressionSave?.cancel(); impressionSave = nil; impressions = nil
        pickFetch?.cancel(); pickFetch = nil; pickFetchDay = nil; fetchedPicks = [:]; pickCache = [:]
    }
    func cancelLoading() {
        work?.cancel(); work = nil
        paginationWork?.cancel(); paginationWork = nil
        shelfWork?.cancel(); shelfWork = nil
        generation = UUID(); loading = false; loadingMore = false
        if snapshot == nil { initialized = false }
    }
    func applyExclusions(_ control: TasteControl, mode: TasteMode) {
        cancelLoading()
        if var filtered = snapshot {
            filtered.tags.removeAll { !control.allows($0.name, source: $0.source, mode: mode) }
            filtered.previousTagCounts = filtered.previousTagCounts.filter { key, _ in
                let parts = key.components(separatedBy: "\n")
                return parts.count == 2 && control.allows(parts[1], source: parts[0], mode: mode)
            }
            snapshot = filtered
        }
        let allowed = Set(snapshot?.tags.map(\.id) ?? [])
        report?.insights.removeAll { !allowed.contains($0.tagKey) }
    }

    func refresh(mode: TasteMode, env: AppEnvironment, language: String) {
        guard env.taste.control.enabled, mode == .comics || !(sourceAddresses ?? env.booru.selectedServers.map(\.canonicalAddress)).isEmpty else { return }
        paginationWork?.cancel(); paginationWork = nil
        shelfWork?.cancel(); shelfWork = nil
        work?.cancel(); let token = UUID(); generation = token
        discoverySession = UUID().uuidString
        seedOffset += 1
        let selection = seedOffset
        initialized = true; loading = true; loadingMore = false; error = nil
        work = Task {
            defer { if generation == token { loading = false; work = nil } }
            do {
                var value = try await env.taste.snapshot(mode, period: .recommendations, offset: 0)
                try Task.checkCancellation()
                guard generation == token else { return }
                let addresses = mode == .comics ? [MangaUrls.source] : sourceAddresses ?? env.booru.selectedServers.map(\.canonicalAddress)
                value.tags.removeAll { !addresses.contains($0.source) }
                let control = env.taste.control
                let preferences = Dictionary(uniqueKeysWithValues: addresses.map { ($0, control.preferences(source: $0)) })
                let wanted = focus
                let preferencesChanged = appliedPreferences != preferences || appliedFocus != wanted
                let model = try? await env.taste.learning(mode, hiddenComics: env.hiddenMangaGalleryIDs)
                try Task.checkCancellation()
                guard generation == token else { return }
                // Nothing learned yet: open with what is popular rather than an empty page.
                let cold = value.tags.isEmpty && wanted == nil
                let seeds = wanted.map { [$0.seed.source: [$0.seed]] } ?? (cold ? Dictionary(uniqueKeysWithValues: addresses.map { ($0, [TasteTag(source: $0, name: "")]) }) : nil)
                let effective = cold ? preferences.mapValues { value in var copy = value; copy.sort = .week; return copy } : wanted == nil ? preferences : preferences.mapValues { value in var copy = value; copy.sort = .recommended; return copy }
                let whyOverride = wanted?.why ?? (cold ? .popular : nil)
                let explanation = await StatisticalInsightService.report(snapshot: value, control: control, language: L10n.language, selectionOffset: selection)
                var batch = TasteRecommendations(); batch.cursor = preferencesChanged ? .init() : results.cursor
                // Works opened, and works already shown on screen this week, stay out.
                let viewed = (model?.seen ?? []).union(wanted == nil && !cold ? shownRecently(mode: mode, env: env) : [])
                var excluded = (preferencesChanged ? Set<String>() : Set(shown)).union(viewed)
                // Continue the deck before starting another cycle. On wrap, prefer
                // works outside the currently visible page; only a depleted deck repeats.
                for cycle in 0..<3 {
                    for _ in 0..<3 {
                        batch = try await RecommendationService.load(mode: mode, snapshot: value, report: explanation, env: env, language: language,
                            booruSource: booruSource, comicSource: comicSource, sourceAddress: source, sourceAddresses: sourceAddresses, preferencesOverride: effective, cursor: batch.cursor,
                            excluding: excluded, shuffled: true, seedOffset: selection, learning: model, seedOverride: seeds, whyOverride: whyOverride)
                        if batch.unsupportedSort || !batch.items.isEmpty || !batch.cursor.hasMore || !batch.failures.isEmpty { break }
                    }
                    if batch.unsupportedSort || !batch.items.isEmpty || batch.cursor.hasMore || !batch.failures.isEmpty || cycle == 2 { break }
                    batch.cursor = .init()
                    excluded = cycle == 0 ? Set(results.items.map(\.id)).union(viewed) : []
                }
                try Task.checkCancellation()
                guard generation == token, env.taste.control.enabled else { return }
                if batch.unsupportedSort {
                    env.taste.change { control in
                        for address in batch.unsupportedSources {
                            var reverted = preferences[address] ?? .init()
                            reverted.sort = appliedPreferences?[address]?.sort ?? .recommended
                            control.setPreferences(reverted, source: address)
                        }
                    }
                    sortMessage = L10n.text("This server does not support that sort. Your previous sort has been restored.")
                    if snapshot == nil { refresh(mode: mode, env: env, language: language) }
                    return
                }
                for (address, value) in preferences where value.sort != appliedPreferences?[address]?.sort { previousSorts[address] = appliedPreferences?[address]?.sort ?? .recommended }
                appliedPreferences = preferences; appliedFocus = wanted; activeSeeds = seeds; activePreferences = effective
                learning = model; starter = cold; lastDismissed = nil
                if cold { batch.failures = [] }
                batch.items = Self.narrowed(batch.items, focus: wanted)
                if preferencesChanged { shown = [] }
                if preferences.values.allSatisfy({ $0.sort == .recommended }), batch.items.count > 1, batch.items.map(\.id) == results.items.map(\.id) {
                    batch.items.append(batch.items.removeFirst())
                }
                snapshot = value; report = explanation; results = batch; remember(batch.items); pageVersion += 1; loading = false
                if let model, wanted == nil, !cold, preferences.values.allSatisfy({ $0.sort == .recommended }) {
                    loadShelves(model, mode: mode, env: env, language: language, addresses: addresses, snapshot: value, preferences: preferences, selection: selection, token: token)
                } else { shelves = [] }
            } catch is CancellationError { }
            catch { if generation == token { self.error = L10n.text("Unable to update taste analysis.") } }
        }
    }
    /// The New artists lens keeps only works by artists never met, when there are any.
    nonisolated static func narrowed(_ items: [TasteRecommendation], focus: TasteFocus?) -> [TasteRecommendation] {
        guard case .novel = focus?.why else { return items }
        let fresh = items.filter(\.freshAuthor)
        return fresh.isEmpty ? items : fresh
    }
    func waitForRefresh() async { await work?.value }
    func waitForShelves() async { await shelfWork?.value }

    /// Filled after the main deck so a slow shelf can never hold the page. Requests
    /// stay bounded, and a shelf that finds too little simply does not appear.
    private func loadShelves(_ model: TasteLearning, mode: TasteMode, env: AppEnvironment, language: String, addresses: [String], snapshot: TasteSnapshot,
                             preferences: [String: RecommendationPreferences], selection: Int, token: UUID) {
        let slow = mode == .booru && env.booru.servers.contains { addresses.contains($0.canonicalAddress) && $0.engine.usesGelbooruPages }
        let plans = model.shelves(sources: addresses, tags: snapshot.tags, offset: selection, limit: slow ? 2 : 4)
        let keepsCurrent = Set(plans.map(\.id)) == Set(shelves.map(\.id))
        if !keepsCurrent { shelves = [] }
        var used = Set(results.items.prefix(16).map(\.id)).union(model.seen)
        shelfWork = Task {
            var built: [TasteShelf] = []
            for plan in plans {
                guard !Task.isCancelled, generation == token else { return }
                var scoped = preferences; scoped[plan.source]?.sort = .recommended
                guard let batch = try? await RecommendationService.load(mode: mode, snapshot: snapshot, report: nil, env: env, language: language, booruSource: booruSource, comicSource: comicSource,
                    sourceAddresses: [plan.source], preferencesOverride: scoped, excluding: used, shuffled: true, seedOffset: selection, requestTimeout: 15, learning: model, seedOverride: [plan.source: [plan.seed]], whyOverride: plan.why) else { continue }
                guard !Task.isCancelled, generation == token else { return }
                let items = Array(batch.items.prefix(12))
                guard items.count >= 3 else { continue }
                used.formUnion(items.map(\.id)); remember(items)
                built.append(.init(plan: plan, items: items))
                shelves = built
            }
            if built.isEmpty { shelves = [] }
        }
    }

    func loadMore(mode: TasteMode, env: AppEnvironment, language: String) async {
        guard !loading, !loadingMore, results.cursor.hasMore, let snapshot, env.taste.control.enabled else { return }
        loadingMore = true
        let token = generation, selection = seedOffset
        let task = Task { await appendPage(mode: mode, env: env, language: language, snapshot: snapshot, token: token, selection: selection) }
        paginationWork = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private func appendPage(mode: TasteMode, env: AppEnvironment, language: String, snapshot: TasteSnapshot, token: UUID, selection: Int) async {
        defer { if token == generation { loadingMore = false; paginationWork = nil } }
        do {
            try Task.checkCancellation()
            guard token == generation else { return }
            var next = results.cursor
            var added: [TasteRecommendation] = []
            var failures: [String] = []
            // Skip a bounded number of pages containing only saved/filtered works.
            for _ in 0..<3 {
                let batch = try await RecommendationService.load(mode: mode, snapshot: snapshot, report: report, env: env, language: language,
                    booruSource: booruSource, comicSource: comicSource, sourceAddress: source, sourceAddresses: sourceAddresses, preferencesOverride: activePreferences ?? appliedPreferences, cursor: next, excluding: Set(shown).union(results.items.map(\.id)).union(learning?.seen ?? []).union(focus == nil && !starter ? shownRecently(mode: mode, env: env) : []), shuffled: true, seedOffset: selection, learning: learning, seedOverride: activeSeeds, whyOverride: focus?.why ?? (starter ? .popular : nil))
                try Task.checkCancellation()
                guard token == generation, env.taste.control.enabled else { return }
                if batch.unsupportedSort {
                    env.taste.change { control in
                        for address in batch.unsupportedSources {
                            var value = control.preferences(source: address); value.sort = previousSorts[address] ?? .recommended
                            control.setPreferences(value, source: address)
                        }
                    }
                    sortMessage = L10n.text("This server does not support that sort. Your previous sort has been restored.")
                    results.cursor.hasMore = false
                    return
                }
                next = batch.cursor; added = Self.narrowed(batch.items, focus: focus); failures = batch.failures
                if !added.isEmpty || !next.hasMore || !failures.isEmpty { break }
            }
            remember(added); results.items += added; results.cursor = next; results.failures = failures
            if !added.isEmpty { pageVersion += 1 }
        } catch is CancellationError { }
        catch { if generation == token { self.error = L10n.text("Unable to update taste analysis.") } }
    }
}
