import XCTest
import SwiftUI
import UIKit
@testable import TEGNAL

final class NativeContentTests: XCTestCase {
    private var originalSite: String?
    override func setUp() {
        super.setUp()
        originalSite = MangaUrls.preferences.string(forKey: "manga.site_address")
        MangaUrls.preferences.set("comics.example", forKey: "manga.site_address")
    }
    override func tearDown() {
        MangaUrls.preferences.set(originalSite, forKey: "manga.site_address")
        super.tearDown()
    }

    private let sampleHash = String(repeating: "0", count: 61) + "abc"
    private var routing: String {
        """
        'use strict';
        gg = { m: function(g) {
        var o = 0;
        switch (g) {
        case 3243:
        o = 1; break;
        }
        return o;
        },
        s: function(h) { var m = /(..)(.)$/.exec(h); return parseInt(m[2]+m[1], 16).toString(10); },
        b: '123456/'
        };
        """
    }

    /// Explore's default "recommended" reads the reader's language and Japanese side by side: half a page of each at the
    /// same page number, taken in turn.
    func testRecommendedLanguagesShareEachPage() async throws {
        let asked = LockedQueries()
        let first = try await GalleryQuery.recommendedPage(GalleryQuery(language: GalleryQuery.recommended, sort: .today), offset: 0, count: 24) { query, offset, count in
            await asked.add("\(query.language):\(offset):\(count):\(query.sort.rawValue)")
            let base: Int64 = query.language == "japanese" ? 2000 : 1000
            return GalleryBatch(ids: (0..<Int64(count)).map { base + Int64(offset) + $0 }, hasMore: query.language == "japanese")
        }
        let languages = GalleryQuery.recommendedLanguages
        XCTAssertEqual(languages.last, "japanese")
        if languages.count == 2 {
            XCTAssertEqual(first.ids.prefix(4), [1000, 2000, 1001, 2001])
            XCTAssertEqual(first.ids.count, 24)
            XCTAssertTrue(first.hasMore)
            let second = try await GalleryQuery.recommendedPage(GalleryQuery(language: GalleryQuery.recommended), offset: 24, count: 24) { query, offset, count in
                await asked.add("\(query.language):\(offset):\(count):\(query.sort.rawValue)")
                return GalleryBatch(ids: [], hasMore: false)
            }
            XCTAssertTrue(second.ids.isEmpty)
            let lines = await asked.values
            XCTAssertEqual(lines, ["\(languages[0]):0:12:today", "japanese:0:12:today", "\(languages[0]):12:12:latest", "japanese:12:12:latest"])
        }
    }

    func testThreeWorksByOneArtistWithinFiveWorksOfEachOtherMakeARun() {
        // A at 0, 3 and 9: five other works between 3 and 9 still joins.
        let artists: [[String]?] = [["A"], ["B"], ["C"], ["a "], ["D"], ["E"], ["F"], ["G"], ["H"], ["A"], ["I"]]
        XCTAssertEqual(AuthorRuns.runs(artists: artists), [AuthorRuns.Run(artist: "A", members: [0, 3, 9])])
        // Six works between two breaks the run, and two works alone are not one.
        let apart: [[String]?] = [["A"], ["A"], ["B"], ["C"], ["D"], ["E"], ["F"], ["G"], ["A"]]
        XCTAssertEqual(AuthorRuns.runs(artists: apart), [])
        XCTAssertEqual(AuthorRuns.runs(artists: [["A"], ["A"], ["B"]]), [])
    }

    func testWorksNotLoadedYetCountAsWorksBetweenAndEachWorkJoinsOneRun() {
        let unknown: [[String]?] = [["A"], nil, nil, nil, nil, nil, ["A"], ["A"], []]
        XCTAssertEqual(AuthorRuns.runs(artists: unknown), [AuthorRuns.Run(artist: "A", members: [0, 6, 7])])
        // A shared work goes to the longer run; the shorter keeps its run only while it still has three.
        let shared: [[String]?] = [["A"], ["A", "B"], ["A"], ["B"], ["B"], ["A"], ["B"]]
        XCTAssertEqual(AuthorRuns.runs(artists: shared), [AuthorRuns.Run(artist: "A", members: [0, 1, 2, 5]),
                                                          AuthorRuns.Run(artist: "B", members: [3, 4, 6])])
    }

    /// Works that name no artist are mostly by different people: they stay cards unless Group
    /// Unknown Artists Together is on, and then they run together; not loaded yet: never.
    func testWorksWithoutAnArtistRunTogetherOnlyWhenAskedTo() {
        let artists: [[String]?] = [[], ["A"], [" "], nil, ["Anonymous"], nil, ["n/a", ""]]
        XCTAssertEqual(AuthorRuns.runs(artists: artists), [], "off by default")
        XCTAssertEqual(AuthorRuns.rows(count: 7, runs: AuthorRuns.runs(artists: artists), columns: 2).compactMap(\.run), [])
        let runs = AuthorRuns.runs(artists: artists, unknown: true)
        XCTAssertEqual(runs, [AuthorRuns.Run(artist: FolderArrangement.unknownArtistName, members: [0, 2, 4, 6], unknown: true)])
        XCTAssertEqual(AuthorRuns.rows(count: 7, runs: runs, columns: 2).first, .run(runs[0]))
        // Named artists run as before, with or without the switch.
        let named: [[String]?] = [["A"], [], ["A"], [], ["A"]]
        XCTAssertEqual(AuthorRuns.runs(artists: named), [AuthorRuns.Run(artist: "A", members: [0, 2, 4])])
        XCTAssertEqual(AuthorRuns.runs(artists: named, unknown: true), [AuthorRuns.Run(artist: "A", members: [0, 2, 4])])
        // A placeholder beside a real name: the work is that artist's.
        XCTAssertEqual(AuthorRuns.runs(artists: [["original", "B"], ["B"], ["B"]]), [AuthorRuns.Run(artist: "B", members: [0, 1, 2])])
        // The trim cuts where the lines after stay as they are, reading the same switch.
        let rows = AuthorRuns.rows(count: 7, runs: runs, columns: 2)
        XCTAssertNotNil(AuthorRuns.cut(rows: rows, artists: artists, columns: 2, groups: true, unknown: true, atLeast: 0))
    }

    func testExploreRunsKeepAPlaceholderArtistOfAWorkWithACircle() {
        // Saved folders group a work whose only artist is a placeholder under its circle; Explore does not change.
        let artists: [[String]?] = (1...3).map { id in
            GalleryFeedPreview.Display(NativeGallery(id: Int64(id), title: "W\(id)", artists: ["original"], language: "", type: "", tags: [], pages: [])).artistNames
        }
        XCTAssertEqual(artists, [["original"], ["original"], ["original"]])
        // "original" says nobody in particular: such works run only as Unknown Artist, when asked to.
        XCTAssertEqual(AuthorRuns.runs(artists: artists), [])
        XCTAssertEqual(AuthorRuns.runs(artists: artists, unknown: true), [AuthorRuns.Run(artist: FolderArrangement.unknownArtistName, members: [0, 1, 2], unknown: true)])
        // The saved work's own names are as before; only Saved's grouping reads its circle.
        let saved = Work(galleryId: 1, title: "W", artists: "original", groups: "Circle")
        XCTAssertEqual(saved.artistNames, ["original"])
        XCTAssertEqual(saved.folderArtistNames, ["Circle"])
    }

    func testASearchForOneArtistNeverRuns() {
        let artists: [[String]?] = [["Some Artist"], ["Some Artist", "Other"], nil, ["some_tag_artist"]]
        XCTAssertTrue(AuthorRuns.searchesOneArtist("artist:some_artist", artists: []))
        XCTAssertTrue(AuthorRuns.searchesOneArtist("artist:some_artist language:korean", artists: []))
        XCTAssertTrue(AuthorRuns.searchesOneArtist("some artist", artists: artists))
        XCTAssertTrue(AuthorRuns.searchesOneArtist("Some_Artist language:korean", artists: artists))
        XCTAssertTrue(AuthorRuns.searchesOneArtist("some_tag_artist", artists: artists))
        XCTAssertFalse(AuthorRuns.searchesOneArtist("", artists: artists))
        XCTAssertFalse(AuthorRuns.searchesOneArtist("female:glasses", artists: artists))
        XCTAssertFalse(AuthorRuns.searchesOneArtist("artist:a artist:b", artists: artists))
        XCTAssertFalse(AuthorRuns.searchesOneArtist("summer", artists: artists))
    }

    /// Settings › Group Works by Artist: on by default in comics and image mode, each mode keeping its
    /// own; off, a feed never forms a run, however many works of one artist it lists together.
    func testGroupWorksByArtistOffLaysOutCardsOnly() {
        let comics = ReaderPreferences.defaults, images = ReaderPreferences.booruDefaults
        let saved = (comics.object(forKey: AuthorRuns.preferenceKey), images.object(forKey: AuthorRuns.booruPreferenceKey))
        defer {
            comics.set(saved.0, forKey: AuthorRuns.preferenceKey)
            images.set(saved.1, forKey: AuthorRuns.booruPreferenceKey)
        }
        comics.removeObject(forKey: AuthorRuns.preferenceKey); images.removeObject(forKey: AuthorRuns.booruPreferenceKey)
        let savedUnknown = (comics.object(forKey: AuthorRuns.unknownPreferenceKey), images.object(forKey: AuthorRuns.booruUnknownPreferenceKey))
        defer {
            comics.set(savedUnknown.0, forKey: AuthorRuns.unknownPreferenceKey)
            images.set(savedUnknown.1, forKey: AuthorRuns.booruUnknownPreferenceKey)
        }
        comics.removeObject(forKey: AuthorRuns.unknownPreferenceKey); images.removeObject(forKey: AuthorRuns.booruUnknownPreferenceKey)
        XCTAssertFalse(AuthorRuns.groupsUnknown(booru: false), "Group Unknown Artists Together is off by default")
        XCTAssertFalse(AuthorRuns.groupsUnknown(booru: true))
        comics.set(true, forKey: AuthorRuns.unknownPreferenceKey)
        XCTAssertTrue(AuthorRuns.groupsUnknown(booru: false))
        XCTAssertFalse(AuthorRuns.groupsUnknown(booru: true), "image mode keeps its own switch")
        XCTAssertTrue(AuthorRuns.isOn(booru: false))
        XCTAssertTrue(AuthorRuns.isOn(booru: true))
        comics.set(false, forKey: AuthorRuns.preferenceKey)
        XCTAssertFalse(AuthorRuns.isOn(booru: false))
        XCTAssertTrue(AuthorRuns.isOn(booru: true), "image mode keeps its own switch")

        let artists: [[String]?] = [["A"], ["A"], ["A"], ["A"], ["B"]]
        XCTAssertTrue(AuthorRuns.groups(enabled: true, query: "", artists: artists))
        XCTAssertFalse(AuthorRuns.groups(enabled: false, query: "", artists: artists))
        XCTAssertFalse(AuthorRuns.groups(enabled: true, oneArtist: true, query: "", artists: artists), "an artist's own feed never runs")
        XCTAssertFalse(AuthorRuns.groups(enabled: true, query: "artist:a", artists: artists))
        func lines(_ groups: Bool) -> [AuthorRuns.Row] {
            AuthorRuns.rows(count: artists.count, runs: groups ? AuthorRuns.runs(artists: artists, columns: 2) : [], columns: 2)
        }
        XCTAssertEqual(lines(AuthorRuns.groups(enabled: true, query: "", artists: artists)).compactMap(\.run).count, 1)
        XCTAssertEqual(lines(AuthorRuns.groups(enabled: false, query: "", artists: artists)), [.works([0, 1]), .works([2, 3]), .works([4])])
        // Group Unknown Artists Together counts only while Group Works by Artist is on.
        let unknown: [[String]?] = [[], [], [], [], ["B"]]
        func unknownLines(_ enabled: Bool) -> [AuthorRuns.Row] {
            let groups = AuthorRuns.groups(enabled: enabled, query: "", artists: unknown)
            return AuthorRuns.rows(count: unknown.count, runs: groups ? AuthorRuns.runs(artists: unknown, columns: 2, unknown: true) : [], columns: 2)
        }
        XCTAssertEqual(unknownLines(true).compactMap(\.run).map(\.unknown), [true])
        XCTAssertEqual(unknownLines(false), [.works([0, 1]), .works([2, 3]), .works([4])])
    }

    func testARunHoldsMoreWorksThanARowFourInThreeColumns() {
        let artists: [[String]?] = [["A"], ["B"], ["A"], ["A"], ["C"], ["D"], ["A"]]
        XCTAssertEqual([1, 2, 3].map { AuthorRuns.minimum(columns: $0) }, [3, 3, 4])
        XCTAssertEqual(AuthorRuns.runs(artists: Array(artists.prefix(4)), columns: 3), [])
        XCTAssertEqual(AuthorRuns.runs(artists: artists, columns: 3), [AuthorRuns.Run(artist: "A", members: [0, 2, 3, 6])])
        XCTAssertEqual(AuthorRuns.runs(artists: artists, columns: 4), [])
    }

    func testARunTakesItsFirstWorksPlaceAfterTheRowItStartsIn() {
        let run = AuthorRuns.Run(artist: "A", members: [1, 2, 4])
        XCTAssertEqual(AuthorRuns.rows(count: 7, runs: [run], columns: 2),
                       [.works([0, 3]), .run(run), .works([5, 6])])
        let atStart = AuthorRuns.Run(artist: "A", members: [0, 1, 2])
        XCTAssertEqual(AuthorRuns.rows(count: 5, runs: [atStart], columns: 2), [.run(atStart), .works([3, 4])])
        XCTAssertEqual(AuthorRuns.rows(count: 5, runs: [], columns: 3), [.works([0, 1, 2]), .works([3, 4])])
        // A run waiting for a row the list never fills comes after the short last row.
        XCTAssertEqual(AuthorRuns.rows(count: 4, runs: [run], columns: 3), [.works([0, 3]), .run(run)])
    }

    /// A long list lets go of its first works only where every line after stays as it is.
    func testALongListIsCutOnlyWhereTheLinesAfterStayAsTheyAre() {
        let plain = [[String]?](repeating: nil, count: 10)
        let rows = AuthorRuns.rows(count: 10, runs: [], columns: 3)
        XCTAssertEqual(AuthorRuns.cut(rows: rows, artists: plain, columns: 3, groups: true, atLeast: 2), 3, "Cut at a row's start, never inside one")
        // Works 1, 2 and 4 make a run that comes after the row [0, 3]: cutting at the run's first work would
        // leave work 3 behind, and cutting at 3 would break the run, so the cut waits for the row after.
        let artists: [[String]?] = [["X"], ["A"], ["A"], ["Y"], ["A"], ["Z"], ["W"], ["V"]]
        let run = AuthorRuns.Run(artist: "A", members: [1, 2, 4])
        let laid = AuthorRuns.rows(count: 8, runs: AuthorRuns.runs(artists: artists, columns: 2), columns: 2)
        XCTAssertEqual(laid, [.works([0, 3]), .run(run), .works([5, 6]), .works([7])])
        XCTAssertEqual(AuthorRuns.cut(rows: laid, artists: artists, columns: 2, groups: true, atLeast: 1), 5)
        XCTAssertEqual(AuthorRuns.cut(rows: laid, artists: artists, columns: 2, groups: true, atLeast: 6), 7)
    }

    /// Works whose rows were scrolled with stay cards when their artist turns out to have a run: the
    /// run is made of the works after them, and every line up to them stays as it was.
    func testWorksKeptAsCardsNeverJoinALaterRun() {
        // Works 0–3 were on screen as cards before anyone knew work 4, 6 and 7 are by A as well.
        let artists: [[String]?] = [["X"], ["A"], ["Y"], ["A"], ["A"], ["Z"], ["A"], ["A"]]
        let shown = Set(0..<4)
        let kept = AuthorRuns.artists(artists) { shown.contains($0) }
        XCTAssertEqual(kept.prefix(4).map { $0 == nil }, [true, true, true, true])
        XCTAssertEqual(Array(kept.suffix(4)), Array(artists.suffix(4)))
        // Without the rows kept, A's run takes works 1 and 3 out of the first two rows.
        XCTAssertEqual(AuthorRuns.runs(artists: artists, columns: 2), [AuthorRuns.Run(artist: "A", members: [1, 3, 4, 6, 7])])
        let before = AuthorRuns.rows(count: 4, runs: [], columns: 2)
        let after = AuthorRuns.rows(count: 8, runs: AuthorRuns.runs(artists: kept, columns: 2), columns: 2)
        XCTAssertEqual(Array(after.prefix(before.count)), before, "The rows already shown stay as they were")
        XCTAssertEqual(after, [.works([0, 1]), .works([2, 3]), .run(AuthorRuns.Run(artist: "A", members: [4, 6, 7])), .works([5])])
    }

    /// A line counts as scrolled with when it moves on screen but not in the list; one pushed by a
    /// change above it moves in the list as well.
    func testALineCountsAsScrolledWithOnlyWhenTheListMoved() {
        let line = FeedLineGeometry(screen: CGRect(x: 0, y: 300, width: 300, height: 280), content: 900)
        var scrolled = line; scrolled.screen.origin.y = 260
        XCTAssertTrue(scrolled.scrolled(from: line))
        var pushed = line; pushed.screen.origin.y = 316; pushed.content = 916
        XCTAssertFalse(pushed.scrolled(from: line))
        XCTAssertFalse(line.scrolled(from: line))
    }

    /// A list that starts over lays its works out afresh; trimmed works are forgotten.
    @MainActor func testWorksKeptAsCardsLastUntilTheListStartsOver() async {
        let loader = GalleryFeedLoader(source: PageRecordingSource())
        await loader.load(GalleryQuery(), reset: true, site: "catalog.example").value
        await loader.load(GalleryQuery(), reset: false).value
        loader.keepAsCards(Array(loader.items.prefix(30)))
        XCTAssertEqual(loader.keptAsCards.count, 30)
        loader.trimLeading(24)
        XCTAssertEqual(loader.keptAsCards, Set(loader.items.prefix(6)))
        await loader.load(GalleryQuery(), reset: true).value
        XCTAssertTrue(loader.keptAsCards.isEmpty)
    }

    /// A work's details arriving tells the feed its artists without the feed observing every work:
    /// the feed checks whether its lines change instead of laying every card out again.
    @MainActor func testArrivingArtistsLayTheLinesOutAgainOnlyWhenTheyChange() async throws {
        let source = ArtistListSource()
        let loader = GalleryFeedLoader(source: source, images: PageImageStore(source: source))
        await loader.load(GalleryQuery(), reset: true, site: "catalog.example").value
        var arrived = 0
        loader.artistsArrived = { arrived += 1 }
        let preview = try XCTUnwrap(loader.previews[loader.items[0]])
        XCTAssertNil(preview.artistNames)
        await preview.load()
        XCTAssertEqual(preview.artistNames, ["Artist 1"])
        XCTAssertEqual(preview.artistNames, preview.display?.artistNames)
        XCTAssertEqual(arrived, 1)
        // The same details again (a cover restored, a row coming back) are no news.
        preview.restoreCachedContent()
        await preview.load()
        XCTAssertEqual(arrived, 1)
    }

    /// A page coming in tells the screen only what it changed: the loaded flag and "more to come"
    /// stay quiet when they stay the same, so the feed around the list is not laid out again.
    @MainActor func testAPageComingInChangesOnlyWhatItChanges() async {
        let source = ArtistListSource()
        let loader = GalleryFeedLoader(source: source, images: PageImageStore(source: source))
        await loader.load(GalleryQuery(), reset: true, site: "catalog.example").value
        XCTAssertTrue(loader.didLoad)
        XCTAssertTrue(loader.hasMore)
        XCTAssertEqual(loader.lastLoadedPage, 1)
        var notified = false
        withObservationTracking { _ = (loader.didLoad, loader.hasMore, loader.error) } onChange: { notified = true }
        await loader.load(GalleryQuery(), reset: false).value
        XCTAssertEqual(loader.items.count, 2 * GalleryFeedLoader.pageSize)
        XCTAssertFalse(notified)
        XCTAssertFalse(loader.loading)
        // The page the jump prompt suggests next still follows, though nothing watches it.
        XCTAssertEqual(loader.lastLoadedPage, 2)
    }

    /// A line of the feed lays out again only when what it shows changes: its works, their
    /// previews, saved and website marks, the run it is, the list's style or its context.
    @MainActor func testAFeedLineLaysOutAgainOnlyWhenWhatItShowsChanges() {
        let works = [FeedItem(id: 1, site: "a.example"), FeedItem(id: 2, site: "a.example")]
        let first = GalleryFeedPreview(id: 1, source: ArtistListSource(), images: PageImageStore(source: ArtistListSource()))
        let style = ArtworkCellStyle(width: 175, columns: 2)
        func key(works: [FeedItem] = works, run: (String, Bool)? = nil, style: ArtworkCellStyle = style, context: AnyHashable = "feed",
                 previews: [ObjectIdentifier?] = [ObjectIdentifier(first), nil], bookmarked: [Bool] = [false, false], marked: [Bool] = [false, false]) -> FeedLineKey {
            FeedLineKey(works: works, run: run, style: style, context: context, previews: previews, bookmarked: bookmarked, marked: marked)
        }
        XCTAssertEqual(key(), key())
        XCTAssertEqual(key(run: ("A", false)), key(run: ("A", false)))
        XCTAssertNotEqual(key(), key(works: works.reversed()))
        XCTAssertNotEqual(key(), key(run: ("A", false)))
        XCTAssertNotEqual(key(run: ("A", false)), key(run: ("A", true)))
        XCTAssertNotEqual(key(), key(previews: [nil, nil]))
        XCTAssertNotEqual(key(), key(bookmarked: [true, false]))
        XCTAssertNotEqual(key(), key(marked: [false, true]))
        XCTAssertNotEqual(key(), key(context: "search"))
        var wider = style
        wider.width = 200
        XCTAssertNotEqual(key(), key(style: wider))
        XCTAssertEqual(AuthorRuns.Row.run(.init(artist: "A", members: [1, 2, 3])).run?.artist, "A")
        XCTAssertNil(AuthorRuns.Row.works([0, 1]).run)
    }

    /// A card, and a row of the tag list, is as tall before its work's details arrive as after: one
    /// that grew pushed the rows under it down while the list was scrolled.
    @MainActor func testCardsKeepTheirHeightWhenTheirDetailsArrive() {
        XCTAssertEqual(ComicsTagRow.chipsHeight(lineHeight: 15.6, lines: 3), 3 * 20 + 2 * 4)
        XCTAssertEqual(ComicsTagRow.chipsHeight(lineHeight: 16, lines: 2), 2 * 20 + 4)
        let tags = ["series:sample series", "female:long hair", "tag:full color"] + (0..<30).map { "tag:sample tag \($0)" }
        for listsTags in [false, true] {
            var style = ArtworkCellStyle(width: listsTags ? 358 : 175, showsCategory: true, columns: listsTags ? 1 : 2)
            style.listsTags = listsTags
            func height(_ card: GalleryCardLayout<Color>) -> CGFloat {
                let host = UIHostingController(rootView: card.environment(\.artworkCellStyle, style).frame(width: style.width))
                return host.sizeThatFits(in: CGSize(width: style.width, height: 2000)).height
            }
            let waiting = height(GalleryCardLayout(title: "Work 900000001", artists: "", language: "") { Color.gray })
            let loaded = height(GalleryCardLayout(title: "A long work title that takes two lines to read in a row of the tag list",
                                                  artists: "Some Artist", language: "japanese", type: "doujinshi", pages: 24, tags: tags) { Color.gray })
            XCTAssertEqual(waiting, loaded, accuracy: 0.5, listsTags ? "Tag list row" : "Card")
        }
    }

    /// After a trim the list starts on the page of its first work, and Previous Page goes back to that page's start.
    @MainActor func testATrimmedListStartsOnTheFirstWorksPage() async {
        let loader = GalleryFeedLoader(source: PageRecordingSource())
        await loader.load(GalleryQuery(), reset: true, site: "catalog.example").value
        for _ in 0..<3 { await loader.load(GalleryQuery(), reset: false).value }
        XCTAssertEqual(loader.ids.count, 96)
        loader.trimLeading(48)
        XCTAssertEqual(loader.ids.first, 48)
        XCTAssertEqual(loader.firstPage, 3)
        XCTAssertFalse(loader.startsMidPage)
        XCTAssertEqual(loader.previousPage, 2)
        loader.trimLeading(30)
        XCTAssertEqual(loader.ids.first, 78)
        XCTAssertEqual(loader.firstPage, 4, "Work 78 is on page 4")
        XCTAssertTrue(loader.startsMidPage)
        XCTAssertEqual(loader.previousPage, 4, "Previous Page reads page 4 from its start")
        await loader.load(GalleryQuery(), reset: false).value
        XCTAssertEqual(loader.ids.last, 119, "Scrolling on still reads the next page")
        XCTAssertEqual(loader.lastLoadedPage, 5)
    }

    @MainActor func testLanguageExceptionsDefaultOffAndPersistIntoLaunchQueries() throws {
        let name = "language-exceptions-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let database = try AppDatabase.inMemory()
        let env = AppEnvironment(database: database, browserPreferences: defaults)
        XCTAssertFalse(env.allowsMangaLanguageExceptions)
        XCTAssertFalse(env.launchMangaQuery.allowsLanguageExceptions)
        env.allowsMangaLanguageExceptions = true
        let restored = AppEnvironment(database: database, browserPreferences: defaults)
        XCTAssertTrue(restored.allowsMangaLanguageExceptions)
        XCTAssertTrue(restored.launchMangaQuery.allowsLanguageExceptions)
        restored.allowsMangaLanguageExceptions = false
        XCTAssertFalse(restored.launchMangaQuery.allowsLanguageExceptions)
    }

    @MainActor func testMangaContentControlsPersistHidingAndArtistExclusionsWithoutDeletingSavedWorks() throws {
        let name = "manga-controls-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let database = try AppDatabase.inMemory()
        _ = try database.upsertWork(galleryId: 1234, title: "Saved work")
        let env = AppEnvironment(database: database, browserPreferences: defaults)
        env.defaultExcludedTags = "tag:excluded"
        env.setMangaGalleryHidden(1234, hidden: true)
        env.blockMangaArtist("Sample Artist")
        env.blockMangaArtist("sample artist")
        let restored = AppEnvironment(database: database, browserPreferences: defaults)
        XCTAssertTrue(restored.hiddenMangaGalleryIDs.contains(1234))
        XCTAssertEqual(restored.defaultExcludedTags, "tag:excluded artist:Sample_Artist")
        XCTAssertTrue(restored.launchMangaQuery.text.contains("-artist:Sample_Artist"))
        XCTAssertNotNil(try database.getWork(galleryId: 1234))
        restored.setMangaGalleryHidden(1234, hidden: false)
        XCTAssertTrue(AppEnvironment(database: database, browserPreferences: defaults).hiddenMangaGalleryIDs.isEmpty)
    }

    @MainActor func testATagsMenuExcludesItFromSearchesAndTakesItBackOut() throws {
        let name = "manga-tag-exclusion-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let env = AppEnvironment(database: try AppDatabase.inMemory(), browserPreferences: defaults)
        env.defaultExcludedTags = "tag:excluded -female:Big_Breasts"
        XCTAssertEqual(AppEnvironment.excludedTagRule("female:big breasts"), "female:big_breasts", "Copy Tag and exclusions keep the category and underscores")
        XCTAssertTrue(env.excludesMangaTag("female:big breasts"), "A minus sign and letter case do not matter")
        XCTAssertFalse(env.toggleExcludedMangaTag("female:big breasts"))
        XCTAssertEqual(env.defaultExcludedTags, "tag:excluded")
        XCTAssertTrue(env.toggleExcludedMangaTag("male:sole male"))
        XCTAssertEqual(AppEnvironment(database: try AppDatabase.inMemory(), browserPreferences: defaults).defaultExcludedTags, "tag:excluded male:sole_male")
        XCTAssertTrue(env.launchMangaQuery.text.contains("-male:sole_male"))
        env.blockMangaArtist("Sample Artist")
        XCTAssertTrue(env.excludesMangaTag("artist:sample artist"))
        XCTAssertFalse(env.toggleExcludedMangaTag("artist:Sample Artist"))
        XCTAssertEqual(env.defaultExcludedTags, "tag:excluded male:sole_male")
    }

    @MainActor func testBrowserFallbackIsOptInAndPersistsSeparatelyFromLegacyPreference() throws {
        let suite = "browser-preference-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "use_in_app_browser")
        let database = try AppDatabase.inMemory()
        let env = AppEnvironment(database: database, browserPreferences: defaults)
        XCTAssertFalse(env.useEmbeddedBrowser)
        env.useEmbeddedBrowser = true
        let restored = AppEnvironment(database: database, browserPreferences: defaults)
        XCTAssertTrue(restored.useEmbeddedBrowser)
        restored.useEmbeddedBrowser = false
        XCTAssertFalse(AppEnvironment(database: database, browserPreferences: defaults).useEmbeddedBrowser)
        XCTAssertTrue(defaults.bool(forKey: "use_in_app_browser"))
    }

    @MainActor func testBrowserRejectsUnsafeNavigationSchemesAndCredentials() {
        for raw in ["https://comics.example/reader/123.html#1", "https://example.com/", "http://example.com/"] {
            XCTAssertTrue(EmbeddedBrowserModel.allows(URL(string: raw)!))
        }
        for raw in ["javascript:alert(1)", "file:///tmp/private", "data:text/html,test", "https://user:password@example.com", "tegnal://123"] {
            XCTAssertFalse(EmbeddedBrowserModel.allows(URL(string: raw)!))
        }
    }

    func testLocalizationCatalogsAndShareExtensionContainAllKeys() throws {
        let app = Bundle.main
        let extensionURL = try XCTUnwrap(app.builtInPlugInsURL?.appendingPathComponent("ShareExtension.appex"))
        let share = try XCTUnwrap(Bundle(url: extensionURL))
        for bundle in [app, share] {
            XCTAssertEqual(bundle.developmentLocalization, "en")
            var catalogs: [String: [String: String]] = [:]
            for language in ["en", "ko", "ja"] {
                let path = try XCTUnwrap(bundle.path(forResource: "Localizable", ofType: "strings", inDirectory: nil, forLocalization: language))
                let data = try Data(contentsOf: URL(fileURLWithPath: path))
                catalogs[language] = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
                XCTAssertGreaterThan(catalogs[language]!.count, 270)
            }
            let english = try XCTUnwrap(catalogs["en"])
            for language in ["ko", "ja"] {
                XCTAssertEqual(Set(english.keys), Set(catalogs[language]!.keys))
                for (key, value) in catalogs[language]! {
                    XCTAssertFalse(value.isEmpty, key)
                    let pattern = #"%(?:[0-9]+\$)?@"#
                    let regex = try NSRegularExpression(pattern: pattern)
                    func placeholders(_ text: String) -> Int { regex.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text)) }
                    XCTAssertEqual(placeholders(value), placeholders(english[key]!), "\(language): \(key)")
                }
            }
            XCTAssertEqual(catalogs["ja"]?["Explore"], "探索")
            XCTAssertEqual(catalogs["ko"]?["Explore"], "탐색")
            XCTAssertEqual(catalogs["en"]?["Explore"], "Explore")
            let format = try XCTUnwrap(english["Metadata matched! Filled %2$@ of %1$@ saved works."])
            XCTAssertEqual(String(format: format, "20", "3"), "Metadata matched! Filled 3 of 20 saved works.")
        }
        XCTAssertEqual(L10n.folderName("My Folder"), "My Folder")
        XCTAssertEqual(Folder(name: "미분류").displayName, L10n.text("Unfiled"))
        XCTAssertEqual(Folder(name: "미분류").name, "미분류")
    }

    func testCategoryFilterAddsOneTypeUnlessTheSearchNamesOne() {
        XCTAssertEqual(GalleryQuery(text: "female:sample").filtered(to: "doujinshi").text, "female:sample type:doujinshi")
        XCTAssertEqual(GalleryQuery(text: "type:manga").filtered(to: "doujinshi").text, "type:manga")
        XCTAssertEqual(GalleryQuery().filtered(to: "").text, "")
        XCTAssertEqual(GalleryQuery().filtered(to: "unknown").text, "", "A category the site cannot filter by is ignored")
        let narrowed = GalleryQuery().filtered(to: "manga").applyingDefaults(tags: "", excluded: "female:excluded")
        XCTAssertEqual(narrowed.text, "type:manga -female:excluded")
        XCTAssertEqual(GalleryCategory.key("Artist CG"), "artistcg")
        XCTAssertEqual(GalleryCategory.key("non-h"), "non-h")
        XCTAssertEqual(GalleryCategory.title("unknown"), "Unknown")
        XCTAssertFalse(AppEnvironment.preview().showsMangaCategories, "Thumbnails show categories only once turned on")
    }

    func testSearchVisibilityAccumulatesSlowScrollAndKeepsFocusedSearchVisible() {
        let tracker = ScrollSearchVisibility()
        for y in stride(from: CGFloat(100), through: 128, by: 4) {
            let change = tracker.update(oldY: y, newY: y + 4, focused: false)
            XCTAssertEqual(change, y == 128 ? false : nil)
        }
        XCTAssertNil(tracker.update(oldY: 132, newY: 130, focused: false))
        XCTAssertEqual(tracker.update(oldY: 130, newY: 108, focused: false), true)
        XCTAssertNil(tracker.update(oldY: 108, newY: 120, focused: false))
        XCTAssertNil(tracker.update(oldY: 4_000, newY: 400, focused: false), "A long list putting its lines back after a trim is no scroll up")
        XCTAssertEqual(tracker.update(oldY: 400, newY: 420, focused: false), false)
        XCTAssertEqual(tracker.update(oldY: 108, newY: 160, focused: true), true)
        XCTAssertEqual(tracker.update(oldY: 160, newY: 0, focused: false), true)
    }

    func testTagCompletionPreservesEarlierTermsAndNamespaces() throws {
        let context = try XCTUnwrap(TagCompletionContext("language:korean  -female:SA"))
        XCTAssertEqual(context.token, "female:sa")
        XCTAssertEqual(context.inserting(TagSuggestion(namespace: "female", name: "sample tag", count: 42)),
                       "language:korean  -female:sample_tag ")
        for input in ["", "a", "female:", "12345", "female:sa ", "https://comics.example/reader/12345.html", "unknown:sa", "female:a:b"] {
            XCTAssertNil(TagCompletionContext(input), input)
        }
    }

    func testSuggestionsParseDeduplicateAndRejectMalformedRows() throws {
        let rows: [[Any]] = [["sample tag", 42, "female"], ["sample tag", 42, "female"],
                             ["sample tag", 12, "male"], ["bad", -1, "tag"], ["bad", 1, "invalid"], ["incomplete"]]
        let suggestions = try TagSuggestion.parse(JSONSerialization.data(withJSONObject: rows))
        XCTAssertEqual(suggestions.map(\.token), ["female:sample_tag", "male:sample_tag"])
        XCTAssertThrowsError(try TagSuggestion.parse(Data("{}".utf8)))
        XCTAssertThrowsError(try TagSuggestion.parse(JSONSerialization.data(withJSONObject: Array(repeating: rows[0], count: 101))))
    }

    func testSuggestionURLMatchesCharacterIndexAndPolicy() throws {
        XCTAssertEqual(try MangaContentSource.suggestionURL("language:KO").absoluteString,
                       "https://tagindex.comics.example/language/k/o.json")
        XCTAssertEqual(try MangaContentSource.suggestionURL("a_b.c").path, "/global/a/_/b/dot/c.json")
        XCTAssertThrowsError(try MangaContentSource.suggestionURL("bad:aa"))
        XCTAssertTrue(ContentTransport.allows(try MangaContentSource.suggestionURL("language:ko")))
        XCTAssertFalse(ContentTransport.allows(URL(string: "https://tagindex.comics.example.evil.example/a")!))
    }

    func testSuggestionCacheAvoidsRepeatedNetworkAndSkipsShortInput() async throws {
        SuggestionFixtureURLProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SuggestionFixtureURLProtocol.self]
        let source = MangaContentSource(transport: ContentTransport(configuration: config))
        let first = try await source.suggestions(for: "language:ko")
        let second = try await source.suggestions(for: "language:KO")
        let skipped = try await source.suggestions(for: "k")
        XCTAssertEqual(first.map(\.token), ["language:korean"])
        XCTAssertEqual(first, second)
        XCTAssertTrue(skipped.isEmpty)
        XCTAssertEqual(SuggestionFixtureURLProtocol.count, 1)
    }

    func testMonthDestinationsPreserveVisibleOrderAndCounts() {
        let works = [Work(galleryId: 30, bookmarkedAt: "2026-10-04T00:00:00Z"),
                     Work(galleryId: 20, bookmarkedAt: "2026-10-01T00:00:00Z"),
                     Work(galleryId: 10, bookmarkedAt: "2025-12-01T00:00:00Z")]
        let months = WorkMonthDestination.make(works)
        XCTAssertEqual(months.map(\.id), ["2026-10", "2025-12"])
        XCTAssertEqual(months.map(\.firstGalleryID), [30, 10])
        XCTAssertEqual(months.map(\.count), [2, 1])
        XCTAssertEqual(months.last?.title, L10n.text("%@-%@", "2025", "12"))
        XCTAssertTrue(WorkMonthDestination.make([]).isEmpty)
        XCTAssertEqual(WorkMonthDestination.make([works[1]]).first?.firstGalleryID, 20)
    }

    func testGalleryKeepsGroupsSeriesAndCharactersSoTheyCanBeSaved() throws {
        let json: [String: Any] = ["title": "Credits", "artists": [["artist": "painter"]], "groups": [["group": "circle one"], ["group": ""]],
                                   "parodys": [["parody": "some show"]], "characters": [["character": "hero"]], "tags": [["tag": "full color"]],
                                   "files": [["hash": sampleHash, "name": "1.jpg"]]]
        let gallery = try NativeGallery.parse(Data("var galleryinfo = ".utf8) + JSONSerialization.data(withJSONObject: json), id: 7)
        XCTAssertEqual(gallery.tags, ["group:circle one", "series:some show", "character:hero", "tag:full color"])

        let groups = ArtworkTagGroup.make(tags: gallery.tags, mode: .comics)
        XCTAssertEqual(Set(groups.map(\.category)), [.group, .series, .character, .general])
        let database = try AppDatabase.inMemory()
        for tag in groups.flatMap(\.tags) where tag.category != .general {
            let kind = SavedCollectionKind(category: tag.category)
            XCTAssertTrue(try database.toggleCollectionTag(tag.query, kind: kind))
            let saved = try database.listArtists().filter { $0.kind == kind.mangaKind }.map { kind.query($0.name, manga: true) }
            XCTAssertEqual(saved, [tag.query.replacingOccurrences(of: " ", with: "_")], "The saved star must match the tag")
        }
        XCTAssertTrue(try database.listArtists().contains { $0.name == "circle_one" && $0.kind == SavedCollectionKind.group.mangaKind })
    }

    func testGalleryReadsItsOtherLanguagesAndRelatedWorks() throws {
        let json: [String: Any] = ["title": "Linked", "language": "english", "files": [["hash": sampleHash, "name": "1.jpg"]],
            "languages": [["galleryid": 7, "name": "english", "language_localname": "English"],
                          ["galleryid": "8", "name": "korean", "language_localname": "한국어"],
                          ["galleryid": 8, "name": "korean"], ["galleryid": 9, "name": "japanese", "language_localname": NSNull()], ["name": "broken"]],
            "related": [11, "12", 11, 0, "nope"]]
        let gallery = try NativeGallery.parse(Data("var galleryinfo = ".utf8) + JSONSerialization.data(withJSONObject: json), id: 7)
        XCTAssertEqual(gallery.versions?.map(\.id), [7, 8, 9], "Repeats and entries without a number are dropped")
        XCTAssertEqual(gallery.relatedIDs, [11, 12])
        XCTAssertEqual(gallery.otherVersions(preferring: "japanese").map(\.displayName), ["Japanese", "한국어"], "This work is left out and your language comes first")
        XCTAssertEqual(gallery.suggestedVersion(for: "korean")?.id, 8)
        XCTAssertNil(gallery.suggestedVersion(for: "english"), "Nothing to suggest when this is already the language")
        XCTAssertNil(gallery.suggestedVersion(for: "french"))
    }

    func testAlternatesAreOptionalInAWorkAlreadyDownloaded() throws {
        let saved = #"{"id":1,"title":"Old","artists":[],"language":"","type":"","tags":[],"pages":[]}"#
        let gallery = try JSONDecoder().decode(NativeGallery.self, from: Data(saved.utf8))
        XCTAssertNil(gallery.versions); XCTAssertNil(gallery.relatedIDs)
        XCTAssertEqual(gallery.otherVersions(preferring: "korean"), [])
    }

    func testDefaultExclusionsApplyToAWorkLoadedDirectly() {
        let gallery = NativeGallery(id: 1, title: "Summer Trip", artists: ["some_artist"], language: "korean", type: "manga",
                                    tags: ["female:long hair", "group:circle one", "tag:full color"], pages: [])
        for term in ["female:long_hair", "-female:long_hair", "artist:Some_Artist", "group:circle_one", "full_color", "summer", "type:manga", "a b language:korean"] {
            XCTAssertTrue(gallery.isExcluded(by: term), term)
        }
        for term in ["", "-", "female:short_hair", "male:long_hair", "tag:long_hair", "winter", "language:japanese"] {
            XCTAssertFalse(gallery.isExcluded(by: term), term)
        }
    }

    func testRelatedWorksKeepOrderAndSkipWhatShouldNotShow() {
        func work(_ id: Int64, language: String = "korean", versions: [GalleryVersion]? = nil, tags: [String] = []) -> NativeGallery {
            NativeGallery(id: id, title: "Work \(id)", artists: [], language: language, type: "manga", tags: tags, pages: [], versions: versions)
        }
        let korean = GalleryVersion(id: 2, language: "korean", localName: nil), japanese = GalleryVersion(id: 3, language: "japanese", localName: nil)
        let current = work(1, versions: [GalleryVersion(id: 1, language: "korean", localName: nil), GalleryVersion(id: 4, language: "english", localName: nil)])
        let translated = GalleryVersion(id: 21, language: "korean", localName: nil), raw = GalleryVersion(id: 20, language: "japanese", localName: nil)
        let works = [work(10), work(4, language: "english"), work(30, tags: ["tag:skip me"]), work(40), work(20, language: "japanese", versions: [raw, translated]),
                     work(21, versions: [raw, translated]), work(3, language: "japanese", versions: [japanese, korean])]
        XCTAssertEqual(RelatedWorks.select(works, for: current, hidden: [40], excluded: "tag:skip_me"), [10, 21, 2],
                       "Order stays, this work's other languages go, hidden and excluded works go, and each work appears once in the reader's language")
        XCTAssertEqual(RelatedWorks.select([work(3, language: "japanese", versions: [japanese, korean])], for: current, hidden: [2], excluded: ""), [])
    }

    func testWorkHeadingLeavesOutALanguageOrKindTheWebsiteDidNotGive() {
        let page = GalleryPage(hash: "a", name: "1.jpg", width: 1, height: 1, hasAVIF: false)
        let pages = Array(repeating: page, count: 44)
        let full = NativeGallery(id: 1, title: "Work", artists: [], language: "korean", type: "manga", tags: [], pages: pages)
        XCTAssertEqual(full.headingMetadata, L10n.text("%@ · %@ · %@ pages", "korean", "manga", "44"))
        let noLanguage = NativeGallery(id: 2, title: "Work", artists: [], language: "", type: "artistcg", tags: [], pages: pages)
        XCTAssertEqual(noLanguage.headingMetadata, "artistcg · " + L10n.text("%@ pages", "44"), "No separator leads the line")
        let neither = NativeGallery(id: 3, title: "Work", artists: [], language: "", type: "", tags: [], pages: pages)
        XCTAssertEqual(neither.headingMetadata, L10n.text("%@ pages", "44"))
    }

    func testRelatedWorksOutliveAWorkThatFailsToLoad() async {
        let gallery = NativeGallery(id: 1, title: "Work", artists: [], language: "korean", type: "manga", tags: [], pages: [], relatedIDs: [5, 404, 6])
        struct Source: ContentProviding {
            func gallery(_ id: Int64) async throws -> NativeGallery {
                if id == 404 { throw ContentError.galleryNotFound }
                if id == 5 { try await Task.sleep(for: .milliseconds(50)) }
                return NativeGallery(id: id, title: "Work", artists: [], language: "korean", type: "manga", tags: [], pages: [])
            }
            func list(_ query: GalleryQuery, offset: Int, count: Int) async throws -> GalleryBatch { GalleryBatch(ids: [], hasMore: false) }
            func image(_ page: GalleryPage, galleryID: Int64, thumbnail: Bool) async throws -> Data { Data() }
        }
        let ids = await RelatedWorks.load(for: gallery, source: Source(), hidden: [], excluded: "")
        XCTAssertEqual(ids, [5, 6], "The slower work keeps its place")
    }

    func testGalleryParsesEntitiesAndPreservesPages() throws {
        let json: [String: Any] = ["title": "A &amp; B &#x1F4D6;", "japanese_title": "",
                                  "files": [["hash": sampleHash, "name": "page.png", "width": 800, "height": 1200, "hasavif": 1]]]
        let text = "var galleryinfo = " + String(decoding: try JSONSerialization.data(withJSONObject: json), as: UTF8.self) + ";"
        let gallery = try NativeGallery.parse(Data(text.utf8), id: 1234)
        XCTAssertEqual(gallery.title, "A & B 📖")
        XCTAssertEqual(gallery.pages.first?.width, 800)
        XCTAssertEqual(gallery.pages.first?.hasAVIF, true)
        XCTAssertThrowsError(try NativeGallery.parse(Data((text + "doSomething();").utf8), id: 1234))
        XCTAssertThrowsError(try NativeGallery.parse(Data("bad {\"files\":[]}".utf8), id: 1234))
    }

    func testTagNamespacesAcceptStringAndNumericFlags() throws {
        let json: [String: Any] = ["title": "Fixture", "files": [["hash": sampleHash, "name": "page.png"]],
            "tags": [["tag": "cat", "female": "1", "male": ""], ["tag": "dog", "male": 1],
                     ["tag": "bird", "female": true], ["tag": "general", "female": "0"], ["tag": "both", "male": "1", "female": 1]]]
        let data = Data("var galleryinfo = ".utf8) + (try JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(try NativeGallery.parse(data, id: 1).tags, ["female:cat", "male:dog", "female:bird", "tag:general", "female:both", "male:both"])
    }

    func testSpreadsRespectBoundariesAndLastPartialSpread() {
        XCTAssertEqual(ReaderLayout.start(3, count: 2), 2)
        XCTAssertEqual(ReaderLayout.next(0, delta: 1, count: 2, total: 3), 2)
        XCTAssertEqual(ReaderLayout.next(2, delta: 1, count: 2, total: 3), 2)
        XCTAssertEqual(ReaderLayout.next(2, delta: -1, count: 2, total: 3), 0)
        XCTAssertEqual(ReaderLayout.next(0, delta: -1, count: 0, total: 1), 0)
    }

    func testTranslationCropUsesOriginalPixelsAndViewport() async throws {
        let source = FixtureContentSource()
        let gallery = try await source.gallery(1)
        let store = PageImageStore(source: source)
        let image = try await store.translationCrop(gallery.pages[0], galleryID: 1, rect: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
        let data = try await source.image(gallery.pages[0], galleryID: 1, thumbnail: false)
        let original = try XCTUnwrap(UIImage(data: data)?.cgImage)
        XCTAssertEqual(image.cgImage?.width, original.width / 2)
        XCTAssertEqual(image.cgImage?.height, original.height / 2)
    }

    func testRoutingUsesCurrentShardAndEpoch() throws {
        let value = try CDNRouting(routing)
        let full = try value.url(hash: sampleHash, format: "webp", thumbnail: false)
        XCTAssertEqual(full.host, "w2.comics.example")
        XCTAssertEqual(full.path, "/123456/3243/\(sampleHash).webp")
        let thumb = try value.url(hash: sampleHash, format: "webp", thumbnail: true)
        XCTAssertEqual(thumb.host, "btn.comics.example")
        XCTAssertEqual(thumb.path, "/webpsmalltn/c/ab/\(sampleHash).webp")
        XCTAssertThrowsError(try value.url(hash: "../invalid", format: "webp", thumbnail: false))
    }

    func testRoutingReadsAReformattedScriptWithMoreGroupsAndServers() throws {
        let reformatted = #"""
        "use strict";
        gg={m:function(g){var o=1;switch(g){case 1:case 2:o=0;break;case 3243:o=2;break;}return o;},
        s:function(h){var m=/(..)(.)$/.exec(h);return parseInt(m[2]+m[1],16).toString(10);},b:"999/"};
        """#
        let value = try CDNRouting(reformatted)
        XCTAssertEqual(try value.url(hash: sampleHash, format: "webp", thumbnail: false).absoluteString, "https://w3.comics.example/999/3243/\(sampleHash).webp")
        XCTAssertEqual(try value.url(hash: sampleHash, format: "avif", thumbnail: true).host, "ctn.comics.example")
        let first = String(repeating: "0", count: 61) + "010", other = String(repeating: "0", count: 64)
        XCTAssertEqual(try value.url(hash: first, format: "webp", thumbnail: false).host, "w1.comics.example")
        XCTAssertEqual(try value.url(hash: first, format: "webp", thumbnail: true).host, "atn.comics.example")
        XCTAssertEqual(try value.url(hash: other, format: "avif", thumbnail: false).host, "a2.comics.example", "Unlisted buckets use the default")
        XCTAssertThrowsError(try CDNRouting(routing.replacingOccurrences(of: "b: '123456/'", with: "")), "Pages can't be found without the path prefix")
        XCTAssertThrowsError(try CDNRouting(routing.replacingOccurrences(of: "case 3243:", with: "case 3243:\no = g % 3; break;\ncase 7:")),
                             "A case this reading can't explain is refused rather than routed wrongly")
    }

    func testRequestPolicyRejectsForeignHostsAndCredentials() {
        let defaults = MangaUrls.preferences
        let previous = defaults.object(forKey: "manga.site_address")
        defer {
            if let previous { defaults.set(previous, forKey: "manga.site_address") }
            else { defaults.removeObject(forKey: "manga.site_address") }
        }
        defaults.set("custom-comics.example", forKey: "manga.site_address")
        for raw in ["http://w1.custom-comics.example/a", "https://w1.custom-comics.example.evil.example/a",
                    "https://user@w1.custom-comics.example/a", "https://example.com/",
                    "https://custom-comics.example.evil.example/", "https://user@custom-comics.example/", "http://custom-comics.example/"] {
            XCTAssertFalse(ContentTransport.allows(URL(string: raw)!))
        }
        XCTAssertTrue(ContentTransport.allows(URL(string: "https://custom-comics.example/")!))
        XCTAssertTrue(ContentTransport.allows(URL(string: "https://tagindex.custom-comics.example/a")!))
        XCTAssertTrue(ContentTransport.allows(URL(string: "https://a2.custom-comics.example/a")!))
    }

    func testReaderRoutesUseTrustedHostAndPage() {
        XCTAssertEqual(ContentRoute.initial("https://comics.example/reader/12345.html#7"), .reader(12345, 7))
        XCTAssertEqual(ContentRoute.initial("https://comics.example/artist/a%20b-all.html"), .artist("a b"))
        XCTAssertNil(ContentRoute.initial("https://evil.example/reader/12345.html"))
    }

    func testRangeRequiresExactOffsets() throws {
        let url = URL(string: "https://ltn.comics.example/index-korean.nozomi")!
        let response = HTTPURLResponse(url: url, statusCode: 206, httpVersion: nil, headerFields: ["Content-Range": "bytes 4-11/100"])!
        XCTAssertEqual(try MangaContentSource.validateRange(response, start: 4, received: 8), 100)
        XCTAssertThrowsError(try MangaContentSource.validateRange(response, start: 0, received: 8))
        XCTAssertThrowsError(try MangaContentSource.validateRange(response, start: 4, received: 7))
    }

    func testBinaryDataRejectsTruncationAndOverflow() throws {
        XCTAssertEqual(try BinaryCursor.ids(Data([0, 0, 4, 0, 0, 0, 8, 0])), [1024, 2048])
        XCTAssertThrowsError(try BinaryCursor.ids(Data([0, 0, 1])))
        XCTAssertThrowsError(try BinaryCursor.ids(Data([0, 0, 0, 0])))
        var reader = BinaryCursor(Data(repeating: 255, count: 8))
        XCTAssertThrowsError(try reader.u64())
        XCTAssertThrowsError(try SearchIndexNode(Data([0, 0, 0, 1])))
    }

    func testBinaryIDsDecodeSlicedDataAndUnsignedValues() throws {
        let sliced = Data([99, 99, 0, 0, 0, 1, 255, 255, 255, 255]).dropFirst(2)
        XCTAssertEqual(try BinaryCursor.ids(sliced), [1, 4_294_967_295])
        XCTAssertEqual(try BinaryCursor.ids(Data()), [])
        let values = Array(1...100_000).map(UInt32.init)
        var data = Data(capacity: values.count * 4)
        for value in values { withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) } }
        XCTAssertEqual(try BinaryCursor.ids(data), values.map(Int64.init))
    }

    func testBoundedImageDecodeAndCache() async throws {
        let fixture = FixtureContentSource()
        let gallery = try await fixture.gallery(900000001)
        let store = PageImageStore(source: fixture)
        let first = try await store.load(gallery.pages[0], galleryID: gallery.id)
        let again = try await store.load(gallery.pages[0], galleryID: gallery.id)
        XCTAssertTrue(first === again)
        XCTAssertLessThanOrEqual(max(first.size.width, first.size.height), 3000)
    }
}

/// Explore's page jump and the shared search field of every viewing-mode list.
extension NativeContentTests {
    /// Comics page jumps per kind of website, known by structure: only where a page costs one request.
    func testPageJumpIsOfferedOnlyWhereAPageCostsOneRequest() {
        let plain = GalleryQuery(language: "korean")
        let merged = GalleryQuery(language: "korean", allowsLanguageExceptions: true)
        XCTAssertEqual(PageJump.comics(backend: .indexed, query: plain, pageSize: 24), .numbered(lastPage: nil))
        XCTAssertEqual(PageJump.comics(backend: .indexed, query: merged, pageSize: 24), .unavailable, "Merging a language with every language's visual collections reads several lists from the start")
        var searched = merged; searched.text = "female:sample"
        XCTAssertEqual(PageJump.comics(backend: .indexed, query: searched, pageSize: 24), .numbered(lastPage: nil), "A search is worked out once; its pages are slices")
        XCTAssertEqual(PageJump.comics(backend: .document, query: plain, pageSize: 24), .numbered(lastPage: 209))
        XCTAssertEqual(PageJump.comics(backend: .document, query: merged, pageSize: 24), .unavailable)
        XCTAssertEqual(PageJump.comics(backend: .keyed, query: plain, pageSize: 24), .unavailable, "A cursor cannot reach page N without reading every page before it")
        // Page 5 of an indexed list is one range of its list file, four bytes a work.
        XCTAssertEqual(MangaContentSource.indexRange(offset: PageJump.offset(page: 5, pageSize: 24), count: 24), 384..<480)
        XCTAssertEqual(PageJump.numbered(lastPage: 40).page(99), 40)
        XCTAssertEqual(PageJump.numbered(lastPage: nil).page(0), 1)
        XCTAssertNil(PageJump.unavailable.page(3))
        XCTAssertEqual(PageJump.numbered(lastPage: 209).limited(toTotal: 100, pageSize: 24), .numbered(lastPage: 5))
        XCTAssertEqual(PageJump.page(offset: 119, pageSize: 24), 5)
    }

    /// A jump asks the website for that page alone, once; a refresh stays on it; a new search starts from page 1.
    @MainActor func testExploreJumpAsksForThatPageOnceAndANewSearchStartsOver() async {
        let source = PageRecordingSource()
        let loader = GalleryFeedLoader(source: source)
        await loader.load(GalleryQuery(), reset: true, site: "catalog.example").value
        await loader.load(GalleryQuery(), reset: true, site: "catalog.example", startPage: 5).value
        var calls = await source.calls
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(calls.last?.offset, 96)
        XCTAssertEqual(calls.last?.count, 24)
        XCTAssertEqual(loader.firstPage, 5)
        XCTAssertEqual(loader.ids.first, 96)
        XCTAssertEqual(loader.pageJump, .numbered(lastPage: 42), "The website's total of 1,000 works makes 42 pages")
        XCTAssertEqual(loader.lastLoadedPage, 5)
        await loader.load(GalleryQuery(), reset: false).value
        calls = await source.calls
        XCTAssertEqual(calls.last?.offset, 120, "Scrolling on reads the next page")
        XCTAssertEqual(loader.lastLoadedPage, 6)
        await loader.load(GalleryQuery(), reset: true, site: "catalog.example").value
        calls = await source.calls
        XCTAssertEqual(calls.last?.offset, 96, "A refresh stays on the page the list starts on")
        await loader.load(GalleryQuery(text: "tag"), reset: true, site: "catalog.example").value
        calls = await source.calls
        XCTAssertEqual(calls.last?.offset, 0)
        XCTAssertEqual(loader.firstPage, 1)
    }

    /// Saved's folder lists: the field shows when pulled more than half out, and tucks itself away only before the list is used.
    func testSearchFieldSettlesWholeAndTucksAwayOnlyBeforeUse() {
        XCTAssertNil(SearchFieldPlacement.settle(revealed: 0))
        XCTAssertNil(SearchFieldPlacement.settle(revealed: SearchFieldPlacement.height))
        XCTAssertEqual(SearchFieldPlacement.settle(revealed: 40), true)
        XCTAssertEqual(SearchFieldPlacement.settle(revealed: 12), false)
        XCTAssertNil(SearchFieldPlacement.settle(revealed: -200), "Scrolled down the list, nothing moves")
        XCTAssertTrue(SearchFieldPlacement.tucksAway(settled: false, focused: false, text: "", revealed: 56))
        XCTAssertFalse(SearchFieldPlacement.tucksAway(settled: true, focused: false, text: "", revealed: 56))
        XCTAssertFalse(SearchFieldPlacement.tucksAway(settled: false, focused: true, text: "", revealed: 56))
        XCTAssertFalse(SearchFieldPlacement.tucksAway(settled: false, focused: false, text: "tag", revealed: 56), "A typed search keeps its field in view")
        XCTAssertFalse(SearchFieldPlacement.tucksAway(settled: false, focused: false, text: "", revealed: 0))
        XCTAssertEqual(SearchFieldPlacement.opacity(revealed: 0), 0, "Tucked away, nothing of it shows through the bar")
        XCTAssertEqual(SearchFieldPlacement.opacity(revealed: SearchFieldPlacement.height), 1)
        XCTAssertEqual(SearchFieldPlacement.opacity(revealed: -300), 0)
    }

    /// The header stays while its own place at the top of the list is still in view, then hides on the way down.
    func testSearchHeaderStaysWithinItsOwnHeight() {
        let tracker = ScrollSearchVisibility()
        XCTAssertEqual(tracker.update(oldY: 0, newY: 80, focused: false, top: 100), true)
        XCTAssertNil(tracker.update(oldY: 80, newY: 110, focused: false, top: 100))
        XCTAssertEqual(tracker.update(oldY: 110, newY: 150, focused: false, top: 100), false)
        XCTAssertEqual(tracker.update(oldY: 150, newY: 120, focused: false, top: 100), true)
    }
}

/// Works by "Artist N", with no pages, so a preview's details arrive without a cover.
private actor ArtistListSource: ContentProviding {
    func suggestions(for token: String) async throws -> [TagSuggestion] { [] }
    func gallery(_ id: Int64) async throws -> NativeGallery {
        NativeGallery(id: id, title: "Work \(id)", artists: ["Artist \(id % 3)"], language: "", type: "", tags: [], pages: [])
    }
    func list(_ query: GalleryQuery, offset: Int, count: Int) async throws -> GalleryBatch {
        GalleryBatch(ids: (offset..<offset + count).map { Int64($0 + 1) }, hasMore: true)
    }
    func image(_ page: GalleryPage, galleryID: Int64, thumbnail: Bool) async throws -> Data { Data() }
}

private actor PageRecordingSource: ContentProviding {
    private(set) var calls: [(offset: Int, count: Int)] = []
    func suggestions(for token: String) async throws -> [TagSuggestion] { [] }
    func gallery(_ id: Int64) async throws -> NativeGallery { throw ContentError.galleryNotFound }
    func list(_ query: GalleryQuery, offset: Int, count: Int) async throws -> GalleryBatch {
        calls.append((offset, count))
        return GalleryBatch(ids: (offset..<min(1000, offset + count)).map(Int64.init), hasMore: offset + count < 1000, total: 1000)
    }
    func image(_ page: GalleryPage, galleryID: Int64, thumbnail: Bool) async throws -> Data { Data() }
    func pageJump(for query: GalleryQuery, pageSize: Int) async -> PageJump { .numbered(lastPage: nil) }
}

/// Opt in via the NativeContentDeviceValidation scheme. These tests never display or persist content.
final class NativeContentLiveTests: XCTestCase {
    @MainActor func testLiveBrowserLoadsWebsiteWithoutNativeAdapter() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TEGNAL_LIVE_TESTS"] == "1")
        let model = EmbeddedBrowserModel(initialUrl: MangaUrls.home)
        model.start()
        for _ in 0..<150 {
            try await Task.sleep(for: .milliseconds(200))
            if model.error != nil || (!model.loading && model.webView.url != nil && !model.title.isEmpty) { break }
        }
        XCTAssertNil(model.error)
        XCTAssertFalse(model.loading)
        XCTAssertEqual(model.webView.url?.host, "comics.example")
        let ready = try await model.webView.evaluateJavaScript("document.readyState") as? String
        XCTAssertEqual(ready, "complete")
        let hasBody = try await model.webView.evaluateJavaScript("document.body != null && document.body.childElementCount > 0") as? Bool
        XCTAssertEqual(hasBody, true)
        model.webView.stopLoading()
    }

    func testLiveTagSuggestionsOnDevice() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TEGNAL_LIVE_TESTS"] == "1")
        let suggestions = try await MangaContentSource().suggestions(for: "language:ko")
        XCTAssertTrue(suggestions.contains { $0.token == "language:korean" && ($0.count ?? 0) > 0 })
    }

    func testLivePopularPeriodsOnDevice() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TEGNAL_LIVE_TESTS"] == "1")
        let source = MangaContentSource()
        for sort in GallerySort.allCases where sort != .latest {
            let batch = try await source.list(GalleryQuery(sort: sort), offset: 0, count: 3)
            XCTAssertEqual(batch.ids.count, 3)
            XCTAssertEqual(Set(batch.ids).count, 3)
        }
        let query = GalleryQuery(language: "all", text: "language:english", sort: .week)
        let result = try await source.list(query, offset: 0, count: 2)
        XCTAssertEqual(result.ids.count, 2)
    }

    /// The address comes from `TEGNAL_LIVE_COMICS_SITE`, so no site is named in the code.
    func testLiveIndexedCatalogConnection() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["TEGNAL_LIVE_TESTS"] == "1", let site = environment["TEGNAL_LIVE_COMICS_SITE"], !site.isEmpty else {
            throw XCTSkip("Opt-in network test; set TEGNAL_LIVE_COMICS_SITE")
        }
        let keys = ["manga.site_address", "manga.resolved_data_host", "manga.resolved_cdn_host", "manga.resolved_backend_site",
                    "manga.resolved_protocol", "manga.resolved_media_hosts", "manga.resolved_preview_base"]
        let defaults = MangaUrls.preferences
        let previous = keys.map { ($0, defaults.object(forKey: $0)) }
        defer { for (key, value) in previous { defaults.set(value, forKey: key) } }
        defaults.set(site, forKey: "manga.site_address")
        MangaUrls.resetResolvedBackend()
        let source = MangaContentSource(transport: ContentTransport())
        let batch = try await source.list(GalleryQuery(), offset: 0, count: 1)
        XCTAssertTrue(MangaUrls.hasResolvedBackend)
        let id = try XCTUnwrap(batch.ids.first)
        let gallery = try await source.gallery(id)
        let page = try XCTUnwrap(gallery.pages.first)
        let thumbnail = try await source.image(page, galleryID: id, thumbnail: true)
        let decodes = await MainActor.run { UIImage(data: thumbnail) != nil }
        XCTAssertTrue(decodes)
        let attachment = XCTAttachment(string: "Configured host: \(MangaUrls.configuredHost)\nData host: \(MangaUrls.dataHost)\nCDN: \(MangaUrls.cdnHost)\nList, metadata and thumbnail decode succeeded.")
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testLiveMetadataImageDecodeAndSearchOnDevice() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TEGNAL_LIVE_TESTS"] == "1")
        let source = MangaContentSource()
        let first = try await source.list(GalleryQuery(), offset: 0, count: 2)
        XCTAssertEqual(first.ids.count, 2)
        let next = try await source.list(GalleryQuery(), offset: 2, count: 2)
        XCTAssertTrue(Set(first.ids).isDisjoint(with: next.ids))
        let store = PageImageStore(source: source)
        for id in first.ids {
            let gallery = try await source.gallery(id)
            XCTAssertFalse(gallery.title.isEmpty)
            XCTAssertFalse(gallery.pages.isEmpty)
            for page in [gallery.pages[0], gallery.pages[gallery.pages.count - 1]] {
                let image = try await store.load(page, galleryID: id)
                XCTAssertGreaterThan(image.size.width, 0)
                XCTAssertGreaterThan(image.size.height, 0)
            }
            let thumb = try await store.load(gallery.pages[0], galleryID: id, thumbnail: true)
            XCTAssertGreaterThan(thumb.size.height, 0)
            if gallery.pages[0].hasAVIF {
                let (ggData, _) = try await ContentTransport.shared.get(URL(string: "\(MangaUrls.dataBaseURL)gg.js")!, limit: 100_000)
                let routing = try CDNRouting(String(decoding: ggData, as: UTF8.self))
                let url = try routing.url(hash: gallery.pages[0].hash, format: "avif", thumbnail: false)
                let (data, _) = try await ContentTransport.shared.get(url, limit: 24_000_000, galleryID: id)
                XCTAssertNotNil(UIImage(data: data), "AVIF must decode on this device")
            }
        }
        // A neutral keyword exercises the B-tree and language intersection, regardless of result count.
        let results = try await source.list(GalleryQuery(language: "korean", text: "test"), offset: 0, count: 2)
        XCTAssertLessThanOrEqual(results.ids.count, 2)
    }
}

private final class SuggestionFixtureURLProtocol: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var requests = 0
    static var count: Int { lock.withLock { requests } }
    static func reset() { lock.withLock { requests = 0 } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        // Only the suggestion host counts: whether the site's own lookup runs first depends on
        // whether an earlier test left it cooling down.
        if request.url?.host?.hasPrefix("tagindex.") == true { Self.lock.withLock { Self.requests += 1 } }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"[["korean",99947,"language"]]"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

extension NativeContentTests {
    func testGalleryHashValidationPreservesLowercaseASCIIAndPageOrder() throws {
        let hash = String(repeating: "0123456789abcdef", count: 4)
        let files = (0..<96).map { ["hash": hash, "name": "\($0).jpg"] }
        let json = try JSONSerialization.data(withJSONObject: ["title": "Pages", "files": files])
        let document = Data("var galleryinfo = ".utf8) + json
        let gallery = try NativeGallery.parse(document, id: 1)
        XCTAssertEqual(gallery.pages.map(\.name), (0..<96).map { "\($0).jpg" })
        XCTAssertTrue(gallery.pages.allSatisfy { $0.hash == hash })
        for invalid in [String(hash.dropLast()), hash + "a", hash.uppercased(),
                        String(repeating: "g", count: 64), String(repeating: "é", count: 32)] {
            let invalidJSON = try JSONSerialization.data(withJSONObject: ["files": [["hash": invalid, "name": "1.jpg"]]])
            XCTAssertThrowsError(try NativeGallery.parse(Data("var galleryinfo = ".utf8) + invalidJSON, id: 1)) { error in
                guard case ContentError.unsupportedFormat = error else { return XCTFail("Unexpected error: \(error)") }
            }
        }
    }

    @MainActor func testCancelledGalleryParsingStopsBeforeDocumentWork() async throws {
        let json = try JSONSerialization.data(withJSONObject: ["files": [["hash": sampleHash, "name": "1.jpg"]]])
        let document = Data("var galleryinfo = ".utf8) + json
        let task = Task { try NativeGallery.parse(document, id: 1) }
        task.cancel()
        do { _ = try await task.value; XCTFail("Canceled metadata must not continue parsing") }
        catch { XCTAssertTrue(error is CancellationError) }
    }

    func testEntityDecoderPreservesUnicodeAndUnknownEntities() {
        XCTAssertEqual(NativeGallery.decodeEntities("제목 📖"), "제목 📖")
        XCTAssertEqual(NativeGallery.decodeEntities("&#x1F4D6; &amp; &#65; &unknown; &#xD800; &amp;lt;"),
                       "📖 & A &unknown; &#xD800; &lt;")
        XCTAssertEqual(NativeGallery.decodeEntities("&quot;&apos;&nbsp;&lt;&gt;"), "\"' <>")
    }

    func testGalleryMetadataConsumersShareOneDownloadAndCachedResult() async throws {
        let fixture = GalleryDocumentFixture()
        defer { fixture.close() }
        let source = fixture.source()
        let first = Task { try await source.gallery(fixture.id) }
        let second = Task { try await source.gallery(fixture.id) }
        try await waitForGalleryCondition { await source.galleryConsumerCount(fixture.id) == 2 && fixture.requestCount == 1 }
        fixture.complete()
        let a = try await first.value, b = try await second.value
        XCTAssertEqual(a.id, b.id)
        XCTAssertEqual(a.title, "Shared metadata")
        XCTAssertEqual(a.pages.count, 1)
        XCTAssertNotNil(source.cachedGallery(fixture.id))
        _ = try await source.gallery(fixture.id)
        XCTAssertEqual(fixture.requestCount, 1, "Concurrent cards and detail views should download and parse metadata once")
    }

    func testCancellingOneGalleryConsumerReturnsWhileAnotherKeepsDownload() async throws {
        let fixture = GalleryDocumentFixture()
        defer { fixture.close() }
        let source = fixture.source()
        let first = Task { try await source.gallery(fixture.id) }
        let second = Task { try await source.gallery(fixture.id) }
        try await waitForGalleryCondition { await source.galleryConsumerCount(fixture.id) == 2 && fixture.requestCount == 1 }
        first.cancel()
        do { _ = try await first.value; XCTFail("Canceled consumer must finish without waiting for the other consumer") }
        catch { XCTAssertTrue(error is CancellationError) }
        let remaining = await source.galleryConsumerCount(fixture.id)
        XCTAssertEqual(remaining, 1)
        XCTAssertEqual(fixture.stoppedCount, 0)
        fixture.complete()
        let result = try await second.value
        XCTAssertEqual(result.id, fixture.id)
        XCTAssertEqual(fixture.requestCount, 1)
    }

    func testCancellingLastGalleryConsumerStopsDownloadAndAllowsRetry() async throws {
        let fixture = GalleryDocumentFixture()
        defer { fixture.close() }
        let source = fixture.source()
        let first = Task { try await source.gallery(fixture.id) }
        try await waitForGalleryCondition { fixture.requestCount == 1 }
        first.cancel()
        do { _ = try await first.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        try await waitForGalleryCondition { fixture.stoppedCount == 1 }
        XCTAssertNil(source.cachedGallery(fixture.id))
        let retry = Task { try await source.gallery(fixture.id) }
        try await waitForGalleryCondition { fixture.requestCount == 2 }
        fixture.complete()
        let result = try await retry.value
        XCTAssertEqual(result.id, fixture.id)
        let remaining = await source.galleryConsumerCount(fixture.id)
        XCTAssertEqual(remaining, 0)
    }

    private func waitForGalleryCondition(_ condition: () async -> Bool) async throws {
        for _ in 0..<200 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for controlled gallery request")
        throw URLError(.timedOut)
    }
}

extension NativeContentTests {
    @MainActor func testLaunchWarmsTenComicCoversOnceAndRetainsNativePagination() async throws {
        let source = LaunchComicSource(data: launchPixel())
        let images = PageImageStore(source: source, diskCapacity: 0)
        let warmup = LaunchFeedWarmup(manga: source, booru: BooruFixtureSource(), images: images)
        let query = GalleryQuery(language: "english", text: "tag:scenery -tag:spoiler")
        await warmup.run(mangaQuery: query, site: "custom.example", servers: [])
        let calls = await source.listCalls, galleries = await source.galleryIDs, thumbnails = await source.thumbnailIDs
        XCTAssertEqual(calls.map(\.offset), [0])
        XCTAssertEqual(calls.map(\.count), [24], "The API page stays intact; only cover speculation is capped")
        XCTAssertEqual(calls.map(\.query), [query])
        XCTAssertEqual(Set(galleries), Set((1...10).map(Int64.init)))
        XCTAssertEqual(Set(thumbnails), Set((1...10).map(Int64.init)))
        let originalLoads = await source.originalImages
        XCTAssertEqual(originalLoads, 0)
        XCTAssertNotNil(images.cachedImage(hash: "launch-1", thumbnail: true))

        let loader = GalleryFeedLoader(source: source, images: images, startup: warmup)
        await loader.load(query, reset: true, useLaunchPage: true, site: "custom.example").value
        XCTAssertEqual(loader.ids, (1...24).map(Int64.init))
        let initialCalls = await source.listCalls
        XCTAssertEqual(initialCalls.count, 1, "The first visible feed must reuse the warmed page")
        await loader.load(query, reset: false).value
        XCTAssertEqual(loader.ids, (1...48).map(Int64.init))
        loader.suspend(); loader.resume()
        await warmup.run(mangaQuery: query, site: "custom.example", servers: [])
        let resumedCalls = await source.listCalls, resumedThumbnails = await source.thumbnailIDs
        XCTAssertEqual(resumedCalls.map(\.offset), [0, 24])
        XCTAssertEqual(resumedThumbnails.count, 10, "Returning from another app must not restart completed warmup")
        XCTAssertEqual(loader.ids.count, 48)
        XCTAssertTrue(loader.didLoad)

        await source.setVersion(1)
        await loader.load(query, reset: true).value
        XCTAssertEqual(loader.ids, (101...124).map(Int64.init), "Pull refresh must fetch fresh results using the remembered site key")
        let refreshedCalls = await source.listCalls
        XCTAssertEqual(refreshedCalls.map(\.offset), [0, 24, 0])
    }

    @MainActor func testCancelledInitialComicConsumerCanReuseWarmPageOnResume() async throws {
        let source = LaunchComicSource(data: launchPixel(), blocked: true)
        let warmup = LaunchFeedWarmup(manga: source, booru: BooruFixtureSource())
        let query = GalleryQuery(), key = LaunchFeedWarmup.MangaKey(site: "comics.example", query: query)
        let cache = warmup.mangaPages
        let background = Task { try await warmup.mangaPage(query: query, site: "comics.example") }
        try await waitForLaunch { await cache.consumerCount(for: key) == 1 }
        let initial = Task { try await warmup.mangaPage(query: query, site: "comics.example", initialConsumer: true) }
        try await waitForLaunch { await cache.consumerCount(for: key) == 2 }
        initial.cancel()
        try await waitForLaunch { await cache.consumerCount(for: key) == 1 }
        await source.unblock()
        _ = try await background.value
        do { _ = try await initial.value; XCTFail("Expected the hidden initial consumer to cancel") }
        catch { XCTAssertTrue(error is CancellationError) }
        let resumed = try await warmup.mangaPage(query: query, site: "comics.example", initialConsumer: true)
        XCTAssertEqual(resumed.ids.count, 24)
        let calls = await source.listCalls
        XCTAssertEqual(calls.count, 1, "Cancellation cannot consume the initial warm-page handoff")
    }

    @MainActor func testSuspendedLaunchStopsQueuedCoversAndResumesWithoutReloadingThePage() async throws {
        let source = LaunchComicSource(data: launchPixel(), blockedImages: true)
        let warmup = LaunchFeedWarmup(manga: source, booru: BooruFixtureSource())
        let query = GalleryQuery()
        let first = Task { await warmup.run(mangaQuery: query, site: "comics.example", servers: []) }
        try await waitForLaunch { await source.thumbnailIDs.count == 2 }
        first.cancel(); await first.value
        let stopped = await source.thumbnailIDs
        XCTAssertEqual(stopped.count, 2, "A canceled launch must not start queued thumbnail work")
        await source.allowImages()
        await warmup.run(mangaQuery: query, site: "comics.example", servers: [])
        let calls = await source.listCalls, thumbnails = await source.thumbnailIDs
        XCTAssertEqual(calls.count, 1, "App activation resumes unfinished covers using the first page already fetched")
        XCTAssertEqual(Set(thumbnails), Set((1...10).map(Int64.init)))
        let completedCount = thumbnails.count
        await warmup.run(mangaQuery: query, site: "comics.example", servers: [])
        let repeated = await source.thumbnailIDs
        XCTAssertEqual(repeated.count, completedCount)
    }

    func testLaunchPageCacheRejectsLateCancelledResultsAfterRefresh() async throws {
        let cache = LaunchPageCache<String, Int>(), source = LaunchValueGate()
        let old = Task { try await cache.value(for: "page") { await source.load() } }
        try await waitForLaunch { await source.requests == 1 }
        await cache.invalidate("page")
        let current = Task { try await cache.value(for: "page") { await source.load() } }
        try await waitForLaunch { await source.requests == 2 }
        await source.release(request: 2, value: 20)
        let currentValue = try await current.value
        XCTAssertEqual(currentValue, 20)
        await source.release(request: 1, value: 10)
        do { _ = try await old.value; XCTFail("Invalidated work must not publish late results") }
        catch { XCTAssertTrue(error is CancellationError) }
        let cached = try await cache.value(for: "page") { await source.load() }
        XCTAssertEqual(cached, 20)
        let requests = await source.requests
        XCTAssertEqual(requests, 2)
    }

    @MainActor func testEmptyComicFeedRemainsLoadedAcrossSuspension() async {
        let source = LaunchComicSource(data: launchPixel(), empty: true)
        let loader = GalleryFeedLoader(source: source)
        await loader.load(GalleryQuery(), reset: true).value
        loader.suspend(); loader.resume()
        XCTAssertTrue(loader.didLoad, "A completed empty feed must be distinguishable from a canceled initial request")
        XCTAssertTrue(loader.ids.isEmpty)
        XCTAssertFalse(loader.hasMore)
        let calls = await source.listCalls
        XCTAssertEqual(calls.count, 1)
    }

    @MainActor private func launchPixel() -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
            UIColor.blue.setFill(); context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }.pngData()!
    }
    private func waitForLaunch(_ condition: @Sendable () async -> Bool) async throws {
        for _ in 0..<200 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Timed out waiting for launch fixture")
        throw URLError(.timedOut)
    }
}

private actor LaunchComicSource: ContentProviding {
    struct ListCall: Sendable { let query: GalleryQuery; let offset: Int; let count: Int }
    private let data: Data
    private let empty: Bool
    private var blocked: Bool
    private var blockedImages: Bool
    private var version = 0
    private(set) var listCalls: [ListCall] = []
    private(set) var galleryIDs: [Int64] = []
    private(set) var thumbnailIDs: [Int64] = []
    private(set) var originalImages = 0
    init(data: Data, blocked: Bool = false, empty: Bool = false, blockedImages: Bool = false) {
        self.data = data; self.blocked = blocked; self.empty = empty; self.blockedImages = blockedImages
    }
    func unblock() { blocked = false }
    func allowImages() { blockedImages = false }
    func setVersion(_ value: Int) { version = value }
    func list(_ query: GalleryQuery, offset: Int, count: Int) async throws -> GalleryBatch {
        listCalls.append(.init(query: query, offset: offset, count: count))
        while blocked { try await Task.sleep(for: .milliseconds(5)) }
        return GalleryBatch(ids: empty ? [] : (1...count).map { Int64(version * 100 + offset + $0) }, hasMore: !empty)
    }
    func gallery(_ id: Int64) async throws -> NativeGallery {
        galleryIDs.append(id)
        return .init(id: id, title: "Launch \(id)", artists: [], language: "english", type: "manga", tags: [],
                     pages: [.init(hash: "launch-\(id)", name: "1.png", width: 8, height: 8, hasAVIF: false)])
    }
    func image(_ page: GalleryPage, galleryID: Int64, thumbnail: Bool) async throws -> Data {
        if thumbnail { thumbnailIDs.append(galleryID) } else { originalImages += 1 }
        while blockedImages { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(5))
        return data
    }
    func suggestions(for token: String) async throws -> [TagSuggestion] { [] }
}

private actor LaunchValueGate {
    private(set) var requests = 0
    private var continuations: [Int: CheckedContinuation<Int, Never>] = [:]
    func load() async -> Int {
        requests += 1
        let request = requests
        return await withCheckedContinuation { continuations[request] = $0 }
    }
    func release(request: Int, value: Int) { continuations.removeValue(forKey: request)?.resume(returning: value) }
}

private final class GalleryDocumentFixture: @unchecked Sendable {
    let id = Int64.random(in: 10_000_000...9_000_000_000)
    private let lock = NSLock()
    private var pending: [GalleryDocumentURLProtocol] = []
    private var requests = 0
    private var stopped = 0
    var requestCount: Int { lock.withLock { requests } }
    var stoppedCount: Int { lock.withLock { stopped } }

    init() { GalleryDocumentURLProtocol.register(self) }
    func source() -> MangaContentSource {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GalleryDocumentURLProtocol.self]
        return MangaContentSource(transport: ContentTransport(configuration: configuration))
    }
    func begin(_ request: GalleryDocumentURLProtocol) {
        lock.withLock { pending.append(request); requests += 1 }
    }
    func stop(_ request: GalleryDocumentURLProtocol) {
        lock.withLock {
            if pending.contains(where: { $0 === request }) { stopped += 1 }
            pending.removeAll { $0 === request }
        }
    }
    func complete() {
        let requests = lock.withLock { let copy = pending; pending.removeAll(); return copy }
        let data = Data(("var galleryinfo = {\"title\":\"Shared metadata\",\"files\":[{\"hash\":\"" + String(repeating: "a", count: 64) + "\",\"name\":\"1.jpg\",\"width\":100,\"height\":150}]};").utf8)
        for request in requests { request.complete(data) }
    }
    func close() {
        let requests = lock.withLock { let copy = pending; pending.removeAll(); return copy }
        for request in requests { request.fail() }
        GalleryDocumentURLProtocol.unregister(id)
    }
}

private final class GalleryDocumentURLProtocol: URLProtocol {
    private static let registryLock = NSLock()
    nonisolated(unsafe) private static var registry: [Int64: GalleryDocumentFixture] = [:]
    private var fixture: GalleryDocumentFixture?
    static func register(_ fixture: GalleryDocumentFixture) { registryLock.withLock { registry[fixture.id] = fixture } }
    static func unregister(_ id: Int64) { registryLock.withLock { _ = registry.removeValue(forKey: id) } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let id = request.url.flatMap { Int64($0.deletingPathExtension().lastPathComponent) }
        fixture = Self.registryLock.withLock { id.flatMap { Self.registry[$0] } }
        guard let fixture else { fail(); return }
        fixture.begin(self)
    }
    override func stopLoading() { fixture?.stop(self) }
    func complete(_ data: Data) {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/javascript"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    func fail() { client?.urlProtocol(self, didFailWithError: URLError(.cancelled)) }
}

private actor LockedQueries {
    private(set) var values: [String] = []
    func add(_ value: String) { values.append(value) }
}
