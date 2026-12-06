import XCTest
import CoreText
import SwiftUI
import Translation
@testable import TEGNAL
#if canImport(FoundationModels)
import FoundationModels
#endif

final class ReaderUXTests: XCTestCase {
    // These tests follow the session's queueing and retries on Japanese pages read by Vision; AI translation of a
    // Japanese work needs the comic text models (ComicTextTests covers that).
    override func setUp() { super.setUp(); ComicTextReader.visionForTests = true }
    override func tearDown() { ComicTextReader.visionForTests = false; super.tearDown() }

    func testContinuousPagesWithoutASizeTakeTheNearestKnownShapeAndTheirImageWinsOnceShown() {
        func page(_ index: Int, _ width: Int, _ height: Int) -> GalleryPage {
            GalleryPage(hash: "\(index)", name: "\(index).jpg", width: width, height: height, hasAVIF: false)
        }
        // The site sized the first two pages only, as with a work longer than its first preview page.
        let pages = [page(0, 0, 0), page(1, 100, 150), page(2, 100, 140), page(3, 0, 0), page(4, 0, 0)]
        XCTAssertEqual(ReaderPageShape.ratios(pages: pages, measured: [:]), [1.5, 1.5, 1.4, 1.4, 1.4])
        XCTAssertEqual(ReaderPageShape.ratios(pages: pages, measured: [3: 2, 1: 1.25]), [1.25, 1.25, 1.4, 2, 2])
        XCTAssertEqual(ReaderPageShape.ratios(pages: [page(0, 0, 0)], measured: [:]), [ReaderPageShape.fallback])
        XCTAssertNil(ReaderPageShape.ratio(.zero))
    }

    func testOnlyFarTallerOrWiderPagesScrollAndSpreadsStayFitted() {
        let phone = CGSize(width: 440, height: 956), phoneSide = CGSize(width: 956, height: 440)
        let iPad = CGSize(width: 1032, height: 1376), iPadSide = CGSize(width: 1376, height: 1032)
        // Automatic shows two pages side by side on an iPad turned on its side: each gets half the width.
        let iPadHalf = CGSize(width: (1376 - 2) / 2, height: 1032)
        let page = CGSize(width: 800, height: 1200), spread = CGSize(width: 1600, height: 1130)
        for place in [phone, phoneSide, iPad, iPadSide, iPadHalf] {
            XCTAssertNil(ReaderLongPage.axis(image: page, viewport: place), "An ordinary page stays fitted in \(place)")
            XCTAssertNil(ReaderLongPage.axis(image: spread, viewport: place), "A two-page spread stays fitted in \(place)")
            XCTAssertEqual(ReaderLongPage.size(image: page, viewport: place, axis: nil).height, min(place.height, place.width * 1.5), accuracy: 0.5)
        }
        // A webtoon strip fills an upright phone's width and runs down past the screen.
        let strip = CGSize(width: 800, height: 12000)
        XCTAssertEqual(ReaderLongPage.axis(image: strip, viewport: phone), .vertical)
        func same(_ size: CGSize, _ expected: CGSize, _ message: String = "", line: UInt = #line) {
            XCTAssertEqual(size.width, expected.width, accuracy: 0.01, message, line: line)
            XCTAssertEqual(size.height, expected.height, accuracy: 0.01, message, line: line)
        }
        same(ReaderLongPage.size(image: strip, viewport: phone, axis: .vertical), CGSize(width: 440, height: 6600))
        // On an iPad or Mac window on its side the shown part is no wider than it is tall.
        XCTAssertEqual(ReaderLongPage.size(image: strip, viewport: iPadSide, axis: ReaderLongPage.axis(image: strip, viewport: iPadSide)).width, 1032, accuracy: 0.01)
        // A strip only a little longer than the phone stays fitted there; an upright iPad, wider for its height, scrolls it.
        let chunk = CGSize(width: 720, height: 2000)
        XCTAssertNil(ReaderLongPage.axis(image: chunk, viewport: phone))
        XCTAssertEqual(ReaderLongPage.axis(image: chunk, viewport: iPad), .vertical)
        // A panorama on an upright phone is shown about a page's shape tall and pans sideways.
        let panorama = CGSize(width: 3000, height: 1000)
        XCTAssertEqual(ReaderLongPage.axis(image: panorama, viewport: phone), .horizontal)
        same(ReaderLongPage.size(image: panorama, viewport: phone, axis: .horizontal), CGSize(width: 1980, height: 660))
        XCTAssertEqual(ReaderLongPage.axis(image: panorama, viewport: iPad), .horizontal)
        XCTAssertEqual(ReaderLongPage.size(image: panorama, viewport: iPad, axis: .horizontal).height, 1376, accuracy: 0.01, "Filling an upright iPad's height")
        // On a phone on its side the same panorama fits well enough whole.
        XCTAssertNil(ReaderLongPage.axis(image: panorama, viewport: phoneSide))
        XCTAssertNil(ReaderLongPage.axis(image: .zero, viewport: phone))
        XCTAssertNil(ReaderLongPage.axis(image: strip, viewport: .zero))
    }

    func testDraggingPastALongPagesEndIsLeftToThePagerAndStepsTurnAtTheEnd() {
        let range: ClosedRange<CGFloat> = 0...1000
        // Along the page: it moves while there is more that way.
        XCTAssertTrue(ReaderLongPage.pansWithin(axis: .vertical, movement: CGPoint(x: 0, y: -20), offset: 0, range: range), "Up at the top reads on")
        XCTAssertFalse(ReaderLongPage.pansWithin(axis: .vertical, movement: CGPoint(x: 0, y: 20), offset: 0, range: range), "Down at the top closes the viewer or goes back")
        XCTAssertTrue(ReaderLongPage.pansWithin(axis: .vertical, movement: CGPoint(x: 2, y: 20), offset: 500, range: range))
        XCTAssertFalse(ReaderLongPage.pansWithin(axis: .vertical, movement: CGPoint(x: 0, y: -20), offset: 1000, range: range), "Up at the bottom turns the page")
        // Across the page the pager always has it.
        XCTAssertFalse(ReaderLongPage.pansWithin(axis: .vertical, movement: CGPoint(x: -30, y: 5), offset: 500, range: range))
        XCTAssertFalse(ReaderLongPage.pansWithin(axis: .horizontal, movement: CGPoint(x: -20, y: 0), offset: 1000, range: range), "Left at the right end turns")
        XCTAssertTrue(ReaderLongPage.pansWithin(axis: .horizontal, movement: CGPoint(x: 20, y: 0), offset: 1000, range: range))
        XCTAssertFalse(ReaderLongPage.pansWithin(axis: .horizontal, movement: CGPoint(x: 0, y: 40), offset: 500, range: range))

        // A step is most of a screen; at the end it is nil, and the page turns.
        XCTAssertEqual(ReaderLongPage.step(1, axis: .vertical, rtl: false, offset: 0, range: range, length: 800), 680)
        XCTAssertEqual(ReaderLongPage.step(1, axis: .vertical, rtl: false, offset: 680, range: range, length: 800), 1000)
        XCTAssertNil(ReaderLongPage.step(1, axis: .vertical, rtl: false, offset: 1000, range: range, length: 800))
        XCTAssertNil(ReaderLongPage.step(-1, axis: .vertical, rtl: false, offset: 0, range: range, length: 800))
        XCTAssertEqual(ReaderLongPage.step(-1, axis: .vertical, rtl: true, offset: 1000, range: range, length: 800), 320, "Up a tall page whatever the reading direction")
        // Read right to left, a wide page starts at its right end and reads leftwards.
        XCTAssertEqual(ReaderLongPage.start(axis: .horizontal, rtl: true, atEnd: false, range: range), 1000)
        XCTAssertEqual(ReaderLongPage.step(1, axis: .horizontal, rtl: true, offset: 1000, range: range, length: 400), 660)
        XCTAssertNil(ReaderLongPage.step(1, axis: .horizontal, rtl: true, offset: 0, range: range, length: 400))
        XCTAssertEqual(ReaderLongPage.start(axis: .horizontal, rtl: false, atEnd: false, range: range), 0)
        // Reached going back, a page opens at its end.
        XCTAssertEqual(ReaderLongPage.start(axis: .vertical, rtl: false, atEnd: true, range: range), 1000)
        XCTAssertEqual(ReaderLongPage.start(axis: .horizontal, rtl: true, atEnd: true, range: range), 0)
    }

    @MainActor func testLongPageScrollsWithItsTranslationAndStepsBeforeTheSpreadTurns() {
        let steps = ReaderPageSteps()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        let view = PageScrollView()
        view.frame = window.bounds
        window.addSubview(view)
        view.setLongPage(ReaderLongPageContext(index: 4, rtl: false, arrivesAtEnd: { false }, steps: steps))
        view.update(image: UIGraphicsImageRenderer(size: CGSize(width: 100, height: 1000)).image { _ in }, contentID: "long")
        view.setTranslation([ReaderTextRegion(text: "Down here", bounds: CGRect(x: 0.1, y: 0.05, width: 0.5, height: 0.02))])
        view.layoutIfNeeded()
        XCTAssertEqual(view.longAxis, .vertical)
        XCTAssertEqual(view.contentSize.width, 400, accuracy: 0.01, "Filling the width")
        XCTAssertEqual(view.contentSize.height, 4000, accuracy: 0.01)
        XCTAssertEqual(view.contentOffset, .zero, "Opening at its top")
        // The label is drawn in the page's coordinates, so it moves with the page.
        let label = view.imageView.subviews.compactMap { $0 as? UILabel }.first { $0.accessibilityIdentifier == "reader.translation.text.0" }
        XCTAssertEqual(label?.frame.minY ?? 0, 4000 * 0.93 - 3, accuracy: 1, "Its box, padded by 3 points")
        let onScreen = { label.map { window.convert($0.frame, from: view.imageView).minY } ?? 0 }
        let before = onScreen()
        view.contentOffset = CGPoint(x: 0, y: 3000)
        XCTAssertEqual(onScreen(), before - 3000, accuracy: 1)

        // A step on moves within the page while it has more; at the end the spread turns instead.
        XCTAssertFalse(steps.step(1, spread: 2, count: 2), "Not the spread on screen")
        view.contentOffset = CGPoint(x: 0, y: 3200)
        XCTAssertFalse(steps.step(1, spread: 4, count: 1), "At its end")
        XCTAssertTrue(steps.step(-1, spread: 4, count: 1), "Back up the page")
        view.setContentOffset(CGPoint(x: 0, y: 1000), animated: false)
        XCTAssertTrue(steps.step(1, spread: 4, count: 2))

        // Reached going back, it opens at its end; a page that is not long stays fitted and steps nowhere.
        let back = PageScrollView()
        back.frame = window.bounds
        window.addSubview(back)
        back.setLongPage(ReaderLongPageContext(index: 3, rtl: false, arrivesAtEnd: { true }, steps: steps))
        back.update(image: UIGraphicsImageRenderer(size: CGSize(width: 100, height: 1000)).image { _ in }, contentID: "back")
        back.layoutIfNeeded()
        XCTAssertEqual(back.contentOffset.y, 3200, accuracy: 0.5)
        let ordinary = PageScrollView()
        ordinary.frame = window.bounds
        window.addSubview(ordinary)
        ordinary.setLongPage(ReaderLongPageContext(index: 6, rtl: false, arrivesAtEnd: { false }, steps: steps))
        ordinary.update(image: UIGraphicsImageRenderer(size: CGSize(width: 800, height: 1200)).image { _ in }, contentID: "page")
        ordinary.layoutIfNeeded()
        XCTAssertNil(ordinary.longAxis)
        XCTAssertFalse(ordinary.panGestureRecognizer.isEnabled, "An ordinary page leaves swipes to the pager")
        XCTAssertFalse(steps.step(1, spread: 6, count: 1))
        // Without the paged modes' context (Continuous Scroll, translation canvases) a long page stays fitted.
        let fitted = PageScrollView()
        fitted.frame = window.bounds
        fitted.update(image: UIGraphicsImageRenderer(size: CGSize(width: 100, height: 1000)).image { _ in })
        fitted.layoutIfNeeded()
        XCTAssertNil(fitted.longAxis)
        XCTAssertEqual(fitted.contentSize.height, 800, accuracy: 0.5)
    }

    func testTranslationJoinsTheLinesOfOneBalloonAndKeepsNeighboursApart() {
        // Vision's origin is at the bottom left; three close lines and one balloon beside them.
        let lines = [
            ReaderTextRegion(text: "We should go", bounds: CGRect(x: 0.10, y: 0.80, width: 0.20, height: 0.03)),
            ReaderTextRegion(text: "before it rains", bounds: CGRect(x: 0.11, y: 0.765, width: 0.19, height: 0.03)),
            ReaderTextRegion(text: "again.", bounds: CGRect(x: 0.14, y: 0.73, width: 0.10, height: 0.03)),
            ReaderTextRegion(text: "Who are you?", bounds: CGRect(x: 0.60, y: 0.80, width: 0.20, height: 0.03)),
        ]
        let balloons = ReaderBalloonGrouping.balloons(lines)
        XCTAssertEqual(balloons.count, 2)
        let first = balloons.first { $0.text.hasPrefix("We") }
        XCTAssertEqual(first?.text, "We should go before it rains again.")
        XCTAssertEqual(first?.lines, 3)
        XCTAssertEqual(balloons.first { $0.text.hasPrefix("Who") }?.lines, 1)
    }

    func testWorkLanguageTagsBecomeRecognitionLanguages() {
        XCTAssertEqual(ReaderSourceLanguage.recognitionLanguages(for: "japanese"), ["ja-JP"])
        XCTAssertEqual(ReaderSourceLanguage.recognitionLanguages(for: "Korean"), ["ko-KR"])
        XCTAssertEqual(ReaderSourceLanguage.recognitionLanguages(for: "chinese"), ["zh-Hans", "zh-Hant"])
        XCTAssertEqual(ReaderSourceLanguage.recognitionLanguages(for: "ja"), ["ja-JP"], "A language code works as well as a name")
        XCTAssertNil(ReaderSourceLanguage.recognitionLanguages(for: "translated"), "Unknown tags fall back to detection")
        XCTAssertNil(ReaderSourceLanguage.recognitionLanguages(for: nil))
        XCTAssertEqual(ReaderSourceLanguage.code(for: "japanese"), "ja")
        XCTAssertTrue(ReaderSourceLanguage.writesVertically("japanese"))
        XCTAssertTrue(ReaderSourceLanguage.writesVertically("chinese"))
        XCTAssertFalse(ReaderSourceLanguage.writesVertically("korean"))
    }

    func testKnownLanguageJoinsVerticalColumnsRightToLeft() {
        // Vision's origin is at the bottom left; two columns of one balloon, the right one first.
        let columns = [
            ReaderTextRegion(text: "傘を", bounds: CGRect(x: 0.50, y: 0.60, width: 0.04, height: 0.12)),
            ReaderTextRegion(text: "明日は雨", bounds: CGRect(x: 0.555, y: 0.56, width: 0.04, height: 0.16)),
            ReaderTextRegion(text: "誰？", bounds: CGRect(x: 0.15, y: 0.60, width: 0.04, height: 0.08)),
        ]
        let balloons = ReaderBalloonGrouping.balloons(columns, language: "ja")
        XCTAssertEqual(balloons.count, 2)
        let first = balloons.first { $0.text.hasPrefix("明日") }
        XCTAssertEqual(first?.text, "明日は雨傘を")
        XCTAssertEqual(first?.vertical, true)
        XCTAssertEqual(first?.lines, 2)
        XCTAssertEqual(balloons.first { $0.text == "誰？" }?.vertical, true, "A lone column keeps its direction")
    }

    func testVerticalProbeCountsCharactersRatherThanOrder() {
        XCTAssertTrue(ReaderVerticalTextSupport.reads("傘を持ってきた\n今日は雨だって", expected: "今日は雨だって傘を持ってきた"))
        XCTAssertTrue(ReaderVerticalTextSupport.reads("今日は雨だつて。傘を持つてきた", expected: "今日は雨だって傘を持ってきた"), "A few misread kana still pass")
        XCTAssertFalse(ReaderVerticalTextSupport.reads("今\n日", expected: "今日は雨だって傘を持ってきた"))
        XCTAssertFalse(ReaderVerticalTextSupport.reads("", expected: "今日は雨だって"))
    }

    /// Real text recognition on a vertical sample, the way comic balloons are set.
    func testVerticalJapaneseIsReadWhereTheSystemCanAndRememberedPerSystem() async throws {
        guard #available(iOS 18.0, *) else { throw XCTSkip("Text recognition needs iOS 18") }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "vertical-probe-\(UUID().uuidString)"))
        let support = ReaderVerticalTextSupport(defaults: defaults, system: "test")
        let supported = await support.isSupported()
        XCTAssertEqual(defaults.object(forKey: "reader.verticalTextRecognition.test") as? Bool, supported, "The result is kept for this system")
        if #available(iOS 27.0, *) { XCTAssertTrue(supported, "iOS 27 reads vertical Japanese") }
        guard supported else { return }
        let image = try XCTUnwrap(ReaderVerticalTextSupport.sampleImage())
        let lines = try await ReaderTextRecognizer.recognize(image, languages: ["ja-JP"])
        let balloons = ReaderBalloonGrouping.balloons(lines, language: "ja")
        XCTAssertEqual(balloons.count, 1, "Both columns are one balloon")
        XCTAssertEqual(balloons.first?.vertical, true)
        XCTAssertTrue(ReaderVerticalTextSupport.reads(balloons.first?.text ?? "", expected: ReaderVerticalTextSupport.sample.joined()))
        XCTAssertTrue(balloons.first?.text.hasPrefix("今日") == true, "Columns read right to left")
    }

    @MainActor func testVerticalWorksUseLiveTextWhereTheSystemCannotReadThem() {
        XCTAssertTrue(ReaderTranslationView.usesTextSession(target: "ko", isMac: false, verticalSource: true, readsVerticalText: true))
        XCTAssertFalse(ReaderTranslationView.usesTextSession(target: "ko", isMac: false, verticalSource: true, readsVerticalText: false))
        XCTAssertTrue(ReaderTranslationView.usesTextSession(target: "ko", isMac: false, verticalSource: false, readsVerticalText: false))
        XCTAssertTrue(ReaderTranslationView.usesTextSession(target: "ko", isMac: true, verticalSource: true, readsVerticalText: false), "The Mac has no Live Text interface")
    }

    func testModelRepliesMustBeInTheTargetLanguage() {
        let sources = ["ちょっと待って！まだ話は終わってないよ", "あの人、本当に先輩なの？"]
        func received(_ texts: [String], target: String) -> [Int: String] {
            let page = ReaderImprovedTranslation(entries: texts.enumerated().map { ($0.offset + 1, $0.element) }, terms: [])
            return page.accepted(for: sources, target: target)
        }

        XCTAssertEqual(received(["잠깐만! 아직 얘기 안 끝났어", "저 사람, 정말 선배야?"], target: "ko").count, 2)
        XCTAssertTrue(received(sources, target: "ko").isEmpty)
        XCTAssertTrue(received(["Wait! We're not done talking yet", "Is that person really your senior?"], target: "ko").isEmpty)
        XCTAssertEqual(received(["Wait! We're not done talking yet", "Is that person really your senior?"], target: "en-US").count, 2)
        XCTAssertTrue(received(["Wait", "Okay"], target: "ko").isEmpty)
    }

    func testZoomedReadingPlacesItsTextOnThePageAndDropsTextCutByTheScreen() {
        let area = CGRect(x: 0.5, y: 0.25, width: 0.25, height: 0.5)
        // Vision's origin is at the bottom left of the crop; the second region touches the crop's left edge.
        let read = [ReaderTextRegion(text: "小さい", bounds: CGRect(x: 0.2, y: 0.5, width: 0.4, height: 0.2)),
                    ReaderTextRegion(text: "切れ", bounds: CGRect(x: 0.0, y: 0.1, width: 0.2, height: 0.1))]
        let placed = ReaderTranslationCrop.place(read, readIn: area)
        XCTAssertEqual(placed.map(\.text), ["小さい"])
        let bounds = placed[0].bounds
        XCTAssertEqual(bounds.minX, 0.55, accuracy: 0.0001)
        XCTAssertEqual(bounds.minY, 0.5, accuracy: 0.0001, "1 − 0.75 + 0.5 × 0.5 in page coordinates")
        XCTAssertEqual(bounds.width, 0.1, accuracy: 0.0001)
        XCTAssertEqual(bounds.height, 0.1, accuracy: 0.0001)
        XCTAssertEqual(ReaderTranslationCrop.place(read, readIn: CGRect(x: 0, y: 0.25, width: 0.25, height: 0.5)).count, 2,
                       "Text at the page's own edge is whole")
    }

    func testTranslationBatchRejectsEarlierPagesAndWrongSourceText() throws {
        guard #available(iOS 18, *) else { throw XCTSkip("Requires Apple Translation") }
        let earlier = ReaderTranslationBatch(sources: ["Earlier line"])
        let current = ReaderTranslationBatch(sources: ["Same index, new page", "Second balloon"])
        func reply(_ batch: ReaderTranslationBatch, _ index: Int, _ source: String, _ translation: String) -> TranslationSession.Response {
            .init(sourceLanguage: Locale.Language(identifier: "en"), targetLanguage: Locale.Language(identifier: "ko"),
                  sourceText: source, targetText: translation, clientIdentifier: batch.requests[index].clientIdentifier)
        }
        let old = reply(earlier, 0, "Earlier line", "이전 페이지")
        let wrongSource = reply(current, 0, "Earlier line", "이전 페이지")
        let second = reply(current, 1, "Second balloon", "두 번째 말풍선")
        XCTAssertTrue(current.match([old, wrongSource]).isEmpty)
        XCTAssertEqual(current.match([second, old, wrongSource]), [1: "두 번째 말풍선"])
    }

    @MainActor func testRetryTranslationOnlyReloadsTheCurrentPage() async throws {
        guard #available(iOS 18, *) else { throw XCTSkip("Requires Vision OCR") }
        let session = ReaderTranslationSession()
        session.toggle()
        defer { session.stop() }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 250)).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 250))
        }
        var loaded: [String] = []
        let earlier = ReaderTranslationJob(index: 7, key: "page 8") { loaded.append("page 8"); return image }
        let current = ReaderTranslationJob(index: 10, key: "page 11") { loaded.append("page 11"); return image }
        func waitForPages() async throws {
            for _ in 0..<100 {
                if session.balloons(for: earlier.key) != nil, session.balloons(for: current.key) != nil { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTFail("The visible pages did not finish OCR")
        }

        session.follow([earlier, current], language: "ja", visibleCount: 2)
        try await waitForPages()
        XCTAssertNil(session.message, "Automatic translation is quiet on a page without dialogue")
        session.follow([current, earlier], language: "ja", retryCurrent: true)
        try await waitForPages()

        XCTAssertEqual(loaded, ["page 8", "page 11", "page 11"])
        XCTAssertEqual(session.message, L10n.text("No text to translate was found in this area."))
    }

    @MainActor func testScrollTranslationDoesNotLoadOffscreenPages() async throws {
        guard #available(iOS 18, *) else { throw XCTSkip("Requires Vision OCR") }
        let session = ReaderTranslationSession()
        session.toggle()
        defer { session.stop() }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 250)).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 250))
        }
        var loaded: [String] = []
        let first = ReaderTranslationJob(index: 0, key: "first") { loaded.append("first"); return image }
        let next = ReaderTranslationJob(index: 1, key: "next") { loaded.append("next"); return image }

        session.follow([first, next], language: "ja")
        for _ in 0..<200 {
            if session.balloons(for: first.key) != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(loaded, ["first"])
        XCTAssertNotNil(session.balloons(for: first.key))
        XCTAssertNil(session.balloons(for: next.key))

        session.follow([next], language: "ja")
        for _ in 0..<200 {
            if session.balloons(for: next.key) != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(loaded, ["first", "next"])
        XCTAssertNotNil(session.balloons(for: next.key))
    }

    func testViewportRetryKeepsOutsideOverlaysAndRemapsTheCroppedReading() {
        let area = ReaderTranslationCrop.visibleArea(frame: CGRect(x: -120, y: -100, width: 400, height: 600),
                                                      imageRatio: 1.5, viewport: CGRect(x: 0, y: 0, width: 200, height: 300))
        XCTAssertEqual(area, CGRect(x: 0.3, y: 1.0 / 6, width: 0.5, height: 0.5))
        let oldIn = ReaderTextRegion(text: "old inside", bounds: CGRect(x: 0.4, y: 0.45, width: 0.1, height: 0.1))
        let oldOut = ReaderTextRegion(text: "old outside", bounds: CGRect(x: 0.03, y: 0.02, width: 0.1, height: 0.1))
        let new = ReaderTextRegion(text: "new", bounds: CGRect(x: 0.2, y: 0.2, width: 0.2, height: 0.2))
        let placed = ReaderTranslationCrop.place([new], readIn: area)
        let result = ReaderTranslationCrop.replacing([oldIn, oldOut], with: placed, in: area)
        XCTAssertEqual(result.map(\.text), ["old outside", "new"])
        XCTAssertEqual(result[1].bounds.minX, 0.4, accuracy: 0.0001)
        XCTAssertEqual(result[1].bounds.minY, 1 - area.maxY + 0.1, accuracy: 0.0001)
        XCTAssertNil(ReaderTranslationCrop.partialArea(ReaderTranslationCrop.fullPage))
    }

    @MainActor func testContinuousTranslationPreparesOnlyOnePageBeyondTheViewport() async throws {
        guard #available(iOS 18, *) else { throw XCTSkip("Requires Vision OCR") }
        let session = ReaderTranslationSession()
        session.toggle()
        defer { session.stop() }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 250)).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 250))
        }
        var loaded: [Int] = []
        let jobs = (0..<3).map { index in
            ReaderTranslationJob(index: index, key: String(index)) { loaded.append(index); return image }
        }
        session.follow(jobs, language: "ja", prepareNext: true)
        for _ in 0..<200 {
            if session.balloons(for: "1") != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(loaded, [0, 1])
        XCTAssertNil(session.balloons(for: "2"))
    }

    func testScreenAreaRendersThePageWithBlackAroundIt() throws {
        let page = try XCTUnwrap(CGContext(data: nil, width: 10, height: 20, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                           bitmapInfo: CGImageAlphaInfo.none.rawValue))
        page.setFillColor(gray: 1, alpha: 1); page.fill(CGRect(x: 0, y: 0, width: 10, height: 20))
        let image = try XCTUnwrap(ReaderTranslationCrop.render(try XCTUnwrap(page.makeImage()), area: CGRect(x: -0.5, y: 0, width: 2, height: 1)))
        XCTAssertEqual(image.width, 20); XCTAssertEqual(image.height, 20)
        let pixels = try XCTUnwrap(image.dataProvider?.data as Data?)
        func brightness(x: Int, y: Int) -> UInt8 { pixels[y * image.bytesPerRow + x * image.bitsPerPixel / 8] }
        XCTAssertEqual(brightness(x: 2, y: 10), 0, "Beside the page is black")
        XCTAssertEqual(brightness(x: 10, y: 10), 255, "The page keeps its pixels")
        XCTAssertEqual(brightness(x: 17, y: 10), 0)
    }

    func testAITranslationStyleKeepsTextReadableAndOpacityInRange() {
        let plain = ReaderTranslationStyle()
        XCTAssertEqual(plain.cssFill, "rgba(255,255,255,1.0)")
        XCTAssertEqual(plain.textColor, .black)
        let dark = ReaderTranslationStyle(background: "black", opacity: 0.1)
        XCTAssertEqual(dark.opacity, ReaderTranslationStyle.opacityRange.lowerBound, "Too clear to read is raised to the lowest allowed")
        XCTAssertEqual(dark.textColor, .white, "Text turns white on black")
        XCTAssertEqual(dark.cssText, "#fff")
        XCTAssertEqual(ReaderTranslationStyle(background: "unknown", opacity: 2).background, .white)
        XCTAssertEqual(ReaderTranslationStyle(background: "unknown", opacity: 2).opacity, 1)
    }

    func testPreferredLanguageFollowsTheSystemAmongWorkLanguages() {
        XCTAssertEqual(PreferredWorkLanguage.systemLanguage("ko-KR"), "korean")
        XCTAssertEqual(PreferredWorkLanguage.systemLanguage("ja"), "japanese")
        XCTAssertEqual(PreferredWorkLanguage.systemLanguage("en-US"), "english")
        XCTAssertEqual(PreferredWorkLanguage.systemLanguage("fr-FR"), "english", "Other system languages fall back to English")
    }

    @MainActor func testLiveTextButtonsStayAtTheScreenCorners() {
        let screen = CGRect(x: 12, y: 70, width: 378, height: 758)
        let zoomed = LiveTextCanvasView.pinnedInsets(content: CGRect(x: -200, y: -300, width: 900, height: 1600), screen: screen)
        XCTAssertEqual(zoomed, UIEdgeInsets(top: 370, left: 212, bottom: 472, right: 310), "Buttons sit at the screen's corners however far the page reaches")
        let moved = LiveTextCanvasView.pinnedInsets(content: CGRect(x: 30, y: 0, width: 402, height: 700), screen: screen)
        XCTAssertEqual(moved.left, 12, "VisionKit hides buttons at negative insets, so they keep just inside the content")
        XCTAssertEqual(moved.bottom, 12)
    }

    @MainActor func testAITranslationIsTheDefaultUntilTheStandardOneIsChosen() {
        let defaults = ReaderPreferences.defaults, key = ReaderPreferences.continuousTranslationKey
        let previous = defaults.object(forKey: key)
        defer { if let previous { defaults.set(previous, forKey: key) } else { defaults.removeObject(forKey: key) } }
        defaults.removeObject(forKey: key)
        XCTAssertTrue(ReaderPreferences.continuousTranslation, "Translate starts AI translation unless a reader chose otherwise")
        ReaderPreferences.continuousTranslation = false
        XCTAssertFalse(ReaderPreferences.continuousTranslation, "Choosing the standard translation is remembered")
        if ReaderTranslationSession.isSupported {
            XCTAssertEqual(ReaderTranslationMode.available, [.ai, .standard, .off])
        } else {
            XCTAssertEqual(ReaderTranslationMode.available, [.standard, .off])
        }
    }

    @MainActor func testAITranslationWaitsForTheModelAndKeepsItsModeAfterNoResult() async throws {
        guard #available(iOS 18, *) else { throw XCTSkip("Requires Vision OCR") }
        let defaults = ReaderPreferences.defaults, key = "reader.translationLanguage"
        let previous = defaults.object(forKey: key)
        defaults.set("ko", forKey: key)
        defer { if let previous { defaults.set(previous, forKey: key) } else { defaults.removeObject(forKey: key) } }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 160)).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 160))
            ("今日はいい天気です。" as NSString).draw(at: CGPoint(x: 25, y: 56), withAttributes: [
                .font: UIFont.systemFont(ofSize: 28), .foregroundColor: UIColor.black,
            ])
        }
        let started = expectation(description: "The model request starts")
        let (replies, reply) = AsyncStream<String>.makeStream()
        defer { reply.finish() }
        var requests: [[String]] = []
        let session = ReaderTranslationSession(model: { sources, target, _ in
            requests.append(sources)
            XCTAssertEqual(target, "ko")
            switch requests.count {
            case 1:
                started.fulfill()
                guard let text = await replies.first(where: { _ in true }) else { return nil }
                return ReaderImprovedTranslation(entries: [(1, text)], terms: [])
            case 2: return nil
            case 4: throw ReaderModelTranslationError.blocked
            default: return ReaderImprovedTranslation(entries: [(1, "오늘 날씨가 좋습니다.")], terms: [])
            }
        })
        session.toggle()
        defer { session.stop() }
        let first = ReaderTranslationJob(index: 0, key: "page 1") { image }
        let second = ReaderTranslationJob(index: 1, key: "page 2") { image }
        func waitUntil(_ predicate: () -> Bool) async throws {
            for _ in 0..<100 {
                if predicate() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTFail("Timed out waiting for the reader state")
        }

        // The catalog tags the edition Korean, but this page contains Japanese dialogue.
        session.follow([first], language: "korean")
        await fulfillment(of: [started], timeout: 5)
        XCTAssertTrue(session.isWorking(on: first.key))
        XCTAssertNil(session.balloons(for: first.key))
        XCTAssertNil(session.message)

        reply.yield("오늘은 날씨가 좋네요.")
        try await waitUntil { session.balloons(for: first.key) != nil }
        XCTAssertEqual(session.balloons(for: first.key)?.map(\.text), ["오늘은 날씨가 좋네요."])

        session.follow([second], language: "ja")
        try await waitUntil { session.message != nil }
        XCTAssertTrue(session.isOn)
        XCTAssertEqual(session.message, ReaderModelTranslationError.invalidResult.localizedDescription)
        XCTAssertNil(session.balloons(for: second.key))
        XCTAssertFalse(session.isWorking(on: second.key))

        session.follow([second], language: "ja")
        XCTAssertFalse(session.isWorking(on: second.key))
        XCTAssertEqual(requests.count, 2)

        session.follow([second], language: "ja", retryCurrent: true)
        try await waitUntil { session.balloons(for: second.key) != nil }
        XCTAssertNil(session.message)
        XCTAssertEqual(session.balloons(for: second.key)?.map(\.text), ["오늘 날씨가 좋습니다."])
        XCTAssertEqual(requests.count, 3)

        let third = ReaderTranslationJob(index: 2, key: "page 3") { image }
        session.follow([third], language: "ja")
        try await waitUntil { session.message != nil }
        XCTAssertEqual(session.message, ReaderModelTranslationError.blocked.localizedDescription)
        XCTAssertTrue(session.isOn)
        XCTAssertNil(session.balloons(for: third.key))
        XCTAssertEqual(requests.count, 4)
    }

    /// The page on screen shows its translation on the way (translation-skeleton.md): the balloons that went to the
    /// translator wait in place until it answers, then give way to the translation. A page off screen keeps its steps to
    /// itself and shows them once it is on screen.
    @MainActor func testAITranslationShowsItsStepsOnlyOnThePageOnScreen() async throws {
        guard #available(iOS 18, *) else { throw XCTSkip("Requires Vision OCR") }
        let defaults = ReaderPreferences.defaults, key = "reader.translationLanguage"
        let previous = defaults.object(forKey: key)
        defaults.set("ko", forKey: key)
        defer { if let previous { defaults.set(previous, forKey: key) } else { defaults.removeObject(forKey: key) } }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 160)).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 160))
            ("今日はいい天気です。" as NSString).draw(at: CGPoint(x: 25, y: 56), withAttributes: [
                .font: UIFont.systemFont(ofSize: 28), .foregroundColor: UIColor.black,
            ])
        }
        let started = expectation(description: "The model request starts")
        let (replies, reply) = AsyncStream<String>.makeStream()
        defer { reply.finish() }
        let session = ReaderTranslationSession(model: { _, _, _ in
            started.fulfill()
            guard let text = await replies.first(where: { _ in true }) else { return nil }
            return ReaderImprovedTranslation(entries: [(1, text)], terms: [])
        })
        session.toggle()
        defer { session.stop() }
        let page = ReaderTranslationJob(index: 0, key: "page 1") { image }
        let next = ReaderTranslationJob(index: 1, key: "page 2") { image }
        func waitUntil(_ predicate: () -> Bool) async throws {
            for _ in 0..<150 {
                if predicate() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTFail("Timed out waiting for the reader state")
        }

        session.follow([page], language: "ja")
        await fulfillment(of: [started], timeout: 5)
        let waiting = try XCTUnwrap(session.progress(for: page.key))
        XCTAssertTrue(waiting.translating, "The lines went to the translator")
        XCTAssertFalse(waiting.read.isEmpty)
        XCTAssertTrue(waiting.read.allSatisfy { $0.text.contains("天気") || $0.text.contains("今日") }, "What waits is what was read")
        XCTAssertNil(session.balloons(for: page.key))

        // Turning to the next page: the page being translated is finished, its steps no longer drawn.
        session.follow([next, page], language: "ja", visibleCount: 1)
        XCTAssertTrue(session.isWorking(on: page.key))
        XCTAssertNil(session.progress(for: page.key), "A page off screen draws nothing")
        // Back again: it shows where it is at once.
        session.follow([page], language: "ja")
        XCTAssertEqual(session.progress(for: page.key)?.translating, true)

        reply.yield("오늘은 날씨가 좋네요.")
        try await waitUntil { session.balloons(for: page.key) != nil }
        XCTAssertNil(session.progress(for: page.key), "The translation takes the steps' place")
        XCTAssertEqual(session.balloons(for: page.key)?.map(\.text), ["오늘은 날씨가 좋네요."])
        session.stop()
        XCTAssertNil(session.progress(for: page.key))
    }

    /// Lines standing in for a translation sit inside the balloon's label, centred, no taller than the lettering.
    func testSkeletonLinesFitTheLabelAndFollowTheLettering() {
        let tall = CGRect(x: 100, y: 50, width: 40, height: 200)
        let lines = TranslationSkeletonView.lines(in: tall, characterHeight: 18)
        XCTAssertFalse(lines.isEmpty)
        XCTAssertLessThanOrEqual(lines.count, 5)
        for line in lines {
            XCTAssertTrue(tall.insetBy(dx: -0.5, dy: -0.5).contains(line), "\(line) inside \(tall)")
            XCTAssertLessThanOrEqual(line.height, 18 * 0.55 + 0.01)
            XCTAssertEqual(line.midX, tall.midX, accuracy: 0.5)
        }
        let top = lines.first!.minY - tall.minY, bottom = tall.maxY - lines.last!.maxY
        XCTAssertEqual(top, bottom, accuracy: 1, "Centred like set text")
        XCTAssertLessThan(lines.last!.width, lines.first!.width, "The last line runs short")
        XCTAssertEqual(TranslationSkeletonView.lines(in: CGRect(x: 0, y: 0, width: 120, height: 14), characterHeight: nil).count, 1)
        XCTAssertTrue(TranslationSkeletonView.lines(in: CGRect(x: 0, y: 0, width: 1, height: 1), characterHeight: nil).isEmpty)
    }

    /// Blocks keep their glow until the lines go out; then only the balloons being translated keep it, and the
    /// skeleton goes once the translation is set over it.
    @MainActor func testSkeletonKeepsTheGlowOnlyOnBalloonsBeingTranslated() throws {
        let view = TranslatedPageView(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        let image = UIGraphicsImageRenderer(size: CGSize(width: 800, height: 1200)).image { _ in }
        view.configure(image, regions: [])
        view.layoutIfNeeded()
        let scroll = try XCTUnwrap(view.subviews.compactMap { $0 as? PageScrollView }.first)
        scroll.layoutIfNeeded()
        let speech = CGRect(x: 0.1, y: 0.6, width: 0.2, height: 0.3), effect = CGRect(x: 0.6, y: 0.2, width: 0.1, height: 0.1)
        var progress = ReaderTranslationProgress(blocks: [speech, effect])
        scroll.setTranslationProgress(progress, style: ReaderTranslationStyle())
        let skeleton = try XCTUnwrap(scroll.imageView.subviews.compactMap { $0 as? TranslationSkeletonView }.first)
        skeleton.layoutIfNeeded()
        XCTAssertTrue(skeleton.isShowing)
        let glows = skeleton.layer.sublayers?.count ?? 0
        XCTAssertEqual(glows, 2, "One glow per block")

        progress.read = [ReaderTextRegion(text: "今日", bounds: speech.insetBy(dx: 0.02, dy: 0.02))]
        progress.translating = true
        scroll.setTranslationProgress(progress, style: ReaderTranslationStyle())
        let fading = (skeleton.layer.sublayers ?? []).filter { $0.opacity == 0 }
        XCTAssertEqual(fading.count, 1, "The effect's glow lets go")

        scroll.setTranslation([ReaderTextRegion(text: "오늘", bounds: speech.insetBy(dx: 0.02, dy: 0.02))])
        XCTAssertNotNil(scroll.imageView.layer.sublayers?.lazy.compactMap { $0.animation(forKey: "reveal") }.first
            ?? scroll.imageView.subviews.lazy.compactMap { $0.layer.animation(forKey: "reveal") }.first,
            "The translation fades in over its skeleton")
        scroll.setTranslationProgress(nil, style: ReaderTranslationStyle())
        XCTAssertNotNil(skeleton.superview, "It fades before it goes")
    }

    /// Scrolling or zooming to the next page must not throw away the page being translated and read it again.
    @MainActor func testAITranslationFinishesTheNeighbouringPageInsteadOfStartingItAgain() async throws {
        guard #available(iOS 18, *) else { throw XCTSkip("Requires Vision OCR") }
        let defaults = ReaderPreferences.defaults, key = "reader.translationLanguage"
        let previous = defaults.object(forKey: key)
        defaults.set("ko", forKey: key)
        defer { if let previous { defaults.set(previous, forKey: key) } else { defaults.removeObject(forKey: key) } }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 160)).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 160))
            ("今日はいい天気です。" as NSString).draw(at: CGPoint(x: 25, y: 56), withAttributes: [
                .font: UIFont.systemFont(ofSize: 28), .foregroundColor: UIColor.black,
            ])
        }
        let started = expectation(description: "The first page reaches the model")
        let (replies, reply) = AsyncStream<Void>.makeStream()
        defer { reply.finish() }
        var requests = 0
        let session = ReaderTranslationSession(model: { _, _, _ in
            requests += 1
            if requests == 1 {
                started.fulfill()
                _ = await replies.first(where: { _ in true })
            }
            return ReaderImprovedTranslation(entries: [(1, "오늘 날씨가 좋습니다.")], terms: [])
        })
        session.toggle()
        defer { session.stop() }
        let first = ReaderTranslationJob(index: 0, key: "page 1") { image }
        let second = ReaderTranslationJob(index: 1, key: "page 2") { image }
        session.follow([first], language: "ja")
        await fulfillment(of: [started], timeout: 10)

        session.follow([second], language: "ja")
        session.follow([first, second], language: "ja", visibleCount: 2)
        XCTAssertTrue(session.isWorking(on: first.key), "The page in progress keeps going")
        reply.yield()
        for _ in 0..<300 where session.balloons(for: second.key) == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNotNil(session.balloons(for: first.key))
        XCTAssertNotNil(session.balloons(for: second.key))
        XCTAssertEqual(requests, 2, "Each page reaches the model once")
    }

    func testTranslatedPagesStayCachedAcrossReadersUpToTheLimit() {
        MainActor.assumeIsolated {
            let cache = ReaderTranslationCache(limit: 2)
            let balloon = [ReaderTextRegion(text: "안녕", bounds: CGRect(x: 0, y: 0, width: 0.5, height: 0.5))]
            cache.store(balloon, for: "a"); cache.store(balloon, for: "b")
            cache.store(balloon, for: "a")
            cache.store(balloon, for: "c")
            XCTAssertEqual(cache.value("a"), balloon, "A page stored again counts as recent")
            XCTAssertNil(cache.value("b"))
            cache.remove("a")
            XCTAssertNil(cache.value("a"))
        }
    }

    @MainActor func testAITranslationKeepsPartialResultsUntilManualRetry() async throws {
        guard #available(iOS 18, *) else { throw XCTSkip("Requires Vision OCR") }
        let defaults = ReaderPreferences.defaults, key = "reader.translationLanguage"
        let previous = defaults.object(forKey: key)
        defaults.set("ko", forKey: key)
        defer { if let previous { defaults.set(previous, forKey: key) } else { defaults.removeObject(forKey: key) } }
        let size = CGSize(width: 640, height: 720)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            for (index, line) in ["今日はいい天気です。", "窓を開けてもいいですか？", "あとで連絡します。"].enumerated() {
                (line as NSString).draw(at: CGPoint(x: 40, y: 65 + index * 220), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 28), .foregroundColor: UIColor.black,
                ])
            }
        }

        let primaryText = "첫 번째 번역"
        let recoveredTexts = ["두 번째 번역", "세 번째 번역"]
        var primaryInputs: [[String]] = []
        var canRecover = false
        let session = ReaderTranslationSession(model: { sources, target, _ in
            XCTAssertEqual(target, "ko")
            primaryInputs.append(sources)
            let entries = canRecover ? [(1, primaryText), (2, recoveredTexts[0]), (3, recoveredTexts[1])] : [(1, primaryText)]
            return ReaderImprovedTranslation(entries: entries, terms: [])
        })
        session.toggle()
        defer { session.stop() }
        let page = ReaderTranslationJob(index: 0, key: "partial page") { image }
        func waitForBalloons(on key: String) async throws -> [ReaderTextRegion] {
            for _ in 0..<200 {
                if let result = session.balloons(for: key) { return result }
                try await Task.sleep(for: .milliseconds(20))
            }
            return try XCTUnwrap(session.balloons(for: key))
        }

        session.follow([page], language: "ja")
        let partial = try await waitForBalloons(on: page.key)
        XCTAssertEqual(primaryInputs.map(\.count), [3])
        XCTAssertEqual(partial.map(\.text), [primaryText])
        XCTAssertNil(session.message, "A partly translated page shows what it has without a notice")
        session.follow([page], language: "ja")
        XCTAssertFalse(session.isWorking(on: page.key))
        XCTAssertEqual(primaryInputs.count, 1)

        canRecover = true
        session.follow([page], language: "ja", retryCurrent: true)
        let full = try await waitForBalloons(on: page.key)
        XCTAssertEqual(primaryInputs.map(\.count), [3, 3])
        XCTAssertEqual(full.map(\.text), [primaryText] + recoveredTexts)
        XCTAssertNil(session.message)
    }

    /// Runs the real on-device model: device validation only (`TEGNAL_LIVE_TESTS=1`).
    func testOnDeviceModelTranslatesAPageWithItsContext() async throws {
        guard ProcessInfo.processInfo.environment["TEGNAL_LIVE_TESTS"] == "1" else { throw XCTSkip("Device validation only") }
        #if canImport(FoundationModels)
        guard #available(iOS 26.0, *) else { throw XCTSkip("The on-device model needs iOS 26") }
        let model = SystemLanguageModel(guardrails: .permissiveContentTransformations)
        print("TEGNAL model availability:", model.availability, "korean:", model.supportsLocale(Locale(identifier: "ko")))
        guard model.isAvailable else { throw XCTSkip("Apple Intelligence is not available: \(model.availability)") }
        let lines = ["ユウカちゃん、遅いよ！", "ごめんごめん、電車が止まっちゃって…", "もう、ユウカちゃんはいつもそうなんだから。"]
        let started = Date()
        let translated = try await ReaderImprovedModelTranslator.translate(lines, target: "ko", terms: [])
        let accepted = translated.accepted(for: lines, target: "ko")
        let result = lines.indices.compactMap { accepted[$0] }
        print("TEGNAL model translation (\(String(format: "%.1f", Date().timeIntervalSince(started))) s):", result)
        XCTAssertEqual(result.count, lines.count)
        XCTAssertTrue(result.allSatisfy { $0.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) } }, "Each line is in Korean")
        XCTAssertTrue(result.joined().contains("유우카"), "The name is translated consistently on the page")
        #else
        throw XCTSkip("This SDK has no on-device model")
        #endif
    }

    func testModelRepliesKeepValidBalloonsFromPartialAndOutOfOrderResults() throws {
        #if canImport(FoundationModels)
        guard #available(iOS 26.0, *) else { throw XCTSkip("The on-device model needs iOS 26") }
        let sources = ["電車が来た", "春香さん、行こう", "雨は大丈夫？", "また明日"]
        let page = ReaderModelTranslator.parse("""
            Here you go:
            **2)** 하루카 씨, 가요.
            4：내일 봐요.
            1. 전철이 왔어.
            1. 전철이 왔어요.
            8. 다음 페이지
            TERM: 春香 → 하루카
            TERM: 電車 → 전철
            """)
        let accepted = page.accepted(for: sources, target: "ko")
        XCTAssertEqual(accepted, [1: "하루카 씨, 가요.", 3: "내일 봐요."])
        XCTAssertEqual(page.verifiedTerms(sources: sources, translations: accepted), [.init(source: "春香", translation: "하루카")])
        #else
        throw XCTSkip("This SDK has no on-device model")
        #endif
    }

    func testReaderGuideMatchesTheModesGestureSettingsWithoutChangingReadingProgress() throws {
        let suite = "reader-guide-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite)); defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(23, forKey: "reader_page_101")
        let paged = ReaderGuideConfiguration(booru: false, defaults: defaults)
        XCTAssertTrue(paged.tapNavigation); XCTAssertTrue(paged.informationSwipe)
        XCTAssertFalse(paged.continuous); XCTAssertFalse(paged.vertical)
        defaults.set("continuous", forKey: "reader.mode"); defaults.set(true, forKey: "reader.rtl")
        defaults.set(false, forKey: "reader.tapNavigation")
        let continuous = ReaderGuideConfiguration(booru: false, defaults: defaults)
        XCTAssertTrue(continuous.continuous); XCTAssertTrue(continuous.vertical); XCTAssertTrue(continuous.rtl)
        XCTAssertFalse(continuous.tapNavigation); XCTAssertFalse(continuous.informationSwipe)
        defaults.set(true, forKey: "reader.continuousPreviewSwipe")
        XCTAssertTrue(ReaderGuideConfiguration(booru: false, defaults: defaults).informationSwipe)
        let image = ReaderGuideConfiguration(booru: true, defaults: defaults)
        XCTAssertFalse(image.continuous); XCTAssertFalse(image.vertical); XCTAssertTrue(image.informationSwipe)
        XCTAssertEqual(defaults.integer(forKey: "reader_page_101"), 23)
        XCTAssertNil(defaults.object(forKey: "reader.helpHidden"), "Reading the guide configuration does not mark it completed")
    }

    func testReaderCoachAdvancesFromRealMenuAndFinishesWithoutReopening() {
        var session = ReaderGuideSession()
        XCTAssertNil(session.step); XCTAssertFalse(session.hasStarted)
        session.openedMenu(); XCTAssertNil(session.step)
        session.start(); XCTAssertEqual(session.step, .navigation)
        session.openedMenu(); XCTAssertEqual(session.step, .tools)
        session.openedMenu(); XCTAssertEqual(session.step, .tools)
        session.advance(); XCTAssertEqual(session.step, .exit)
        session.finish(); XCTAssertNil(session.step); XCTAssertTrue(session.hasStarted)
        session.openedMenu(); XCTAssertNil(session.step)
        session.start(); XCTAssertEqual(session.step, .navigation, "Settings can replay the overlay")
        session.advance(); session.advance(); session.advance(); XCTAssertNil(session.step)
    }

    func testMangaReturnFindsOnlyTheLastViewedVisibleWorkWithoutReloadingTheList() {
        var examined = 0
        let loaded = (1...200).lazy.map { examined += 1; return Int64($0) }
        XCTAssertNil(MangaViewerReturn.targetID(openedID: 10, viewedID: 10, availableIDs: loaded))
        XCTAssertNil(MangaViewerReturn.targetID(openedID: nil, viewedID: 10, availableIDs: loaded))
        XCTAssertEqual(examined, 0, "An unchanged work must preserve the exact scroll offset without scanning the list")
        XCTAssertEqual(MangaViewerReturn.targetID(openedID: 10, viewedID: 175, availableIDs: loaded), 175)
        XCTAssertEqual(examined, 175, "Stop scanning as soon as the last viewed work is found")
        XCTAssertNil(MangaViewerReturn.targetID(openedID: 10, viewedID: 201, availableIDs: loaded))
        XCTAssertNil(MangaViewerReturn.targetID(openedID: 10, viewedID: 175, availableIDs: loaded.filter { $0 != 175 }),
                     "A removed or hidden work must not jump to an unrelated row")
    }

    @MainActor func testInterruptedExitCancellationCannotResetTheNextDrag() async throws {
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 640)), motion = ReaderExitMotion()
        defer { motion.restore() }
        motion.begin(view, snapshot: false); motion.update(distance: 180); motion.cancel()
        motion.begin(view, snapshot: false); motion.update(distance: 64)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(motion.surface === view)
        XCTAssertEqual(view.transform.ty, 64, "The previous spring-back completion must not move the new drag")
        motion.restore()
        XCTAssertEqual(view.transform, .identity)
        XCTAssertFalse(view.clipsToBounds)
    }

    func testExitReversalCancelsEvenWhileStillBeyondTheDismissalThreshold() {
        var intent = ReaderExitIntent()
        intent.update(distance: 180)
        XCTAssertTrue(intent.shouldFinish(delta: .init(x: 0, y: 180), velocity: .zero))
        intent.update(distance: 172)
        XCTAssertTrue(intent.reversed)
        XCTAssertFalse(intent.shouldFinish(delta: .init(x: 0, y: 172), velocity: .init(x: 0, y: 100)))
        intent.update(distance: 200)
        XCTAssertFalse(intent.shouldFinish(delta: .init(x: 0, y: 200), velocity: .init(x: 0, y: 800)))
        var steady = ReaderExitIntent(); steady.update(distance: 180); steady.update(distance: 177)
        XCTAssertTrue(steady.shouldFinish(delta: .init(x: 0, y: 177), velocity: .zero), "Small touch noise should not cancel a deliberate pull")
        XCTAssertFalse(steady.shouldFinish(delta: .init(x: 0, y: 177), velocity: .init(x: 0, y: -1)), "Releasing upward must never dismiss")
    }
    func testBackSwipeUsesTheLeadingSafeAreaAndIsOffByDefault() throws {
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 400), insets = UIEdgeInsets(top: 20, left: 50, bottom: 20, right: 50)
        XCTAssertTrue(ReaderHorizontalSwipe.isLeadingStart(.init(x: 65, y: 100), bounds: bounds, safeArea: insets))
        XCTAssertFalse(ReaderHorizontalSwipe.isLeadingStart(.init(x: 20, y: 100), bounds: bounds, safeArea: insets))
        XCTAssertFalse(ReaderHorizontalSwipe.isLeadingStart(.init(x: 65, y: 10), bounds: bounds, safeArea: insets))
        XCTAssertFalse(ReaderHorizontalSwipe.isLeadingStart(.init(x: 160, y: 100), bounds: bounds, safeArea: insets))
        XCTAssertEqual(ReaderHorizontalSwipe.direction(delta: .init(x: 120, y: 10), backOnly: true), -1)
        XCTAssertNil(ReaderHorizontalSwipe.direction(delta: .init(x: -120, y: 10), backOnly: true))
        XCTAssertNil(ReaderHorizontalSwipe.direction(delta: .init(x: 120, y: 100), backOnly: true))
        let suite = "reader-back-swipe-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite)); defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(defaults.bool(forKey: "reader.continuousBackSwipe"))
        defaults.set(true, forKey: "reader.continuousBackSwipe")
        ReaderPreferenceReset.reset(booru: false, defaults: defaults)
        XCTAssertFalse(defaults.bool(forKey: "reader.continuousBackSwipe"))
    }
    @MainActor func testImageExitChoosesTheWholeNavigationContainer() {
        let child = UIViewController(), parent = UIViewController()
        parent.addChild(child); parent.view.addSubview(child.view); child.didMove(toParent: parent)
        XCTAssertTrue(ReaderExitSurface.view(for: child, movesContainer: false) === child.view)
        XCTAssertTrue(ReaderExitSurface.view(for: child, movesContainer: true) === parent.view)
    }

    @MainActor func testExitGestureOwnsScrollingAndWorkSwipesStayWithinTheCurrentList() {
        let view = ExitGestureView(), scroll = UIScrollView()
        XCTAssertFalse(view.gestureRecognizer(view.pan, shouldRecognizeSimultaneouslyWith: scroll.panGestureRecognizer))
        XCTAssertTrue(view.gestureRecognizer(view.pan, shouldBeRequiredToFailBy: scroll.panGestureRecognizer))
        let work = WorkSwipeView()
        XCTAssertTrue(work.gestureRecognizer(work.pan, shouldBeRequiredToFailBy: scroll.panGestureRecognizer))
        XCTAssertEqual(MangaReaderSequence.neighbor(20, delta: 1, ids: [10, 20, 30]), 30)
        XCTAssertEqual(MangaReaderSequence.neighbor(20, delta: -1, ids: [10, 20, 30]), 10)
        XCTAssertNil(MangaReaderSequence.neighbor(30, delta: 1, ids: [10, 20, 30]))
        XCTAssertNil(MangaReaderSequence.neighbor(99, delta: -1, ids: [10, 20, 30]))
    }
    func testViewerResetPreservesProgressConnectionsAndOtherModeOptions() throws {
        let suite = "reader-reset-" + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite)); defer { preferences.removePersistentDomain(forName: suite) }
        preferences.set("continuous", forKey: "reader.mode"); preferences.set(true, forKey: "reader.continuousWorkSwipe")
        preferences.set(42, forKey: "reader_page_101"); preferences.set("https://example.com", forKey: "manga_site_address")
        preferences.set(false, forKey: "booru.showNotes"); preferences.set("original", forKey: BooruImageQuality.viewerKey)
        ReaderPreferenceReset.reset(booru: false, defaults: preferences)
        XCTAssertNil(preferences.object(forKey: "reader.mode")); XCTAssertNil(preferences.object(forKey: "reader.continuousWorkSwipe"))
        XCTAssertEqual(preferences.integer(forKey: "reader_page_101"), 42)
        XCTAssertEqual(preferences.string(forKey: "manga_site_address"), "https://example.com")
        XCTAssertEqual(preferences.object(forKey: "booru.showNotes") as? Bool, false)
        ReaderPreferenceReset.reset(booru: true, defaults: preferences)
        XCTAssertNil(preferences.object(forKey: "booru.showNotes"))
        XCTAssertNil(preferences.object(forKey: BooruImageQuality.viewerKey), "Image Quality returns to Automatic")
    }

    @MainActor func testEmptyMetadataReservesAFullLineAndScalesWithTextSize() {
        let normal = UIHostingController(rootView: MetadataPlaceholder().environment(\.dynamicTypeSize, .large))
        let large = UIHostingController(rootView: MetadataPlaceholder().environment(\.dynamicTypeSize, .accessibility3))
        let available = CGSize(width: 300, height: 300)
        XCTAssertGreaterThanOrEqual(normal.sizeThatFits(in: available).height, 22)
        XCTAssertGreaterThan(large.sizeThatFits(in: available).height, normal.sizeThatFits(in: available).height)
    }

    func testFavoriteArtistTagsPersistAndRecognizeSpacesAndUnderscores() throws {
        let database = try AppDatabase.inMemory()
        var favorites = try MangaArtistFavorite.toggle("sample_artist", in: database)
        XCTAssertTrue(favorites.contains("sample_artist"))
        XCTAssertEqual(try database.listArtists().map(\.name), ["sample_artist"])
        favorites = try MangaArtistFavorite.toggle("Sample Artist", in: database)
        XCTAssertTrue(favorites.isEmpty, "Holding an already-favorited artist removes it even if the website formats its name differently")
        _ = try database.addFavoriteArtist(name: "another_artist")
        _ = try MangaArtistFavorite.toggle("sample_artist", in: database)
        favorites = try MangaArtistFavorite.toggle("sample_artist", in: database)
        XCTAssertEqual(favorites, ["another_artist"], "Other favorite artists remain unchanged")
    }

    func testContinuousInformationSwipeDefaultsOffAndPagedModesRemainEnabled() throws {
        let suite = "reader-preview-swipe-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(ReaderInformationReveal.isEnabled(mode: ReaderMode.continuous.rawValue,
                                                    continuousOptIn: defaults.bool(forKey: "reader.continuousPreviewSwipe")))
        for mode in [ReaderMode.horizontal, .vertical] {
            for optIn in [false, true] { XCTAssertTrue(ReaderInformationReveal.isEnabled(mode: mode.rawValue, continuousOptIn: optIn)) }
        }
        defaults.set(true, forKey: "reader.continuousPreviewSwipe")
        let restored = try XCTUnwrap(UserDefaults(suiteName: suite))
        XCTAssertTrue(ReaderInformationReveal.isEnabled(mode: ReaderMode.continuous.rawValue,
                                                   continuousOptIn: restored.bool(forKey: "reader.continuousPreviewSwipe")))
        defaults.set(false, forKey: "reader.continuousPreviewSwipe")
        XCTAssertFalse(ReaderInformationReveal.isEnabled(mode: ReaderMode.continuous.rawValue,
                                                    continuousOptIn: restored.bool(forKey: "reader.continuousPreviewSwipe")))
    }

    func testMangaThumbnailsDefaultToReaderAndInformationOptInRetainsDiscovery() throws {
        let suite = "manga-thumbnail-opening-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let context = DiscoveryContext(origin: .recommendation, query: "artist:sample", session: "thumbnail-opening-test")
        let opening = MangaThumbnailOpening.stored(in: defaults)
        XCTAssertEqual(opening, .viewer)
        XCTAssertEqual(opening.route(for: 12345, context: context), .discoveredReader(12345, 1, context))
        XCTAssertEqual(opening.url(for: 12345), MangaUrls.readerUrl(for: 12345))
        defaults.set(true, forKey: MangaThumbnailOpening.preferenceKey)
        let restored = try XCTUnwrap(UserDefaults(suiteName: suite))
        let information = MangaThumbnailOpening.stored(in: restored)
        XCTAssertEqual(information, .information)
        XCTAssertEqual(information.route(for: 12345, context: context), .discoveredGallery(12345, context))
        XCTAssertEqual(information.url(for: 12345), MangaUrls.galleryUrl(for: 12345))
        defaults.set(false, forKey: MangaThumbnailOpening.preferenceKey)
        XCTAssertEqual(MangaThumbnailOpening.stored(in: restored).route(for: 12345, context: context), .discoveredReader(12345, 1, context))
    }

    func testALongTagListFoldsOnlyWhenItHidesSeveralTags() {
        XCTAssertFalse(ArtworkTagFold(count: 40, limit: nil).folds)
        XCTAssertFalse(ArtworkTagFold(count: 20, limit: 16).folds, "Hiding four or fewer is not worth a button")
        let fold = ArtworkTagFold(count: 21, limit: 16)
        XCTAssertTrue(fold.folds)
        XCTAssertEqual(fold.shown, 16)
        XCTAssertEqual(fold.hidden, 5)
    }

    func testReaderResumeChoicesPreserveExplicitPagesAndDefaultToConfirmation() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "reader-resume-\(UUID().uuidString)"))
        XCTAssertEqual(ReaderResumeBehavior.stored(in: defaults), .ask)
        defaults.set("unknown", forKey: "reader.resumeBehavior")
        XCTAssertEqual(ReaderResumeBehavior.stored(in: defaults), .ask)
        for behavior in ReaderResumeBehavior.allCases {
            XCTAssertEqual(behavior.opening(initial: 5, saved: 20, resumesProgress: true), .page(5))
            XCTAssertEqual(behavior.opening(initial: 1, saved: 20, resumesProgress: false), .page(1))
            XCTAssertEqual(behavior.opening(initial: 1, saved: 0, resumesProgress: true), .page(1))
        }
        XCTAssertEqual(ReaderResumeBehavior.ask.opening(initial: 1, saved: 20, resumesProgress: true), .confirmation(20))
        XCTAssertEqual(ReaderResumeBehavior.ask.opening(initial: 1, saved: 1, resumesProgress: true), .page(1), "Only the first page read is nothing to continue from")
        XCTAssertEqual(ReaderResumeBehavior.ask.opening(initial: 1, saved: 2, resumesProgress: true), .confirmation(2))
        XCTAssertEqual(ReaderResumeBehavior.continueReading.opening(initial: 1, saved: 20, resumesProgress: true), .page(20))
        XCTAssertEqual(ReaderResumeBehavior.fromBeginning.opening(initial: 1, saved: 20, resumesProgress: true), .page(1))
        let pending = ReaderOpening.confirmation(20)
        XCTAssertEqual(pending.initialPage, 1)
        XCTAssertEqual(pending.resolved(continuing: false), .page(1))
        XCTAssertEqual(pending.resolved(continuing: true), .page(20))
    }

    @MainActor func testResumePromptLoadsTheWorkAndFirstPageBeforeAsking() async throws {
        let id = Int64.random(in: 1_000_000_000...2_000_000_000), preferences = ReaderPreferences.defaults
        let progressKey = "reader_page_\(id)"
        let settings: [String: Any] = [progressKey: 3, "reader.resumeBehavior": ReaderResumeBehavior.ask.rawValue,
                                      "reader.helpHidden": true, "reader.autoAdvance": false, "reader.prefetch": 0, "reader.keepAwake": false]
        let previous = settings.keys.map { ($0, preferences.object(forKey: $0)) }
        for (key, value) in settings { preferences.set(value, forKey: key) }
        defer { for (key, value) in previous { preferences.set(value, forKey: key) } }
        let source = CountingContentSource(), images = PageImageStore(source: source, allowsPrefetch: { false })
        let gallery = try await source.gallery(id)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousWindow = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        var exited = false
        let host = UIHostingController(rootView: NativeReaderView(galleryID: id, initialPage: 1, source: source, images: images,
                                                                savesProgress: true, search: { _ in }, exit: { exited = true }).environment(AppEnvironment.preview()))
        window.rootViewController = host; window.makeKeyAndVisible()
        defer { host.dismiss(animated: false); window.isHidden = true; window.rootViewController = nil; previousWindow?.makeKey() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while host.presentedViewController == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotNil(host.presentedViewController, "Ask only after loading the work")
        XCTAssertNotNil(images.cachedImage(hash: gallery.pages[0].hash), "Load the first page before presenting the choice")
        XCTAssertEqual(preferences.integer(forKey: progressKey), 3, "Loading the first page must retain the resume point until the choice")
        XCTAssertFalse(exited)
    }

    @MainActor func testGalleryHeadingAndActionSizingKeepTheButtonPositionStable() {
        let env = AppEnvironment.preview()
        func size<V: View>(_ view: V) -> CGSize { UIHostingController(rootView: view.environment(env)).sizeThatFits(in: CGSize(width: 320, height: 1000)) }
        let short = size(GalleryDetailHeading(title: "Short title", metadata: "English · manga · 24 pages"))
        let long = size(GalleryDetailHeading(title: String(repeating: "Long work title ", count: 20), metadata: "English · manga · 24 pages"))
        XCTAssertEqual(short.height, long.height, accuracy: 0.5, "Metadata follows the actual title while total heading height reserves two lines")
        let button = Button {} label: {
            Label("Read", systemImage: "book").font(.headline).frame(maxWidth: .infinity, maxHeight: .infinity).padding(.vertical, 8)
        }.buttonStyle(.borderedProminent)
        let original = Button {} label: {
            Label("Read", systemImage: "book").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 8)
        }.buttonStyle(.borderedProminent)
        XCTAssertEqual(size(GalleryActionHeight { button }).height, size(original).height * 1.25, accuracy: 0.5)
    }

    func testDetailPreviewsRequireMeaningfulScrollAndReachingMetadataEnd() {
        for height: CGFloat in [320, 678, 1024] {
            for travel: CGFloat in [0, 12, 48, 120] {
                let shortInfo = CGRect(x: 20, y: 20 - travel, width: 300, height: 100)
                XCTAssertFalse(GalleryPreviewLoading.shouldLoad(metadata: shortInfo, viewportHeight: height),
                               "A visible preview section is not permission to load on a small scroll")
            }
            let longInfo = CGRect(x: 20, y: -400, width: 300, height: height + 500)
            XCTAssertFalse(GalleryPreviewLoading.shouldLoad(metadata: longInfo, viewportHeight: height),
                           "Do not fetch previews while the user is still reading long metadata")
            let reachedEnd = CGRect(x: 20, y: -400, width: 300, height: height + 300)
            XCTAssertTrue(GalleryPreviewLoading.shouldLoad(metadata: reachedEnd, viewportHeight: height))
        }
        XCTAssertFalse(GalleryPreviewLoading.shouldLoad(metadata: .zero, viewportHeight: 0))
    }

    @MainActor func testGlassControlsAvoidMacWheelCrashWithoutRemovingIOSInteraction() async throws {
        guard #available(iOS 26, *) else { throw XCTSkip("Requires Liquid Glass") }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let button = Button("Glass control") {}.padding()
        let surfaces = [
            AnyView(button.glassSurface(isInteractive: true)),
            AnyView(button.glassCapsule(isInteractive: true)),
            AnyView(button.glassCircle(isInteractive: true)),
            AnyView(button.modifier(ReaderMenuGlass()))
        ]
        func hasFlexInteraction(_ view: UIView) -> Bool {
            // Diagnostic only: production code uses public Glass APIs and never
            // accesses or changes the system's private gesture recognizers.
            (view.gestureRecognizers ?? []).contains { String(reflecting: type(of: $0)).contains("FlexInteraction") }
                || view.subviews.contains(where: hasFlexInteraction)
        }
        for (index, surface) in surfaces.enumerated() {
            let host = UIHostingController(rootView: surface)
            let window = UIWindow(windowScene: scene)
            window.rootViewController = host; window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertEqual(hasFlexInteraction(window), !ProcessInfo.processInfo.isiOSAppOnMac,
                           "Glass surface \(index) must omit FlexInteraction only on Mac")
        }
    }

    @MainActor func testMacSystemLanguageUsesDirectAppleTranslationInsteadOfLiveTextControls() {
        XCTAssertTrue(ReaderTranslationView.usesTextSession(target: "system", isMac: true))
        XCTAssertTrue(ReaderTranslationView.usesTextSession(target: "ko", isMac: true))
        XCTAssertTrue(ReaderTranslationView.usesTextSession(target: "ko", isMac: false))
        XCTAssertFalse(ReaderTranslationView.usesTextSession(target: "system", isMac: false))
    }

    @MainActor func testMacTranslationCanvasRecognizesAndDisplaysTranslatedImageText() async throws {
        guard #available(iOS 26.0, *), ProcessInfo.processInfo.isiOSAppOnMac else { throw XCTSkip("Requires the physical Mac translation engine") }
        guard await LanguageAvailability().status(from: Locale.Language(identifier: "en"), to: Locale.Language(identifier: "ko")) == .installed else { throw XCTSkip("English/Korean translation models are not installed") }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 900, height: 180)).image { context in
            UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 900, height: 180))
            ("Hello, how are you today?" as NSString).draw(at: CGPoint(x: 30, y: 50), withAttributes: [.font: UIFont.systemFont(ofSize: 48), .foregroundColor: UIColor.black])
        }
        let done = expectation(description: "Image OCR and Apple translation complete")
        var failure: String?
        let host = UIHostingController(rootView: TargetedTranslationCanvas(image: image, target: "ko", retry: 0,
            ready: { done.fulfill() }, failed: { failure = $0; done.fulfill() }))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        await fulfillment(of: [done], timeout: 45)
        XCTAssertNil(failure)
        func labels(in view: UIView) -> [UILabel] {
            (view as? UILabel).map { [$0] } ?? view.subviews.flatMap { labels(in: $0) }
        }
        let translated = labels(in: host.view).filter { $0.accessibilityIdentifier?.hasPrefix("reader.translation.text.") == true }
        XCTAssertFalse(translated.isEmpty)
        XCTAssertTrue(translated.contains { ($0.text ?? "").range(of: "[가-힣]", options: .regularExpression) != nil }, "The image overlay must display actual Korean translation")
    }

    @MainActor func testInstalledAppleTranslationEngineOnMac() async throws {
        guard #available(iOS 26.0, *), ProcessInfo.processInfo.isiOSAppOnMac else { throw XCTSkip("Requires the physical Mac translation engine") }
        let source = Locale.Language(identifier: "en"), target = Locale.Language(identifier: "ko")
        guard await LanguageAvailability().status(from: source, to: target) == .installed else { throw XCTSkip("English/Korean translation models are not installed on this Mac") }
        let session = TranslationSession(installedSource: source, target: target)
        let response = try await session.translate("Hello, how are you?")
        XCTAssertFalse(response.targetText.isEmpty)
        XCTAssertNotEqual(response.targetText, "Hello, how are you?")
    }

    @MainActor func testSaveFeedbackUsesSameModeSpecificResultAndRecordsToggle() throws {
        let env = AppEnvironment.preview(), server = BooruServer.presets[0]
        try env.booru.saveServer(server)
        let post = BooruFixtureSource.post(201, server: server, tags: ["blue_hair", "green_eyes"])
        let item = TasteRecommendation(item: .init(source: server.canonicalAddress, id: post.postID, tags: post.tags), post: post, gallery: nil,
                                       reason: .init(source: server.canonicalAddress, name: "blue_hair"), score: 1)
        let saved = try TasteRecommendationAction.toggle(item, env: env, session: "test")
        XCTAssertEqual(saved, .added(.booru)); XCTAssertEqual(saved.message, L10n.text("Saved to Favorites"))
        let removed = try BooruFavoriteAction.toggle(post, store: env.booru, context: .recommended("blue_hair", session: "test"))
        XCTAssertEqual(removed, .removed(.booru)); XCTAssertEqual(removed.message, L10n.text("Favorite removed"))
        XCTAssertFalse(env.booru.isFavorite(post))
        let events = try env.booru.tasteStore.events()
        XCTAssertEqual(events.filter { $0.kind == .save }.count, 1)
        XCTAssertEqual(events.filter { $0.kind == .remove }.count, 1)
        enum Failure: Error { case failed }
        let feedback = WorkSaveFeedback.perform { throw Failure.failed }
        XCTAssertEqual(feedback.result, .failed)
        XCTAssertNotEqual(WorkSaveFeedback(saved).id, WorkSaveFeedback(saved).id)
    }

    func testInformationRevealRequiresAnUpwardBottomSwipe() {
        let bounds = CGRect(x: 0, y: 0, width: 390, height: 844)
        XCTAssertTrue(ReaderInformationReveal.isInZone(CGPoint(x: 195, y: 740), bounds: bounds))
        XCTAssertFalse(ReaderInformationReveal.isInZone(CGPoint(x: 195, y: 420), bounds: bounds))
        XCTAssertFalse(ReaderInformationReveal.isInZone(CGPoint(x: 500, y: 740), bounds: bounds))
        XCTAssertTrue(ReaderInformationReveal.shouldReveal(delta: .init(x: 5, y: -120), velocity: .zero))
        XCTAssertTrue(ReaderInformationReveal.shouldReveal(delta: .init(x: 5, y: -30), velocity: .init(x: 0, y: -700)))
        XCTAssertFalse(ReaderInformationReveal.shouldReveal(delta: .init(x: 5, y: -12), velocity: .init(x: 0, y: -700)))
        XCTAssertFalse(ReaderInformationReveal.shouldReveal(delta: .init(x: 5, y: 120), velocity: .zero))
        XCTAssertFalse(ReaderInformationReveal.shouldReveal(delta: .init(x: 120, y: -80), velocity: .zero))
    }

    func testExitRecognizesShortFlickAndRejectsAccidentalDrags() {
        XCTAssertTrue(ReaderDismissal.shouldExit(delta: CGPoint(x: 8, y: 110), velocity: .zero))
        XCTAssertTrue(ReaderDismissal.shouldExit(delta: CGPoint(x: 2, y: 30), velocity: CGPoint(x: 0, y: 700)))
        XCTAssertFalse(ReaderDismissal.shouldExit(delta: CGPoint(x: 2, y: 30), velocity: CGPoint(x: 0, y: 100)))
        XCTAssertFalse(ReaderDismissal.shouldExit(delta: CGPoint(x: 120, y: 80), velocity: CGPoint(x: 800, y: 600)))
        XCTAssertFalse(ReaderDismissal.shouldExit(delta: CGPoint(x: 0, y: -120), velocity: CGPoint(x: 0, y: -800)))
    }

    func testContinuousScrollDismissalStartsOnlyAtTheTopHandle() {
        let bounds = CGRect(x: 0, y: 0, width: 390, height: 844)
        XCTAssertTrue(ReaderDismissal.isInExitZone(CGPoint(x: 195, y: 60), bounds: bounds, safeTop: 47))
        XCTAssertFalse(ReaderDismissal.isInExitZone(CGPoint(x: 195, y: 400), bounds: bounds, safeTop: 47))
        XCTAssertFalse(ReaderDismissal.isInExitZone(CGPoint(x: 195, y: 30), bounds: bounds, safeTop: 47))
        XCTAssertFalse(ReaderDismissal.isInExitZone(CGPoint(x: 195, y: 112), bounds: bounds, safeTop: 47))
    }

    func testTagGroupsKeepSearchQueriesAndDifferentiateNamespacesAndAPICategories() {
        let groups = ArtworkTagGroup.make(tags: ["artist:sample", "parody:series_one", "character:hero", "female:long_hair", "male:glasses", "sky", "hero", "sample"],
                                          artists: ["sample"], categories: ["hero": 4], mode: .images)
        XCTAssertEqual(groups.first?.category, .artist)
        XCTAssertEqual(groups.first?.tags.count, 1)
        XCTAssertEqual(groups.first { $0.category == .series }?.tags.first?.query, "parody:series_one")
        XCTAssertEqual(groups.first { $0.category == .series }?.tags.first?.name, "series one")
        XCTAssertEqual(groups.first { $0.category == .character }?.tags.count, 1)
        XCTAssertEqual(groups.first { $0.category == .female }?.tags.first?.query, "female:long_hair")
        XCTAssertEqual(groups.first { $0.category == .male }?.tags.first?.name, "glasses")
        XCTAssertEqual(groups.first { $0.category == .general }?.tags.first?.name, "sky")
    }

    @MainActor func testLiveTextControlsFollowAsymmetricSafeAreasWithoutResizing() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let canvas = LiveTextCanvasView(), controller = UIViewController()
        controller.view = canvas
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller; window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        window.layoutIfNeeded(); canvas.layoutIfNeeded()
        let size = canvas.bounds.size
        // Live Text's buttons are placed from the page on screen; a page filling the screen puts
        // them just inside the safe area.
        canvas.scroll.update(image: UIGraphicsImageRenderer(size: size).image { context in
            UIColor.white.setFill(); context.fill(CGRect(origin: .zero, size: size))
        })
        window.layoutIfNeeded(); canvas.layoutIfNeeded()
        let initial = canvas.interaction.supplementaryInterfaceContentInsets
        for extra in [UIEdgeInsets(top: 0, left: 80, bottom: 0, right: 0),
                      UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 120), .zero] {
            controller.additionalSafeAreaInsets = extra
            try await Task.sleep(for: .milliseconds(30))
            window.layoutIfNeeded(); canvas.layoutIfNeeded()
            let actual = canvas.interaction.supplementaryInterfaceContentInsets
            XCTAssertEqual(canvas.bounds.size, size, "An inset-only change must not require resizing the canvas")
            XCTAssertEqual(actual.left, initial.left + extra.left, accuracy: 1)
            XCTAssertEqual(actual.right, initial.right + extra.right, accuracy: 1)
            XCTAssertEqual(actual.top, canvas.safeAreaInsets.top + 8, accuracy: 1)
            XCTAssertEqual(actual.bottom, canvas.safeAreaInsets.bottom + 12, accuracy: 1)
        }
    }

    @MainActor func testLiveTextActionOnlyInvokesTranslateInsideOwnedImage() {
        let image = UIImageView()
        let button = UIButton()
        var translated = false
        var copied = false
        button.menu = UIMenu(children: [
            UIAction(title: "복사") { _ in copied = true },
            UIMenu(children: [UIAction(title: "번역하기") { _ in translated = true }])
        ])
        image.addSubview(button)
        XCTAssertTrue(ReaderLiveTextAction.activate(in: image))
        XCTAssertTrue(translated)
        XCTAssertFalse(copied)
        XCTAssertFalse(ReaderLiveTextAction.activate(in: UIView()))
    }

    @MainActor func testTranslationDoesNotToggleActiveOrDisabledActions() {
        let root = UIView()
        let button = UIButton()
        var calls = 0
        button.menu = UIMenu(children: [UIAction(title: "翻訳", state: .on) { _ in calls += 1 }])
        root.addSubview(button)
        XCTAssertTrue(ReaderLiveTextAction.activate(in: root))
        XCTAssertEqual(calls, 0)
        button.isEnabled = false
        XCTAssertFalse(ReaderLiveTextAction.activate(in: root))
        button.isEnabled = true
        button.menu = UIMenu(children: [UIAction(title: "Translate", attributes: .disabled) { _ in calls += 1 }])
        XCTAssertFalse(ReaderLiveTextAction.activate(in: root))
        XCTAssertEqual(calls, 0)
        let identifiedControl = UIButton()
        identifiedControl.accessibilityIdentifier = "ImageAnalysis.Translate"
        identifiedControl.addAction(UIAction { _ in calls += 1 }, for: .primaryActionTriggered)
        root.addSubview(identifiedControl)
        XCTAssertTrue(ReaderLiveTextAction.activate(in: root))
        XCTAssertEqual(calls, 1)
        identifiedControl.isSelected = true
        XCTAssertTrue(ReaderLiveTextAction.activate(in: root))
        XCTAssertEqual(calls, 1)
    }

    @MainActor func testShortZoomedPageHasVerticalSpaceAndRestoresParentScrolling() {
        let parent = UIScrollView(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        let page = PageScrollView()
        page.frame = parent.bounds
        parent.addSubview(page)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 400)).image { _ in }
        page.update(image: image)
        page.layoutIfNeeded()
        page.setZoomScale(2.5, animated: false)
        page.layoutIfNeeded()
        XCTAssertEqual(page.contentInset.top, 400, accuracy: 1)
        XCTAssertEqual(page.contentInset.bottom, 400, accuracy: 1)
        XCTAssertEqual(page.contentInset.left, 200, accuracy: 1)
        XCTAssertEqual(page.contentInset.right, 200, accuracy: 1)
        XCTAssertFalse(parent.isScrollEnabled)
        let verticalRange = page.contentSize.height + page.contentInset.top + page.contentInset.bottom - page.bounds.height
        XCTAssertGreaterThan(verticalRange, 300, "Even a short landscape page must pan vertically")
        page.setZoomScale(1, animated: false)
        page.layoutIfNeeded()
        XCTAssertTrue(parent.isScrollEnabled)
        XCTAssertFalse(page.panGestureRecognizer.isEnabled)
        XCTAssertEqual(page.contentInset.top, page.contentInset.bottom)
    }

    @MainActor func testTwoZoomedPagesKeepTheirSharedPagerLocked() {
        let parent = UIScrollView(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        let pages = [PageScrollView(), PageScrollView()]
        let image = UIGraphicsImageRenderer(size: CGSize(width: 800, height: 1200)).image { _ in }
        for page in pages {
            page.frame = parent.bounds
            parent.addSubview(page)
            page.update(image: image)
            page.layoutIfNeeded()
            page.setZoomScale(2, animated: false)
        }
        pages[0].setZoomScale(1, animated: false)
        XCTAssertFalse(parent.isScrollEnabled)
        pages[1].setZoomScale(1, animated: false)
        XCTAssertTrue(parent.isScrollEnabled)
    }

    @MainActor func testExploreBookmarkTogglesOnOffAndOn() throws {
        let env = AppEnvironment.preview()
        let id: Int64 = 900000001
        _ = try ContentBookmarkAction.toggle(id: id, gallery: nil, env: env)
        XCTAssertNotNil(try env.database.getWork(galleryId: id))
        XCTAssertEqual(try ContentBookmarkAction.toggle(id: id, gallery: nil, env: env).message, L10n.text("Bookmark removed"))
        XCTAssertNil(try env.database.getWork(galleryId: id))
        _ = try ContentBookmarkAction.toggle(id: id, gallery: nil, env: env)
        XCTAssertEqual(try env.database.listWorks().filter { $0.galleryId == id }.count, 1)
    }

    @MainActor func testRefreshKeepsResultsOnFailureAndRestartsAtFirstPage() async {
        let source = RefreshContentSource()
        let loader = GalleryFeedLoader(source: source)
        await loader.load(GalleryQuery(), reset: true).value
        XCTAssertEqual(loader.ids, [1])
        await loader.load(GalleryQuery(), reset: false).value
        XCTAssertEqual(loader.ids, [1, 2])
        await source.setFailure(true)
        let refresh = loader.load(GalleryQuery(), reset: true)
        XCTAssertEqual(loader.ids, [1, 2])
        await refresh.value
        XCTAssertEqual(loader.ids, [1, 2])
        XCTAssertNotNil(loader.error)
        await source.setFailure(false)
        await loader.retry(GalleryQuery()).value
        XCTAssertEqual(loader.ids, [1])
        XCTAssertNil(loader.error)
        let offsets = await source.offsets
        XCTAssertEqual(offsets, [0, 1, 0, 0])
    }

    @MainActor func testRefreshSurvivesRefreshableCallerCancellation() async {
        let loader = GalleryFeedLoader(source: RefreshContentSource())
        await loader.load(GalleryQuery(), reset: true).value
        let caller = Task { await loader.load(GalleryQuery(), reset: true).value }
        caller.cancel()
        await caller.value
        XCTAssertEqual(loader.ids, [1])
        XCTAssertFalse(loader.loading)
        XCTAssertNil(loader.error)
    }

    @MainActor func testNewFilterRejectsLateResultsFromCancelledQuery() async {
        let loader = GalleryFeedLoader(source: RefreshContentSource())
        let previous = loader.load(GalleryQuery(language: "english"), reset: true)
        await Task.yield()
        let latest = loader.load(GalleryQuery(), reset: true)
        await latest.value
        await previous.value
        XCTAssertEqual(loader.ids, [1])
        XCTAssertFalse(loader.loading)
        XCTAssertNil(loader.error)
    }

    @MainActor private func feedSource(blocked: Set<Int64> = [], failedMetadata: Set<Int64> = [], failedImages: Set<Int64> = []) -> PreparedFeedSource {
        let data = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 12)).pngData { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 12))
        }
        return PreparedFeedSource(data: data, blocked: blocked, failedMetadata: failedMetadata, failedImages: failedImages)
    }

    @MainActor private func loadCovers(_ loader: GalleryFeedLoader) async {
        for id in loader.ids { await loader.preview(id)?.load() }
    }

    @MainActor func testPaginationDoesNotDownloadOffscreenCovers() async {
        let source = feedSource()
        let loader = GalleryFeedLoader(source: source, images: PageImageStore(source: source))
        await loader.load(GalleryQuery(), reset: true).value
        await loader.load(GalleryQuery(), reset: false).value
        let idleRequests = await source.imageRequests
        XCTAssertTrue(idleRequests.isEmpty, "Loading IDs must not eagerly download all 48 covers")
        loader.prioritizeCovers(startingAt: 20, count: 4)
        for id: Int64 in 21...24 { await loader.preview(id)?.load() }
        let requests = await source.imageRequests
        XCTAssertEqual(Set(requests), Set((21...24).map(Int64.init)))
    }

    @MainActor func testCancelingOffscreenCardStopsItsUnsharedCover() async throws {
        let source = feedSource(blocked: [1])
        let preview = GalleryFeedPreview(id: 1, source: source, images: PageImageStore(source: source))
        let visible = Task { await preview.load() }
        await source.waitForImage(1)
        visible.cancel()
        // Let the cancellation handler release the final consumer before the
        // simulated transport completes its otherwise uncancelable response.
        try await Task.sleep(for: .milliseconds(20))
        await source.release(1)
        await visible.value
        XCTAssertNil(preview.image, "An offscreen card must not finish decoding its obsolete response")
        await preview.load()
        XCTAssertNotNil(preview.image, "Returning to the card must remain retryable")
    }

    @MainActor func testCancelingLookaheadPreservesVisibleCardConsumer() async throws {
        let source = feedSource(blocked: [1])
        let preview = GalleryFeedPreview(id: 1, source: source, images: PageImageStore(source: source))
        let speculative = Task { await preview.load() }
        await source.waitForImage(1)
        let visible = Task { await preview.load() }
        try await Task.sleep(for: .milliseconds(20))
        speculative.cancel()
        try await Task.sleep(for: .milliseconds(20))
        await source.release(1)
        await speculative.value
        await visible.value
        XCTAssertNotNil(preview.image)
        let requests = await source.imageRequests
        XCTAssertEqual(requests, [1], "Visible and speculative consumers share one request")
    }

    @MainActor func testEvictedPreviewCanRenderCachedCoverBeforeAppearanceOrTask() async {
        let source = feedSource()
        let preview = GalleryFeedPreview(id: 1, source: source, images: PageImageStore(source: source))
        await preview.load()
        let prepared = preview.image
        preview.discardDisplayContent()
        XCTAssertNil(preview.image)
        XCTAssertNotNil(prepared)
        XCTAssertTrue(preview.displayImage === prepared, "The first returning frame must read decoded pixels synchronously")
        preview.cancel()
        XCTAssertNil(preview.displayImage, "A replaced query must not show an old cached cover")
    }

    @MainActor func testPreparedCoverWindowFollowsViewportInsteadOfNewestPage() async {
        let source = feedSource(), images = PageImageStore(source: source)
        let loader = GalleryFeedLoader(source: source, images: images)
        await loader.load(GalleryQuery(), reset: true).value
        await loadCovers(loader)
        let prepared = loader.preview(1)?.image
        loader.prioritizeCovers(startingAt: 0, count: 12, columns: 2)
        for _ in 0..<4 { await loader.load(GalleryQuery(), reset: false).value }
        XCTAssertTrue(loader.preview(1)?.image === prepared, "Appending IDs must not evict covers near the viewport")
        loader.prioritizeCovers(startingAt: 84, count: 12, columns: 2)
        XCTAssertNil(loader.preview(1)?.image, "Distant rows must release their pinned pixels")
        loader.prioritizeCovers(startingAt: 0, count: 12, columns: 2)
        XCTAssertTrue(loader.preview(1)?.image === prepared, "Reverse scrolling must restore the approaching window synchronously")
        for index in stride(from: 0, to: loader.ids.count, by: 2) {
            loader.prioritizeCovers(startingAt: index, count: 12, columns: 2)
            for id in loader.ids[index..<min(index + 2, loader.ids.count)] { await loader.preview(id)?.load() }
        }
        XCTAssertLessThanOrEqual(loader.previews.values.filter { $0.image != nil }.count, 72)
        loader.cancel()
    }

    @MainActor func testOffscreenCardReleasesPinnedContentAndReusesImageCache() async {
        let source = feedSource()
        let preview = GalleryFeedPreview(id: 1, source: source, images: PageImageStore(source: source))
        await preview.load()
        let image = preview.image
        let display = preview.display
        XCTAssertNotNil(image)
        preview.discardDisplayContent()
        XCTAssertNil(preview.image)
        XCTAssertNil(preview.gallery)
        XCTAssertEqual(preview.display, display, "Scrolling back must retain the text that determines the row height")
        preview.restoreCachedContent()
        XCTAssertTrue(preview.image === image, "A decoded cached cover must be restored without awaiting a task")
        await preview.load()
        XCTAssertTrue(preview.image === image)
        let requests = await source.imageRequests
        XCTAssertEqual(requests, [1], "Returning to a cached card must not download again")
    }

    @MainActor func testFeedPublishesImmediatelyWhileOneCoverRemainsBlocked() async throws {
        let source = feedSource(blocked: [1])
        let store = PageImageStore(source: source)
        let loader = GalleryFeedLoader(source: source, images: store)
        await loader.load(GalleryQuery(), reset: true).value
        loader.prioritizeCovers(startingAt: 0, count: 4)
        await source.waitForImage(1)
        XCTAssertEqual(loader.ids, Array(1...24).map(Int64.init))
        XCTAssertFalse(loader.loading, "A blocked cover must never keep pagination loading")
        XCTAssertNotNil(loader.preview(1)?.gallery, "Metadata should appear before its slow cover")
        XCTAssertNil(loader.preview(1)?.image)
        await loader.preview(2)?.load()
        XCTAssertNotNil(loader.preview(2)?.image, "Other cards must complete independently")
        await source.release(1)
        await loadCovers(loader)
        for id in loader.ids {
            let preview = try XCTUnwrap(loader.preview(id))
            let gallery = try XCTUnwrap(preview.gallery)
            let image = try XCTUnwrap(preview.image)
            XCTAssertEqual(gallery.id, id)
            XCTAssertTrue(image === store.cachedImage(hash: gallery.pages[0].hash, thumbnail: true))
        }
    }

    @MainActor func testOffscreenFeedTextPreservesItsMeasuredCardHeight() throws {
        let gallery = NativeGallery(id: 1, title: "A previously loaded gallery with a long title that spans both lines", artists: ["Sample artist"],
                                    language: "english", type: "manga", tags: [], pages: [])
        let source = CachedReaderFixture(gallery: gallery)
        let preview = GalleryFeedPreview(id: 1, source: source, images: PageImageStore(source: source))
        func height(_ display: GalleryFeedPreview.Display?) -> CGFloat {
            let host = UIHostingController(rootView: GalleryCardLayout(title: display?.title ?? "Work 1", artists: display?.artists ?? "",
                                                                      language: display?.language ?? "") { Color.clear })
            return host.sizeThatFits(in: CGSize(width: 170, height: 1000)).height
        }
        let before = height(preview.display)
        let clearedTextHeight = height(nil)
        // A card reserves its title and artist lines before its details arrive (feed-layout-stability.md), so a card
        // with no text yet is as tall as a loaded one.
        XCTAssertEqual(clearedTextHeight, before, accuracy: 0.5, "A card must not grow when its details arrive")
        preview.discardDisplayContent()
        XCTAssertNil(preview.gallery)
        XCTAssertEqual(height(preview.display), before, accuracy: 0.5, "A returning row must not change height while its metadata reloads")
        let attachment = XCTAttachment(string: "Loaded card: \(before) pt; cleared text: \(clearedTextHeight) pt; retained text: \(height(preview.display)) pt")
        attachment.name = "Reverse scroll card layout"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor func testFeedAppendDoesNotWaitForCoversAndCoalescesRequests() async {
        let source = feedSource(blocked: [25])
        let loader = GalleryFeedLoader(source: source, images: PageImageStore(source: source))
        await loader.load(GalleryQuery(), reset: true).value
        await loadCovers(loader)
        let firstImage = loader.preview(1)?.image
        let request = loader.load(GalleryQuery(), reset: false)
        let duplicate = loader.load(GalleryQuery(), reset: false)
        await request.value
        await duplicate.value
        loader.prioritizeCovers(startingAt: 24, count: 4)
        await source.waitForImage(25)
        XCTAssertEqual(loader.ids, Array(1...48).map(Int64.init))
        XCTAssertFalse(loader.loading)
        XCTAssertTrue(loader.preview(1)?.image === firstImage)
        XCTAssertNil(loader.preview(25)?.image)
        await loader.preview(26)?.load()
        XCTAssertNotNil(loader.preview(26)?.image)
        await source.release(25)
        await loadCovers(loader)
        let offsets = await source.offsets
        XCTAssertEqual(offsets, [0, 24])
        let requests = await source.imageRequests
        XCTAssertEqual(requests.count, 48)
        XCTAssertEqual(Set(requests).count, 48, "Visible cells and prefetch must share each cover request")
    }

    @MainActor func testAllPrefetchWorkersBlockedStillAllowsNextPage() async {
        let source = feedSource(blocked: [1, 2])
        let loader = GalleryFeedLoader(source: source, images: PageImageStore(source: source))
        await loader.load(GalleryQuery(), reset: true).value
        loader.prioritizeCovers(startingAt: 0, count: 4)
        for id: Int64 in 1...2 { await source.waitForImage(id) }
        let requests = await source.imageRequests
        XCTAssertEqual(Set(requests), [1, 2])
        let concurrency = await source.maximumActiveImages
        XCTAssertEqual(concurrency, 2)
        await loader.load(GalleryQuery(), reset: false).value
        XCTAssertEqual(loader.ids, Array(1...48).map(Int64.init))
        XCTAssertFalse(loader.loading)
        // A visible cell can bypass the blocked speculative queue.
        await loader.preview(25)?.load()
        XCTAssertNotNil(loader.preview(25)?.image)
        for id: Int64 in 1...2 { await source.release(id) }
        await loadCovers(loader)
    }

    @MainActor func testPrefetchPrioritizesApproachingRowsOverDistantCovers() async {
        let source = feedSource(blocked: [1, 2])
        let loader = GalleryFeedLoader(source: source, images: PageImageStore(source: source))
        await loader.load(GalleryQuery(), reset: true).value
        loader.prioritizeCovers(startingAt: 0, count: 4)
        for id: Int64 in 1...2 { await source.waitForImage(id) }
        loader.prioritizeCovers(startingAt: 20, count: 4)
        await source.release(1)
        await source.waitForImage(21)
        let requests = await source.imageRequests
        XCTAssertEqual(requests.dropFirst(2).first, 21)
        XCTAssertFalse(requests.contains(3), "Old offscreen speculation must be discarded")
        await source.release(2)
        await loadCovers(loader)
    }

    @MainActor func testReverseScrollPrefetchesRowsAboveTheViewport() async {
        let source = feedSource(blocked: [49, 50])
        let loader = GalleryFeedLoader(source: source, images: PageImageStore(source: source))
        for reset in [true, false, false] { await loader.load(GalleryQuery(), reset: reset).value }
        loader.prioritizeCovers(startingAt: 48, count: 4, columns: 2)
        for id: Int64 in 49...50 { await source.waitForImage(id) }
        loader.prioritizeCovers(startingAt: 40, count: 4, columns: 2)
        await source.release(49)
        await source.waitForImage(42)
        let requests = await source.imageRequests
        XCTAssertEqual(requests.dropFirst(2).first, 42, "A reversed scroll must warm the current row and then earlier rows")
        XCTAssertFalse(requests.contains(51), "Do not continue warming rows below the old viewport")
        await source.release(50)
        loader.cancel()
    }

    @MainActor func testFilterChangeCancelsOldCoversWithoutDelayingNewResults() async {
        let source = feedSource(blocked: [1])
        let loader = GalleryFeedLoader(source: source, images: PageImageStore(source: source))
        await loader.load(GalleryQuery(), reset: true).value
        loader.prioritizeCovers(startingAt: 0, count: 4)
        await source.waitForImage(1)
        let previous = loader.preview(1)
        await loader.load(GalleryQuery(language: "english"), reset: true).value
        XCTAssertEqual(loader.ids, Array(1001...1024).map(Int64.init))
        XCTAssertEqual(Set(loader.previews.keys.map(\.id)), Set(loader.ids))
        XCTAssertFalse(loader.loading)
        await loadCovers(loader)
        await source.release(1)
        await previous?.load()
        XCTAssertNil(previous?.image)
        XCTAssertTrue(loader.ids.allSatisfy { loader.preview($0)?.image != nil })
        XCTAssertNil(loader.error)
    }

    @MainActor func testUnavailableCoverDoesNotBlockOtherPreparedCards() async {
        let source = feedSource(failedMetadata: [3], failedImages: [5])
        let loader = GalleryFeedLoader(source: source, images: PageImageStore(source: source))
        await loader.load(GalleryQuery(), reset: true).value
        await loadCovers(loader)
        XCTAssertEqual(loader.ids, Array(1...24).map(Int64.init))
        XCTAssertNil(loader.preview(3)?.gallery)
        XCTAssertNotNil(loader.preview(5)?.gallery)
        XCTAssertNil(loader.preview(5)?.image)
        XCTAssertTrue(loader.ids.filter { $0 != 3 && $0 != 5 }.allSatisfy { loader.preview($0)?.image != nil })
        XCTAssertFalse(loader.loading)
        XCTAssertNil(loader.error)
    }

    @MainActor func testFeedRetainsRowMetadataWhileBoundingPinnedCoversDuringLongScroll() async {
        let source = feedSource()
        let loader = GalleryFeedLoader(source: source, images: PageImageStore(source: source))
        await loader.load(GalleryQuery(), reset: true).value
        await loadCovers(loader)
        let first = loader.preview(1)
        let firstDisplay = first?.display
        while loader.hasMore {
            let previousCount = loader.ids.count
            await loader.load(GalleryQuery(), reset: false).value
            for id in loader.ids.dropFirst(previousCount) { await loader.preview(id)?.load() }
        }
        XCTAssertEqual(loader.ids, Array(1...108).map(Int64.init))
        XCTAssertEqual(Set(loader.previews.keys.map(\.id)), Set(loader.ids))
        XCTAssertTrue(loader.preview(1) === first, "An earlier row must keep its identity after multiple page appends")
        XCTAssertEqual(first?.display, firstDisplay)
        let retained = Set(loader.ids.suffix(72))
        for (item, preview) in loader.previews {
            if retained.contains(item.id) { XCTAssertNotNil(preview.image) }
            else {
                XCTAssertNil(preview.image)
                XCTAssertNil(preview.gallery)
                XCTAssertNotNil(preview.display)
            }
        }
    }

    func testConcurrentLoadsShareDownloadAndDecodedImage() async throws {
        let source = CountingContentSource()
        let gallery = try await source.gallery(1)
        let store = PageImageStore(source: source)
        async let first = store.load(gallery.pages[0], galleryID: 1)
        async let second = store.load(gallery.pages[0], galleryID: 1)
        let pair = try await (first, second)
        XCTAssertTrue(pair.0 === pair.1)
        let count = await source.requests
        XCTAssertEqual(count, 1)
    }

    func testPrefetchEliminatesNextPageDownload() async throws {
        let source = CountingContentSource()
        let gallery = try await source.gallery(1)
        let store = PageImageStore(source: source)
        await store.prefetch(gallery, current: 0, count: 2)
        let before = await source.requests
        let start = ContinuousClock.now
        _ = try await store.load(gallery.pages[1], galleryID: 1)
        let duration = start.duration(to: .now)
        let after = await source.requests
        XCTAssertEqual(before, 3)
        XCTAssertEqual(before, after)
        print("READER_CACHE_HIT_DURATION=\(duration)")
    }

    func testPrefetchBoundsIncompleteFinalSpreadAndDisabledSetting() {
        XCTAssertEqual(PageImageStore.prefetchIndices(total: 5, current: 4, count: 3, visibleCount: 4), [4, 3])
        XCTAssertEqual(PageImageStore.prefetchIndices(total: 6, current: 4, count: 3, visibleCount: 4), [4, 3])
        XCTAssertEqual(PageImageStore.prefetchIndices(total: 8, current: 0, count: 2, visibleCount: 4), [0, 4, 5])
        XCTAssertEqual(PageImageStore.prefetchIndices(total: 8, current: 0, count: 0), [])
        XCTAssertEqual(PageImageStore.prefetchIndices(total: 0, current: 0, count: 3), [])
        XCTAssertEqual(PageImageStore.prefetchIndices(total: 5, current: 5, count: 3), [])
        XCTAssertEqual(PageImageStore.prefetchIndices(total: 5, current: 4, count: Int.max), [4, 3])
    }

    func testEnergyPolicySkipsSpeculationButStillLoadsRequestedPage() async throws {
        let source = CountingContentSource()
        let gallery = try await source.gallery(1)
        let store = PageImageStore(source: source, allowsPrefetch: { false })
        await store.prefetch(gallery, current: 0, count: 3)
        let speculative = await source.requests
        XCTAssertEqual(speculative, 0)
        _ = try await store.load(gallery.pages[0], galleryID: 1)
        let requested = await source.requests
        XCTAssertEqual(requested, 1)
    }

    @MainActor func testHiddenFeedStopsCoversAndResumesWithoutReplacingResults() async throws {
        let source = feedSource(blocked: [1, 2])
        let loader = GalleryFeedLoader(source: source, images: PageImageStore(source: source))
        await loader.load(GalleryQuery(), reset: true).value
        loader.prioritizeCovers(startingAt: 0, count: 4)
        for id: Int64 in 1...2 { await source.waitForImage(id) }
        let first = try XCTUnwrap(loader.preview(1))
        await loader.load(GalleryQuery(), reset: false).value
        await loader.load(GalleryQuery(), reset: false).value
        let pending = Task { await first.load() }
        await Task.yield()
        loader.suspend()
        for id: Int64 in 1...2 { await source.release(id) }
        await pending.value
        XCTAssertNil(first.image)
        XCTAssertFalse(loader.loading)
        await loader.load(GalleryQuery(), reset: false).value
        let offsets = await source.offsets
        XCTAssertEqual(offsets, [0, 24, 48], "A hidden feed must not request more pages")
        XCTAssertEqual(loader.ids, Array(1...72).map(Int64.init))
        let restarted = expectation(description: "Earlier visible cover restarts after resume")
        let observer = Task { await source.waitForImage(1, occurrences: 2); restarted.fulfill() }
        loader.resume()
        await fulfillment(of: [restarted], timeout: 3)
        observer.cancel()
        await loadCovers(loader)
        XCTAssertTrue(loader.preview(1) === first)
        XCTAssertNotNil(first.image, "A canceled cover must remain retryable on return")
        XCTAssertTrue(loader.ids.allSatisfy { loader.preview($0)?.image != nil })
    }

    func testDiskPageCacheSurvivesStoreRecreationWithoutDownload() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = CountingContentSource()
        let gallery = try await source.gallery(1)
        let firstStore = PageImageStore(source: source, diskDirectory: directory)
        async let first = firstStore.load(gallery.pages[0], galleryID: 1)
        async let second = firstStore.load(gallery.pages[0], galleryID: 1)
        _ = try await (first, second)
        let secondStore = PageImageStore(source: source, diskDirectory: directory)
        let restored = try await secondStore.load(gallery.pages[0], galleryID: 1)
        XCTAssertGreaterThan(restored.size.width, 0)
        let requests = await source.requests
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 1)
    }

    func testCancellingOneConsumerKeepsSharedDownloadAlive() async throws {
        let source = CountingContentSource()
        let gallery = try await source.gallery(1)
        let store = PageImageStore(source: source)
        let first = Task { try await store.load(gallery.pages[0], galleryID: 1) }
        let second = Task { try await store.load(gallery.pages[0], galleryID: 1) }
        try await Task.sleep(for: .milliseconds(50))
        first.cancel()
        do { _ = try await first.value; XCTFail("Cancelled consumer must not receive an image") } catch {}
        _ = try await second.value
        let count = await source.requests
        XCTAssertEqual(count, 1)
    }

    func testChunkedTransportEnforcesBodyLimitAndStatus() async throws {
        let defaults = ReaderPreferences.defaults
        let previous = defaults.string(forKey: "manga.site_address")
        defaults.set("comics.example", forKey: "manga.site_address")
        defer {
            if let previous { defaults.set(previous, forKey: "manga.site_address") }
            else { defaults.removeObject(forKey: "manga.site_address") }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ContentFixtureURLProtocol.self]
        let transport = ContentTransport(configuration: configuration)
        let root = "https://ltn.comics.example/"
        let (data, response) = try await transport.get(URL(string: root + "small")!, limit: 16)
        XCTAssertEqual(data, Data([1, 2, 3, 4, 5, 6]))
        XCTAssertEqual(response.statusCode, 200)
        do { _ = try await transport.get(URL(string: root + "small")!, limit: 4); XCTFail("Must reject streamed overflow") }
        catch ContentError.tooLarge {} catch { XCTFail("Wrong error: \(error)") }
        do { _ = try await transport.get(URL(string: root + "missing")!, limit: 16); XCTFail("Must reject 404") }
        catch ContentError.unavailable(404) {} catch { XCTFail("Wrong error: \(error)") }
        let task = Task { try await transport.get(URL(string: root + "small")!, limit: 16) }
        task.cancel()
        do { _ = try await task.value; XCTFail("Must cancel") } catch {}
    }

    func testOCRFindsSyntheticPageText() async throws {
        let source = FixtureContentSource()
        let gallery = try await source.gallery(1)
        let image = try await PageImageStore(source: source).load(gallery.pages[0], galleryID: 1)
        guard #available(iOS 18.0, *) else { throw XCTSkip("Text recognition needs iOS 18") }
        let regions = try await ReaderTextRecognizer.shared.recognize(image)
        XCTAssertTrue(regions.map(\.text).joined(separator: " ").contains("Native Reader"))
        XCTAssertTrue(regions.allSatisfy { $0.bounds.width > 0 && $0.bounds.height > 0 })
    }

    @MainActor func testBookmarkIsIdempotentAndPreservesFolders() throws {
        let env = AppEnvironment.preview()
        for folder in try env.database.listFolders() { try env.database.deleteFolder(id: folder.id!) }
        XCTAssertEqual(try ContentBookmarkAction.save(id: 900000001, gallery: nil, env: env).message, L10n.text("Saved to bookmarks"))
        XCTAssertEqual(try ContentBookmarkAction.save(id: 900000001, gallery: nil, env: env).message, L10n.text("Already bookmarked"))
        XCTAssertEqual(try env.database.listWorks().filter { $0.galleryId == 900000001 }.count, 1)
        XCTAssertFalse(try env.database.getWork(galleryId: 900000001)!.folders.isEmpty)
    }
}

private actor CountingContentSource: ContentProviding {
    private let fixture = FixtureContentSource()
    private(set) var requests = 0
    func gallery(_ id: Int64) async throws -> NativeGallery { try await fixture.gallery(id) }
    func list(_ query: GalleryQuery, offset: Int, count: Int) async throws -> GalleryBatch { try await fixture.list(query, offset: offset, count: count) }
    func image(_ page: GalleryPage, galleryID: Int64, thumbnail: Bool) async throws -> Data {
        requests += 1
        try await Task.sleep(for: .milliseconds(150))
        return try await fixture.image(page, galleryID: galleryID, thumbnail: thumbnail)
    }
}

private final class ContentFixtureURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: request.url!.lastPathComponent == "missing" ? 404 : 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data([1, 2, 3]))
        client?.urlProtocol(self, didLoad: Data([4, 5, 6]))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private actor RefreshContentSource: ContentProviding {
    var offsets: [Int] = []
    private var fails = false
    func setFailure(_ value: Bool) { fails = value }
    func list(_ query: GalleryQuery, offset: Int, count: Int) async throws -> GalleryBatch {
        offsets.append(offset)
        // Deliberately ignore cancellation to simulate a late transport response.
        try? await Task.sleep(for: .milliseconds(query.language == "english" ? 150 : 30))
        if query.language == "english" { return GalleryBatch(ids: [99], hasMore: false) }
        if fails { throw ContentError.unavailable(503) }
        return GalleryBatch(ids: [Int64(offset + 1)], hasMore: true)
    }
    func gallery(_ id: Int64) async throws -> NativeGallery { try await FixtureContentSource().gallery(id) }
    func image(_ page: GalleryPage, galleryID: Int64, thumbnail: Bool) async throws -> Data { Data() }
}

/// A gated cover request makes publication order deterministic without timing assertions or network access.
private actor PreparedFeedSource: ContentProviding {
    let data: Data
    var blocked: Set<Int64>
    let failedMetadata: Set<Int64>
    let failedImages: Set<Int64>
    private var gates: [Int64: CheckedContinuation<Void, Never>] = [:]
    private var observers: [Int64: (occurrences: Int, continuation: CheckedContinuation<Void, Never>)] = [:]
    private var activeImages = 0
    private(set) var maximumActiveImages = 0
    private(set) var imageRequests: [Int64] = []
    private(set) var offsets: [Int] = []

    init(data: Data, blocked: Set<Int64>, failedMetadata: Set<Int64>, failedImages: Set<Int64>) {
        self.data = data; self.blocked = blocked
        self.failedMetadata = failedMetadata; self.failedImages = failedImages
    }

    func list(_ query: GalleryQuery, offset: Int, count: Int) async throws -> GalleryBatch {
        offsets.append(offset)
        let end = min(108, offset + count)
        let base = query.language == "english" ? 1001 : 1
        return GalleryBatch(ids: (offset..<end).map { Int64(base + $0) }, hasMore: end < 108)
    }

    func gallery(_ id: Int64) async throws -> NativeGallery {
        if failedMetadata.contains(id) { throw ContentError.unavailable(404) }
        let page = GalleryPage(hash: String(format: "%064llx", id), name: "cover.png", width: 8, height: 12, hasAVIF: false)
        return NativeGallery(id: id, title: "Work \(id)", artists: [], language: "korean", type: "manga", tags: [], pages: [page])
    }

    func image(_ page: GalleryPage, galleryID: Int64, thumbnail: Bool) async throws -> Data {
        imageRequests.append(galleryID)
        activeImages += 1
        maximumActiveImages = max(maximumActiveImages, activeImages)
        defer { activeImages -= 1 }
        if let observer = observers[galleryID], imageRequests.filter({ $0 == galleryID }).count >= observer.occurrences {
            observers.removeValue(forKey: galleryID)?.continuation.resume()
        }
        if blocked.contains(galleryID) { await withCheckedContinuation { gates[galleryID] = $0 } }
        try Task.checkCancellation()
        if failedImages.contains(galleryID) { throw URLError(.timedOut) }
        return data
    }

    func waitForImage(_ id: Int64, occurrences: Int = 1) async {
        if imageRequests.filter({ $0 == id }).count >= occurrences { return }
        await withCheckedContinuation { observers[id] = (occurrences, $0) }
    }

    func release(_ id: Int64) {
        blocked.remove(id)
        gates.removeValue(forKey: id)?.resume()
    }
}

extension ReaderUXTests {
    @MainActor func testCachedReaderPersistsExplicitStartingPageWithoutTurningAndResumesThere() async throws {
        let id = Int64.random(in: 1_000_000_000...2_000_000_000)
        let progressKey = "reader_page_\(id)"
        let preferences = ReaderPreferences.defaults
        let settings: [String: Any] = ["reader.resumeBehavior": ReaderResumeBehavior.continueReading.rawValue,
                                      "reader.pagesPerSpread": 1, "reader.helpHidden": true, "reader.autoAdvance": false,
                                      "reader.prefetch": 0, "reader.keepAwake": false, "reader.mode": ReaderMode.horizontal.rawValue]
        let previous = settings.keys.map { ($0, preferences.object(forKey: $0)) }
        for (key, value) in settings { preferences.set(value, forKey: key) }
        ReaderPreferences.defaults.set(20, forKey: progressKey)
        defer {
            ReaderPreferences.defaults.removeObject(forKey: progressKey)
            for (key, value) in previous {
                if let value { preferences.set(value, forKey: key) } else { preferences.removeObject(forKey: key) }
            }
        }
        let pages = (0..<24).map { GalleryPage(hash: String(format: "%064x", $0 + 1), name: "\($0).jpg", width: 800, height: 1200, hasAVIF: false) }
        let gallery = NativeGallery(id: id, title: "Cached reader", artists: [], language: "", type: "", tags: [], pages: pages)
        let source = CachedReaderFixture(gallery: gallery)
        let images = PageImageStore(source: source, allowsPrefetch: { false })
        let env = AppEnvironment.preview()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: NativeReaderView(galleryID: id, initialPage: 5, source: source, images: images,
                                                                savesProgress: true, search: { _ in }, exit: {}).environment(env))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while ReaderPreferences.defaults.integer(forKey: progressKey) != 5 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(ReaderPreferences.defaults.integer(forKey: progressKey), 5, "Opening a cached explicit page must replace the old resume point even without turning")
        window.rootViewController = nil
        let reopened = UIHostingController(rootView: NativeReaderView(galleryID: id, initialPage: 1, source: source, images: images,
                                                                    savesProgress: true, search: { _ in }, exit: {}).environment(env))
        window.rootViewController = reopened
        func shownPage(in controller: UIViewController) -> Int? {
            if let pager = controller as? UIPageViewController {
                return (pager.viewControllers?.first as? ReaderPager.PageController)?.index
            }
            return controller.children.lazy.compactMap { shownPage(in: $0) }.first
        }
        let reopenedDeadline = ContinuousClock.now.advanced(by: .seconds(3))
        while shownPage(in: reopened) == nil && ContinuousClock.now < reopenedDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(shownPage(in: reopened), 4, "A normal reopen must use the newly saved fifth page")
    }

    func testReaderStartsWithCachedThumbnailAndDistinguishesFullResolution() async throws {
        let source = CountingContentSource()
        let gallery = try await source.gallery(1)
        let page = gallery.pages[0]
        let images = PageImageStore(source: source)
        let thumbnail = try await images.load(page, galleryID: gallery.id, thumbnail: true)
        let preview = try XCTUnwrap(ReaderPageImage.cached(hash: page.hash, images: images))
        XCTAssertTrue(preview.image === thumbnail)
        XCTAssertFalse(preview.satisfies(page.hash), "A cached preview must still upgrade to full resolution")
        let fullImage = try await images.load(page, galleryID: gallery.id)
        let full = try XCTUnwrap(ReaderPageImage.cached(hash: page.hash, images: images))
        XCTAssertTrue(full.image === fullImage, "Prefer a decoded full page over its thumbnail")
        XCTAssertTrue(full.satisfies(page.hash), "Retained full pixels need no reload after lifecycle changes")
        XCTAssertFalse(full.satisfies("another-page"))
        let requests = await source.requests
        XCTAssertEqual(requests, 2)
    }

    func testReaderInitialPageMatchesResumeAndSpreadRules() {
        XCTAssertEqual(ReaderLayout.initialPage(1, saved: 7, total: 10, count: 2), 6)
        XCTAssertEqual(ReaderLayout.initialPage(4, saved: 9, total: 10, count: 2), 2)
        XCTAssertEqual(ReaderLayout.initialPage(100, saved: 0, total: 5, count: 2), 4)
        XCTAssertEqual(ReaderLayout.initialPage(Int.min, saved: 0, total: 5, count: 0), 0)
        XCTAssertEqual(ReaderLayout.initialPage(5, saved: 0, total: 0, count: 2), 0)
    }

    @MainActor func testSamePageResolutionUpgradePreservesZoomAndViewport() {
        let page = PageScrollView()
        page.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        let thumbnail = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 600)).image { _ in }
        let full = UIGraphicsImageRenderer(size: CGSize(width: 1600, height: 2400)).image { _ in }
        page.update(image: thumbnail, contentID: "page-1")
        page.layoutIfNeeded()
        page.setZoomScale(2.5, animated: false)
        page.setContentOffset(CGPoint(x: 100, y: 350), animated: false)
        page.layoutIfNeeded()
        let offset = page.contentOffset, imageBounds = page.imageView.bounds, imageFrame = page.imageView.frame
        page.update(image: full, contentID: "page-1")
        page.layoutIfNeeded()
        XCTAssertTrue(page.imageView.image === full)
        XCTAssertEqual(page.zoomScale, 2.5, accuracy: 0.01)
        XCTAssertEqual(page.contentOffset, offset)
        XCTAssertEqual(page.imageView.bounds, imageBounds)
        XCTAssertEqual(page.imageView.frame, imageFrame)
        page.update(image: full, contentID: "page-2")
        page.layoutIfNeeded()
        XCTAssertEqual(page.zoomScale, 1, accuracy: 0.01, "A different page still starts fitted to the viewport")
    }

    /// A preview of another shape than its page (a cropped list thumbnail) must not leave the page letterboxed in the
    /// preview's frame: translated balloons are placed on the frame and would sit off their lettering.
    @MainActor func testPageOfAnotherShapeThanItsPreviewIsLaidOutAgain() {
        let page = PageScrollView()
        page.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        let thumbnail = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 600)).image { _ in }
        let full = UIGraphicsImageRenderer(size: CGSize(width: 1512, height: 2150)).image { _ in }
        page.update(image: thumbnail, contentID: "page-1")
        page.layoutIfNeeded()
        page.update(image: full, contentID: "page-1")
        page.layoutIfNeeded()
        let frame = page.imageView.bounds.size
        XCTAssertEqual(frame.width / frame.height, 1512 / 2150, accuracy: 0.002, "The frame takes the page's own shape")
        XCTAssertTrue(PageScrollView.sameShape(CGSize(width: 232, height: 330), CGSize(width: 1512, height: 2150)), "Rounding is the same shape")
        XCTAssertFalse(PageScrollView.sameShape(CGSize(width: 800, height: 1200), CGSize(width: 1512, height: 2150)))
    }

    @MainActor private func pagerFixture(current: Binding<Int>, images: PageImageStore,
                                         tap: @escaping (CGFloat) -> Void = { _ in }, isActive: Bool = true) -> ReaderPager {
        let pages = (0..<6).map { GalleryPage(hash: String(format: "%064x", $0 + 1), name: "\($0).jpg", width: 800, height: 1200, hasAVIF: false) }
        let gallery = NativeGallery(id: 1, title: "Reader", artists: [], language: "", type: "", tags: [], pages: pages)
        return ReaderPager(gallery: gallery, images: images, vertical: false, rtl: false, current: current,
                           tap: tap, gesture: { _ in }, count: 1, viewport: { _, _, _ in }, isActive: isActive)
    }

    @MainActor func testPagerReusesSpreadAndForwardsLatestActionsWithoutReplacingItsRoot() {
        var current = 0, firstCalls = 0, latestCalls = 0
        let binding = Binding(get: { current }, set: { current = $0 })
        let images = PageImageStore(source: FixtureContentSource())
        let parent = pagerFixture(current: binding, images: images, tap: { _ in firstCalls += 1 })
        let coordinator = ReaderPager.Coordinator(parent)
        let page = coordinator.page(0)
        let originalContent = page.rootView
        let controller = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal)
        controller.setViewControllers([page], direction: .forward, animated: false)
        coordinator.update(pagerFixture(current: binding, images: images, tap: { _ in latestCalls += 1 }), controller: controller)
        XCTAssertTrue(coordinator.page(0) === page)
        originalContent.tap(0.5)
        XCTAssertEqual(firstCalls, 0)
        XCTAssertEqual(latestCalls, 1, "Existing roots must forward through the latest parent without rebuilding")
        coordinator.update(pagerFixture(current: binding, images: images, isActive: false), controller: controller)
        XCTAssertFalse(page.rootView.isActive, "Lifecycle changes still reach retained image tasks")
    }

    @MainActor func testPagerHonorsPageJumpRequestedDuringInteractiveSwipe() {
        var current = 0
        let binding = Binding(get: { current }, set: { current = $0 })
        let images = PageImageStore(source: FixtureContentSource())
        let parent = pagerFixture(current: binding, images: images)
        let coordinator = ReaderPager.Coordinator(parent)
        let first = coordinator.page(0), swiped = coordinator.page(1)
        let controller = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal)
        controller.setViewControllers([first], direction: .forward, animated: false)
        coordinator.pageViewController(controller, willTransitionTo: [swiped])
        current = 4
        coordinator.update(parent, controller: controller)
        XCTAssertTrue(controller.viewControllers?.first === first)
        controller.setViewControllers([swiped], direction: .forward, animated: false)
        coordinator.pageViewController(controller, didFinishAnimating: true, previousViewControllers: [first], transitionCompleted: true)
        XCTAssertEqual(current, 4, "A completed swipe must not overwrite a newer explicit page jump")
        XCTAssertEqual((controller.viewControllers?.first as? ReaderPager.PageController)?.index, 4)
        XCTAssertTrue(coordinator.pages.keys.allSatisfy { abs($0 - 4) <= 1 })
    }

    @MainActor func testPagerCompletedAndCancelledSwipesKeepPositionConsistent() {
        var current = 0
        let binding = Binding(get: { current }, set: { current = $0 })
        let coordinator = ReaderPager.Coordinator(pagerFixture(current: binding, images: PageImageStore(source: FixtureContentSource())))
        let first = coordinator.page(0), second = coordinator.page(1)
        let controller = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal)
        controller.setViewControllers([first], direction: .forward, animated: false)
        coordinator.pageViewController(controller, willTransitionTo: [second])
        coordinator.pageViewController(controller, didFinishAnimating: true, previousViewControllers: [first], transitionCompleted: false)
        XCTAssertEqual(current, 0)
        coordinator.pageViewController(controller, willTransitionTo: [second])
        controller.setViewControllers([second], direction: .forward, animated: false)
        coordinator.pageViewController(controller, didFinishAnimating: true, previousViewControllers: [first], transitionCompleted: true)
        XCTAssertEqual(current, 1)
    }

    @MainActor func testPagerKeepsJumpThatArrivesBeforeSwipeDelegateCallback() {
        var current = 0
        let binding = Binding(get: { current }, set: { current = $0 })
        let parent = pagerFixture(current: binding, images: PageImageStore(source: FixtureContentSource()))
        let coordinator = ReaderPager.Coordinator(parent)
        let first = coordinator.page(0), swiped = coordinator.page(1)
        let controller = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal)
        controller.setViewControllers([first], direction: .forward, animated: false)
        current = 5
        coordinator.pageViewController(controller, willTransitionTo: [swiped])
        coordinator.update(parent, controller: controller)
        controller.setViewControllers([swiped], direction: .forward, animated: false)
        coordinator.pageViewController(controller, didFinishAnimating: true, previousViewControllers: [first], transitionCompleted: true)
        XCTAssertEqual(current, 5)
        XCTAssertEqual((controller.viewControllers?.first as? ReaderPager.PageController)?.index, 5)
    }

    @MainActor func testPageImageReplacementRecomputesAspectFitButUnchangedImageKeepsZoom() {
        let page = PageScrollView()
        page.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        let landscape = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 400)).image { _ in }
        let portrait = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 1200)).image { _ in }
        page.update(image: landscape)
        page.layoutIfNeeded()
        page.setZoomScale(2.5, animated: false)
        page.update(image: landscape)
        XCTAssertEqual(page.zoomScale, 2.5, accuracy: 0.01)
        page.update(image: portrait)
        page.layoutIfNeeded()
        XCTAssertEqual(page.zoomScale, 1, accuracy: 0.01)
        XCTAssertEqual(page.imageView.bounds.height, 800, accuracy: 1)
        XCTAssertEqual(page.imageView.bounds.width, 800 / 3, accuracy: 1)
    }

    @MainActor func testPageGesturesFollowTheirActionsAndReachVoiceOver() throws {
        let page = PageScrollView()
        func taps(_ count: Int, touches: Int = 1) -> UITapGestureRecognizer? {
            page.gestureRecognizers?.compactMap { $0 as? UITapGestureRecognizer }.first { $0.numberOfTapsRequired == count && $0.numberOfTouchesRequired == touches }
        }
        let hold = try XCTUnwrap(page.gestureRecognizers?.compactMap { $0 as? UILongPressGestureRecognizer }.first { abs($0.minimumPressDuration - 0.55) < 0.001 })
        page.setGestureActions([.hold: .bookmark, .doubleTap: .zoom, .twoFingerTap: .none])
        XCTAssertNotNil(taps(2), "Zoom waits for a second tap")
        XCTAssertTrue(hold.isEnabled)
        XCTAssertEqual(taps(1, touches: 2)?.isEnabled, false)
        XCTAssertEqual(page.imageView.accessibilityCustomActions?.map(\.name), [L10n.text("Quick Menu"), L10n.text("Bookmark"), L10n.text("Tap Right"), L10n.text("Tap Left")])

        page.setGestureActions([.hold: .none, .doubleTap: .none, .twoFingerTap: .share])
        XCTAssertNil(taps(2), "No double tap action: single taps act at once")
        XCTAssertFalse(hold.isEnabled)
        XCTAssertEqual(taps(1, touches: 2)?.isEnabled, true)
        XCTAssertEqual(page.imageView.accessibilityCustomActions?.map(\.name), [L10n.text("Quick Menu"), L10n.text("Share"), L10n.text("Tap Right"), L10n.text("Tap Left")])

        var performed: [ViewerGesture] = []
        page.gesture = { performed.append($0) }
        page.setGestureActions([.hold: .bookmark, .doubleTap: .details, .twoFingerTap: .none])
        XCTAssertNotNil(taps(2))
        let details = try XCTUnwrap(page.imageView.accessibilityCustomActions?.first { $0.name == L10n.text("Work Details") })
        XCTAssertTrue(details.actionHandler?(details) ?? false)
        XCTAssertEqual(performed, [.doubleTap])
    }

    @MainActor func testTranslationLabelsFollowImageTransformAndChangedRegionBounds() throws {
        let view = TranslatedPageView(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        let image = UIGraphicsImageRenderer(size: CGSize(width: 800, height: 1200)).image { _ in }
        let regions = [ReaderTextRegion(text: "Translated", bounds: CGRect(x: 0.1, y: 0.2, width: 0.4, height: 0.1))]
        view.configure(image, regions: regions)
        view.layoutIfNeeded()
        let scroll = try XCTUnwrap(view.subviews.compactMap { $0 as? PageScrollView }.first)
        scroll.layoutIfNeeded()
        func visibleLabel() throws -> UILabel {
            try XCTUnwrap(scroll.imageView.subviews.compactMap { $0 as? UILabel }.first {
                $0.accessibilityIdentifier == "reader.translation.text.0"
            })
        }
        let label = try visibleLabel()
        let background = try XCTUnwrap(scroll.imageView.subviews.first { $0 !== label })
        let originalFrame = label.frame
        let backgroundFrame = background.frame
        let textSize = label.sizeThatFits(CGSize(width: label.frame.width, height: .greatestFiniteMagnitude))
        XCTAssertEqual(label.backgroundColor?.cgColor.alpha ?? 0, 0)
        XCTAssertEqual(background.backgroundColor?.cgColor.alpha, 1)
        XCTAssertGreaterThanOrEqual(background.bounds.width, textSize.width + 12)
        XCTAssertGreaterThanOrEqual(background.bounds.height, textSize.height + 8)
        XCTAssertLessThan(background.bounds.height, label.bounds.height)
        XCTAssertGreaterThan(background.layer.cornerRadius, 0)
        XCTAssertEqual(background.center, label.center)
        scroll.setZoomScale(2, animated: false)
        scroll.setContentOffset(CGPoint(x: 50, y: 80), animated: false)
        view.configure(image, regions: regions)
        XCTAssertTrue(try visibleLabel() === label)
        XCTAssertEqual(label.frame, originalFrame, "Zoom and pan transform the existing image hierarchy")
        XCTAssertEqual(background.frame, backgroundFrame)
        view.configure(image, regions: [.init(text: "Translated", bounds: CGRect(x: 0.1, y: 0.5, width: 0.4, height: 0.1))])
        XCTAssertNotEqual(try visibleLabel().frame, originalFrame, "Equal text at new OCR bounds must not retain stale positioning")
    }
}

private struct CachedReaderFixture: ContentProviding {
    let gallery: NativeGallery
    func cachedGallery(_ id: Int64) -> NativeGallery? { id == gallery.id ? gallery : nil }
    func gallery(_ id: Int64) async throws -> NativeGallery { throw ContentError.unavailable(503) }
    func list(_ query: GalleryQuery, offset: Int, count: Int) async throws -> GalleryBatch { .init(ids: [], hasMore: false) }
    func image(_ page: GalleryPage, galleryID: Int64, thumbnail: Bool) async throws -> Data { throw ContentError.unavailable(503) }
}

extension ReaderUXTests {
    @MainActor func testPageTurnKeepsTheNextDownloadAcrossPrefetchWindows() async throws {
        let fixture = FixtureContentSource(), sample = try await fixture.gallery(1)
        let source = ReaderTurnSource(data: try await fixture.image(sample.pages[0], galleryID: sample.id, thumbnail: false))
        let gallery = try await source.gallery(7), images = PageImageStore(source: source, allowsPrefetch: { true })
        let prefetcher = ReaderPagePrefetcher()
        defer { prefetcher.cancel() }
        prefetcher.update(gallery: gallery, images: images, current: 0, count: 3)
        try await waitForReaderTurn { await source.requests(for: 1) == 1 }
        // SwiftUI replaces its page task before the newly visible view attaches.
        prefetcher.update(gallery: gallery, images: images, current: 1, count: 3)
        let visible = Task { try await images.load(gallery.pages[1], galleryID: gallery.id) }
        try await waitForReaderTurn { await images.consumerCount(hash: gallery.pages[1].hash) == 2 }
        await source.release(1)
        _ = try await visible.value
        let downloads = await source.requests(for: 1)
        print("READER_PAGE_TURN_DOWNLOADS=\(downloads)")
        XCTAssertEqual(downloads, 1)
        let canceled = await source.cancellations(for: 1)
        XCTAssertEqual(canceled, 0)
        await source.releaseAll()
    }

    @MainActor func testRollingPrefetchKeepsItsConcurrencyBoundDuringFastTurns() async throws {
        let fixture = FixtureContentSource(), sample = try await fixture.gallery(1)
        let source = ReaderTurnSource(data: try await fixture.image(sample.pages[0], galleryID: sample.id, thumbnail: false))
        let gallery = try await source.gallery(7), images = PageImageStore(source: source, allowsPrefetch: { true })
        let prefetcher = ReaderPagePrefetcher()
        defer { prefetcher.cancel() }
        prefetcher.update(gallery: gallery, images: images, current: 0, count: 3)
        try await waitForReaderTurn { await source.requests(for: 3) == 1 }
        prefetcher.update(gallery: gallery, images: images, current: 1, count: 3)
        prefetcher.update(gallery: gallery, images: images, current: 2, count: 3)
        await source.release(2)
        try await waitForReaderTurn { await source.requests(for: 4) == 1 }
        let fifth = await source.requests(for: 5), peak = await source.maximumConcurrent
        XCTAssertEqual(fifth, 0, "Nearby in-flight requests retain the three speculative slots")
        XCTAssertLessThanOrEqual(peak, 3)
        for page in 1...3 {
            let count = await source.requests(for: page)
            XCTAssertEqual(count, 1)
        }
        prefetcher.cancel()
        try await waitForReaderTurn { await source.activeCount == 0 }
    }

    @MainActor func testVisibleSpreadLoadsBeforeStartingMoreSpeculation() async throws {
        let fixture = FixtureContentSource(), sample = try await fixture.gallery(1)
        let source = ReaderTurnSource(data: try await fixture.image(sample.pages[0], galleryID: sample.id, thumbnail: false))
        let gallery = try await source.gallery(7), images = PageImageStore(source: source, allowsPrefetch: { true })
        let prefetcher = ReaderPagePrefetcher()
        defer { prefetcher.cancel() }
        prefetcher.update(gallery: gallery, images: images, current: 0, count: 3, visibleCount: 2)
        try await waitForReaderTurn { await source.requests(for: 1) == 1 }
        let next = await source.requests(for: 2)
        XCTAssertEqual(next, 0, "The second visible page gets priority over future pages")
        await source.release(1)
        try await waitForReaderTurn { await source.requests(for: 2) == 1 }
        prefetcher.cancel()
        try await waitForReaderTurn { await source.activeCount == 0 }
    }

    @MainActor func testDismissingPrefetchStopsUnusedWorkAndKeepsAVisibleConsumer() async throws {
        let fixture = FixtureContentSource(), sample = try await fixture.gallery(1)
        let source = ReaderTurnSource(data: try await fixture.image(sample.pages[0], galleryID: sample.id, thumbnail: false))
        let gallery = try await source.gallery(7), images = PageImageStore(source: source, allowsPrefetch: { true })
        let prefetcher = ReaderPagePrefetcher()
        defer { prefetcher.cancel() }
        prefetcher.update(gallery: gallery, images: images, current: 0, count: 3)
        try await waitForReaderTurn { await source.requests(for: 3) == 1 }
        let visible = Task { try await images.load(gallery.pages[1], galleryID: gallery.id) }
        try await waitForReaderTurn { await images.consumerCount(hash: gallery.pages[1].hash) == 2 }
        prefetcher.cancel()
        try await waitForReaderTurn { await source.activeCount == 1 }
        let canceled = await source.cancellations(for: 1)
        XCTAssertEqual(canceled, 0)
        await source.release(1)
        _ = try await visible.value
        let count = await source.requests(for: 1)
        XCTAssertEqual(count, 1)
    }

    private func waitForReaderTurn(_ predicate: () async -> Bool) async throws {
        for _ in 0..<400 {
            if await predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Reader request did not reach the expected state")
        throw URLError(.timedOut)
    }
}

private actor ReaderTurnSource: ContentProviding {
    private let data: Data
    private var counts: [Int: Int] = [:]
    private var cancelled: [Int: Int] = [:]
    private(set) var maximumConcurrent = 0
    var activeCount: Int { pending.count }
    private var pending: [UUID: (Int, CheckedContinuation<Data, Error>)] = [:]
    private var released: Set<Int> = [0]
    init(data: Data) { self.data = data }
    func gallery(_ id: Int64) async throws -> NativeGallery {
        NativeGallery(id: id, title: "Reader turns", artists: [], language: "korean", type: "manga", tags: [], pages: (0..<12).map {
            GalleryPage(hash: String(format: "%064x", $0 + 100), name: "\($0).png", width: 800, height: 1200, hasAVIF: false)
        })
    }
    func list(_ query: GalleryQuery, offset: Int, count: Int) async throws -> GalleryBatch { .init(ids: [], hasMore: false) }
    func requests(for page: Int) -> Int { counts[page, default: 0] }
    func cancellations(for page: Int) -> Int { cancelled[page, default: 0] }
    func image(_ page: GalleryPage, galleryID: Int64, thumbnail: Bool) async throws -> Data {
        try Task.checkCancellation()
        let index = Int((page.name as NSString).deletingPathExtension)!
        counts[index, default: 0] += 1
        if released.contains(index) { return data }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()) }
                else {
                    pending[id] = (index, continuation)
                    maximumConcurrent = max(maximumConcurrent, pending.count)
                }
            }
        } onCancel: { Task { await self.cancel(id) } }
    }
    private func cancel(_ id: UUID) {
        guard let (page, continuation) = pending.removeValue(forKey: id) else { return }
        cancelled[page, default: 0] += 1
        continuation.resume(throwing: CancellationError())
    }
    func release(_ page: Int) {
        released.insert(page)
        for id in pending.keys.filter({ pending[$0]?.0 == page }) { pending.removeValue(forKey: id)?.1.resume(returning: data) }
    }
    func releaseAll() { for page in 0..<12 { release(page) } }
}

@MainActor final class ReadingQueueTests: XCTestCase {
    private func makeQueue(_ suite: String = UUID().uuidString) -> (ReadingQueue, UserDefaults, URL) {
        let defaults = UserDefaults(suiteName: suite)!
        let covers = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        return (ReadingQueue(defaults: defaults, covers: covers), defaults, covers)
    }
    private func item(_ id: Int64) -> ReadingQueueItem { .init(id: id, title: "Work \(id)", artists: "", details: "", site: nil) }

    func testWorksWaitInOrderOnceAndLeaveWhenRead() throws {
        let (queue, defaults, covers) = makeQueue()
        let cover = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 900)).image { context in UIColor.red.setFill(); context.fill(CGRect(x: 0, y: 0, width: 600, height: 900)) }
        XCTAssertTrue(queue.add(item(1), cover: cover))
        XCTAssertTrue(queue.add(item(2), cover: nil))
        XCTAssertFalse(queue.add(item(1), cover: nil), "A waiting work keeps its place")
        XCTAssertTrue(queue.add(item(3), cover: nil))
        XCTAssertEqual(queue.items.map(\.id), [1, 2, 3])
        XCTAssertEqual(queue.sequence(from: 2), [2, 3], "The reader pages on through the rest of the list")
        XCTAssertLessThanOrEqual(try XCTUnwrap(queue.cover(1)).size.height, 240, "Covers are kept small")

        queue.move(fromOffsets: [2], toOffset: 0)
        XCTAssertEqual(ReadingQueue(defaults: defaults, covers: covers).items.map(\.id), [3, 1, 2], "The order survives a relaunch")

        queue.finished(1)
        XCTAssertEqual(queue.items.map(\.id), [3, 1, 2], "A work read to the end stays while it is open")
        queue.left(2)
        XCTAssertEqual(queue.items.map(\.id), [3, 1, 2], "Leaving a work not read to the end keeps it")
        queue.left(1)
        XCTAssertEqual(queue.items.map(\.id), [3, 2], "Leaving it takes it out")
        XCTAssertNil(queue.cover(1))
        queue.left(1)
        queue.finished(9)
        XCTAssertTrue(queue.readThrough.isEmpty, "A work not in the list is never marked")
        queue.clear()
        XCTAssertNil(defaults.data(forKey: ReadingQueue.key))
    }

    func testCoversMoveOutOfCachesAndALostOneComesBack() throws {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        let legacy = root.appendingPathComponent("Caches"), covers = root.appendingPathComponent("Support")
        let red = UIGraphicsImageRenderer(size: CGSize(width: 60, height: 90)).image { context in UIColor.red.setFill(); context.fill(CGRect(x: 0, y: 0, width: 60, height: 90)) }
        let first = ReadingQueue(defaults: defaults, covers: legacy)
        first.add(item(1), cover: red)
        first.add(item(2), cover: red)
        XCTAssertNotNil(first.cover(1))

        // Covers kept in the old place move to the new one.
        let queue = ReadingQueue(defaults: defaults, covers: covers, legacyCovers: legacy)
        XCTAssertNotNil(queue.cover(1))
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
        XCTAssertEqual(try covers.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)

        // A cover the system removed is found again: the library first, then the website, once.
        try FileManager.default.removeItem(at: covers.appendingPathComponent("1.jpg"))
        try FileManager.default.removeItem(at: covers.appendingPathComponent("2.jpg"))
        var asked: [Int64] = []
        queue.libraryCover = { $0 == 1 ? red : nil }
        queue.websiteCover = { id in asked.append(id); return id == 2 ? red : nil }
        let revision = queue.coverRevision
        let looked = expectation(description: "covers looked for")
        Task { @MainActor in
            await queue.recoverCover(1)
            await queue.recoverCover(2)
            await queue.recoverCover(2)
            await queue.recoverCover(9)
            looked.fulfill()
        }
        wait(for: [looked], timeout: 5)
        XCTAssertNotNil(queue.cover(1))
        XCTAssertNotNil(queue.cover(2))
        XCTAssertEqual(asked, [2], "The website is asked only when the library has none, and once")
        XCTAssertEqual(queue.coverRevision, revision + 2)
        XCTAssertFalse(asked.contains(9), "A work not in the list is never looked up")
    }

    func testACarriedWorkJoinsOnlyWhenLetGoOverTheDropPanel() {
        let (queue, _, _) = makeQueue()
        let panel = CGRect(x: 16, y: 560, width: 370, height: 190)
        queue.beginCarry(item(7), cover: nil, at: CGPoint(x: 100, y: 300))
        queue.dropZone = panel
        queue.moveCarry(to: CGPoint(x: 120, y: 400))
        XCTAssertFalse(queue.isOverDropZone)
        XCTAssertFalse(queue.endCarry(), "Letting go anywhere else adds nothing")
        XCTAssertNil(queue.carried)
        XCTAssertTrue(queue.items.isEmpty)

        queue.beginCarry(item(9), cover: nil, at: CGPoint(x: 100, y: 300))
        queue.dropZone = panel
        queue.moveCarry(to: CGPoint(x: 200, y: 640))
        XCTAssertTrue(queue.isOverDropZone)
        XCTAssertTrue(queue.endCarry())
        XCTAssertEqual(queue.items.map(\.id), [9])
        XCTAssertNil(queue.carried)
        XCTAssertFalse(queue.isOverDropZone)
    }
}

final class WeeklyHabitsTests: XCTestCase {
    private func defaults() -> UserDefaults { UserDefaults(suiteName: UUID().uuidString)! }

    func testBackupReminderWaitsAWeekFromFirstLaunchAndFromTheLastSave() {
        let store = defaults(), start = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertFalse(BackupReminder.isDue(now: start, defaults: store), "A new install is not asked at once")
        XCTAssertFalse(BackupReminder.isDue(now: start.addingTimeInterval(6 * 86400), defaults: store))
        XCTAssertTrue(BackupReminder.isDue(now: start.addingTimeInterval(7 * 86400), defaults: store))
        BackupReminder.shown(now: start.addingTimeInterval(7 * 86400), defaults: store)
        XCTAssertFalse(BackupReminder.isDue(now: start.addingTimeInterval(8 * 86400), defaults: store), "Shown once a week")
        BackupReminder.saved(now: start.addingTimeInterval(13 * 86400), defaults: store)
        XCTAssertFalse(BackupReminder.isDue(now: start.addingTimeInterval(15 * 86400), defaults: store), "A saved backup restarts the week")
        XCTAssertTrue(BackupReminder.isDue(now: start.addingTimeInterval(20 * 86400), defaults: store))
        store.set(false, forKey: BackupReminder.enabledKey)
        XCTAssertFalse(BackupReminder.isDue(now: start.addingTimeInterval(40 * 86400), defaults: store), "Settings turns it off")
    }

    func testOnlyASingleTagOpensInTheTagLanguage() {
        XCTAssertTrue(TagBrowsing.matches("female:nun"))
        XCTAssertTrue(TagBrowsing.matches("series:example"))
        XCTAssertFalse(TagBrowsing.matches("artist:someone"), "Artists keep their own language")
        XCTAssertFalse(TagBrowsing.matches("language:korean"))
        XCTAssertFalse(TagBrowsing.matches("female:nun male:priest"))
        XCTAssertFalse(TagBrowsing.matches("nun"))
        XCTAssertFalse(TagBrowsing.matches("female:"))
    }

    func testThumbnailGesturesKeepTheirDefaultsAndATapAlwaysActs() {
        let store = defaults()
        XCTAssertEqual(ThumbnailGesture.tap.action(in: store), .open)
        XCTAssertEqual(ThumbnailGesture.doubleTap.action(in: store), .upNext)
        XCTAssertEqual(ThumbnailGesture.hold.action(in: store), .bookmark)
        store.set("details", forKey: ThumbnailGesture.hold.key())
        store.set("bookmark", forKey: ThumbnailGesture.doubleTap.key())
        XCTAssertEqual(ThumbnailGesture.hold.action(in: store), .details)
        XCTAssertEqual(ThumbnailGesture.doubleTap.action(in: store), .bookmark)
        store.set("none", forKey: ThumbnailGesture.tap.key())
        XCTAssertEqual(ThumbnailGesture.tap.action(in: store), .open, "A tap cannot be left with nothing to do")
    }

    func testImageModeGesturesKeepTodaysBehaviorAndTheirOwnChoices() {
        let store = defaults()
        XCTAssertEqual(ThumbnailGesture.tap.action(booru: true, in: store), .open)
        XCTAssertEqual(ThumbnailGesture.doubleTap.action(booru: true, in: store), ThumbnailAction.none)
        XCTAssertEqual(ThumbnailGesture.hold.action(booru: true, in: store), .favorite)
        store.set("folder", forKey: ThumbnailGesture.hold.key(booru: true))
        XCTAssertEqual(ThumbnailGesture.hold.action(booru: true, in: store), .folder)
        XCTAssertEqual(ThumbnailGesture.hold.action(in: store), .bookmark, "Each mode keeps its own choices")
        store.set("upNext", forKey: ThumbnailGesture.doubleTap.key(booru: true))
        XCTAssertEqual(ThumbnailGesture.doubleTap.action(booru: true, in: store), ThumbnailAction.none, "Images have no Up Next")
    }

    func testViewerGesturesKeepTodaysBehaviorUntilChanged() {
        let store = defaults()
        XCTAssertEqual(ViewerGesture.hold.action(in: store), .bookmark)
        XCTAssertEqual(ViewerGesture.doubleTap.action(in: store), .zoom)
        XCTAssertEqual(ViewerGesture.twoFingerTap.action(in: store), ViewerAction.none)
        XCTAssertEqual(ViewerGesture.hold.action(booru: true, in: store), .favorite)
        XCTAssertEqual(ViewerGesture.doubleTap.action(booru: true, in: store), .zoom)
        // Someone who turned Double Tap to Zoom off before keeps quick taps.
        store.set(false, forKey: ReaderPreferences.doubleTapZoomKey)
        XCTAssertEqual(ViewerGesture.doubleTap.action(in: store), ViewerAction.none)
        XCTAssertEqual(ViewerGesture.customActions(in: store).map(\.action), [.bookmark], "VoiceOver keeps the page's Bookmark action")
    }

    func testViewerGestureChoicesFollowEachMode() {
        let store = defaults()
        ViewerGesture.hold.choose(.share, in: store)
        ViewerGesture.twoFingerTap.choose(.details, in: store)
        XCTAssertEqual(ViewerGesture.hold.action(in: store), .share)
        XCTAssertEqual(ViewerGesture.twoFingerTap.action(in: store), .details)
        XCTAssertEqual(ViewerGesture.customActions(in: store).map(\.action), [.share, .details])
        store.set("zoom", forKey: ViewerGesture.hold.key)
        XCTAssertEqual(ViewerGesture.hold.action(in: store), .bookmark, "Only a double tap can zoom")
        store.set("favorite", forKey: ViewerGesture.twoFingerTap.key)
        XCTAssertEqual(ViewerGesture.twoFingerTap.action(in: store), ViewerAction.none, "Comics have no favorites")
        store.set("previews", forKey: ViewerGesture.hold.key)
        XCTAssertEqual(ViewerGesture.hold.action(booru: true, in: store), .favorite, "Images have no page previews")
        XCTAssertFalse(ViewerGesture.doubleTap.choices().contains(.favorite))
        XCTAssertEqual(ViewerGesture.doubleTap.choices().first, .zoom)
    }

    func testDoubleTapChoiceKeepsTheOlderSwitchInStep() {
        let store = defaults()
        ViewerGesture.doubleTap.choose(.none, in: store)
        XCTAssertEqual(store.object(forKey: ReaderPreferences.doubleTapZoomKey) as? Bool, false, "Taps stop waiting for a second one")
        ViewerGesture.doubleTap.choose(.bookmark, in: store)
        XCTAssertEqual(store.object(forKey: ReaderPreferences.doubleTapZoomKey) as? Bool, true)
        XCTAssertEqual(ViewerGesture.doubleTap.action(in: store), .bookmark)
        XCTAssertEqual(ViewerGesture.customActions(in: store).map(\.action), [.bookmark], "One action is offered once")
        ReaderPreferenceReset.reset(booru: false, defaults: store)
        for gesture in ViewerGesture.allCases { XCTAssertEqual(gesture.action(in: store), gesture.standard(), "Reset Viewer Settings resets the gestures") }
    }
}

@MainActor final class RecentWorksTests: XCTestCase {
    func testAMissingCoverComesBackFromTheWebsite() throws {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let covers = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        let red = UIGraphicsImageRenderer(size: CGSize(width: 60, height: 90)).image { context in UIColor.red.setFill(); context.fill(CGRect(x: 0, y: 0, width: 60, height: 90)) }
        let recents = RecentWorks(defaults: defaults, covers: covers)
        recents.opened(work(5))
        recents.opened(work(6))
        recents.storeCover(red, for: 5)
        var asked = 0
        recents.websiteCover = { _ in asked += 1; return red }
        let looked = expectation(description: "cover looked for")
        Task { @MainActor in
            await recents.recoverCover(6)
            await recents.recoverCover(6)
            await recents.recoverCover(5)
            looked.fulfill()
        }
        wait(for: [looked], timeout: 5)
        XCTAssertTrue(recents.hasCover(6))
        XCTAssertEqual(asked, 1, "Asked once, and never for a cover that is there")
    }

    private func work(_ id: Int64, title: String = "", tags: [String] = []) -> RecentWork {
        RecentWork(item: ReadingQueueItem(id: id, title: title.isEmpty ? "Work \(id)" : title, artists: "", details: "", site: nil),
                   openedAt: Date(timeIntervalSince1970: Double(id)), language: "korean", type: "manga", tags: tags)
    }

    func testRecentWorksKeepTheNewestFirstUpToTheChosenCount() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let covers = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let recents = RecentWorks(defaults: defaults, covers: covers)
        XCTAssertEqual(recents.limit, 50, "Fifty works unless changed")
        for id in 1...70 { recents.opened(work(Int64(id))) }
        XCTAssertEqual(recents.entries.count, 50)
        XCTAssertEqual(recents.entries.first?.id, 70)
        XCTAssertEqual(recents.entries.last?.id, 21)

        recents.opened(work(30))
        XCTAssertEqual(recents.entries.first?.id, 30, "Opening a work again moves it to the top")
        XCTAssertEqual(recents.entries.filter { $0.id == 30 }.count, 1)

        recents.setLimit(20)
        XCTAssertEqual(recents.entries.count, 20, "A lower count drops the oldest at once")
        XCTAssertEqual(RecentWorks(defaults: defaults, covers: covers).entries.map(\.id), recents.entries.map(\.id), "The list survives a relaunch")

        recents.setLimit(900)
        XCTAssertEqual(recents.limit, 500, "Five hundred at most")

        recents.setLimit(0)
        XCTAssertTrue(recents.entries.isEmpty, "Don't Keep clears the list")
        recents.opened(work(99))
        XCTAssertTrue(recents.entries.isEmpty, "and keeps nothing new")
    }

    func testRecentWorksAreSearchedAsSavedIs() {
        let entry = work(7, title: "Summer Trip", tags: ["female:glasses", "artist:someone", "tag:school"])
        XCTAssertTrue(entry.matches(WorkQuery("summer")))
        XCTAssertTrue(entry.matches(WorkQuery("female:glasses")))
        XCTAssertTrue(entry.matches(WorkQuery("artist:someone summer")))
        XCTAssertTrue(entry.matches(WorkQuery("language:korean")))
        XCTAssertTrue(entry.matches(WorkQuery("7")))
        XCTAssertFalse(entry.matches(WorkQuery("-female:glasses")))
        XCTAssertFalse(entry.matches(WorkQuery("female:glass")), "A namespaced term matches a whole tag")
        XCTAssertFalse(entry.matches(WorkQuery("winter")))
    }

    func testRecentImagesKeepTheirOwnCount() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let recents = RecentImages(defaults: defaults)
        XCTAssertEqual(recents.limit, 50)
        recents.setLimit(0)
        XCTAssertEqual(RecentImages(defaults: defaults).limit, 0)
    }
}

extension ReaderUXTests {
    func testImprovedTranslationKeepsValidBalloonsAndVerifiedTerms() {
        let sources = ["ユウカ先輩、行こう！", "雨が降っている", "傘は？", "ありがとう", "また明日"]
        let page = ReaderImprovedTranslation(entries: [(1, "유우카 선배, 가요!"), (2, "비가 와요"),
                                                       (2, "비가 내리네요"), (3, "傘は？"), (5, "내일 봐요"), (9, "추가")],
                                            terms: [.init(source: "ユウカ", translation: "유우카"), .init(source: "傘", translation: "우산")])
        let accepted = page.accepted(for: sources, target: "ko")
        XCTAssertEqual(accepted, [0: "유우카 선배, 가요!", 4: "내일 봐요"])
        XCTAssertEqual(page.verifiedTerms(sources: sources, translations: accepted), [.init(source: "ユウカ", translation: "유우카")])
    }

    func testImprovedOCRRecoversSmallTextWithoutReplacingACompleteLineWithAFragment() {
        let full = ReaderTextRegion(text: "忘れないで", bounds: CGRect(x: 0.21, y: 0.56, width: 0.19, height: 0.021), confidence: 0.9)
        let fragment = ReaderTextRegion(text: "忘れ", bounds: CGRect(x: 0.21, y: 0.56, width: 0.08, height: 0.021), confidence: 0.98)
        let missing = ReaderTextRegion(text: "急いで", bounds: CGRect(x: 0.69, y: 0.32, width: 0.13, height: 0.012), confidence: 0.95)
        XCTAssertEqual(ImprovedReaderOCR.merge([full], rescanned: [fragment, missing]), [full, missing])
        let areas = ImprovedReaderOCR.recoveryAreas(for: [missing], width: 650, height: 1000)
        XCTAssertEqual(areas.count, 1)
        XCTAssertTrue(areas[0].contains(CGPoint(x: missing.bounds.midX, y: 1 - missing.bounds.midY)))
        let tall = ImprovedReaderOCR.recoveryAreas(for: [full], width: 1000, height: 4700)
        XCTAssertEqual(tall.count, 4)
        XCTAssertGreaterThan(tall[0].maxY, tall[1].minY)
    }

    @MainActor func testImprovedOCRKeepsWholePageBalloonsAfterAFocusedCropSplitsOrDropsLines() throws {
        let right = ReaderTextRegion(text: "明日は雨", bounds: CGRect(x: 0.555, y: 0.56, width: 0.04, height: 0.16))
        let left = ReaderTextRegion(text: "傘を持とう", bounds: CGRect(x: 0.495, y: 0.58, width: 0.04, height: 0.14))
        let short = ReaderTextRegion(text: "はい", bounds: CGRect(x: 0.15, y: 0.60, width: 0.04, height: 0.08), confidence: 0.55)
        let recovered = ReaderTextRegion(text: "あ。", bounds: CGRect(x: 0.25, y: 0.30, width: 0.04, height: 0.08))
        var cropped = right
        cropped.placement = .init(bounds: right.bounds, background: 0xFFFFFF, erase: right.bounds)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 500)).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 500))
        }
        let balloons = ImprovedReaderOCR.balloons([cropped, left, recovered], original: [right, left, short],
                                                  language: "ja", sourceHint: "ja", rightToLeft: true, image: try XCTUnwrap(image.cgImage))
        XCTAssertEqual(balloons.map(\.text), ["明日は雨傘を持とう", "はい", "あ。"])
        XCTAssertEqual(balloons.first?.bounds, right.bounds.union(left.bounds))
    }

    func testImprovedOCRUsesACompleteEnclosedReadingWithoutDuplicateOverlays() {
        let first = ReaderTextRegion(text: "よかった", bounds: CGRect(x: 0.22, y: 0.63, width: 0.04, height: 0.12))
        let second = ReaderTextRegion(text: "間に合う", bounds: CGRect(x: 0.28, y: 0.60, width: 0.04, height: 0.14))
        let ink = first.bounds.union(second.bounds)
        var enclosed = ReaderTextRegion(text: "間に合う、よかった", bounds: ink)
        enclosed.placement = .init(bounds: ink.insetBy(dx: -0.01, dy: -0.01), background: 0xFFFFFF, erase: ink)
        XCTAssertEqual(ImprovedReaderOCR.reconcile(original: [first, second], refined: [enclosed]), [enclosed])
        enclosed.placement = nil
        XCTAssertEqual(ImprovedReaderOCR.reconcile(original: [first, second], refined: [enclosed]), [first, second])
    }

    @MainActor func testImprovedOCRJoinsShortVerticalColumnsWithoutCrossingABalloonOutline() throws {
        let right = ReaderTextRegion(text: "「女性」に", bounds: CGRect(x: 0.84, y: 0.47, width: 0.046, height: 0.054))
        let left = ReaderTextRegion(text: "慣れましょう", bounds: CGRect(x: 0.785, y: 0.36, width: 0.042, height: 0.164))
        let name = ReaderTextRegion(text: "田中くん♥", bounds: CGRect(x: 0.625, y: 0.31, width: 0.042, height: 0.134))
        func result(divider: Bool) throws -> [String] {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let image = UIGraphicsImageRenderer(size: CGSize(width: 800, height: 1200), format: format).image { context in
                UIColor.white.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 800, height: 1200))
                if divider {
                    UIColor.black.setFill()
                    context.fill(CGRect(x: 664, y: 550, width: 6, height: 110))
                }
            }
            return ImprovedReaderOCR.balloons([right, left, name], language: "ja", rightToLeft: true,
                                                image: try XCTUnwrap(image.cgImage)).map(\.text)
        }
        XCTAssertEqual(Set(try result(divider: false)), ["「女性」に慣れましょう", "田中くん♥"])
        XCTAssertEqual(Set(try result(divider: true)), ["「女性」に", "慣れましょう", "田中くん♥"])
    }

    @MainActor func testImprovedOCROrdersRightPanelFirstAndSamplesItsBackground() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 500, height: 300)).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 500, height: 300))
            UIColor.gray.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 235, height: 300))
            context.fill(CGRect(x: 265, y: 0, width: 235, height: 300))
            UIColor(red: 0.96, green: 0.83, blue: 0.57, alpha: 1).setFill()
            context.fill(CGRect(x: 310, y: 70, width: 150, height: 125))
        }
        let left = ReaderTextRegion(text: "左の台詞", bounds: CGRect(x: 0.15, y: 0.58, width: 0.12, height: 0.08))
        let right = ReaderTextRegion(text: "右の台詞", bounds: CGRect(x: 0.69, y: 0.51, width: 0.12, height: 0.18))
        let panels = ImprovedReaderOCR.balloons([left, right], language: "ja", rightToLeft: true, image: try XCTUnwrap(image.cgImage))
        XCTAssertEqual(panels.map(\.text), [right.text, left.text])
        let placement = try XCTUnwrap(panels.first?.placement)
        XCTAssertGreaterThan(placement.bounds.width, right.bounds.width)
        let background = try XCTUnwrap(placement.background)
        XCTAssertGreaterThan((background >> 16) & 255, background & 255, "Samples the right panel's colored speech balloon")
    }

    @MainActor func testImprovedOCRDistinguishesBoldInkFromDarkBalloonPaper() throws {
        let size = CGSize(width: 500, height: 500)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            // A tight OCR region through a heavy black stroke over white paper.
            UIColor.black.setFill()
            context.fill(CGRect(x: 101, y: 93, width: 58, height: 89))
            // A genuinely dark balloon with light ink.
            context.fill(CGRect(x: 302, y: 68, width: 128, height: 138))
            UIColor.white.setFill()
            context.fill(CGRect(x: 352, y: 105, width: 25, height: 65))
        }
        let darkInk = ReaderTextRegion(text: "あ。", bounds: CGRect(x: 0.21, y: 0.65, width: 0.10, height: 0.15))
        let lightInk = ReaderTextRegion(text: "待って", bounds: CGRect(x: 0.69, y: 0.65, width: 0.08, height: 0.15))
        let balloons = ImprovedReaderOCR.balloons([darkInk, lightInk], language: "ja", rightToLeft: true,
                                                 image: try XCTUnwrap(image.cgImage))
        let first = try XCTUnwrap(balloons.first { $0.text == darkInk.text }?.placement)
        let second = try XCTUnwrap(balloons.first { $0.text == lightInk.text }?.placement)
        XCTAssertEqual(first.background, 0xFFFFFF)
        XCTAssertEqual(first.colors(style: ReaderTranslationStyle()).text, UIColor.black)
        XCTAssertEqual(second.background, 0x000000)
        XCTAssertEqual(second.colors(style: ReaderTranslationStyle()).text, UIColor.white)
    }

    func testInkColorTakesThePaperBackOutOfSoftStrokes() throws {
        func blend(_ ink: (Int, Int, Int), _ paper: (Int, Int, Int), _ share: Double) -> (Int, Int, Int) {
            func c(_ a: Int, _ b: Int) -> Int { Int((Double(a) * share + Double(b) * (1 - share)).rounded()) }
            return (c(ink.0, paper.0), c(ink.1, paper.1), c(ink.2, paper.2))
        }
        // Strokes at most half ink: the cores are grey or pink, the lettering black or red.
        let white = (255, 255, 255)
        let soft = stride(from: 0.1, through: 0.5, by: 0.05).map { blend((0, 0, 0), white, $0) }
        let black = try XCTUnwrap(ComicTextTypesetting.inkColor(soft, paper: white))
        XCTAssertLessThanOrEqual(max(black.0, black.1, black.2), 8, "\(black)")
        let pink = stride(from: 0.1, through: 0.55, by: 0.05).map { blend((210, 20, 30), white, $0) }
        let red = try XCTUnwrap(ComicTextTypesetting.inkColor(pink, paper: white))
        XCTAssertGreaterThan(red.0, 180); XCTAssertLessThan(red.1, 40); XCTAssertLessThan(red.2, 50)
        // White lettering on a dark balloon comes back white; ink like the paper stays as it is.
        let dark = (20, 20, 24)
        let light = try XCTUnwrap(ComicTextTypesetting.inkColor([blend(white, dark, 0.6), blend(white, dark, 0.7)], paper: dark))
        XCTAssertGreaterThanOrEqual(min(light.0, light.1, light.2), 245, "\(light)")
        XCTAssertEqual(ComicTextTypesetting.inkColor([(250, 250, 250)], paper: white).map { [$0.0, $0.1, $0.2] }, [250, 250, 250])
        XCTAssertNil(ComicTextTypesetting.inkColor([], paper: white))
    }

    @MainActor func testTranslationTextKeepsTheOriginalInkWhenItStandsOut() {
        let box = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
        let red = ReaderTranslationPlacement(bounds: box, background: 0xFFFFFF, ink: 0xD21E1E)
        XCTAssertEqual(red.colors(style: ReaderTranslationStyle()).text,
                       UIColor(red: 210 / 255, green: 30 / 255, blue: 30 / 255, alpha: 1))
        let faint = ReaderTranslationPlacement(bounds: box, background: 0xFFFFFF, ink: 0xF0E8A0)
        XCTAssertEqual(faint.colors(style: ReaderTranslationStyle()).text, UIColor.black)
    }

    @MainActor func testImprovedOCRSamplesWhitePaperAcrossAnEstimatedPanelCut() throws {
        let size = CGSize(width: 800, height: 1000)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.gray.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 350, width: size.width, height: 100))
        }
        let caption = ReaderTextRegion(text: "登場人物", bounds: CGRect(x: 0.20, y: 0.585, width: 0.50, height: 0.03))
        let balloons = ImprovedReaderOCR.balloons([caption], language: "ja", rightToLeft: true, image: try XCTUnwrap(image.cgImage))
        let placement = try XCTUnwrap(balloons.first?.placement)
        XCTAssertEqual(placement.background, 0xFFFFFF)
        XCTAssertEqual(placement.colors(style: ReaderTranslationStyle(background: .black)).text, UIColor.black)
    }

    func testModelCanSkipEffectsWithoutDroppingShortDialogueOrRetryingThem() throws {
        #if canImport(FoundationModels)
        guard #available(iOS 26, *) else { throw XCTSkip("Requires Foundation Models") }
        let result = ReaderModelTranslator.parse("""
            1. [[SKIP]]
            2. 어? / 3. 잘못 이어진 문장
            3.
            4. [오류]
            5. 고마워요 [[SKIP]] TERM: 3
            6. 2. 다른 말풍선
            """)
        let sources = ["スリッ", "え？", "ポン", "さようなら", "ありがとう", "もういいよ"]
        XCTAssertEqual(result.accepted(for: sources, target: "ko"), [0: "", 1: "어?", 2: "", 4: "고마워요"])
        #endif
    }

    /// Brackets and symbols in a reply stay as the model wrote them (user's rule, 2026-12-02):
    /// inner thoughts in （…） must never lose their text. Only SKIP is taken out.
    func testBracketsInRepliesStayAndOnlySkipIsRemoved() {
        func clean(_ reply: String, _ source: String = "ねえ") -> String? { ReaderImprovedTranslation.cleaned(reply, source: source) }
        XCTAssertEqual(clean("SKIP"), "")
        XCTAssertEqual(clean("[[skip]]"), "")
        XCTAssertEqual(clean("고마워요 [[SKIP]]"), "고마워요")
        XCTAssertEqual(clean("Let's skip it"), "Let's skip it", "The word skip in a translation is not the SKIP marker")
        XCTAssertEqual(clean("(웃음)"), "(웃음)")
        XCTAssertEqual(clean("[[윙크]] 있잖아"), "[[윙크]] 있잖아")
        XCTAssertEqual(clean("【한숨】 정말이지…"), "【한숨】 정말이지…")
        XCTAssertEqual(clean("그건 (비밀)이야", "それは（秘密）だよ"), "그건 (비밀)이야", "Half-width brackets for a full-width original stay")
        XCTAssertEqual(clean("*♡* 「좋아」 <정말>"), "*♡* 「좋아」 <정말>")
        XCTAssertNil(clean("[오류]"))
        XCTAssertEqual(ReaderImprovedTranslation(entries: [(1, "(그렇구나)"), (2, "응")], terms: [])
            .accepted(for: ["（なるほど）", "うん"], target: "ko"), [0: "(그렇구나)", 1: "응"])
    }

    func testNearbyReadingsBecomeOneBalloonAndDistantOnesStayApart() {
        let first = ReaderTextRegion(text: "今日は", bounds: CGRect(x: 0.40, y: 0.70, width: 0.05, height: 0.15), vertical: true)
        let second = ReaderTextRegion(text: "いい天気", bounds: CGRect(x: 0.35, y: 0.70, width: 0.045, height: 0.15), vertical: true)
        let apart = ReaderTextRegion(text: "また明日", bounds: CGRect(x: 0.10, y: 0.20, width: 0.05, height: 0.15), vertical: true)
        let merged = ImprovedReaderOCR.mergingNearby([first, second, apart])
        XCTAssertEqual(merged.map(\.text), ["今日はいい天気", "また明日"])
        XCTAssertEqual(merged[0].placement?.bounds, first.bounds.union(second.bounds), "One label covers both")
        XCTAssertNil(merged[1].placement, "A balloon on its own is left as it was")
        let english = ImprovedReaderOCR.mergingNearby([
            ReaderTextRegion(text: "I told you", bounds: CGRect(x: 0.1, y: 0.50, width: 0.3, height: 0.04)),
            ReaderTextRegion(text: "already!", bounds: CGRect(x: 0.1, y: 0.45, width: 0.25, height: 0.04)),
        ])
        XCTAssertEqual(english.map(\.text), ["I told you already!"])
    }

    func testModelSetLabelsMergeOnlyWhenTheyShareTheirBalloon() {
        func typeset(_ text: String, _ label: CGRect) -> ReaderTextRegion {
            var region = ReaderTextRegion(text: text, bounds: label.insetBy(dx: 0.01, dy: 0.01), vertical: true)
            region.placement = ReaderTranslationPlacement(bounds: label, background: 0xFFFFFF,
                                                          patches: [ReaderTranslationPatch(area: region.bounds, png: Data())])
            return region
        }
        // Two balloons drawn into one shape: labels side by side, touching, each in its own part.
        let left = typeset("夢を見たの", CGRect(x: 0.10, y: 0.10, width: 0.20, height: 0.20))
        let right = typeset("待っている", CGRect(x: 0.305, y: 0.15, width: 0.20, height: 0.20))
        XCTAssertEqual(ImprovedReaderOCR.mergingNearby([left, right]).map(\.text), ["夢を見たの", "待っている"])
        // Two blocks in one balloon: their labels are nearly the same rectangle.
        let other = typeset("ずっと前に", CGRect(x: 0.12, y: 0.11, width: 0.19, height: 0.19))
        XCTAssertEqual(ImprovedReaderOCR.mergingNearby([left, other]).map(\.text), ["夢を見たのずっと前に"])
    }

    func testShortLinesInsideABalloonAreLeftAsDrawn() async throws {
        let size = CGSize(width: 200, height: 200)
        let image = try XCTUnwrap(UIGraphicsImageRenderer(size: size).image { context in
            UIColor.white.setFill(); context.fill(CGRect(origin: .zero, size: size))
        }.cgImage)
        let balloon = ReaderTranslationPlacement(bounds: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2), background: 0xFFFFFF,
                                                 erase: CGRect(x: 0.45, y: 0.45, width: 0.1, height: 0.1))
        let short = ReaderTextRegion(text: "え？", bounds: CGRect(x: 0.45, y: 0.45, width: 0.1, height: 0.1), placement: balloon)
        let line = ReaderTextRegion(text: "なんですって", bounds: CGRect(x: 0.1, y: 0.1, width: 0.1, height: 0.3), placement: balloon)
        let effects = await ImprovedReaderOCR.effectsToLeaveOriginal([short, line], in: image)
        XCTAssertEqual(effects, [0])
    }

    func testShortLetteringCountsOnlyLetters() {
        func region(_ text: String) -> ReaderTextRegion { ReaderTextRegion(text: text, bounds: CGRect(x: 0, y: 0, width: 0.1, height: 0.1)) }
        XCTAssertTrue(ImprovedReaderOCR.isShortLettering(region("ドン!!")))
        XCTAssertTrue(ImprovedReaderOCR.isShortLettering(region("ザッ")))
        XCTAssertFalse(ImprovedReaderOCR.isShortLettering(region("なんですって")))
        XCTAssertFalse(ImprovedReaderOCR.isShortLettering(region("……")))
    }

    @MainActor func testImprovedOCRReadsASingleKanaInsideABalloon() async throws {
        guard #available(iOS 18.0, *) else { throw XCTSkip("Requires Vision text recognition") }
        let size = CGSize(width: 1000, height: 1500)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.gray.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.white.setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 125, y: 200, width: 330, height: 330))
            let font = UIFont(name: "HiraginoSans-W8", size: 125) ?? UIFont.boldSystemFont(ofSize: 125)
            ("あ。" as NSString).draw(at: CGPoint(x: 207, y: 277), withAttributes: [
                .font: font, .foregroundColor: UIColor.black,
            ])
        }
        let regions = try await ImprovedReaderOCR.recognize(try XCTUnwrap(image.cgImage), languages: ["ja-JP"]).refined
        XCTAssertTrue(regions.contains { $0.text.contains("あ") && $0.placement?.erase != nil })
    }

    /// Eight original scenes rendered as clear print, vertical type, and small type on a tall page.
    @MainActor func testCompareOCRAcross24JapanesePages() async throws {
        guard #available(iOS 18.0, *) else { throw XCTSkip("Requires Vision text recognition") }
        let scenes = [
            ("先輩、電車が来ました。", "선배, 전철이 왔어요.", "着いたら電話してね。", "도착하면 전화해."),
            ("明日は早く出よう。", "내일은 일찍 나가자.", "忘れ物はない？", "빠뜨린 건 없어?"),
            ("この傘を使って。", "이 우산 써.", "ありがとう、助かった。", "고마워, 덕분에 살았어."),
            ("窓を閉めてもいい？", "창문 닫아도 돼?", "うん、少し寒いね。", "응, 좀 춥네."),
            ("今日は何を作るの？", "오늘은 뭐 만들 거야?", "祖母のレシピだよ。", "할머니 레시피야."),
            ("右の扉を開けて。", "오른쪽 문을 열어.", "鍵は机の上だよ。", "열쇠는 책상 위에 있어."),
            ("約束を覚えている？", "약속 기억해?", "もちろん、駅で会おう。", "당연하지, 역에서 만나."),
            ("もう一度読んで。", "한 번 더 읽어 줘.", "最後の行が好きなんだ。", "마지막 줄이 좋거든."),
        ]
        let clock = ContinuousClock()
        var baseline = 0, improved = 0
        var baselineTime = Duration.zero, improvedTime = Duration.zero
        func normalized(_ text: String) -> String { String(text.filter(\.isLetter)) }
        for (first, _, second, _) in scenes {
            for variant in 0..<3 {
                let tall = variant == 2
                let size = CGSize(width: 1100, height: tall ? 3900 : 1450)
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                let original = UIGraphicsImageRenderer(size: size, format: format).image { context in
                    UIColor.gray.setFill()
                    context.fill(CGRect(origin: .zero, size: size))
                    for (index, text) in [first, second].enumerated() {
                        let x: CGFloat = index == 0 ? 595 : 90
                        let y: CGFloat = index == 0 ? (tall ? 660 : 490) : (tall ? 2550 : 740)
                        UIColor.white.setFill()
                        context.cgContext.fillEllipse(in: CGRect(x: x - 55, y: y - 80, width: 435, height: 320))
                        if variant == 1 {
                            let font = CTFontCreateWithName("HiraginoSans-W6" as CFString, 30, nil)
                            let value = NSAttributedString(string: text, attributes: [
                                NSAttributedString.Key(kCTFontAttributeName as String): font,
                                NSAttributedString.Key(kCTVerticalFormsAttributeName as String): true,
                            ])
                            let setter = CTFramesetterCreateWithAttributedString(value)
                            let frame = CTFramesetterCreateFrame(setter, CFRange(),
                                CGPath(rect: CGRect(x: x + 60, y: size.height - y - 200, width: 220, height: 285), transform: nil),
                                [kCTFrameProgressionAttributeName: CTFrameProgression.rightToLeft.rawValue] as CFDictionary)
                            context.cgContext.saveGState()
                            context.cgContext.translateBy(x: 0, y: size.height)
                            context.cgContext.scaleBy(x: 1, y: -1)
                            CTFrameDraw(frame, context.cgContext)
                            context.cgContext.restoreGState()
                        } else {
                            (text as NSString).draw(at: CGPoint(x: x + 24, y: y + 14), withAttributes: [
                                .font: UIFont.systemFont(ofSize: tall ? 17 : 28, weight: .medium), .foregroundColor: UIColor.black,
                            ])
                        }
                    }
                }
                let scale = min(1, 3000 / size.height)
                let displaySize = CGSize(width: size.width * scale, height: size.height * scale)
                let display = UIGraphicsImageRenderer(size: displaySize, format: format).image { _ in
                    original.draw(in: CGRect(origin: .zero, size: displaySize))
                }
                let pixels = try XCTUnwrap(display.cgImage)
                let baselineStart = clock.now
                let normal = try await ReaderTextRecognizer.recognize(pixels, languages: ["ja-JP"])
                baselineTime += clock.now - baselineStart
                let improvedStart = clock.now
                let recovered = try await ImprovedReaderOCR.recognize(pixels, languages: ["ja-JP"], loadDetail: { original }).refined
                improvedTime += clock.now - improvedStart
                for expected in [first, second].map(normalized) {
                    if normal.contains(where: { normalized($0.text) == expected }) { baseline += 1 }
                    if recovered.contains(where: { normalized($0.text) == expected }) { improved += 1 }
                }
            }
        }
        print("24-page Japanese OCR benchmark, exact dialogue regions / 48: full-page \(baseline), enhanced \(improved); total OCR time full-page \(baselineTime), enhanced \(improvedTime)")
        XCTAssertGreaterThanOrEqual(improved, 16, "The clear-print dialogue must remain readable")
    }
}

extension ReaderUXTests {
    @MainActor func testImprovedKoreanLetteringKeepsWordsAndPunctuationTogether() {
        let text = "구부리면 아파요?"
        let fitted = ReaderTranslationLabel.fitted(text, in: CGRect(x: 0, y: 0, width: 35, height: 58))
        XCTAssertEqual(fitted.text.split(whereSeparator: \.isWhitespace), ["구부리면", "아파요?"])
        XCTAssertGreaterThan(fitted.font.pointSize, 5)
        let short = ReaderTranslationLabel.fitted("다행이다.", in: CGRect(x: 0, y: 0, width: 23, height: 45))
        XCTAssertEqual(short.text, "다행이다.")
    }
}
