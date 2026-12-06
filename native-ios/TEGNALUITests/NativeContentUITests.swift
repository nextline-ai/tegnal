import XCTest
import Vision
import UIKit

private extension XCUIElement {
    func waitForSelected(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline { if isSelected { return true }; RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        return isSelected
    }
}

final class NativeContentUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }
    private func workInformationPreview(_ app: XCUIApplication, page: Int) -> XCUIElement {
        let query = app.descendants(matching: .any).matching(identifier: "content.detail.preview.\(page)")
        for _ in 0..<8 {
            if let visible = query.allElementsBoundByIndex.first(where: \.isHittable) { return visible }
            let scrolls = app.scrollViews.matching(identifier: "content.detail.scroll")
            (scrolls.allElementsBoundByIndex.first(where: \.isHittable) ?? scrolls.firstMatch).swipeUp()
        }
        return query.firstMatch
    }
    private func wait(_ item: XCUIElement, _ predicate: String, _ value: String) {
        expectation(for: NSPredicate(format: predicate, value), evaluatedWith: item)
        waitForExpectations(timeout: 10)
    }
    private func launchReader(extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "-manga.showInformationBeforeReading", "YES", "-AppleLanguages", "(ko)", "-AppleLocale", "ko_KR"] + extra
        app.launch()
        let card = element(app, "content.gallery.900000001")
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        card.tap()
        let read = element(app, "content.read")
        XCTAssertTrue(read.waitForExistence(timeout: 10))
        read.tap()
        XCTAssertTrue(element(app, "reader.image").waitForExistence(timeout: 10))
        // Cached previews can exist before fullScreenCover finishes presenting.
        // Wait for the usable destination, not just an image in the view tree.
        if extra.contains("--reader-help-test") {
            expectation(for: NSPredicate(format: "hittable == true"), evaluatedWith: element(app, "reader.help.close"))
        } else {
            expectation(for: NSPredicate { _, _ in
                app.images.matching(identifier: "reader.image").allElementsBoundByIndex.contains { $0.isHittable }
                    && !app.navigationBars.allElementsBoundByIndex.contains { $0.isHittable }
            }, evaluatedWith: app)
        }
        waitForExpectations(timeout: 10)
        return app
    }
    private func tap(_ app: XCUIApplication, x: CGFloat, y: CGFloat = 0.5) {
        app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
    }
    /// The quick menu has no Exit button; the reader closes by pulling its handle down.
    private func exitReader(_ app: XCUIApplication) {
        if element(app, "reader.menu.close").exists { element(app, "reader.menu.close").tap() }
        let handle = element(app, "reader.exitHandle")
        XCTAssertTrue(handle.waitForExistence(timeout: 5))
        handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
    }

    private func menu(_ app: XCUIApplication) {
        expectation(for: NSPredicate { _, _ in
            app.images.matching(identifier: "reader.image").allElementsBoundByIndex.contains { $0.isHittable }
        }, evaluatedWith: app)
        waitForExpectations(timeout: 10)
        tap(app, x: 0.5)
        XCTAssertTrue(element(app, "reader.position").waitForExistence(timeout: 5))
    }
    private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testComicReaderKeepsPageAcrossCompactAndWideViewports() {
        let app = launchReader()
        tap(app, x: 0.9)
        menu(app)
        XCTAssertEqual(element(app, "reader.position").label, "페이지 2 / 3")
        element(app, "reader.menu.close").tap()
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = orientation
            XCTAssertTrue(element(app, "reader.image").waitForExistence(timeout: 5))
            menu(app)
            XCTAssertEqual(element(app, "reader.position").label, "페이지 2 / 3")
            XCTAssertTrue(element(app, "reader.settings").isHittable)
            capture(app, orientation == .portrait ? "Comic reader compact viewport" : "Comic reader wide viewport")
            element(app, "reader.menu.close").tap()
        }
    }

    func testDownloadRunsInTheQuickMenuAndCanBeDeleted() {
        let app = launchReader()
        menu(app)
        let download = element(app, "reader.download")
        XCTAssertTrue(download.waitForExistence(timeout: 5))
        download.tap()
        // The download shows in the quick menu's icon instead of opening the Downloads page.
        XCTAssertFalse(element(app, "manga.downloads").waitForExistence(timeout: 2))
        let downloaded = element(app, "reader.download.offline")
        XCTAssertTrue(downloaded.waitForExistence(timeout: 20))
        capture(app, "Downloaded comic in the quick menu")
        // Downloaded: tapping the filled icon asks before deleting the download.
        downloaded.tap()
        XCTAssertTrue(app.buttons["reader.download.delete"].waitForExistence(timeout: 5))
        app.alerts.buttons["취소"].tap()
        XCTAssertTrue(downloaded.exists)
        downloaded.tap()
        let delete = app.alerts.buttons.matching(identifier: "reader.download.delete").firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        delete.tap()
        XCTAssertTrue(element(app, "reader.download").waitForExistence(timeout: 5))
    }

    func testSettingsSwitchExploreBetweenNativeAndBuiltInBrowser() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "-manga.showInformationBeforeReading", "YES", "--native-content-tab-test", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        app.tabBars.buttons["Explore"].tap()
        XCTAssertTrue(element(app, "content.gallery.900000001").waitForExistence(timeout: 10))
        app.tabBars.buttons["Settings"].tap()
        let setting = app.settingsRow("settings.embeddedBrowser")
        XCTAssertTrue(setting.isHittable)
        XCTAssertEqual(setting.value as? String, "0")
        setting.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertEqual(setting.value as? String, "1")
        capture(app, "Built-in browser setting enabled")
        app.tabBars.buttons["Explore"].tap()
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Browser ready"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["JavaScript ready"].exists)
        XCTAssertFalse(element(app, "content.gallery.900000001").exists)
        app.links["Next test page"].tap()
        XCTAssertTrue(app.staticTexts["Second page"].waitForExistence(timeout: 5))
        app.tabBars.buttons["Settings"].tap()
        app.tabBars.buttons["Explore"].tap()
        XCTAssertTrue(app.staticTexts["Second page"].waitForExistence(timeout: 5))
        element(app, "browser.back").tap()
        XCTAssertTrue(app.staticTexts["Browser ready"].waitForExistence(timeout: 5))
        element(app, "browser.forward").tap()
        XCTAssertTrue(app.staticTexts["Second page"].waitForExistence(timeout: 5))
        element(app, "browser.reload").tap()
        XCTAssertTrue(app.staticTexts["Second page"].waitForExistence(timeout: 5))
        app.links["New-window test page"].tap()
        expectation(for: NSPredicate(format: "value CONTAINS '/third'"), evaluatedWith: element(app, "browser.address"))
        waitForExpectations(timeout: 5)
        capture(app, "Embedded WebKit with navigation")
        app.tabBars.buttons["Settings"].tap()
        for _ in 0..<4 where !setting.isHittable { app.swipeUp() }
        setting.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertEqual(setting.value as? String, "0")
        app.tabBars.buttons["Explore"].tap()
        XCTAssertTrue(element(app, "content.gallery.900000001").waitForExistence(timeout: 10))
        XCTAssertFalse(app.webViews.firstMatch.exists)
    }

    func testWorksByOneArtistPostedTogetherShareOneRow() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "--native-content-long-feed", "--author-run-test", "-AppleLanguages", "(en)"]
        app.launch()
        let run = element(app, "content.authorRun.900000003")
        XCTAssertTrue(run.waitForExistence(timeout: 15))
        XCTAssertTrue(run.staticTexts["Serial Artist"].exists)
        XCTAssertTrue(run.staticTexts["4 works in a row"].exists)
        // The run's works are cards in its strip; the works between them stay in the grid.
        let member = element(app, "content.gallery.900000005")
        let between = element(app, "content.gallery.900000004")
        XCTAssertTrue(member.exists && between.exists)
        XCTAssertTrue(run.frame.contains(member.frame.origin), "\(run.frame) \(member.frame)")
        XCTAssertFalse(run.frame.intersects(between.frame))
        capture(app, "One artist's works in one row")
    }

    /// Settings › Explore & Search › Group Works by Artist off: Explore lays out without the run, while
    /// it stays open, and the work at the top of the screen stays where it was.
    func testGroupWorksByArtistOffShowsCardsWithoutMovingTheScreen() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "--native-content-tab-test", "--native-content-long-feed", "--author-run-test", "-AppleLanguages", "(en)"]
        app.launch()
        func tab(_ name: String) -> XCUIElement {
            let tab = app.tabBars.buttons[name]
            return tab.waitForExistence(timeout: 5) ? tab : app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", name)).firstMatch
        }
        tab("Explore").tap()
        let run = element(app, "content.authorRun.900000003")
        XCTAssertTrue(run.waitForExistence(timeout: 15))
        // A work at the top of the screen, below the run: the run going away adds rows above it. From
        // the 11th work on, rows hold the same works with the run or without it.
        let anchor = element(app, "content.gallery.900000013")
        let window = app.windows.firstMatch
        for _ in 0..<30 where !(anchor.exists && anchor.frame.minY < 260) {
            // Short, slow drags that stop where they end, so the work is caught near the top.
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)), withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        XCTAssertTrue(anchor.exists && anchor.frame.minY < 260, "\(anchor.frame)")
        let before = anchor.frame.minY
        tab("Settings").tap()
        let setting = app.settingsRow("settings.groupsArtists")
        XCTAssertEqual(setting.value as? String, "1", "on by default")
        let unknown = app.settingsRow("settings.groupsUnknownArtists")
        XCTAssertEqual(unknown.value as? String, "0", "Group Unknown Artists Together is off by default")
        XCTAssertTrue(unknown.isEnabled)
        setting.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertEqual(setting.value as? String, "0")
        XCTAssertFalse(unknown.isEnabled, "it counts only while works are grouped by artist")
        tab("Explore").tap()
        XCTAssertTrue(anchor.waitForExistence(timeout: 5))
        var after = CGFloat.nan
        for _ in 0..<10 {
            after = anchor.exists ? anchor.frame.minY : .nan
            if !run.exists && abs(after - before) < 40 { break }
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTAssertFalse(run.exists, "the run is gone")
        XCTAssertLessThan(abs(after - before), 40, "the work at the top stays: \(before) → \(after)")
        capture(app, "Group Works by Artist off")
    }

    /// A list scrolled through thousands of works stalled every scroll. It now lets go of the works
    /// far above, without moving what is on screen, and starts on a later page.
    func testALongListLetsGoOfItsFirstWorksWithoutMovingTheScreen() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "--native-content-long-feed", "--endless-feed", "--slow-feed-pages",
                               "--feed-keeps-works", "48", "-AppleLanguages", "(en)"]
        app.launch()
        XCTAssertTrue(element(app, "content.gallery.900000001").waitForExistence(timeout: 15))
        let cards = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'content.gallery.'"))
        func onScreen() -> [String: CGRect] {
            let screen = app.windows.firstMatch.frame
            var frames: [String: CGRect] = [:]
            for card in cards.allElementsBoundByIndex where card.exists && screen.intersects(card.frame) { frames[card.identifier] = card.frame }
            return frames
        }
        var moved: [String] = []
        for _ in 0..<14 {
            app.swipeUp(velocity: .fast)
            Thread.sleep(forTimeInterval: 1.2)
            let before = onScreen()
            // A page asked for during the swipe arrives now, under a still screen.
            Thread.sleep(forTimeInterval: 2.5)
            let after = onScreen()
            for (id, frame) in before { if let now = after[id], abs(now.minY - frame.minY) > 1 { moved.append("\(id) \(frame.minY) → \(now.minY)") } }
            // A trim that loses its place shows other works altogether.
            if !before.isEmpty, before.keys.allSatisfy({ after[$0] == nil }) { moved.append("\(before.keys.sorted()) → \(after.keys.sorted())") }
        }
        XCTAssertTrue(moved.isEmpty, moved.joined(separator: "\n"))
        element(app, "content.jump").tap()
        app.buttons["Jump to Top"].tap()
        let page = element(app, "content.page")
        XCTAssertTrue(page.waitForExistence(timeout: 5))
        XCTAssertNotEqual(page.label, "Page 1")
        XCTAssertFalse(element(app, "content.gallery.900000001").exists)
        capture(app, "A long list starts on a later page")
    }

    func testCategoryMenuNarrowsTheFeedAndCardsShowTheirCategory() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "--native-content-long-feed", "--show-categories", "-AppleLanguages", "(en)"]
        app.launch()
        let manga = element(app, "content.gallery.900000001")
        XCTAssertTrue(manga.waitForExistence(timeout: 15))
        XCTAssertTrue(manga.label.contains("Manga"), manga.label)
        element(app, "content.category").tap()
        app.buttons["Doujinshi"].tap()
        let doujinshi = element(app, "content.gallery.900000005")
        XCTAssertTrue(doujinshi.waitForExistence(timeout: 10))
        XCTAssertTrue(doujinshi.label.contains("Doujinshi"), doujinshi.label)
        XCTAssertFalse(manga.exists)
        XCTAssertTrue(element(app, "content.category").label.contains("Doujinshi"))
        capture(app, "Feed narrowed to one category")
        element(app, "content.category").tap()
        app.buttons["All Categories"].tap()
        XCTAssertTrue(manga.waitForExistence(timeout: 10))
    }

    func testLibraryCategoryMenuCountsAndNarrowsSavedWorks() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "--category-library-test", "--show-categories", "-AppleLanguages", "(en)"]
        app.launch()
        XCTAssertTrue(element(app, "works.card.900000002").waitForExistence(timeout: 10))
        XCTAssertTrue(element(app, "works.card.900000002").label.contains("Artist CG"))
        element(app, "works.category").tap()
        capture(app, "Library category menu")
        app.buttons["Manga (2)"].tap()
        XCTAssertTrue(element(app, "works.card.900000001").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "works.card.900000006").exists)
        XCTAssertFalse(element(app, "works.card.900000002").exists)
        capture(app, "Library narrowed to one category")
    }

    func testDraggingTheFastScrollHandleCrossesALargeFolder() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "--library-jump-test", "--large-folder-test", "-AppleLanguages", "(en)"]
        app.launch()
        let first = element(app, "works.card.950000001")
        XCTAssertTrue(first.waitForExistence(timeout: 20))
        let handle = element(app, "fastScroll")
        XCTAssertTrue(handle.waitForExistence(timeout: 10), "A folder of 6,000 works gets the handle")
        // The handle shows while the list moves, as the system's indicator does.
        app.swipeUp(velocity: .slow)
        // The handle's element is its thumb; the track runs down to the bottom of the list, and a
        // finger past its end holds the thumb at the end.
        let frame = handle.frame
        let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: frame.midY))
        let end = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: app.frame.maxY - 30))
        start.press(forDuration: 0.3, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.5)
        capture(app, "Fast scroll handle dragged to the bottom of a large folder")
        let value = handle.value as? String ?? ""
        let pattern = try? NSRegularExpression(pattern: "([0-9,]+) / 6,000")
        let match = pattern?.firstMatch(in: value, range: NSRange(value.startIndex..., in: value))
        let place = match.flatMap { Range($0.range(at: 1), in: value) }.flatMap { Int(value[$0].replacingOccurrences(of: ",", with: "")) } ?? 0
        XCTAssertGreaterThan(place, 5000, value)
        let cards = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'works.card.'"))
        let shown = cards.allElementsBoundByIndex.filter(\.isHittable).compactMap { Int64($0.identifier.dropFirst("works.card.".count)) }
        XCTAssertFalse(shown.isEmpty)
        XCTAssertGreaterThan(shown.max() ?? 0, 950000001 + 600, "The cards at the bottom of the folder show: \(shown)")
        XCTAssertFalse(first.exists && first.isHittable)
        // Held halfway, the label says where the list is; let go, the list stays there. The handle
        // has faded by now, so a scroll shows it again first.
        app.swipeDown(velocity: .slow)
        let thumb = handle.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: thumb.midX, dy: thumb.midY))
            .press(forDuration: 0.3, thenDragTo: app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: thumb.midX, dy: app.frame.midY)),
                   withVelocity: .slow, thenHoldForDuration: 6)
        let middle = handle.value as? String ?? ""
        let halfway = pattern?.firstMatch(in: middle, range: NSRange(middle.startIndex..., in: middle))
            .flatMap { Range($0.range(at: 1), in: middle) }.flatMap { Int(middle[$0].replacingOccurrences(of: ",", with: "")) } ?? 0
        XCTAssertTrue((1000...5000).contains(halfway), middle)
        // Jump to Top comes back.
        element(app, "works.jump").tap()
        element(app, "works.jump.top").tap()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        // A grouped folder offers its groups.
        element(app, "works.jump").tap()
        XCTAssertTrue(element(app, "works.jump.group").waitForExistence(timeout: 3))
        element(app, "works.jump.group").tap()
        XCTAssertTrue(app.navigationBars["Go to Group"].waitForExistence(timeout: 5))
        capture(app, "Go to Group list")
    }

    func testLibraryWorkOpensRequestedInformationInBrowserAndCloses() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "-manga.showInformationBeforeReading", "YES", "--library-jump-test", "--browser-fallback-test", "-AppleLanguages", "(en)"]
        app.launch()
        let card = element(app, "works.card.910000001")
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.tap()
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Browser ready"].waitForExistence(timeout: 10))
        let address = element(app, "browser.address").value as? String ?? ""
        XCTAssertTrue(address.contains("/galleries/910000001.html"), address)
        XCTAssertFalse(element(app, "reader.image").exists)
        capture(app, "Library work in browser fallback")
        element(app, "browser.close").tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5))
    }

    func testSavedInformationDismissesDownwardFromTheGrabber() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "-manga.showInformationBeforeReading", "YES", "--library-jump-test", "-AppleLanguages", "(en)"]
        app.launch()
        let card = element(app, "works.card.910000001")
        XCTAssertTrue(card.waitForExistence(timeout: 10)); card.tap()
        let read = element(app, "content.read")
        XCTAssertTrue(read.waitForExistence(timeout: 10))
        let navigation = app.navigationBars["Work Details"]
        XCTAssertTrue(navigation.exists)
        capture(app, "Saved work uses the draggable information sheet")
        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = "Saved information sheet hierarchy"; hierarchy.lifetime = .keepAlways; add(hierarchy)
        let grabber = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: navigation.frame.midX, dy: navigation.frame.minY - 8))
        grabber.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)))
        XCTAssertTrue(read.waitForNonExistence(timeout: 5))
        XCTAssertTrue(card.isHittable)
    }

    func testBottomSwipeRevealsWorkInformationWithoutAdvancingThePage() {
        let app = launchReader()
        for mode in [nil, "수직으로 넘기기", "스크롤로 보기"] as [String?] {
            if let mode {
                element(app, "reader.settings").tap()
                element(app, "reader.settings.mode").tap()
                app.buttons[mode].tap()
                if mode == "스크롤로 보기" {
                    element(app, "reader.settings.continuousInformationSwipe").switches.firstMatch.tap()
                }
                element(app, "reader.settings.done").tap()
                element(app, "reader.menu.close").tap()
            }
            let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
            bottom.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)))
            let number = element(app, "content.detail.workNumber")
            XCTAssertTrue(number.waitForExistence(timeout: 5))
            XCTAssertFalse(element(app, "content.read").isHittable)
            XCTAssertFalse(element(app, "content.detail.cover").isHittable)
            capture(app, "Bottom swipe reveals work information " + (mode ?? "horizontal"))
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "Work information hierarchy " + (mode ?? "horizontal"); hierarchy.lifetime = .keepAlways; add(hierarchy)
            app.buttons["완료"].tap()
            menu(app)
            XCTAssertEqual(element(app, "reader.position").label, "페이지 1 / 3", "Opening work information must not also scroll or turn the page")
        }
    }

    func testExploreInformationDefersPreviewsUntilScrollingAndOpensChosenPage() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "-manga.showInformationBeforeReading", "YES", "-AppleLanguages", "(en)"]
        app.launch()
        let card = element(app, "content.gallery.900000001")
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.tap()
        verifyDeferredDetailPreviews(app)
    }

    func testSavedWorkOpensTheSameInformationAndDeferredPreviews() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "-manga.showInformationBeforeReading", "YES", "--library-jump-test", "-AppleLanguages", "(en)"]
        app.launch()
        let card = element(app, "works.card.910000001")
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.tap()
        XCTAssertFalse(element(app, "reader.image").exists)
        verifyDeferredDetailPreviews(app)
        element(app, "content.close").tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5))
    }

    func testPreviewColumnSettingCreatesProportionalGridWithoutPageNumbers() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "-manga.showInformationBeforeReading", "YES", "--native-content-tab-test", "-AppleLanguages", "(en)"]
        app.launch()
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 10))
        app.buttons["Settings"].tap()
        let picker = app.settingsRow("settings.previewColumns")
        XCTAssertTrue(picker.isHittable)
        XCTAssertTrue(picker.label.contains("Automatic (2× Grid)"))
        picker.tap()
        app.buttons["6"].tap()
        capture(app, "Preview column setting")
        app.buttons["Explore"].tap()
        let card = element(app, "content.gallery.900000001")
        XCTAssertTrue(card.waitForExistence(timeout: 10)); card.tap()
        let first = element(app, "content.detail.preview.1")
        let second = element(app, "content.detail.preview.2")
        let third = element(app, "content.detail.preview.3")
        let scroll = element(app, "content.detail.scroll")
        for _ in 0..<6 where !third.isHittable { scroll.swipeUp() }
        XCTAssertTrue(third.isHittable)
        XCTAssertGreaterThan(second.frame.minX - first.frame.maxX, 0)
        XCTAssertLessThan(second.frame.minX - first.frame.maxX, 14)
        XCTAssertEqual(first.frame.minY, third.frame.minY, accuracy: 1)
        XCTAssertLessThan(first.frame.width, scroll.frame.width / 5)
        XCTAssertFalse(first.staticTexts["1"].exists)
        XCTAssertFalse(second.staticTexts["2"].exists)
        capture(app, "Dense previews with proportional spacing and no page numbers")
        third.tap()
        XCTAssertTrue(element(app, "reader.image").waitForExistence(timeout: 10))
        menu(app)
        element(app, "reader.information").tap()
        let readerFirst = workInformationPreview(app, page: 1), readerSecond = workInformationPreview(app, page: 2)
        XCTAssertTrue(readerSecond.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(readerSecond.frame.minX - readerFirst.frame.maxX, 0)
        XCTAssertLessThan(readerSecond.frame.minX - readerFirst.frame.maxX, 14)
        XCTAssertLessThan(readerFirst.frame.width, app.frame.width / 5)
        XCTAssertFalse(readerFirst.staticTexts["1"].exists)
        capture(app, "Reader uses the same dense preview setting")
    }

    private func verifyDeferredDetailPreviews(_ app: XCUIApplication) {
        XCTAssertTrue(element(app, "content.read").waitForExistence(timeout: 10))
        let preview = element(app, "content.detail.preview.3")
        XCTAssertFalse(preview.exists, "Opening information must not create page thumbnail tasks")
        let scroll = element(app, "content.detail.scroll")
        let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        start.press(forDuration: 0.05, thenDragTo: scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.70)), withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertFalse(preview.exists, "A tiny scroll must not trigger page previews")
        for _ in 0..<6 where !preview.isHittable { scroll.swipeUp() }
        XCTAssertTrue(preview.isHittable)
        capture(app, "Information page previews after intentional scrolling")
        preview.tap()
        XCTAssertTrue(element(app, "reader.image").waitForExistence(timeout: 10))
        menu(app)
        XCTAssertEqual(element(app, "reader.position").label, "Page 3 / 3")
        exitReader(app)
        XCTAssertTrue(element(app, "content.detail.preview.3").waitForExistence(timeout: 5))
    }

    func testEnglishLocalization() { verifyLocalization("en", explore: "Explore", read: "Read", guide: "Reader Guide", menu: "Quick Menu") }
    func testJapaneseLocalization() { verifyLocalization("ja", explore: "探索", read: "読む", guide: "ビューアの使い方", menu: "クイックメニュー") }
    func testKoreanLocalization() { verifyLocalization("ko", explore: "탐색", read: "읽기", guide: "읽기 모드 안내", menu: "퀵 메뉴") }
    func testUnsupportedLanguageFallsBackToEnglish() { verifyLocalization("fr", explore: "Explore", read: "Read", guide: "Reader Guide", menu: "Quick Menu") }

    private func verifyLocalization(_ language: String, explore: String, read: String, guide: String, menu menuTitle: String) {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "-manga.showInformationBeforeReading", "YES", "--native-content-tab-test", "--reader-help-test",
                               "-AppleLanguages", "(\(language))", "-AppleLocale", language]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons[explore].waitForExistence(timeout: 10))
        capture(app, "Localized folders " + language)
        app.tabBars.buttons[explore].tap()
        let card = element(app, "content.gallery.900000001")
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        capture(app, "Localized explore " + language)
        card.tap()
        let readButton = element(app, "content.read")
        XCTAssertTrue(readButton.waitForExistence(timeout: 10))
        XCTAssertEqual(readButton.label, read)
        readButton.tap()
        XCTAssertTrue(element(app, "reader.help.close").waitForExistence(timeout: 10))
        XCTAssertFalse(app.navigationBars[guide].exists)
        element(app, "reader.help.next").tap()
        capture(app, "Localized guide " + language)
        element(app, "reader.help.close").tap()
        // The guide's second step opens the quick menu and leaves it open; a tap would close it.
        if !element(app, "reader.position").waitForExistence(timeout: 2) { menu(app) }
        capture(app, "Localized quick menu " + language)
        element(app, "reader.settings").tap()
        capture(app, "Localized reader settings " + language)
        element(app, "reader.settings.done").tap()
    }

    func testReaderBookmarksAtBothScreenEdgesWithoutTurningPages() {
        let app = launchReader()
        for x in [0.06, 0.94] {
            app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.65)).press(forDuration: 0.8)
            XCTAssertTrue(element(app, "reader.toast").waitForExistence(timeout: 3))
            menu(app)
            XCTAssertEqual(element(app, "reader.position").label, "페이지 1 / 3")
            element(app, "reader.menu.close").tap()
        }
    }

    func testImmersiveReaderGesturesPreviewAndBookmark() {
        let app = launchReader()
        XCTAssertFalse(app.navigationBars.allElementsBoundByIndex.contains { $0.isHittable })
        XCTAssertFalse(element(app, "reader.position").exists)
        capture(app, "Immersive reader without chrome")
        let image = element(app, "reader.image")
        image.doubleTap()
        wait(image, "value == %@", "250%")
        image.doubleTap()
        wait(image, "value == %@", "100%")
        tap(app, x: 0.9)
        menu(app)
        XCTAssertEqual(element(app, "reader.position").label, "페이지 2 / 3")
        element(app, "reader.menu.close").tap()
        tap(app, x: 0.1)
        menu(app)
        XCTAssertEqual(element(app, "reader.position").label, "페이지 1 / 3")
        XCTAssertFalse(element(app, "reader.previous").isEnabled)
        capture(app, "Reader quick menu Liquid Glass white controls")
        element(app, "reader.information").tap()
        let last = workInformationPreview(app, page: 3)
        XCTAssertTrue(last.waitForExistence(timeout: 10))
        last.tap()
        XCTAssertEqual(element(app, "reader.position").label, "페이지 3 / 3")
        XCTAssertFalse(element(app, "reader.next").isEnabled)
        element(app, "reader.menu.close").tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.8)
        XCTAssertTrue(element(app, "reader.toast").waitForExistence(timeout: 3))
        XCTAssertEqual(element(app, "reader.toast").label, "북마크를 표시했습니다")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(element(app, "reader.image").waitForExistence(timeout: 5))
        XCUIDevice.shared.orientation = .portrait
        XCUIDevice.shared.press(.home)
        app.activate()
        menu(app)
        exitReader(app)
        XCTAssertTrue(element(app, "content.read").waitForExistence(timeout: 5))
        XCTAssertEqual(app.webViews.count, 0)
    }

    func testReadingModesAndPersistentQuickMenu() {
        let app = launchReader()
        menu(app)
        element(app, "reader.settings").tap()
        let rtl = element(app, "reader.settings.rtl")
        rtl.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        wait(rtl, "value == %@", "1")
        let bottom = element(app, "reader.settings.bottomMenu")
        bottom.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        wait(bottom, "value == %@", "1")
        element(app, "reader.settings.done").tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: element(app, "reader.settings.done"))
        waitForExpectations(timeout: 10)
        expectation(for: NSPredicate(format: "hittable == true"), evaluatedWith: element(app, "reader.menu.close"))
        waitForExpectations(timeout: 10)
        element(app, "reader.menu.close").tap()
        XCTAssertTrue(element(app, "reader.settings").waitForExistence(timeout: 5))
        // Allow the sheet and glass morph transition to complete before capturing pixels.
        sleep(1)
        capture(app, "Persistent Liquid Glass white controls")
        tap(app, x: 0.1)
        menu(app)
        XCTAssertEqual(element(app, "reader.position").label, "페이지 2 / 3")
        element(app, "reader.settings").tap()
        element(app, "reader.settings.mode").tap()
        app.buttons["수직으로 넘기기"].tap()
        element(app, "reader.settings.done").tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: element(app, "reader.settings.done"))
        waitForExpectations(timeout: 10)
        expectation(for: NSPredicate(format: "hittable == true"), evaluatedWith: element(app, "reader.menu.close"))
        waitForExpectations(timeout: 10)
        element(app, "reader.menu.close").tap()
        app.swipeUp()
        menu(app)
        XCTAssertEqual(element(app, "reader.position").label, "페이지 3 / 3")
        element(app, "reader.settings").tap()
        element(app, "reader.settings.mode").tap()
        app.buttons["스크롤로 보기"].tap()
        element(app, "reader.settings.done").tap()
        element(app, "reader.information").tap()
        workInformationPreview(app, page: 1).tap()
        element(app, "reader.menu.close").tap()
        app.swipeUp()
        menu(app)
        XCTAssertNotEqual(element(app, "reader.position").label, "페이지 1 / 3")
        capture(app, "Continuous reader with quick menu")
    }

    func testContinuousScrollBackwardsKeepsReaderOpenAndTopHandleCloses() {
        let app = launchReader()
        menu(app)
        element(app, "reader.settings").tap()
        element(app, "reader.settings.mode").tap()
        app.buttons["스크롤로 보기"].tap()
        element(app, "reader.settings.done").tap()
        element(app, "reader.information").tap()
        workInformationPreview(app, page: 2).tap()
        element(app, "reader.menu.close").tap()
        let page = element(app, "reader.image")
        XCTAssertTrue(page.waitForExistence(timeout: 5))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        wait(page, "value == %@", "250%")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        wait(page, "value == %@", "100%")
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
        from.press(forDuration: 0.05, thenDragTo: to)
        XCTAssertFalse(element(app, "content.read").isHittable)
        menu(app)
        capture(app, "Continuous scroll backwards stays in reader")
        element(app, "reader.menu.close").tap()
        let handle = element(app, "reader.exitHandle")
        XCTAssertTrue(handle.waitForExistence(timeout: 5))
        handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
        XCTAssertTrue(element(app, "content.read").waitForExistence(timeout: 5))
    }

    func testComicInformationUsesReadableTagsWithoutGenderHeadings() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "-manga.showInformationBeforeReading", "YES", "-AppleLanguages", "(ko)", "-AppleLocale", "ko_KR"]
        app.launch()
        let card = element(app, "content.gallery.900000001")
        XCTAssertTrue(card.waitForExistence(timeout: 10)); card.tap()
        let tag = element(app, "tags.female.female:sample")
        for _ in 0..<3 where !tag.isHittable { app.swipeUp() }
        XCTAssertTrue(tag.isHittable)
        XCTAssertGreaterThan(tag.frame.height, 30)
        XCTAssertFalse(app.staticTexts["여성 태그"].exists)
        XCTAssertFalse(app.staticTexts["남성 태그"].exists)
        capture(app, "Comic information uses readable tags with color-only gender groups")
    }

    func testReaderTagSizesMatchLanguageAndKeepCategoryColors() throws {
        let app = launchReader()
        menu(app)
        element(app, "reader.information").tap()
        let language = element(app, "content.detail.language")
        let tag = element(app, "tags.female.female:sample")
        XCTAssertTrue(language.waitForExistence(timeout: 5))
        XCTAssertTrue(tag.waitForExistence(timeout: 5))
        // List accessibility bounds include row insets. Compare the rendered
        // text instead, so a padded language row cannot hide a tiny tag font.
        let screenshot = try XCTUnwrap(app.screenshot().image.cgImage)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: screenshot).perform([request])
        func textHeight(_ value: String) -> CGFloat? {
            guard let box = request.results?.first(where: { $0.topCandidates(1).first?.string.lowercased() == value })?.boundingBox else { return nil }
            return box.height * CGFloat(screenshot.height)
        }
        let languageHeight = try XCTUnwrap(textHeight("english"))
        let tagHeight = try XCTUnwrap(textHeight("sample"))
        XCTAssertEqual(tagHeight / languageHeight, 1, accuracy: 0.12)
        capture(app, "Consistent language and categorized tag sizes")
    }

    /// Translate starts AI translation by default; the switch under the page picks the standard one.
    private func startStandardTranslation(_ app: XCUIApplication) {
        let standard = app.buttons["기본 번역"]
        if !standard.exists {
            menu(app)
            element(app, "reader.translate").tap()
        }
        XCTAssertTrue(standard.waitForExistence(timeout: 10))
        if !standard.isSelected { standard.tap() }
        XCTAssertTrue(element(app, "reader.translation.retry").waitForExistence(timeout: 10))
    }

    func testTranslateStartsAITranslationWithASwitchUnderThePage() {
        let app = launchReader(extra: ["--reader-japanese-test"])
        menu(app)
        element(app, "reader.translate").tap()
        let ai = app.buttons["AI 번역"], standard = app.buttons["기본 번역"], off = app.buttons["끄기"]
        XCTAssertTrue(ai.waitForExistence(timeout: 10), "Translating shows the mode switch under the page")
        XCTAssertTrue(ai.isSelected, "AI translation is the default")
        XCTAssertFalse(element(app, "reader.original").exists, "AI translation stays in the reader")
        XCTAssertFalse(app.buttons["개선된 AI"].exists)
        let retry = element(app, "reader.translation.retry")
        // A page is translated once: Retry Translation shows only until the page has a translation (a shared one then
        // shows Report instead; this test's on-device translation has nothing to report).
        if retry.exists {
            XCTAssertEqual(retry.label, "다시 번역")
            XCTAssertEqual(retry.frame.midX, app.frame.midX, accuracy: 2)
            XCTAssertLessThan(retry.frame.midY, app.frame.height * 0.2)
        }
        XCTAssertFalse(element(app, "reader.translation.report").exists)
        XCTAssertFalse(element(app, "reader.translation.toggle").exists)
        XCTAssertFalse(element(app, "reader.original").exists)
        capture(app, "AI selected in the translation bar")
        off.tap()
        XCTAssertTrue(off.waitForSelected(timeout: 5), "Off stops translating")
        XCTAssertFalse(retry.exists)
        XCTAssertTrue(ai.exists, "The switch stays under the page after Off")
        menu(app)
        XCTAssertEqual(element(app, "reader.translate").label, "번역 끄기")
        element(app, "reader.translate").tap()
        XCTAssertTrue(ai.waitForNonExistence(timeout: 5), "Stop Translating closes the switch")
        menu(app)
        XCTAssertEqual(element(app, "reader.translate").label, "번역")
        element(app, "reader.translate").tap()
        XCTAssertTrue(ai.waitForExistence(timeout: 10))
        standard.tap()
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        XCTAssertEqual(retry.frame.midX, app.frame.midX, accuracy: 2)
        XCTAssertLessThan(retry.frame.midY, app.frame.height * 0.2)
        XCTAssertFalse(element(app, "reader.original").exists)
        XCTAssertTrue(standard.isSelected)
        // Live Text may show its privacy sheet before it can translate on this device.
        if !off.isHittable {
            let close = app.buttons["닫기"].firstMatch
            if close.isHittable {
                close.tap()
            } else {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                    .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
                if !off.isHittable {
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.89, dy: 0.517)).tap()
                }
            }
        }
        capture(app, "Standard translation with the mode switch beside Live Text's buttons")
        XCTAssertTrue(off.isHittable)
        off.tap()
        XCTAssertTrue(off.waitForSelected(timeout: 5))
        XCTAssertTrue(retry.waitForNonExistence(timeout: 5))
    }

    func testOneTapTranslationOnDevice() throws {
        let app = launchReader()
        startStandardTranslation(app)
        let retry = element(app, "reader.translation.retry")
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: retry)
        waitForExpectations(timeout: 60)
        sleep(5)
        capture(app, "Apple Live Text image translation")
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["ko-KR", "en-US"]
        try VNImageRequestHandler(cgImage: try XCTUnwrap(app.screenshot().image.cgImage)).perform([request])
        let visibleText = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        XCTAssertTrue(visibleText.contains("확대하려면") && visibleText.contains("탭하세요"), "The actual Apple overlay must display translated page content: \(visibleText)")
        func translateControlNearBottom() throws -> Bool {
            try VNImageRequestHandler(cgImage: try XCTUnwrap(app.screenshot().image.cgImage)).perform([request])
            // Vision's origin is at the bottom left: the control sits in the screen's bottom band.
            return (request.results ?? []).contains { ($0.topCandidates(1).first?.string.contains("번역") ?? false) && $0.boundingBox.midY < 0.15 }
        }
        XCTAssertTrue(try translateControlNearBottom(), "The Translate control sits at the bottom of the screen, below the page")
        func analyses() -> Int { Int((element(app, "reader.translation.canvas").value as? String ?? "").filter(\.isNumber)) ?? 0 }
        XCTAssertEqual(analyses(), 1)
        let translatedImage = element(app, "reader.translation.image")
        translatedImage.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        wait(translatedImage, "value == %@", "250%")
        sleep(5)
        XCTAssertEqual(translatedImage.value as? String, "250%")
        capture(app, "Apple image translation enlarged")
        XCTAssertTrue(retry.isEnabled)
        XCTAssertEqual(analyses(), 1, "Zooming does not start translation")
        XCTAssertTrue(try translateControlNearBottom(), "Zoom leaves the Translate control at the bottom of the screen")
        try VNImageRequestHandler(cgImage: try XCTUnwrap(app.screenshot().image.cgImage)).perform([request])
        let enlargedText = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        XCTAssertTrue(enlargedText.contains("탭") || enlargedText.contains("확대"), "The enlarged page must still contain translated content: \(enlargedText)")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.55))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.75)))
        app.pinch(withScale: 1.2, velocity: 1)
        sleep(1)
        XCTAssertNotEqual(translatedImage.value as? String, "250%", "Pinch must reach the image through the system overlay")
        XCTAssertNotEqual(translatedImage.value as? String, "100%")
        XCTAssertEqual(analyses(), 1, "Panning and pinching do not start translation")
        element(app, "reader.translation.retry").tap()
        wait(element(app, "reader.translation.canvas"), "value CONTAINS %@", "2")
        XCTAssertEqual(analyses(), 2, "The retry button analyzes the page again")
        try VNImageRequestHandler(cgImage: try XCTUnwrap(app.screenshot().image.cgImage)).perform([request])
        let controlsText = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        XCTAssertTrue(controlsText.contains { $0.contains("번역") }, "The native translation control must stay on screen after zoom and pan")
        capture(app, "Translation controls remain in viewport after pan and pinch")
        app.buttons["끄기"].tap()
        XCTAssertFalse(retry.exists)
        XCTAssertTrue(element(app, "reader.image").exists)
    }

    func testJapaneseTranslationStartsOnRepeatedOpen() throws {
        let app = launchReader(extra: ["--reader-japanese-test"])
        for attempt in 1...3 {
            startStandardTranslation(app)
            let retry = element(app, "reader.translation.retry")
            expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: retry)
            waitForExpectations(timeout: 60)
            sleep(5)
            capture(app, "Japanese automatic translation \(attempt)")
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["ko-KR", "ja-JP"]
            try VNImageRequestHandler(cgImage: try XCTUnwrap(app.screenshot().image.cgImage)).perform([request])
            let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            XCTAssertTrue(text.contains("날씨") || text.contains("공원"), "Actual translated page content is required: \(text)")
            XCTAssertTrue(retry.isEnabled)
            app.buttons["끄기"].tap()
        }
    }

    func testZoomedSideTapsTurnPagesAndTheMiddleOpensTheQuickMenu() {
        let app = launchReader()
        let image = element(app, "reader.image")
        image.doubleTap()
        wait(image, "value == %@", "250%")
        tap(app, x: 0.9)
        menu(app)
        XCTAssertEqual(element(app, "reader.position").label, "페이지 2 / 3", "A right-side tap turns the page while zoomed")
        element(app, "reader.menu.close").tap()
        image.doubleTap()
        wait(image, "value == %@", "250%")
        tap(app, x: 0.1)
        menu(app)
        XCTAssertEqual(element(app, "reader.position").label, "페이지 1 / 3", "A left-side tap goes back while zoomed")
        XCTAssertEqual(image.value as? String, "100%", "The page reached by a tap starts fitted")
        element(app, "reader.menu.close").tap()
        image.doubleTap()
        wait(image, "value == %@", "250%")
        tap(app, x: 0.5)
        XCTAssertTrue(element(app, "reader.position").waitForExistence(timeout: 5), "The middle opens the quick menu while zoomed")
        XCTAssertEqual(element(app, "reader.position").label, "페이지 1 / 3")
    }

    func testZoomedShortPagePansVerticallyWithoutExitOrPaging() {
        let app = launchReader(extra: ["--reader-short-page-test"])
        let image = element(app, "reader.image")
        image.doubleTap()
        wait(image, "value == %@", "250%")
        let before = image.frame
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)))
        sleep(1)
        XCTAssertTrue(image.isHittable, "The enlarged reader must remain visible and interactive")
        XCTAssertFalse(element(app, "content.read").isHittable, "Downward pan while zoomed must never dismiss")
        XCTAssertGreaterThan(image.frame.minY, before.minY + 80, "Short pages need real vertical travel, not only bounce")
        app.swipeLeft()
        XCTAssertEqual(image.value as? String, "250%", "Horizontal pan must not turn a page")
        capture(app, "Short zoomed image with free vertical movement")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        wait(image, "value == %@", "100%")
        tap(app, x: 0.9)
        menu(app)
        XCTAssertEqual(element(app, "reader.position").label, "페이지 2 / 3")
        element(app, "reader.menu.close").tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)))
        XCTAssertTrue(element(app, "content.read").waitForExistence(timeout: 5))
    }

    func testLongPageScrollsWithSideTapsAndSwipesBeforeThePageTurns() {
        let app = launchReader(extra: ["--reader-long-page-test"])
        let screen = app.frame
        func shown() -> XCUIElement {
            app.images.matching(identifier: "reader.image").allElementsBoundByIndex.first { $0.isHittable } ?? element(app, "reader.image")
        }
        expectation(for: NSPredicate { _, _ in shown().frame.height > screen.height * 2 }, evaluatedWith: app)
        waitForExpectations(timeout: 10)
        XCTAssertEqual(shown().frame.width, screen.width, accuracy: 2, "A strip fills the width")
        XCTAssertEqual(shown().frame.minY, screen.minY, accuracy: 2, "It opens at its top")
        tap(app, x: 0.9)
        sleep(1)
        XCTAssertLessThan(shown().frame.minY, screen.minY - screen.height * 0.6, "A side tap scrolls down the page first")
        // Pulled down away from its top, the page scrolls back up instead of closing the reader.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
        sleep(1)
        XCTAssertTrue(shown().exists, "A pull down inside a long page scrolls it")
        XCTAssertGreaterThan(shown().frame.minY, screen.minY - screen.height * 0.6, "It moved back up")
        menu(app)
        XCTAssertEqual(element(app, "reader.position").label, "페이지 1 / 3")
        element(app, "reader.menu.close").tap()
        // Swipes run along the page to its end, without turning it.
        for _ in 0..<4 { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))) }
        sleep(1)
        XCTAssertEqual(shown().frame.maxY, screen.maxY, accuracy: 2, "At the end of the page")
        capture(app, "Long page scrolled to its end")
        tap(app, x: 0.9)
        menu(app)
        XCTAssertEqual(element(app, "reader.position").label, "페이지 2 / 3", "At its end a side tap turns the page")
        element(app, "reader.menu.close").tap()
        // Going back, the page before opens at its end.
        tap(app, x: 0.1)
        menu(app)
        XCTAssertEqual(element(app, "reader.position").label, "페이지 1 / 3")
        element(app, "reader.menu.close").tap()
        XCTAssertEqual(shown().frame.maxY, screen.maxY, accuracy: 2, "Reached going back, a long page shows its end")
        // A swipe across the page turns it at once.
        app.swipeLeft()
        menu(app)
        XCTAssertEqual(element(app, "reader.position").label, "페이지 2 / 3")
    }

    func testFavoritingATagKeepsItOnItsLine() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let card = element(app, "content.gallery.900000001")
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        card.tap()
        XCTAssertTrue(element(app, "reader.image").waitForExistence(timeout: 10))
        menu(app)
        element(app, "reader.information").tap()
        let artist = element(app, "content.detail.artist.TEGNAL")
        XCTAssertTrue(artist.waitForExistence(timeout: 5))
        let line = artist.frame.minY
        artist.press(forDuration: 0.8)
        let save = app.buttons["tag.menu.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5), "Holding an artist opens its menu")
        XCTAssertEqual(save.label, "Add to Artists")
        XCTAssertTrue(app.buttons["tag.menu.copy"].exists)
        XCTAssertTrue(app.buttons["tag.menu.exclude"].exists)
        save.tap()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(artist.frame.minY, line, accuracy: 3)
        XCTAssertEqual(artist.value as? String, "Favorite Artist")
    }

    func testHoldingAGroupSavesIt() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let card = element(app, "content.gallery.900000001")
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        card.tap()
        XCTAssertTrue(element(app, "reader.image").waitForExistence(timeout: 10))
        menu(app)
        element(app, "reader.information").tap()
        let group = element(app, "tags.group.group:sample circle")
        XCTAssertTrue(group.waitForExistence(timeout: 5))
        group.press(forDuration: 0.8)
        let save = app.buttons["tag.menu.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5), "Holding a tag opens its menu")
        XCTAssertEqual(save.label, "Save Tag")
        save.tap()
        Thread.sleep(forTimeInterval: 1)
        group.press(forDuration: 0.8)
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertEqual(save.label, "Remove Saved Tag", "The menu now offers to remove it")
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); attachment.name = "group saved"; attachment.lifetime = .keepAlways; add(attachment)
    }

    private func launchLinkedWork(_ language: String, locale: String, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "--work-links-test", "-AppleLanguages", "(\(language))", "-AppleLocale", locale] + extra
        app.launch()
        return app
    }
    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }

    func testAWorkLeadsToItsOtherLanguagesAndRelatedWorks() {
        let app = launchLinkedWork("ko", locale: "ko_KR", extra: ["-manga.showInformationBeforeReading", "YES"])
        let card = element(app, "content.gallery.900000001")
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        card.tap()
        let suggestion = element(app, "content.detail.versionSuggestion")
        XCTAssertTrue(suggestion.waitForExistence(timeout: 10), "An English work with a Korean version offers it to a Korean reader")
        XCTAssertGreaterThan(suggestion.frame.minY, element(app, "content.bookmark").frame.maxY, "It sits just below Save to Library")
        shot("language suggestion")
        suggestion.tap()
        wait(element(app, "content.detail.metadata"), "label BEGINSWITH %@", "korean")
        XCTAssertFalse(element(app, "content.detail.versionSuggestion").exists, "Already in the reader's language")
        XCTAssertTrue(element(app, "content.detail.version.900000001").waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "content.detail.version.900000002").exists, "A work never links to itself")
        shot("opened version")
        app.navigationBars.buttons["BackButton"].tap()
        wait(element(app, "content.detail.metadata"), "label BEGINSWITH %@", "english")

        let scroll = app.scrollViews.matching(identifier: "content.detail.scroll").firstMatch
        let related = element(app, "content.gallery.900000011")
        for _ in 0..<8 where !related.isHittable { scroll.swipeUp() }
        XCTAssertTrue(related.waitForExistence(timeout: 10))
        XCTAssertTrue(element(app, "content.gallery.900000012").exists)
        XCTAssertFalse(app.scrollViews.matching(identifier: "content.detail.related").firstMatch.descendants(matching: .any).matching(identifier: "content.gallery.900000002").firstMatch.exists,
                       "This work's own translation is not a related work")
        shot("related works")
        related.tap()
        wait(element(app, "content.detail.title"), "label CONTAINS %@", "900000011")
    }

    func testReaderInformationOffersYourLanguageBelowSaving() {
        let app = launchLinkedWork("ko", locale: "ko_KR")
        let card = element(app, "content.gallery.900000001")
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        card.tap()
        XCTAssertTrue(element(app, "reader.image").waitForExistence(timeout: 10))
        menu(app)
        element(app, "reader.information").tap()
        let suggestion = element(app, "content.detail.versionSuggestion")
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(suggestion.frame.minY, element(app, "content.bookmark").frame.maxY)
        shot("reader language suggestion")
    }

    func testChangingLanguageInTheReaderKeepsThePage() {
        let app = launchLinkedWork("en", locale: "en_US")
        let card = element(app, "content.gallery.900000001")
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        card.tap()
        XCTAssertTrue(element(app, "reader.image").waitForExistence(timeout: 10))
        menu(app)
        element(app, "reader.next").tap()
        XCTAssertEqual(element(app, "reader.position").label, "Page 2 / 3")
        element(app, "reader.information").tap()
        let version = element(app, "content.detail.version.900000002")
        XCTAssertTrue(version.waitForExistence(timeout: 5))
        shot("reader languages")
        version.tap()
        XCTAssertTrue(element(app, "reader.image").waitForExistence(timeout: 10))
        menu(app)
        XCTAssertEqual(element(app, "reader.position").label, "Page 2 / 3")
        element(app, "reader.information").tap()
        wait(element(app, "content.detail.metadata"), "label BEGINSWITH %@", "korean")
    }

    func testChoosingAFolderSavesAtOnceAndOffersAnotherChange() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let card = element(app, "content.gallery.900000001")
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        card.tap()
        XCTAssertTrue(element(app, "reader.image").waitForExistence(timeout: 10))
        menu(app)
        element(app, "reader.bookmark").tap()
        let change = element(app, "reader.toast.folder")
        XCTAssertTrue(change.waitForExistence(timeout: 3))
        change.tap()
        // The sheet starts with Create New Folder; the folders follow it.
        let folder = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@ AND identifier != %@", "workFolder.", "workFolder.create")).firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 5))
        folder.tap()
        XCTAssertTrue(folder.waitForNonExistence(timeout: 5))
        XCTAssertTrue(change.waitForExistence(timeout: 5), "The notice must offer another change")
        XCTAssertTrue(element(app, "reader.toast").label.contains("Saved to folder"))
        XCTAssertTrue(element(app, "reader.toast").label.contains("Unfiled"))
    }

    func testWorkInformationLeadsWithTitleAndDetails() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "-manga.showInformationBeforeReading", "NO",
                               "-AppleLanguages", "(ko)", "-AppleLocale", "ko_KR"]
        app.launch()
        let card = element(app, "content.gallery.900000001")
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        card.tap()
        XCTAssertTrue(element(app, "reader.image").waitForExistence(timeout: 10))
        menu(app)
        element(app, "reader.information").tap()

        // Do not scroll before checking the initial layout.
        let title = element(app, "content.detail.title")
        XCTAssertTrue(title.waitForExistence(timeout: 3))
        XCTAssertTrue(title.isHittable)
        XCTAssertFalse(element(app, "content.detail.moreInformation").exists)
    }

    func testHelpCanBeDismissedAndReopened() {
        let app = launchReader(extra: ["--reader-help-test"])
        XCTAssertTrue(element(app, "reader.help.close").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "reader.help.overlay").exists)
        XCTAssertTrue(element(app, "reader.image").exists, "The actual work stays behind the overlay")
        XCTAssertFalse(app.segmentedControls.element.exists, "There is no separate manual")
        capture(app, "Reader center coach mark")
        tap(app, x: 0.5)
        XCTAssertTrue(element(app, "reader.settings").waitForExistence(timeout: 5))
        capture(app, "Reader real quick menu coach mark")
        element(app, "reader.help.next").tap()
        XCTAssertFalse(element(app, "reader.settings").exists)
        capture(app, "Reader exit coach mark")
        element(app, "reader.help.next").tap()
        XCTAssertFalse(element(app, "reader.help.overlay").exists)
        menu(app)
        element(app, "reader.settings").tap()
        app.swipeUp()
        app.swipeUp()
        element(app, "reader.settings.help").tap()
        XCTAssertTrue(element(app, "reader.help.close").waitForExistence(timeout: 5))
        element(app, "reader.help.close").tap()
    }

    func testMultiplePagesAutoAdvanceAndDownwardExit() {
        let app = launchReader(extra: ["--reader-auto-test"])
        menu(app)
        element(app, "reader.settings").tap()
        element(app, "reader.settings.spread").tap()
        app.buttons["2페이지"].tap()
        // Auto Advance sits below the translation settings.
        let auto = app.descendants(matching: .any)["reader.settings.auto"]
        for _ in 0..<4 where !auto.exists { app.swipeUp() }
        auto.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        element(app, "reader.settings.done").tap()
        element(app, "reader.menu.close").tap()
        capture(app, "Two pages side by side")
        // Auto advance moves by the spread size; the quick menu then pauses it.
        sleep(3)
        menu(app)
        XCTAssertEqual(element(app, "reader.position").label, "페이지 3 / 3")
        // The exit gesture also works while the quick menu is open.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)))
        XCTAssertTrue(element(app, "content.read").waitForExistence(timeout: 5))
    }

    func testExploreTabAndDetailSearch() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "-manga.showInformationBeforeReading", "YES", "-AppleLanguages", "(ko)", "-AppleLocale", "ko_KR", "--native-content-tab-test"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["탐색"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.tabBars.buttons["전체"].exists)
        app.tabBars.buttons["탐색"].tap()
        XCTAssertFalse(element(app, "content.open").exists)
        XCTAssertFalse(element(app, "content.close").exists)
        element(app, "content.sort").tap()
        app.buttons["주간 인기순"].tap()
        element(app, "content.language").tap()
        app.buttons["영어"].tap()
        let card = element(app, "content.gallery.900000001")
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.tap()
        element(app, "content.read").tap()
        menu(app)
        element(app, "reader.information").tap()
        element(app, "tags.female.female:sample").tap()
        XCTAssertTrue(element(app, "content.gallery.900000001").waitForExistence(timeout: 10))
        XCTAssertEqual(element(app, "content.search").value as? String, "female:sample")
        capture(app, "Explore tab tag search")
    }

    func testFolderQuickJumpToOldestAndMonth() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "-manga.showInformationBeforeReading", "YES", "-AppleLanguages", "(ko)", "-AppleLocale", "ko_KR", "--library-jump-test"]
        app.launch()
        let jump = element(app, "works.jump")
        XCTAssertTrue(jump.waitForExistence(timeout: 10))
        // The site menu, which also adds a work by number, ends the bar right after Quick Jump.
        XCTAssertLessThanOrEqual(element(app, "content.siteMenu").frame.midX - jump.frame.midX, 44)
        jump.tap()
        app.buttons["맨 아래로"].tap()
        let oldest = element(app, "works.card.910000120")
        expectation(for: NSPredicate(format: "hittable == true"), evaluatedWith: oldest)
        waitForExpectations(timeout: 10)
        capture(app, "Folder oldest work without scrolling")
        jump.tap()
        app.buttons["맨 위로"].tap()
        XCTAssertTrue(element(app, "works.card.910000001").isHittable)
        jump.tap()
        app.buttons["저장한 날짜로 보기"].tap()
        let august = element(app, "works.month.2026-08")
        XCTAssertTrue(august.waitForExistence(timeout: 5))
        capture(app, "Folder saved date picker")
        august.tap()
        expectation(for: NSPredicate(format: "hittable == true"), evaluatedWith: element(app, "works.card.910000061"))
        waitForExpectations(timeout: 10)
        capture(app, "Folder jumped to August")

        // Works saved together are picked all at once, to move or delete together.
        jump.tap()
        app.buttons["저장한 날짜로 보기"].tap()
        let together = element(app, "works.batch.1786780800.select")
        XCTAssertTrue(together.waitForExistence(timeout: 5))
        together.tap()
        expectation(for: NSPredicate(format: "hittable == true"), evaluatedWith: element(app, "works.card.920000001"))
        waitForExpectations(timeout: 10)
        capture(app, "Works saved together selected")
        element(app, "works.selection.delete").tap()
        XCTAssertTrue(app.alerts.staticTexts["작품 6개를 삭제합니다."].waitForExistence(timeout: 5))
        app.alerts.buttons["취소"].tap()
    }

    /// The Automatic Backups screen lists the backups, Back Up Now adds one, and Restore asks plainly first.
    func testDeleteAllDataAsksForEveryCheckBeforeTheHoldButton() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "--native-content-tab-test", "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "--automatic-backups-test"]
        app.launch()
        app.tabBars.buttons["Settings"].tap()
        app.settingsRow("settings.libraryManagement").tap()
        let entry = element(app, "settings.deleteAllData")
        for _ in 0..<6 where !entry.isHittable { app.swipeUp() }
        entry.tap()
        let next = element(app, "deleteAll.continue")
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        XCTAssertFalse(next.isEnabled, "Nothing is chosen yet")
        XCTAssertTrue(element(app, "deleteAll.startFresh").exists)
        element(app, "deleteAll.eraseICloud").tap()
        capture(app, "Delete all data choice")
        XCTAssertTrue(next.isEnabled)
        // The link sits under the bottom bar until the page scrolls; XCUITest counts it hittable there.
        element(app, "deleteAll").swipeUp()
        Thread.sleep(forTimeInterval: 1)
        next.tap()
        let checks = app.descendants(matching: .any).matching(identifier: "deleteAll.ack")
        XCTAssertTrue(checks.firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "deleteAll.hold").exists, "The hold button waits for every check")
        // The checks sit under the bottom bar until the page scrolls to its end; XCUITest counts them hittable there.
        element(app, "deleteAll").swipeUp()
        element(app, "deleteAll").swipeUp()
        // A tap while the page still coasts only stops it.
        Thread.sleep(forTimeInterval: 1)
        for index in 0..<checks.count {
            let check = checks.element(boundBy: index)
            check.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            expectation(for: NSPredicate(format: "isSelected == true"), evaluatedWith: check)
            waitForExpectations(timeout: 3)
        }
        let hold = element(app, "deleteAll.hold")
        for _ in 0..<4 where !hold.exists || !hold.isHittable { app.swipeUp() }
        XCTAssertTrue(hold.waitForExistence(timeout: 3), "Every item checked shows the hold button")
        capture(app, "Delete all data confirm")
        element(app, "deleteAll.keep").tap()
        XCTAssertFalse(element(app, "deleteAll").waitForExistence(timeout: 2), "Keep My Data closes the page and deletes nothing")
    }

    func testAutomaticBackupsListBackUpNowAndTheRestoreQuestion() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "--native-content-tab-test", "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "--automatic-backups-test"]
        app.launch()
        app.tabBars.buttons["Settings"].tap()
        let tools = app.settingsRow("settings.libraryManagement")
        tools.tap()
        let entry = element(app, "settings.automaticBackups")
        for _ in 0..<4 where !entry.isHittable { app.swipeUp() }
        entry.tap()
        let rows = app.descendants(matching: .any).matching(identifier: "backups.row")
        let first = rows.firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertEqual(rows.count, 2, "The two backups made for the test are listed")
        let labels = rows.allElementsBoundByIndex.map(\.label).joined(separator: "\n")
        XCTAssertTrue(labels.contains("Data from 1.5.1"), "The data version is shown")
        XCTAssertTrue(labels.contains("Manual backup"))
        XCTAssertTrue(labels.contains("Kept longer"), "The newest backups are kept longer")
        XCTAssertFalse(labels.contains("Always kept"), "Nothing is always kept unless chosen")
        XCTAssertTrue(labels.contains(" ago"), "Each backup says how long ago it was made")
        XCTAssertTrue(element(app, "backups.periodic").exists, "The backup every 3 days can be turned off")
        capture(app, "Automatic backups")
        element(app, "backups.backUpNow").tap()
        expectation(for: NSPredicate(format: "count == 3"), evaluatedWith: rows)
        waitForExpectations(timeout: 15)
        let menu = element(app, "backups.menu")
        menu.tap()
        element(app, "backups.restore").tap()
        let alert = app.alerts["Restore This Backup?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        XCTAssertTrue(alert.staticTexts.containing(NSPredicate(format: "label CONTAINS 'not merged'")).count > 0, "The question says it replaces, not merges")
        capture(app, "Automatic backups restore question")
        alert.buttons["Cancel"].tap()
        XCTAssertFalse(alert.waitForExistence(timeout: 1), "Cancelling restores nothing")

        // Always keep one: it moves to its own section, outside the limit.
        menu.tap()
        element(app, "backups.keep").tap()
        app.buttons["Always Keep"].firstMatch.tap()
        XCTAssertTrue(element(app, "backups.alwaysSize").waitForExistence(timeout: 10), "The status shows what is kept outside the limit")
        let pinnedRow = rows.matching(NSPredicate(format: "label CONTAINS 'Always kept'")).firstMatch
        XCTAssertTrue(pinnedRow.waitForExistence(timeout: 5), rows.allElementsBoundByIndex.map(\.label).joined(separator: " | "))
        capture(app, "Automatic backups always kept")
        let footer = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'are outside the'")).firstMatch
        for _ in 0..<4 where !footer.exists { app.swipeUp() }
        XCTAssertTrue(footer.exists, "The always-kept section says it is outside the limit")
    }

    /// Duplicates are found by title without brackets, cleaned up in one go with the chosen keeper, and undone.
    func testDuplicateCleanupRemovesExtraCopiesInOneGoAndUndoes() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "--native-content-tab-test", "-AppleLanguages", "(ko)", "-AppleLocale", "ko_KR", "--duplicate-cleanup-test"]
        app.launch()
        app.tabBars.buttons["설정"].tap()
        app.settingsRow("settings.duplicates").tap()
        let summary = element(app, "duplicates.summary")
        XCTAssertTrue(summary.waitForExistence(timeout: 10))
        XCTAssertEqual(summary.label, "여러 폴더에 저장된 작품 1개 · 뺄 폴더 1개", "The same work number is found first")
        capture(app, "Duplicate cleanup by work number")
        element(app, "duplicates.match").tap()
        app.buttons["제목과 작가가 같을 때"].tap()
        expectation(for: NSPredicate(format: "label == %@", "중복 묶음 2개 · 지울 사본 2개"), evaluatedWith: summary)
        waitForExpectations(timeout: 10)
        capture(app, "Duplicate cleanup options")
        let first = element(app, "duplicates.copy.930000010")
        for _ in 0..<6 where !(first.exists && first.isHittable) { app.swipeUp() }
        XCTAssertEqual(first.value as? String, "남김", "Saved first stays by default")
        XCTAssertEqual(element(app, "duplicates.copy.930000030").value as? String, "제거")
        // Keep the later copy of the other work instead.
        let later = element(app, "duplicates.copy.930000050")
        for _ in 0..<4 where !(later.exists && later.isHittable) { app.swipeUp() }
        capture(app, "Duplicate cleanup groups")
        later.tap()
        XCTAssertEqual(later.value as? String, "남김")
        element(app, "duplicates.apply").tap()
        element(app, "duplicates.confirm").tap()
        let undo = element(app, "duplicates.undo")
        XCTAssertTrue(undo.waitForExistence(timeout: 10))
        for _ in 0..<6 where !(summary.exists && summary.isHittable) { app.swipeDown() }
        XCTAssertEqual(summary.label, "중복 묶음 0개 · 지울 사본 0개")
        capture(app, "Duplicate cleanup done")
        undo.tap()
        expectation(for: NSPredicate(format: "label == %@", "중복 묶음 2개 · 지울 사본 2개"), evaluatedWith: summary)
        waitForExpectations(timeout: 10)
    }

    /// The first time a website's favorites can be synced, nothing changes until the person chooses how.
    func testFavoritesSyncAsksHowToStartFirst() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "-AppleLanguages", "(ko)", "-AppleLocale", "ko_KR", "--favorites-setup-test"]
        app.launch()
        let keep = element(app, "favoritesSetup.keepLibrary")
        XCTAssertTrue(keep.waitForExistence(timeout: 10))
        XCTAssertTrue(element(app, "favoritesSetup.bringIn").exists)
        XCTAssertTrue(element(app, "favoritesSetup.off").exists)
        capture(app, "Favorites sync first choice")
        keep.tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: keep)
        waitForExpectations(timeout: 10)
    }

    /// A comics translation add-on names `female:` tags by their `tag:` translation, and Korean typed into the search
    /// is suggested and searched as the tag.
    func testComicsTranslationsNameGenderTagsAndTranslateSearches() throws {
        let addon: [String: Any] = ["format": "tegnal-addon", "schemaVersion": 1, "id": "uitest.comics-ko", "version": "1.0", "mode": "comics",
                                    "name": ["en": "Test Names"], "author": "Test",
                                    "contents": ["tagTranslations": ["language": "ko", "entries": ["tag:sample": "샘플 태그", "tag:example": "예시"]]]]
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("uitest-comics-ko.tegnaladdon")
        try JSONSerialization.data(withJSONObject: addon).write(to: file)
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "-manga.showInformationBeforeReading", "YES", "-AppleLanguages", "(ko)", "-AppleLocale", "ko_KR",
                               "--addon-install=" + file.path]
        app.launch()
        let card = element(app, "content.gallery.900000001")
        XCTAssertTrue(card.waitForExistence(timeout: 10)); card.tap()
        let tag = app.descendants(matching: .any).matching(NSPredicate(format: "identifier ENDSWITH %@", ".female:sample")).firstMatch
        XCTAssertTrue(tag.waitForExistence(timeout: 10))
        for _ in 0..<3 where !tag.isHittable { app.swipeUp() }
        XCTAssertTrue(tag.label.contains("샘플 태그"), "female:sample is named by its tag: translation, got \(tag.label)")
        capture(app, "Comics translation on a female tag")
        app.terminate()
        app.launch()

        let search = element(app, "content.search")
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        XCTAssertTrue(element(app, "content.gallery.900000001").waitForExistence(timeout: 10))
        search.tap()
        search.typeText("language:korean 예")
        let suggestion = element(app, "content.suggestion.tag:example")
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5), "Korean words are suggested as their tag at once")
        capture(app, "Korean suggestion from a translation add-on")
        suggestion.tap()
        XCTAssertEqual(search.value as? String, "language:korean tag:example ")
        search.typeText("샘플 태그\n")
        XCTAssertTrue(element(app, "content.gallery.900000001").waitForExistence(timeout: 10))
        XCTAssertEqual(search.value as? String, "language:korean tag:example tag:sample", "A typed Korean name is searched as its tag")
    }

    func testExploreScrollSearchAndTagCompletion() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "-manga.showInformationBeforeReading", "YES", "-AppleLanguages", "(ko)", "-AppleLocale", "ko_KR", "--native-content-long-feed"]
        app.launch()
        let search = element(app, "content.search")
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        app.swipeUp()
        capture(app, "Explore after scroll")
        expectation(for: NSPredicate { _, _ in !search.exists || !search.isHittable }, evaluatedWith: search)
        waitForExpectations(timeout: 5)
        app.swipeDown()
        expectation(for: NSPredicate(format: "hittable == true"), evaluatedWith: search)
        waitForExpectations(timeout: 5)
        search.tap()
        search.typeText("language:korean female:sa")
        let suggestion = element(app, "content.suggestion.female:sample_tag")
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
        capture(app, "Explore tag autocomplete")
        suggestion.tap()
        XCTAssertEqual(search.value as? String, "language:korean female:sample_tag ")
        search.typeText("\n")
        XCTAssertTrue(element(app, "content.gallery.900000001").waitForExistence(timeout: 10))
        XCTAssertFalse(suggestion.exists)
        capture(app, "Explore completed tag search")
    }

    /// The confirmation takes focus from the search field, which closes the history panel;
    /// the alert must stay until it is answered.
    func testExploreSearchHistoryClearConfirmationStaysOpen() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let search = element(app, "content.search")
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap(); search.typeText("female:sample\n")
        XCTAssertTrue(element(app, "content.gallery.900000001").waitForExistence(timeout: 10))
        search.tap()
        search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 20))
        let entry = element(app, "history.query.female:sample")
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        element(app, "history.clear").tap()
        let alert = app.alerts["Clear History?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 3))
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertTrue(alert.exists, "The confirmation must not close by itself")
        capture(app, "Explore clear history confirmation")
        alert.buttons["Clear History"].tap()
        XCTAssertFalse(alert.exists)
        search.tap()
        XCTAssertTrue(app.staticTexts["Nothing Saved Yet"].waitForExistence(timeout: 5))
        XCTAssertFalse(entry.exists)
    }

    func testRecentWorksFolderInSavedFollowsTheSetting() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "--native-content-tab-test", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        app.tabBars.buttons["Saved"].tap()
        XCTAssertFalse(element(app, "manga.recentFolder").waitForExistence(timeout: 3), "Off until chosen in Settings")
        app.tabBars.buttons["Settings"].tap()
        let setting = app.settingsRow("settings.recentWorksInSaved")
        XCTAssertTrue(setting.isHittable)
        XCTAssertEqual(setting.value as? String, "0")
        setting.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertEqual(setting.value as? String, "1")
        capture(app, "Recent works folder setting")
        app.tabBars.buttons["Saved"].tap()
        let folder = element(app, "manga.recentFolder")
        XCTAssertTrue(folder.waitForExistence(timeout: 5))
        capture(app, "Recent works folder in Saved")
        folder.tap()
        // Laid out as a folder's works: its back capsule, search bar and grid controls.
        let back = element(app, "recentWorks.back")
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "recentWorks.search").exists)
        XCTAssertTrue(element(app, "recentWorks.select").exists)
        capture(app, "Recent works opened from Saved")
        back.tap()
        XCTAssertTrue(folder.waitForExistence(timeout: 5))
        folder.press(forDuration: 1.0)
        app.buttons["Hide from Saved"].tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: folder)
        waitForExpectations(timeout: 5)
    }

    func testSlowThumbnailDoesNotHoldFeedLoading() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "-manga.showInformationBeforeReading", "YES", "--slow-detail-cover-test", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let card = element(app, "content.gallery.900000001")
        XCTAssertTrue(card.waitForExistence(timeout: 5), "The list must not wait for the 20-second cover response")
        XCTAssertTrue(element(app, "content.loading").waitForNonExistence(timeout: 5))
        let metadata = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "네이티브 읽기 테스트"), object: card)
        XCTAssertEqual(XCTWaiter.wait(for: [metadata], timeout: 5), .completed)
        card.tap()
        XCTAssertTrue(element(app, "content.read").waitForExistence(timeout: 5), "Slow covers must not prevent opening a work")
    }

    func testExplorePreparedCardsAcrossInfiniteScroll() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "-manga.showInformationBeforeReading", "YES", "--native-content-long-feed", "-AppleLanguages", "(ko)", "-AppleLocale", "ko_KR"]
        app.launch()
        XCTAssertTrue(element(app, "content.gallery.900000001").waitForExistence(timeout: 10))
        let nextPage = element(app, "content.gallery.900000025")
        for _ in 0..<18 {
            if nextPage.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(nextPage.isHittable)
        for card in app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "content.gallery.")).allElementsBoundByIndex where card.isHittable {
            XCTAssertTrue(card.label.contains("네이티브 읽기 테스트"), "A visible card must already have its prepared metadata and cover")
        }
        let previousY = nextPage.frame.minY
        XCUIDevice.shared.press(.home); app.activate()
        expectation(for: NSPredicate(format: "hittable == true"), evaluatedWith: nextPage)
        waitForExpectations(timeout: 10)
        XCTAssertEqual(nextPage.frame.minY, previousY, accuracy: 8, "Returning to the app must retain the loaded page and scroll position")
        capture(app, "Explore prepared thumbnails beyond the first page")
        nextPage.tap()
        XCTAssertTrue(element(app, "content.read").waitForExistence(timeout: 5))
    }

    func testExploreReverseScrollKeepsPreparedTextAndCardHeight() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "-manga.showInformationBeforeReading", "YES", "--native-content-long-feed", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let first = element(app, "content.gallery.900000001")
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        let prepared = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "네이티브 읽기 테스트"), object: first)
        XCTAssertEqual(XCTWaiter.wait(for: [prepared], timeout: 5), .completed)
        let originalHeight = first.frame.height
        let later = element(app, "content.gallery.900000025")
        for _ in 0..<12 {
            if later.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(later.isHittable)
        XCTAssertFalse(first.isHittable)
        for _ in 0..<12 {
            if first.isHittable { break }
            app.swipeDown()
            for card in app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "content.gallery.")).allElementsBoundByIndex where card.isHittable {
                XCTAssertTrue(card.label.contains("네이티브 읽기 테스트"), "Returning rows must retain their text while covers are restored")
            }
        }
        XCTAssertTrue(first.isHittable)
        XCTAssertEqual(first.frame.height, originalHeight, accuracy: 1)
        capture(app, "Explore returning to previously loaded rows")
        first.tap()
        XCTAssertTrue(element(app, "content.read").waitForExistence(timeout: 5))
    }

    func testPreparedExploreCoverKeepsDetailLayoutAndDismissesDownward() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "-manga.showInformationBeforeReading", "YES", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let card = element(app, "content.gallery.900000001")
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        let cardY = card.frame.minY
        card.tap()
        let read = element(app, "content.read"), cover = element(app, "content.detail.cover"), title = element(app, "content.detail.title")
        XCTAssertTrue(read.waitForExistence(timeout: 10))
        let loaded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Thumbnail loaded"), object: cover)
        XCTAssertEqual(XCTWaiter.wait(for: [loaded], timeout: 5), .completed)
        let coverFrame = cover.frame, titleY = title.frame.minY, readY = read.frame.minY
        XCTAssertEqual(coverFrame.height, 300, accuracy: 1)
        capture(app, "Work details using the prepared Explore thumbnail")
        read.tap()
        XCTAssertTrue(element(app, "reader.exitHandle").waitForExistence(timeout: 5))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)))
        XCTAssertTrue(element(app, "reader.exitHandle").waitForNonExistence(timeout: 5))
        XCTAssertTrue(read.isHittable)
        XCTAssertEqual(cover.frame.height, coverFrame.height, accuracy: 1)
        XCTAssertEqual(title.frame.minY, titleY, accuracy: 1)
        XCTAssertEqual(read.frame.minY, readY, accuracy: 1)
        // Dismiss from the content, including after returning from the immersive reader.
        cover.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)))
        XCTAssertTrue(read.waitForNonExistence(timeout: 5))
        XCTAssertTrue(card.isHittable)
        XCTAssertEqual(card.frame.minY, cardY, accuracy: 1)
    }

    func testImageFailureStillAllowsExit() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "-manga.showInformationBeforeReading", "YES", "-AppleLanguages", "(ko)", "-AppleLocale", "ko_KR", "--native-content-image-error"]
        app.launch()
        XCTAssertTrue(element(app, "content.gallery.900000001").waitForExistence(timeout: 10))
        element(app, "content.gallery.900000001").tap()
        XCTAssertTrue(element(app, "content.read").waitForExistence(timeout: 10))
        element(app, "content.read").tap()
        XCTAssertTrue(element(app, "content.retry").waitForExistence(timeout: 10))
        tap(app, x: 0.5, y: 0.3)
        XCTAssertTrue(element(app, "reader.exit").waitForExistence(timeout: 5))
        element(app, "reader.exit").tap()
        XCTAssertTrue(element(app, "content.read").waitForExistence(timeout: 5))
    }

    func testBrowseLongPressAndNetworkRetry() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-content-ui-test", "-manga.showInformationBeforeReading", "YES", "-AppleLanguages", "(ko)", "-AppleLocale", "ko_KR", "--native-content-initial-error"]
        app.launch()
        let retry = element(app, "content.retry")
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        retry.tap()
        let card = element(app, "content.gallery.900000001")
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        XCTAssertTrue(element(app, "content.grid").exists)
        capture(app, "Browse shared gallery grid")
        XCTAssertEqual(card.value as? String, "북마크 안 됨")
        card.press(forDuration: 0.8)
        XCTAssertTrue(element(app, "content.toast").waitForExistence(timeout: 3))
        XCTAssertEqual(element(app, "content.toast").label, "북마크를 표시했습니다")
        wait(card, "value == %@", "북마크됨")
        capture(app, "Explore bookmark badge")
        XCTAssertFalse(element(app, "content.read").exists, "Long press must not also open the gallery")
        card.press(forDuration: 0.8)
        wait(card, "value == %@", "북마크 안 됨")
        XCTAssertEqual(element(app, "content.toast").label, "북마크를 해제했습니다")
        for _ in 0..<3 {
            app.swipeDown()
            XCTAssertTrue(card.waitForExistence(timeout: 5))
            XCTAssertFalse(app.staticTexts["결과 없음"].exists)
        }
        capture(app, "Explore bookmark removed and refresh retained")
    }
}
