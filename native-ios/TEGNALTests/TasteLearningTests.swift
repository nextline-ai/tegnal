import XCTest
import GRDB
@testable import TEGNAL

final class TasteLearningTests: XCTestCase {
    private let source = "https://a.example"
    private let now = Date(timeIntervalSince1970: 1792033200)
    private var counter = 0
    private func daysAgo(_ days: Double) -> Date { now.addingTimeInterval(-days * 86400) }
    private func event(_ kind: TasteEvent.Kind, _ id: Int64, tags: [String] = [], days: Double = 1, context: DiscoveryContext = .init(origin: .feed, session: "s"),
                       dwell: TasteDwell? = nil, signal: TasteSignal? = nil) -> TasteEvent {
        counter += 1
        var value = TasteEvent(kind: kind, item: .init(source: source, id: id, tags: tags), context: context, dwell: dwell, signal: signal?.rawValue)
        value.id = "event-\(counter)"; value.at = daysAgo(days).timeIntervalSince1970
        return value
    }
    private func learning(_ events: [TasteEvent], library: [String: RecapWorkInfo] = [:], control: TasteControl = .init(), mode: TasteMode = .booru) -> TasteLearning {
        TasteLearning(index: RecapIndex(events: events, control: control, mode: mode, library: library), control: control, now: now)
    }
    private func credited(_ id: Int64, tags: [String], artist: String, score: Double = 0.2) -> TasteRecommendation {
        .init(item: .init(source: source, id: id, tags: tags, credits: ["artist:" + artist]), post: nil, gallery: nil, reason: .init(source: source, name: tags[0]), score: score, rankingTags: Set(tags))
    }
    private func by(_ artist: String, _ value: TasteEvent) -> TasteEvent { var copy = value; copy.item.credits = ["artist:" + artist]; return copy }
    private func weight(_ model: TasteLearning, _ tag: String) -> Double { model.tags[TasteControl.tagKey(source: source, tag: tag)]?.weight ?? 0 }
    private func candidate(_ id: Int64, tags: [String], score: Double = 0.2) -> TasteRecommendation {
        .init(item: .init(source: source, id: id, tags: tags), post: nil, gallery: nil, reason: .init(source: source, name: tags[0]), score: score, rankingTags: Set(tags))
    }

    // MARK: Learning

    private func launched(_ value: TasteEvent, _ launch: String) -> TasteEvent { var copy = value; copy.launch = launch; return copy }

    func testASaveTakenBackInTheSameLaunchWeighsNothingAndCanBeRecommendedAgain() {
        let opened = launched(event(.open, 7, tags: ["rain"], days: 2), "one")
        let saved = launched(event(.save, 7, tags: ["rain"], days: 2), "one")
        let removed = launched(event(.remove, 7, tags: ["rain"], days: 1.9), "one")
        let slip = learning([opened, saved, removed])
        XCTAssertEqual(weight(slip, "rain"), 0)
        XCTAssertFalse(slip.seen.contains(saved.item.key), "The work stays eligible for recommendations")

        let viewed = launched(event(.open, 8, tags: ["sun"], days: 3), "one")
        let kept = launched(event(.save, 8, tags: ["sun"], days: 3), "one")
        let later = launched(event(.remove, 8, tags: ["sun"], days: 1), "two")
        XCTAssertTrue(learning([viewed, kept, later]).seen.contains(kept.item.key), "A save kept past its launch was a real choice")

        let dismissed = launched(event(.open, 7, tags: ["rain"], days: 1.8, signal: .dismissed), "one")
        XCTAssertTrue(learning([opened, saved, removed, dismissed]).dismissed.contains(saved.item.key), "Feedback is never erased")
    }

    func testTodaysPicksStayAllDayChangeTheNextDayAndFavorNewerWorks() {
        let items = (1...12).map { candidate(Int64($0), tags: ["tag\($0)"], score: 1 - Double($0) / 20) }
        let first = TodayPicks.choose(from: items, stored: nil, today: "2026-11-05")
        XCTAssertEqual(first.picks.count, 3)
        XCTAssertEqual(TodayPicks.choose(from: items, stored: first.stored, today: "2026-11-05").picks.map(\.id), first.picks.map(\.id), "The same all day")
        let tomorrow = TodayPicks.choose(from: items, stored: first.stored, today: "2026-11-06")
        XCTAssertTrue(Set(tomorrow.picks.map(\.id)).isDisjoint(with: first.picks.map(\.id)))
        XCTAssertTrue(Set(tomorrow.stored.earlier).isSuperset(of: first.stored.ids))
        let top = TodayPicks.ordered(items, day: "2026-11-05").prefix(4).map(\.item.id)
        XCTAssertGreaterThanOrEqual(top.filter { $0 > 6 }.count, 2, "Newer numbers rise even when ranked lower")
        XCTAssertEqual(TodayPicks.jitter("2026-11-05\na"), 0.3805, accuracy: 0.0001, "The same number as on Android")
    }

    func testRecentSavesOutweighOldOnes() {
        let model = learning([event(.save, 1, tags: ["new"], days: 2), event(.save, 2, tags: ["old"], days: 400)])
        XCTAssertGreaterThan(weight(model, "new"), weight(model, "old") * 20)
    }
    func testASaveLosesHalfItsPullEveryHalfLife() {
        let model = learning([event(.save, 1, tags: ["a"], days: 0), event(.save, 2, tags: ["b"], days: TasteLearning.halfLife)])
        XCTAssertEqual(weight(model, "b") / weight(model, "a"), 0.5, accuracy: 0.001)
    }
    func testFinishedAndLongViewsTeachButGlancesDoNot() {
        let model = learning([
            event(.open, 1, tags: ["read"], dwell: .init(seconds: 240, pages: 30, finished: true)),
            event(.open, 2, tags: ["glance"], dwell: .init(seconds: 8, pages: 1)),
            event(.open, 3, tags: ["opened"])
        ], mode: .comics)
        XCTAssertGreaterThan(weight(model, "read"), 0.78)
        XCTAssertEqual(weight(model, "glance"), 0)
        XCTAssertEqual(weight(model, "opened"), 0)
    }

    // MARK: Signal model (same numbers as Android's taste_learning_test.dart)

    func testAComicOpenedForFewerThanTwoPagesWasNotRead() {
        let model = learning([
            event(.open, 1, tags: ["one_page"], days: 0, dwell: .init(seconds: 600, pages: 1)),
            event(.open, 2, tags: ["two_pages"], days: 0, dwell: .init(seconds: 60, pages: 2, total: 20)),
            event(.open, 3, tags: ["whole"], days: 0, dwell: .init(seconds: 300, pages: 20, finished: true, total: 20))
        ], mode: .comics)
        XCTAssertEqual(weight(model, "one_page"), 0, "a long look at the first page is still not a read")
        XCTAssertEqual(weight(model, "two_pages"), 0.24, accuracy: 0.0001)
        XCTAssertEqual(weight(model, "whole"), 0.8, accuracy: 0.0001)
        XCTAssertEqual(TasteWeights.read(.init(seconds: 20, pages: 12)), 20.0 / 45 * 0.4, accuracy: 0.0001, "no page count: depth over 24 pages, pace over 45 s")
    }
    func testLeavingAComicOnItsFirstPageBarelyMarksItsArtist() {
        let bounce = by("mira", event(.open, 1, tags: ["rain"], days: 0, dwell: .init(seconds: 30, pages: 1)))
        let model = learning([bounce], mode: .comics)
        XCTAssertEqual(model.artistDislike(source: source, name: "mira"), 0.1 / 1.1, accuracy: 0.0001)
        XCTAssertEqual(model.tagDislike(source: source, tag: "rain"), 0)
        let read = by("mira", event(.open, 1, tags: ["rain"], days: 0, dwell: .init(seconds: 90, pages: 10, total: 10)))
        XCTAssertEqual(learning([bounce, read], mode: .comics).artistDislike(source: source, name: "mira"), 0, "a work read another time was no bounce")
    }
    func testReReadsAddASmallerShareAtMostTwice() {
        let reads = (0..<4).map { _ in event(.open, 1, tags: ["again"], days: 0, dwell: .init(seconds: 60, pages: 2, total: 20)) }
        XCTAssertEqual(weight(learning(reads, mode: .comics), "again"), 0.24 * (1 + 0.35 + 0.35), accuracy: 0.0001)
    }
    func testViewingAnImageWithoutDoingAnythingTeachesNothing() {
        let model = learning([
            event(.open, 1, tags: ["viewed"], days: 0, dwell: .init(seconds: 600, pages: 1)),
            event(.open, 2, tags: ["downloaded"], days: 0, dwell: .init(seconds: 10, pages: 1, actions: ["download"])),
            event(.open, 3, tags: ["everything"], days: 0, dwell: .init(seconds: 10, pages: 1, actions: ["zoom", "download", "share"]))
        ])
        XCTAssertEqual(weight(model, "viewed"), 0, "a view alone is not liking")
        XCTAssertEqual(weight(model, "downloaded"), 0.5, accuracy: 0.0001)
        XCTAssertEqual(weight(model, "everything"), 0.7, accuracy: 0.0001)
        XCTAssertTrue(model.seen.contains(source + "#1"), "a viewed image is still not shown again")
    }
    func testAQuickActionStillRecordsAViewing() throws {
        var session = TasteViewingSession()
        let start = Date(timeIntervalSince1970: 100)
        session.resume(at: start); session.note(.download); session.note(.download)
        let dwell = try XCTUnwrap(session.finish(at: start.addingTimeInterval(1), total: 0))
        XCTAssertEqual(dwell.actions, ["download"]); XCTAssertNil(dwell.total)
        XCTAssertNil(session.finish(at: start.addingTimeInterval(2)))
    }
    func testNotInterestedLandsOnTheArtistFarMoreThanOnItsTags() {
        let base = [by("sora", event(.save, 9, tags: ["kept"], days: 3))]
        let model = learning(base + [by("mira", event(.open, 1, tags: ["rain", "umbrella"], days: 0, signal: .dismissed))])
        XCTAssertEqual(model.artistDislike(source: source, name: "mira"), 0.8 / 1.8, accuracy: 0.0001)
        XCTAssertEqual(model.tagDislike(source: source, tag: "rain"), 0, "one artist's work says nothing about its tags")
        func scored(_ model: TasteLearning, _ artist: String) -> Double {
            model.personalize(credited(5, tags: ["rain", "umbrella"], artist: artist)).score
        }
        let plain = learning(base)
        XCTAssertEqual(scored(model, "sora"), scored(plain, "sora"), accuracy: 0.0001, "the same tags by someone else are untouched")
        XCTAssertEqual(scored(plain, "mira") - scored(model, "mira"), 0.8 / 1.8, accuracy: 0.0001)
    }
    func testATagIsDislikedOnlyAcrossDifferentArtists() {
        let same = (1...3).map { by("mira", event(.open, Int64($0), tags: ["rain", "x\($0)"], days: 0, signal: .dismissed)) }
        XCTAssertEqual(learning(same).tagDislike(source: source, tag: "rain"), 0)
        let different = (1...3).map { by("artist\($0)", event(.open, Int64($0), tags: ["rain", "x\($0)"], days: 0, signal: .dismissed)) }
        let model = learning(different)
        XCTAssertEqual(model.tagDislike(source: source, tag: "rain"), 0.3 / 1.3, accuracy: 0.0001)
        XCTAssertEqual(model.tagDislike(source: source, tag: "x1"), 0)
        XCTAssertEqual(model.artistDislike(source: source, name: "artist1"), 0.8 / 1.8, accuracy: 0.0001)
    }
    func testLikingAnArtistOffsetsOneDismissalAndUndoIsExact() {
        let library = Dictionary(uniqueKeysWithValues: (1...2).map { (source + "#\($0)", RecapWorkInfo(artists: ["Mira"])) })
        let saves = (1...2).map { event(.save, Int64($0), tags: ["sky"], days: 0) }
        let dismissal = by("mira", event(.open, 3, tags: ["sky"], days: 0, signal: .dismissed))
        let model = learning(saves + [dismissal], library: library)
        XCTAssertEqual(model.artistDislike(source: source, name: "Mira"), 0.8 / 3.8, accuracy: 0.0001)
        XCTAssertTrue(model.isAverse(model.people[0]))
        let undone = learning(saves + [dismissal, by("mira", event(.open, 3, tags: ["sky"], days: 0, signal: .restored))], library: library)
        XCTAssertEqual(undone.artistDislike(source: source, name: "mira"), 0)
        XCTAssertFalse(undone.isAverse(undone.people[0]))
    }
    func testImageSitesFindTheArtistAmongTagsOfOlderDismissals() {
        let library = [source + "#1": RecapWorkInfo(artists: ["mira"])]
        let model = learning([event(.save, 1, tags: ["mira", "sky"], days: 0), event(.open, 2, tags: ["mira", "rain"], days: 0, signal: .dismissed)], library: library)
        XCTAssertEqual(model.artistDislike(source: source, name: "mira"), 0.8 / 2.8, accuracy: 0.0001)
    }
    func testComicsCreditsComeFromNamespacedTags() {
        let item = TasteItem(source: source, id: 1, tags: [], credits: ["artist:mira"])
        let facets = TasteFacets(key: item.key, item: item, tags: ["group:circle", "series:atlas", "character:kai", "female:glasses"], library: nil, knownArtists: [])
        XCTAssertEqual(facets.artists, ["mira"]); XCTAssertEqual(facets.groups, ["circle"]); XCTAssertEqual(facets.series, ["atlas"])
        XCTAssertEqual(facets.characters, ["kai"]); XCTAssertEqual(facets.tags, ["female:glasses"]); XCTAssertEqual(facets.author, "artist:mira")
        let unknown = TasteItem(source: source, id: 2, tags: [])
        XCTAssertEqual(TasteFacets(key: unknown.key, item: unknown, tags: ["rain"], library: nil, knownArtists: []).author, "work:" + unknown.key)
        XCTAssertEqual(TasteItem.credits(artists: ["Mira Sato", "anonymous"], categories: ["sky_atlas": 3, "kai": 4, "rain": 0]), ["artist:mira_sato", "artist:anonymous", "character:kai", "series:sky_atlas"])
        XCTAssertNil(TasteItem.credits(artists: []))
    }
    func testCreditsAndActionsAreOptionalOnTheWire() throws {
        let plain = try JSONEncoder().encode(TasteItem(source: source, id: 1, tags: ["a"]))
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("credits"))
        let old = Data(#"{"source":"s","id":1,"tags":["a"],"metadata":[]}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(TasteItem.self, from: old).credits)
        XCTAssertNil(try JSONDecoder().decode(TasteDwell.self, from: Data(#"{"seconds":5,"pages":2,"finished":false}"#.utf8)).actions)
        let credited = TasteItem(source: source, id: 1, tags: ["a"], credits: ["artist:mira"])
        XCTAssertEqual(try JSONDecoder().decode(TasteItem.self, from: JSONEncoder().encode(credited)), credited)
    }
    func testEverywhereTagsCarryLessInformation() {
        XCTAssertEqual(TasteLearning.informativeness(1, corpus: 10), 1)
        XCTAssertEqual(TasteLearning.informativeness(10, corpus: 10), 1 - 0.8 * 9 / 13, accuracy: 0.0001)
    }
    func testOneArtistCannotTakeOverThePage() {
        func item(_ id: Int64, _ artist: String, _ score: Double) -> TasteRecommendation {
            credited(id, tags: ["t\(id)"], artist: artist, score: score)
        }
        let deck = (1...5).map { item(Int64($0), "mira", 1) } + (6...10).map { item(Int64($0), "sora", 0.9) }
        let top = RecommendationService.mix(deck, limit: 4, discoverySlots: 0).map { $0.item.credits?.first }
        XCTAssertEqual(top.filter { $0 == "artist:sora" }.count, 2)
    }
    func testImportedLibrariesCountLessThanDeliberateSaves() {
        let model = learning([event(.imported, 1, tags: ["imported"]), event(.save, 2, tags: ["chosen"], context: .init(origin: .search, query: "chosen", session: "s"))])
        XCTAssertGreaterThan(weight(model, "chosen"), weight(model, "imported") * 3)
    }
    func testRemovingAWorkTakesItsEvidenceBack() {
        let model = learning([event(.save, 1, tags: ["a"], days: 1), event(.remove, 1, tags: ["a"], days: 1)])
        XCTAssertLessThan(weight(model, "a"), 0.05)
        XCTAssertTrue(model.ranked().isEmpty)
    }
    func testExcludedTagsAreNeverLearned() {
        var control = TasteControl(); control.setAnalysisExcluded(["blocked"], mode: .booru)
        XCTAssertEqual(weight(learning([event(.save, 1, tags: ["blocked", "fine"])], control: control), "blocked"), 0)
    }

    // MARK: Seen and dismissed

    func testViewedWorksAreSeenButSignalsAreNot() {
        let model = learning([event(.open, 1, tags: ["a"]), event(.open, 2, tags: ["a"], signal: .dismissed)])
        XCTAssertEqual(model.seen, [source + "#1"])
        XCTAssertEqual(model.dismissed, [source + "#2"])
    }
    func testUndoRestoresAWorkAndItsTags() {
        let events = [event(.save, 9, tags: ["a"], days: 3), event(.open, 1, tags: ["a"], days: 1, signal: .dismissed), event(.open, 1, tags: ["a"], days: 0.5, signal: .restored)]
        let model = learning(events)
        XCTAssertTrue(model.dismissed.isEmpty)
        let plain = learning([events[0]]).personalize(candidate(5, tags: ["a"]))
        XCTAssertEqual(model.personalize(candidate(5, tags: ["a"])).score, plain.score, accuracy: 0.01)
    }
    func testDismissingTeachesAgainstItsTags() {
        let base = [event(.save, 9, tags: ["kept"], days: 3)]
        let dismissed = base + (1...4).map { event(.open, Int64($0), tags: ["unwanted"], signal: .dismissed) }
        XCTAssertLessThan(learning(dismissed).personalize(candidate(5, tags: ["unwanted"])).score, learning(base).personalize(candidate(5, tags: ["unwanted"])).score)
    }
    func testFeedbackIsNotActivityInTheRecap() throws {
        var control = TasteControl(); control.timeZone = "Asia/Seoul"
        var feedback = event(.open, 1, tags: ["a"], days: 1, signal: .dismissed), save = event(.save, 2, tags: ["a"], days: 1)
        feedback.epoch = control.epoch; save.epoch = control.epoch
        let recap = try XCTUnwrap(RecapIndex(events: [feedback, save], control: control, mode: .booru, library: [:]).recap(period: .month, offset: 0, now: now))
        XCTAssertEqual(recap.opens, 0); XCTAssertEqual(recap.saves, 1)
    }
    func testSignalsSurviveTheWireAndOldEventsStillDecode() throws {
        let store = try AppDatabase.inMemory().tasteStore
        try store.record(signal: .dismissed, item: .init(source: source, id: 1, tags: ["a"]))
        let saved = try XCTUnwrap(store.events().first)
        XCTAssertEqual(saved.signal, "dismissed"); XCTAssertEqual(saved.kind, .open)
        XCTAssertFalse(saved.context.organic, "older peers must not read feedback as organic interest")
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(event(.open, 1)), as: UTF8.self).contains("signal"))
        var paused = try store.control(); paused.enabled = false
        try store.setControl(paused)
        try store.record(signal: .dismissed, item: .init(source: source, id: 2, tags: ["a"]))
        XCTAssertEqual(try store.events().count, 1)
    }

    // MARK: Steering

    func testBoostsSteerScoreAndSurviveControlCoding() throws {
        var control = TasteControl()
        let key = TasteControl.tagKey(source: source, tag: "a")
        control.setBoost(1, key: key); control.discoveryLevel = 2
        let decoded = try JSONDecoder().decode(TasteControl.self, from: JSONEncoder().encode(control))
        XCTAssertEqual(decoded.boost(key), 1); XCTAssertEqual(decoded.discoveryLevel, 2)
        XCTAssertNil(try JSONDecoder().decode(TasteControl.self, from: JSONEncoder().encode(TasteControl())).tasteBoosts)
        let events = [event(.save, 1, tags: ["a"])]
        let more = learning(events, control: control).personalize(candidate(5, tags: ["a"])).score
        var reduced = TasteControl(); reduced.setBoost(-1, key: key)
        XCTAssertGreaterThan(more, learning(events).personalize(candidate(5, tags: ["a"])).score)
        XCTAssertLessThan(learning(events, control: reduced).personalize(candidate(5, tags: ["a"])).score, learning(events).personalize(candidate(5, tags: ["a"])).score)
        control.setBoost(0, key: key)
        XCTAssertNil(control.tasteBoosts?[key])
    }
    @MainActor func testDeletingAnalysisAlsoForgetsSteering() {
        let env = AppEnvironment.preview()
        env.taste.change { $0.setBoost(1, key: "s\na"); $0.discoveryLevel = 2 }
        env.taste.reset()
        XCTAssertNil(env.taste.control.tasteBoosts); XCTAssertNil(env.taste.control.discoveryLevel)
    }
    func testAdventureFavorsUnknownTagsAndFamiliarFavorsKnownOnes() {
        let events = [event(.save, 1, tags: ["known"])]
        func score(_ level: Int) -> Double {
            var control = TasteControl(); control.discoveryLevel = level
            return learning(events, control: control).personalize(candidate(5, tags: ["strange", "unseen"])).score
        }
        XCTAssertLessThan(score(0), score(1)); XCTAssertLessThan(score(1), score(2))
        XCTAssertEqual([0, 1, 2].map { level -> Int in var control = TasteControl(); control.discoveryLevel = level; return learning(events, control: control).discoverySlots }, [1, 3, 5])
    }
    func testNovelWorksTakeTheDiscoverySlots() {
        let familiar = (1...12).map { var item = candidate(Int64($0), tags: ["a"], score: 1); item.novel = false; return item }
        let novel = (20...28).map { var item = candidate(Int64($0), tags: ["b"], score: 0.1); item.novel = true; return item }
        let mixed = RecommendationService.mix(familiar + novel, limit: 10, discoverySlots: 5)
        XCTAssertEqual(mixed.filter(\.novel).count, 5)
        XCTAssertEqual(RecommendationService.mix(familiar + novel, limit: 10, discoverySlots: 1).filter(\.novel).count, 1)
    }

    // MARK: Explanations

    func testExplanationsCiteWhatActuallyHappened() {
        let hidden = TasteTag(source: source, name: "quiet", hidden: 5, sessions: ["a", "b", "c"])
        var candidate = TasteRecommendation(item: .init(source: source, id: 7, tags: ["quiet"]), post: nil, gallery: nil, reason: hidden, score: 0.2, rankingTags: ["quiet"])
        let model = learning([event(.save, 1, tags: ["quiet"], days: 90)])
        XCTAssertEqual(model.personalize(candidate).why, .hidden("quiet"))
        candidate = self.candidate(7, tags: ["sky"])
        XCTAssertEqual(learning((1...4).map { event(.save, Int64($0), tags: ["sky"], days: 3) }).personalize(candidate).why, .recent("sky"))
        XCTAssertEqual(learning((1...4).map { event(.save, Int64($0), tags: ["sky"], days: 200) }).personalize(candidate).why, .taste("sky"))
        XCTAssertEqual(model.personalize(candidate, why: .popular).why, .popular)
    }
    func testArtistsAreCreditedAndNotCountedAsTheirOwnTag() {
        let library = Dictionary(uniqueKeysWithValues: (1...4).map { (source + "#\($0)", RecapWorkInfo(artists: ["mira"])) })
        let model = learning((1...4).map { event(.save, Int64($0), tags: ["mira", "sky"]) }, library: library)
        let result = model.personalize(candidate(9, tags: ["mira", "sky"]))
        XCTAssertEqual(result.why, .person("mira", .artist, 4))
        XCTAssertEqual(result.factors.filter { $0.name == "mira" }.count, 1)
        XCTAssertEqual(model.people.first?.query, "mira")
        XCTAssertFalse(model.ranked().contains { $0.name == "mira" })
    }
    func testNoReasonIsEverInventedForColdStart() {
        XCTAssertEqual(learning([]).personalize(candidate(1, tags: ["sky"], score: 0), why: .popular).why, .popular)
        XCTAssertTrue(learning([]).shelves(sources: [source], tags: [], offset: 0).isEmpty)
    }

    // MARK: Picks

    func testPicksSpreadAcrossReasonsSoOneMissCannotSinkThePage() {
        func item(_ id: Int64, _ tag: String, _ why: RecommendationWhy, novel: Bool = false) -> TasteRecommendation {
            var value = candidate(id, tags: [tag]); value.why = why; value.novel = novel; return value
        }
        let deck = [item(1, "a", .taste("a")), item(2, "a", .taste("a")), item(3, "a", .taste("a")), item(4, "b", .recent("b")), item(5, "c", .novel("c"), novel: true), item(6, "d", .taste("d"))]
        let picks = TasteRecommendation.picks(from: deck)
        XCTAssertEqual(picks.count, 3)
        XCTAssertEqual(Set(picks.map(\.reason.name)).count, 3, "no two picks fail for the same reason")
        XCTAssertEqual(Set(picks.map(\.id)), [4, 1, 5].map { source + "#\($0)" }.reduce(into: Set<String>()) { $0.insert($1) })
    }
    func testPicksStillFillWhenEveryWorkSharesOneReason() {
        let deck = (1...5).map { candidate(Int64($0), tags: ["a"]) }
        XCTAssertEqual(Set(TasteRecommendation.picks(from: deck).map(\.id)).count, 3)
        XCTAssertEqual(TasteRecommendation.picks(from: Array(deck.prefix(2))).count, 2)
        XCTAssertTrue(TasteRecommendation.picks(from: []).isEmpty)
    }

    // MARK: Shelves

    func testShelvesComeFromDifferentReasonsAndRotate() {
        var events: [TasteEvent] = []
        for id in 1...6 { events.append(event(.save, Int64(id), tags: ["old_love", "old_friend"], days: 300)) }
        for id in 10...14 { events.append(event(.save, Int64(id), tags: ["rain", "umbrella"], days: 3)) }
        for id in 20...24 { events.append(event(.save, Int64(id), tags: ["snow"], days: 4)) }
        let library = Dictionary(uniqueKeysWithValues: (10...24).map { (source + "#\($0)", RecapWorkInfo(artists: ["mira"])) })
        let model = learning(events, library: library)
        let shelves = model.shelves(sources: [source], tags: [], offset: 0)
        XCTAssertEqual(Set(shelves.map(\.kind)).count, shelves.count)
        XCTAssertTrue(shelves.map(\.kind).contains(.recent)); XCTAssertTrue(shelves.map(\.kind).contains(.person))
        XCTAssertTrue(shelves.map(\.kind).contains(.comeback)); XCTAssertTrue(shelves.map(\.kind).contains(.pair))
        XCTAssertNotEqual(shelves.map(\.id), model.shelves(sources: [source], tags: [], offset: 1).map(\.id))
        XCTAssertTrue(model.shelves(sources: ["https://other.example"], tags: [], offset: 0).isEmpty, "servers never borrow each other's taste")
    }
    func testAnEverywhereTagNeverBecomesAPairOrThread() {
        var events: [TasteEvent] = []
        for id in 1...10 { events.append(event(.save, Int64(id), tags: ["scenery", "rain", "umbrella"], days: 3)) }
        for id in 11...30 { events.append(event(.save, Int64(id), tags: ["scenery", "snow"], days: 3)) }
        let model = learning(events)
        XCTAssertFalse(model.recentTags.contains { $0.name == "scenery" })
        XCTAssertFalse(model.pairs.contains { $0.first.name == "scenery" || $0.second.name == "scenery" })
        XCTAssertTrue(model.pairs.contains { Set([$0.first.name, $0.second.name]) == ["rain", "umbrella"] })
    }
    func testMutedTagsLeaveSeedsShelvesAndThreads() {
        var control = TasteControl()
        control.setBoost(-1, key: TasteControl.tagKey(source: source, tag: "rain"))
        let model = learning((1...5).map { event(.save, Int64($0), tags: ["rain"], days: 3) }, control: control)
        XCTAssertTrue(model.isMuted(.init(source: source, name: "rain")))
        XCTAssertFalse(model.recentTags.contains { $0.name == "rain" })
        XCTAssertLessThan(model.seedWeight(.init(source: source, name: "rain")), 0)
    }
    func testPersonQueriesUseEachSitesSyntax() {
        XCTAssertEqual(TasteLearnedPerson(source: MangaUrls.source, name: "mira sato", role: .artist, weight: 1).query, "artist:mira_sato")
        XCTAssertEqual(TasteLearnedPerson(source: MangaUrls.source, name: "sky atlas", role: .series, weight: 1).query, "series:sky_atlas")
        XCTAssertEqual(TasteLearnedPerson(source: source, name: "mira_sato", role: .artist, weight: 1).query, "mira_sato")
    }

    // MARK: Retrieval

    @MainActor func testPairSeedsRequireBothTagsAndDismissedWorksStayAway() async throws {
        let env = AppEnvironment.preview(), server = BooruServer.presets[0]
        try env.booru.saveServer(server); try env.booru.select(server)
        let address = server.canonicalAddress
        let snapshot = TasteSnapshot(tags: [TasteTag(source: address, name: "rain", general: 5)], saves: 5, opens: 0, searches: 0, activity: [:], digest: "x", period: nil)
        let events = (1...3).map { id -> TasteEvent in
            var value = event(.save, Int64(id), tags: ["rain"]); value.item.source = address; return value
        }
        var dismissed = event(.open, 203, tags: ["rain", "umbrella"], signal: .dismissed); dismissed.item.source = address
        let model = learning(events + [dismissed])
        let source = PairTasteSource()
        let result = try await RecommendationService.load(mode: .booru, snapshot: snapshot, report: nil, env: env, language: "all", booruSource: source, learning: model,
            seedOverride: [address: [TasteTag(source: address, name: "rain umbrella", general: 1)]], whyOverride: .pair("rain", "umbrella"))
        XCTAssertEqual(result.items.map(\.item.id), [201])
        XCTAssertEqual(result.items.first?.why, .pair("rain", "umbrella"))
        let queries = await source.queries
        XCTAssertEqual(queries.count, 1)
        XCTAssertTrue(queries[0].contains("rain umbrella"))
    }
    @MainActor func testColdStartOpensWithPopularWorksAndExplainsWhy() async throws {
        let env = AppEnvironment.preview(), server = BooruServer.presets[0]
        try env.booru.saveServer(server); try env.booru.select(server)
        let feed = TasteFeedState(source: server.canonicalAddress, booruSource: PairTasteSource())
        feed.refresh(mode: .booru, env: env, language: "all")
        await feed.waitForRefresh()
        XCTAssertTrue(feed.starter)
        XCTAssertFalse(feed.results.items.isEmpty)
        XCTAssertTrue(feed.results.items.allSatisfy { $0.why == .popular })
    }
    // MARK: Ideas from X's recommender (2026-12-01)

    func testEachAuthorGetsSaveReadAndBounceEstimatesAgainstTheModeAverage() throws {
        var events: [TasteEvent] = []
        for id in Int64(1)...3 {
            let whole = TasteDwell(seconds: 300, pages: 20, finished: true, total: 20)
            events.append(by("mira", event(.open, id, tags: ["rain"], days: 2, dwell: whole)))
            events.append(by("mira", event(.save, id, tags: ["rain"], days: 2)))
        }
        for id in Int64(4)...6 { events.append(by("sora", event(.open, id, tags: ["rain"], days: 2, dwell: TasteDwell(seconds: 5, pages: 1)))) }
        let model = learning(events, mode: .comics)
        let mira = [TasteFacets.key(source: source, role: "artist", name: "mira")], sora = [TasteFacets.key(source: source, role: "artist", name: "sora")]
        let base = model.baselineRates
        XCTAssertEqual(base.save, 0.5, accuracy: 0.0001); XCTAssertEqual(base.read, 0.5, accuracy: 0.0001); XCTAssertEqual(base.bounce, 0.5, accuracy: 0.0001)
        let rates = try XCTUnwrap(model.actionRates(mira))
        let fade: Double = pow(0.5, 2.0 / 45.0)
        let expected: Double = (3 * fade + 4 * 0.5) / (3 * fade + 4)
        XCTAssertEqual(rates.save, expected, accuracy: 0.0001, "three saved works, shrunk toward the average by four works")
        XCTAssertGreaterThan(model.actionLift(mira), 0.2)
        XCTAssertLessThan(model.actionLift(sora), -0.2)
        XCTAssertEqual(model.actionLift([TasteFacets.key(source: source, role: "artist", name: "kai")]), 0, "an artist never met is expected to do as well as average")
        let first = model.personalize(credited(10, tags: ["rain"], artist: "mira")).score, second = model.personalize(credited(11, tags: ["rain"], artist: "sora")).score
        XCTAssertGreaterThan(first - second, 0.4)
    }
    func testCurrentInterestFollowsTheLatestActions() {
        let old = (1...10).map { event(.save, Int64($0), tags: ["sea"], days: 60) }
        let recent = (11...12).map { event(.save, Int64($0), tags: ["forest"], days: 0.5) }
        let model = learning(old + recent)
        let forest = TasteTag(source: source, name: "forest"), sea = TasteTag(source: source, name: "sea")
        XCTAssertEqual(model.sessionInterest(forest.id), 1, accuracy: 0.0001)
        XCTAssertLessThan(model.sessionInterest(sea.id), 0.05)
        XCTAssertGreaterThan(weight(model, "sea"), weight(model, "forest"), "long-term taste still favors the sea")
        XCTAssertGreaterThan(model.seedWeight(forest), model.seedWeight(sea), "but today's interest leads retrieval")
        XCTAssertGreaterThan(model.personalize(candidate(20, tags: ["forest"])).score, learning(old + recent.map { var copy = $0; copy.at -= 20 * 86400; return copy }).personalize(candidate(20, tags: ["forest"])).score)
    }
    func testOnlyTheLastTwentyPositiveActionsMakeCurrentInterest() {
        let earlier = (1...5).map { event(.save, Int64($0), tags: ["sea"], days: 0.2) }
        let later = (6...25).map { event(.save, Int64($0), tags: ["forest"], days: 0.1) }
        XCTAssertEqual(learning(earlier + later).sessionInterest(TasteControl.tagKey(source: source, tag: "sea")), 0)
    }
    func testArtistsShownOftenAndNeverOpenedTire() {
        let model = { (impressions: TasteImpressions) in self.learning([self.event(.save, 1, tags: ["rain"])]).withImpressions(impressions) }
        let key = TasteFacets.key(source: source, role: "artist", name: "mira")
        var shown = TasteImpressions(epoch: TasteControl().epoch)
        for id in 0..<2 { shown.note("w\(id)", authors: [key], at: now.timeIntervalSince1970) }
        let item = credited(10, tags: ["rain"], artist: "mira")
        let fresh = model(.init()).personalize(item).score
        XCTAssertEqual(model(shown).personalize(item).score, fresh, accuracy: 0.0001, "a few showings cost nothing")
        for id in 2..<15 { shown.note("w\(id)", authors: [key], at: now.timeIntervalSince1970) }
        XCTAssertEqual(model(shown).fatigue([key]), 0.5 * 13 / 17, accuracy: 0.0001)
        XCTAssertLessThan(model(shown).personalize(item).score, fresh - 0.2)
        var other = shown; other.epoch = "older"
        XCTAssertEqual(model(other).personalize(item).score, fresh, accuracy: 0.0001, "showings from before a reset are forgotten")
        let opened = learning((1...3).map { by("mira", event(.open, Int64(30 + $0), tags: ["rain"], dwell: .init(seconds: 200, pages: 20, total: 20))) }).withImpressions(shown)
        XCTAssertLessThan(opened.fatigue([key]), model(shown).fatigue([key]), "opening an artist's works forgives their showings")
    }
    func testShownWorksCountOnceAWeekAndThenReturn() {
        var shown = TasteImpressions()
        let start = now.timeIntervalSince1970
        XCTAssertTrue(shown.note("a", authors: ["x"], at: start))
        XCTAssertFalse(shown.note("a", authors: ["x"], at: start + 3 * 86400))
        XCTAssertEqual(shown.recentlyShown(at: start + 3 * 86400), ["a"])
        XCTAssertEqual(shown.exposure("x", at: start + 14 * 86400), 0.5, accuracy: 0.0001)
        XCTAssertEqual(shown.recentlyShown(at: start + 8 * 86400), [])
        XCTAssertTrue(shown.note("a", authors: ["x"], at: start + 8 * 86400))
        for id in 0..<(TasteWeights.shownLimit + 5) { shown.note("n\(id)", authors: [], at: start + 9 * 86400 + Double(id)) }
        XCTAssertEqual(shown.shown.count, TasteWeights.shownLimit)
        XCTAssertNil(shown.shown["n0"], "the oldest showings go first")
    }
    func testOneArtistFadesDownToAFloorButNeverDisappears() {
        let deck = (1...10).map { credited(Int64($0), tags: ["t\($0)"], artist: "mira", score: 1) } + (11...20).map { credited(Int64($0), tags: ["t\($0)"], artist: "sora", score: 0.45) }
        let top = RecommendationService.mix(deck, limit: 10, discoverySlots: 0).map { $0.item.credits?.first }
        XCTAssertEqual(top.prefix(2).filter { $0 == "artist:mira" }.count, 2, "a strong favorite still leads")
        XCTAssertGreaterThan(top.filter { $0 == "artist:sora" }.count, 0)
        XCTAssertGreaterThan(top.filter { $0 == "artist:mira" }.count, 5, "the floor keeps a much better match ahead")
        let single = (1...6).map { credited(Int64($0), tags: ["t\($0)"], artist: "mira", score: Double($0)) }
        XCTAssertEqual(RecommendationService.mix(single, limit: 6, discoverySlots: 0).map(\.item.id), [6, 5, 4, 3, 2, 1], "one artist alone keeps its order")
    }
    func testDiscoverySlotsLeanTowardArtistsNeverMet() {
        let model = learning([by("mira", event(.save, 1, tags: ["rain"]))])
        var known = model.personalize(credited(10, tags: ["rain"], artist: "mira", score: 1)), unknown = model.personalize(credited(11, tags: ["rain"], artist: "kai", score: 0.95))
        XCTAssertFalse(known.freshAuthor); XCTAssertTrue(unknown.freshAuthor)
        known.score = 1; unknown.score = 0.95; known.novel = true; unknown.novel = true
        XCTAssertEqual(RecommendationService.mix([known, unknown], limit: 1, discoverySlots: 10).first?.item.id, 11)
        XCTAssertEqual(RecommendationService.mix([known, unknown], limit: 1, discoverySlots: 0).first?.item.id, 10, "outside discovery slots relevance decides")
    }
    @MainActor func testFollowedArtistsAndTagPairsTakeTurnsInRetrieval() async throws {
        let env = AppEnvironment.preview(), server = BooruServer.presets[0]
        try env.booru.saveServer(server); try env.booru.select(server)
        let address = server.canonicalAddress
        let library = Dictionary(uniqueKeysWithValues: (1...4).map { (address + "#\($0)", RecapWorkInfo(artists: ["mira"])) })
        let events = (1...4).map { id -> TasteEvent in var value = event(.save, Int64(id), tags: ["rain", "umbrella"]); value.item.source = address; return value }
        let model = TasteLearning(index: RecapIndex(events: events, control: .init(), mode: .booru, library: library), control: .init(), now: now)
        XCTAssertEqual(model.followedSeeds(address).map(\.name), ["mira"])
        let snapshot = TasteSnapshot(tags: ["rain", "umbrella", "lake"].map { TasteTag(source: address, name: $0, general: 4) }, saves: 4, opens: 0, searches: 0, activity: [:], digest: "x", period: nil)
        let plain = TasteLearning(index: RecapIndex(events: events, control: .init(), mode: .booru, library: [:]), control: .init(), now: now)
        func queries(_ learning: TasteLearning) async throws -> [String] {
            let source = PairTasteSource()
            _ = try await RecommendationService.load(mode: .booru, snapshot: snapshot, report: nil, env: env, language: "all", booruSource: source, learning: learning)
            return await source.queries
        }
        let before = try await queries(plain), after = try await queries(model)
        XCTAssertTrue(after.contains("mira"), "an artist the person keeps saving is searched")
        XCTAssertFalse(before.contains("mira"))
        XCTAssertEqual(after.count, before.count, "the same number of requests as before")
        XCTAssertEqual(after.first, before.first, "the tag of current interest leads in both")
    }
    func testShowingsFromOtherDevicesJoinWithoutCountingTwice() {
        let start = now.timeIntervalSince1970
        var phone = TasteImpressions(epoch: "e"), pad = TasteImpressions(epoch: "e"), stale = TasteImpressions(epoch: "old")
        phone.note("a", authors: ["x"], at: start)
        pad.note("b", authors: ["x"], at: start - 14 * 86400)
        stale.note("c", authors: ["x"], at: start)
        let merged = TasteImpressions.merged(phone, [pad, stale], at: start)
        XCTAssertEqual(merged.recentlyShown(at: start), ["a"], "older than a week on the other device, and another epoch, stay out")
        XCTAssertEqual(merged.exposure("x", at: start), 1.5, accuracy: 0.0001)
        XCTAssertEqual(phone.exposure("x", at: start), 1, "this device's own record is unchanged, so its upload never carries others' showings")
    }
    func testTheDeviceThatChoseFirstTodayDecidesThePicks() {
        let mine = TodayPicks.Stored(day: "2026-12-01", ids: ["s#1", "s#2", "s#3"], earlier: ["s#9"], chosenAt: 200)
        let theirs = TodayPicks.Stored(day: "2026-12-01", ids: ["s#4", "s#5", "s#6"], earlier: ["s#8"], chosenAt: 100)
        let yesterday = TodayPicks.Stored(day: "2026-11-30", ids: ["s#7"], chosenAt: 50)
        let adopted = TodayPicks.adopted(local: mine, remote: [theirs, yesterday], today: "2026-12-01")
        XCTAssertEqual(adopted?.ids, theirs.ids)
        XCTAssertEqual(adopted?.earlier, ["s#8", "s#9"])
        XCTAssertEqual(TodayPicks.adopted(local: mine, remote: [yesterday], today: "2026-12-01")?.ids, mine.ids)
        let items = (4...12).map { candidate(Int64($0), tags: ["t\($0)"]) }
        let keyed = TodayPicks.Stored(day: "2026-12-01", ids: items.prefix(3).map(\.id), chosenAt: 100)
        let chosen = TodayPicks.choose(from: items, stored: keyed, today: "2026-12-01", now: 500)
        XCTAssertEqual(chosen.picks.map(\.id), keyed.ids)
        XCTAssertEqual(chosen.stored.chosenAt, 100, "following another device keeps its time, so it keeps winning")
        let fresh = TodayPicks.choose(from: items, stored: nil, today: "2026-12-01", now: 500)
        XCTAssertEqual(fresh.stored.chosenAt, 500)
        XCTAssertEqual(fresh.stored.reasons?.count, 3)
    }
    func testOldStoredPicksStillDecode() throws {
        let old = try JSONDecoder().decode(TodayPicks.Stored.self, from: Data(#"{"day":"2026-11-25","ids":["a"],"earlier":[]}"#.utf8))
        XCTAssertNil(old.chosenAt); XCTAssertNil(old.reasons)
    }
    func testLensesOfferCurrentInterestArtistsAndNewArtists() {
        let library = Dictionary(uniqueKeysWithValues: (1...3).map { (source + "#\($0)", RecapWorkInfo(artists: ["mira"])) })
        let model = learning((1...3).map { event(.save, Int64($0), tags: ["forest"], days: 0.5) }, library: library)
        let lenses = model.lenses(source, discovery: [TasteTag(source: source, name: "lake", hidden: 5, sessions: ["a", "b", "c"])])
        XCTAssertEqual(lenses.map(\.kind), ["recent", "person", "novel"])
        XCTAssertEqual(lenses[0].focus.why, .recent("forest"))
        XCTAssertEqual(lenses[1].focus.seed.name, "mira")
        var fresh = candidate(1, tags: ["a"]); fresh.freshAuthor = true
        let known = candidate(2, tags: ["a"])
        let novel = TasteFocus(seed: .init(source: source, name: "lake"), why: .novel("lake"))
        XCTAssertEqual(TasteFeedState.narrowed([fresh, known], focus: novel).map(\.item.id), [1])
        XCTAssertEqual(TasteFeedState.narrowed([known], focus: novel).map(\.item.id), [2], "never an empty feed")
        XCTAssertEqual(TasteFeedState.narrowed([fresh, known], focus: nil).count, 2)
    }
    func testCurrentInterestTakesTheFirstRetrievalSlot() {
        let old = (1...8).map { event(.save, Int64($0), tags: ["sea"], days: 50) }
        let model = learning(old + [event(.save, 20, tags: ["forest"], days: 0.2)])
        XCTAssertEqual(model.currentTag(source)?.name, "forest")
        XCTAssertNil(learning(old).currentTag(source), "nothing lately, no current interest")
    }
    func testLibraryMatchCountsHalfNow() {
        let model = learning([])
        XCTAssertEqual(model.personalize(candidate(1, tags: ["a"], score: 1)).score - model.personalize(candidate(1, tags: ["a"], score: 0)).score, TasteWeights.libraryMatch, accuracy: 0.0001)
    }
    func testReadingListAddsCountAndLaterReadsOrSavesCountMore() {
        let fade = pow(0.5, 1 / 45.0)
        let queued = event(.open, 1, tags: ["rain"], days: 1, signal: .queued)
        let model = learning([queued], mode: .comics)
        XCTAssertEqual(weight(model, "rain"), TasteWeights.queueAdd * fade, accuracy: 0.0001)
        XCTAssertTrue(model.seen.contains(queued.item.key), "already in the reading list, so not recommended again")
        let whole = TasteDwell(seconds: 300, pages: 20, finished: true, total: 20)
        let read = event(.open, 1, tags: ["rain"], days: 1, dwell: whole)
        let plainRead = weight(learning([read], mode: .comics), "rain")
        let afterQueue = weight(learning([queued, read], mode: .comics), "rain")
        XCTAssertEqual(afterQueue - plainRead, (TasteWeights.queueAdd + TasteWeights.queueReturn) * fade, accuracy: 0.0001, "reading a queued work adds the return on top")
        let saved = event(.save, 1, tags: ["rain"], days: 1)
        let both = weight(learning([queued, read, saved, event(.open, 1, tags: ["rain"], days: 1, signal: .queued)], mode: .comics), "rain")
        let noQueue = weight(learning([read, saved], mode: .comics), "rain")
        XCTAssertEqual(both - noQueue, (TasteWeights.queueAdd + 2 * TasteWeights.queueReturn) * fade, accuracy: 0.0001, "one return for reading, one for saving, and a second add counts nothing")
        let earlierRead = event(.open, 1, tags: ["rain"], days: 3, dwell: whole)
        XCTAssertEqual(weight(learning([earlierRead, queued], mode: .comics), "rain") - weight(learning([earlierRead], mode: .comics), "rain"), TasteWeights.queueAdd * fade, accuracy: 0.0001, "a read before the add is no return")
    }
    @MainActor func testDismissRemovesAtOnceAndUndoRestoresTheSamePlace() async throws {
        let env = AppEnvironment.preview(), server = BooruServer.presets[0]
        try env.booru.saveServer(server); try env.booru.select(server)
        let feed = TasteFeedState(source: server.canonicalAddress, booruSource: PairTasteSource())
        feed.refresh(mode: .booru, env: env, language: "all")
        await feed.waitForRefresh()
        let order = feed.results.items.map(\.id), target = try XCTUnwrap(feed.results.items.dropFirst().first)
        feed.dismiss(target, mode: .booru, env: env)
        XCTAssertFalse(feed.results.items.contains { $0.id == target.id })
        XCTAssertEqual(feed.lastDismissed?.id, target.id)
        XCTAssertEqual(try env.booru.tasteStore.events().filter { $0.signal == "dismissed" }.count, 1)
        feed.undoDismiss(mode: .booru, env: env)
        XCTAssertEqual(feed.results.items.map(\.id), order)
        XCTAssertNil(feed.lastDismissed)
        XCTAssertEqual(try env.booru.tasteStore.events().filter { $0.signal == "restored" }.count, 1)
    }
}

private actor PairTasteSource: BooruProviding {
    var queries: [String] = []
    func posts(server: BooruServer, query: String, page: Int) async throws -> BooruBatch {
        queries.append(query)
        guard page == 0 else { return .init(posts: [], hasMore: false) }
        return .init(posts: [
            BooruFixtureSource.post(201, server: server, tags: ["rain", "umbrella"]),
            BooruFixtureSource.post(202, server: server, tags: ["rain"]),
            BooruFixtureSource.post(203, server: server, tags: ["rain", "umbrella"]),
            BooruFixtureSource.post(204, server: server, tags: ["rain", "lake"]),
            BooruFixtureSource.post(205, server: server, tags: ["rain", "street"])
        ], hasMore: false)
    }
    func suggestions(server: BooruServer, token: String) async throws -> [BooruTag] { [] }
    func pools(server: BooruServer, query: String, page: Int) async throws -> [BooruPool] { [] }
    func poolPosts(server: BooruServer, poolID: Int64, page: Int) async throws -> BooruBatch { .init(posts: [], hasMore: false) }
    func notes(server: BooruServer, postID: Int64) async throws -> [BooruNote] { [] }
}
