import XCTest
@testable import TEGNAL

final class SavedFastScrollTests: XCTestCase {
    func testPlaceAlongTheListMapsToALineAndBack() {
        XCTAssertEqual(FastScrollMap.index(at: 0, count: 100), 0)
        XCTAssertEqual(FastScrollMap.index(at: 1, count: 100), 99)
        XCTAssertEqual(FastScrollMap.index(at: 0.5, count: 101), 50)
        XCTAssertEqual(FastScrollMap.index(at: -3, count: 10), 0)
        XCTAssertEqual(FastScrollMap.index(at: 7, count: 10), 9)
        XCTAssertEqual(FastScrollMap.index(at: .nan, count: 10), 0)
        XCTAssertEqual(FastScrollMap.index(at: 0.7, count: 1), 0)
        XCTAssertEqual(FastScrollMap.index(at: 0.7, count: 0), 0)
        for count in [2, 7, 907, 6000] {
            for index in [0, count / 3, count / 2, count - 1] {
                XCTAssertEqual(FastScrollMap.index(at: FastScrollMap.fraction(of: index, count: count), count: count), index)
            }
        }
    }

    func testThumbFollowsTheFingerWithinItsTrack() {
        XCTAssertEqual(FastScrollMap.thumbTop(0, track: 600, thumb: 46), 0)
        XCTAssertEqual(FastScrollMap.thumbTop(1, track: 600, thumb: 46), 554)
        XCTAssertEqual(FastScrollMap.thumbTop(2, track: 600, thumb: 46), 554)
        XCTAssertEqual(FastScrollMap.fraction(thumbCenter: 23, track: 600, thumb: 46), 0)
        XCTAssertEqual(FastScrollMap.fraction(thumbCenter: 577, track: 600, thumb: 46), 1)
        XCTAssertEqual(FastScrollMap.fraction(thumbCenter: 300, track: 600, thumb: 46), 0.5, accuracy: 0.001)
        XCTAssertEqual(FastScrollMap.fraction(thumbCenter: 900, track: 600, thumb: 46), 1)
        XCTAssertEqual(FastScrollMap.fraction(thumbCenter: 30, track: 40, thumb: 46), 0)
        let top = FastScrollMap.thumbTop(0.3, track: 600, thumb: 46)
        XCTAssertEqual(FastScrollMap.fraction(thumbCenter: top + 23, track: 600, thumb: 46), 0.3, accuracy: 0.0001)
        // The list's own place: scrolled half of what it can go.
        XCTAssertEqual(FastScrollMap.fraction(offset: 2000, content: 4800, viewport: 800), 0.5)
        XCTAssertEqual(FastScrollMap.fraction(offset: 100, content: 500, viewport: 800), 0)
        XCTAssertEqual(FastScrollMap.fraction(offset: 9000, content: 4800, viewport: 800), 1)
    }

    func testOnlyALongListGetsTheHandle() {
        XCTAssertFalse(FastScrollMap.isLong(content: 3000, viewport: 800))
        XCTAssertTrue(FastScrollMap.isLong(content: 3200, viewport: 800))
        XCTAssertFalse(FastScrollMap.isLong(content: 3200, viewport: 0))
    }

    func testVoiceOverStepsByLabelOrByATwentieth() {
        let labels = ["A", "A", "A", "B", "B", "C", "C", "C", "C", "D"]
        let heading: (Int) -> String? = { labels[$0] }
        XCTAssertEqual(FastScrollMap.step(from: 0, forward: true, count: 10, heading: heading), 3)
        XCTAssertEqual(FastScrollMap.step(from: 4, forward: true, count: 10, heading: heading), 5)
        XCTAssertEqual(FastScrollMap.step(from: 9, forward: true, count: 10, heading: heading), 9)
        XCTAssertEqual(FastScrollMap.step(from: 6, forward: false, count: 10, heading: heading), 3)
        XCTAssertEqual(FastScrollMap.step(from: 3, forward: false, count: 10, heading: heading), 0)
        XCTAssertEqual(FastScrollMap.step(from: 1, forward: false, count: 10, heading: heading), 0)
        let counted: (Int) -> String? = { _ in nil }
        XCTAssertEqual(FastScrollMap.step(from: 0, forward: true, count: 400, heading: counted), 20)
        XCTAssertEqual(FastScrollMap.step(from: 10, forward: false, count: 400, heading: counted), 0)
        XCTAssertEqual(FastScrollMap.step(from: 395, forward: true, count: 400, heading: counted), 399)
        XCTAssertEqual(FastScrollMap.step(from: 0, forward: true, count: 5, heading: counted), 1)
    }

    func testInitialsAsContactsShowThem() {
        XCTAssertEqual(SavedScrollHeading.initial("apple"), "A")
        XCTAssertEqual(SavedScrollHeading.initial("  Émile"), "E")
        XCTAssertEqual(SavedScrollHeading.initial("이야기 3"), "ㅇ")
        XCTAssertEqual(SavedScrollHeading.initial("까치"), "ㄱ")
        XCTAssertEqual(SavedScrollHeading.initial("하늘"), "ㅎ")
        XCTAssertEqual(SavedScrollHeading.initial("123"), "#")
        XCTAssertEqual(SavedScrollHeading.initial("[Circle] Title"), "#")
        XCTAssertEqual(SavedScrollHeading.initial(""), "#")
        XCTAssertEqual(SavedScrollHeading.initial("ねこ"), "ね")
    }

    func testMonthsAreReadFromTheSavedDate() {
        XCTAssertNil(SavedScrollHeading.month(iso: nil))
        XCTAssertNil(SavedScrollHeading.month(iso: "2026"))
        XCTAssertNil(SavedScrollHeading.month(iso: "2026-13-01"))
        let march = SavedScrollHeading.month(iso: "2026-03-05T12:00:00Z")
        XCTAssertNotNil(march)
        XCTAssertTrue(march?.contains("2026") == true, march ?? "")
        XCTAssertEqual(march, SavedScrollHeading.month(iso: "2026-03-28T01:00:00Z"))
        XCTAssertNotEqual(march, SavedScrollHeading.month(iso: "2026-04-01T00:00:00Z"))
    }

    private func work(_ id: Int64, title: String, artist: String, saved: String) -> Work {
        Work(galleryId: id, title: title, artists: artist, language: "korean", type: "manga", bookmarkedAt: saved)
    }

    func testGroupedRowsAreLabelledByGroupAndLooseRowsBySort() {
        let works = [
            work(1, title: "Summer 2", artist: "A", saved: "2026-05-02T00:00:00Z"),
            work(2, title: "Lonely", artist: "", saved: "2026-04-02T00:00:00Z"),
            work(3, title: "Summer", artist: "A", saved: "2026-03-02T00:00:00Z"),
            work(4, title: "Other", artist: "", saved: "2026-02-02T00:00:00Z"),
            work(5, title: "Third", artist: "", saved: "2026-01-02T00:00:00Z"),
        ]
        let lines = FolderArrangement(sort: .saved, grouping: .auto).lines(works)
        let rows = WorkRow.rows(lines, columns: 2)
        let entries = FastScrollEntries.works(rows: rows, sort: .saved)
        XCTAssertEqual(entries.count, rows.count)
        XCTAssertEqual(entries.total, 5)
        XCTAssertEqual(entries.title(0), "A")
        XCTAssertEqual(entries.targets[0], AnyHashable(Int64(1)))
        XCTAssertEqual(entries.before, [0, 2, 4])
        XCTAssertEqual(entries.title(1), SavedScrollHeading.month(iso: "2026-04-02"))
        XCTAssertEqual(entries.accessibilityValue(0), "A, " + entries.position(0))
        XCTAssertEqual(entries.title(9), "")

        let destinations = SavedGroupDestination.works(lines)
        XCTAssertEqual(destinations.map(\.title), ["A"])
        XCTAssertEqual(destinations.first?.count, 2)
        XCTAssertEqual(destinations.first?.target, AnyHashable(Int64(1)))
    }

    func testCardsAreLabelledByWhatTheyAreSortedBy() {
        let works = [
            work(10, title: "banana", artist: "Kim", saved: "2026-05-02T00:00:00Z"),
            work(11, title: "apple", artist: "Lee", saved: "2026-05-01T00:00:00Z"),
        ]
        XCTAssertEqual(FastScrollEntries.works(works, sort: .title).title(0), "B")
        XCTAssertEqual(FastScrollEntries.works(works, sort: .artist).title(1), "Lee")
        let read = FastScrollEntries.works(works, sort: .recentlyRead)
        // Never read: the label is the place in the count.
        XCTAssertEqual(read.title(1), read.position(1))
        XCTAssertEqual(read.position(1), L10n.text("fastScroll.count", "2", "2"))
        XCTAssertEqual(read.targets, [AnyHashable(Int64(10)), AnyHashable(Int64(11))])
    }

    private struct Item: Identifiable, Sendable { let id: String; let artist: String; let title: String; let score: Int }

    func testMediaRowsAndItemsUseTheFolderSort() {
        let items = (0..<7).map { Item(id: "i\($0)", artist: $0 < 3 ? "maker" : "solo\($0)", title: "Title \($0)", score: $0) }
        let facts: (Item) -> MediaFacts = { MediaFacts(artists: [$0.artist], title: $0.title, score: $0.score) }
        let arranged = MediaArrangement(sort: .saved, grouping: .auto).arrange(items, facts: facts)
        let heading = FastScrollEntries.mediaHeading(arranged.items, sort: .title, facts: facts) { _ in nil }
        let rows = MediaRow.rows(arranged.lines, columns: 2)
        let entries = FastScrollEntries.media(rows: rows, heading: heading)
        XCTAssertEqual(entries.title(0), "maker")
        XCTAssertEqual(entries.title(1), "T")
        XCTAssertEqual(entries.total, 7)
        XCTAssertEqual(entries.targets[0], AnyHashable("i0"))
        XCTAssertEqual(SavedGroupDestination.media(arranged.lines).map(\.count), [3])

        let byScore = FastScrollEntries.media(items: items, heading: FastScrollEntries.mediaHeading(items, sort: .score, facts: facts) { _ in nil })
        XCTAssertEqual(byScore.title(6), byScore.position(6))
        let byArtist = FastScrollEntries.media(items: items, heading: FastScrollEntries.mediaHeading(items, sort: .artist, facts: facts) { _ in nil })
        XCTAssertEqual(byArtist.title(4), "solo4")
        let counted = FastScrollEntries.media(items: items, heading: FastScrollEntries.mediaHeading(items, sort: nil, facts: facts) { _ in nil })
        XCTAssertEqual(counted.title(0), counted.position(0))
    }
}
