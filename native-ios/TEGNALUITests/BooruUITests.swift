import XCTest
import UIKit

final class BooruUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        #if targetEnvironment(simulator)
        XCUIDevice.shared.orientation = .portrait
        #endif
    }
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }
    /// The mode the address was recognized as, as the Mode picker shows it ("Comics Mode" → "Comics").
    private func waitForDetectedMode(_ app: XCUIApplication, _ mode: String, timeout: TimeInterval = 5) -> Bool {
        let picker = element(app, "website.mode")
        let names = ["Comics Mode": ["Comics", "만화", "漫画"], "Image Mode": ["Images", "이미지", "画像"], "Video Mode": ["Videos", "동영상", "動画"]]
        let wanted = mode.isEmpty ? names.values.flatMap { $0 } : names[mode] ?? [mode]
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if picker.exists {
                let text = picker.label + " " + ((picker.value as? String) ?? "")
                if wanted.contains(where: text.contains) { return true }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        } while Date() < deadline
        return false
    }
    private func modeTitles(_ mode: String) -> [String] {
        switch mode {
        case "manga": return ["Comics Mode", "만화 모드", "漫画モード"]
        case "video": return ["Video Mode", "동영상 모드", "動画モード"]
        default: return ["Image Mode", "이미지 모드", "画像モード"]
        }
    }
    private func assertMode(_ app: XCUIApplication, _ mode: String) {
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value IN %@", modeTitles(mode)), object: element(app, "app.mode"))
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed)
    }
    private let modeOrder = ["manga", "booru", "video"]
    private func currentMode(_ app: XCUIApplication) -> String {
        let value = element(app, "app.mode").value as? String ?? ""
        return modeOrder.first { modeTitles($0).contains(value) } ?? "booru"
    }
    /// The chosen mode sits in the middle of the switch with its neighbours on either side, so a
    /// tap on the left or right third moves one mode that way.
    private func tapMode(_ app: XCUIApplication, towards mode: String) {
        let steps = modeOrder.firstIndex(of: mode)! - modeOrder.firstIndex(of: currentMode(app))!
        guard steps != 0 else { return }
        element(app, "app.mode").coordinate(withNormalizedOffset: CGVector(dx: steps > 0 ? 5.0 / 6 : 1.0 / 6, dy: 0.5)).tap()
    }
    private func selectMode(_ app: XCUIApplication, _ mode: String) {
        for _ in 0..<4 where currentMode(app) != mode {
            let before = currentMode(app)
            tapMode(app, towards: mode)
            let moved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in self.currentMode(app) != before }, object: nil)
            _ = XCTWaiter.wait(for: [moved], timeout: 3)
        }
        assertMode(app, mode)
    }
    private func dragMode(_ app: XCUIApplication, to mode: String) {
        let control = element(app, "app.mode")
        // The row follows the finger: pulling it right brings the mode on the left to the middle.
        let end = modeOrder.firstIndex(of: mode)! < modeOrder.firstIndex(of: currentMode(app))! ? 5.0 / 6 : 1.0 / 6
        control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.05,
            thenDragTo: control.coordinate(withNormalizedOffset: CGVector(dx: end, dy: 0.5)))
    }
    private func launch(extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--booru-ui-test", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + extra
        app.launch()
        if !extra.contains("--onboarding-test") {
            let tab = app.tabBars.buttons["Explore"]
            if tab.exists { tab.tap() }
            else { app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Explore")).firstMatch.tap() }
        }
        return app
    }
    /// A library from before server folders is asked once how its folders work, and nothing changes before.
    func testAnOlderLibraryChoosesItsFolderStyleOnce() {
        let app = XCUIApplication()
        app.launchArguments = ["--booru-ui-test", "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "--booru-folder-style-test"]
        app.launch()
        let shared = element(app, "booru.folderStyle.shared")
        XCTAssertTrue(shared.waitForExistence(timeout: 10))
        XCTAssertTrue(element(app, "booru.folderStyle.byServer").exists)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "1 folders hold images from several servers")).firstMatch.exists)
        capture(app, "Image folder style choice")
        shared.tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: shared)
        waitForExpectations(timeout: 10)
    }

    /// Opens a server's own settings (its account, blacklist, check and cookies) from the More tab:
    /// the first server listed, or the one with [id].
    private func openServerSettings(_ app: XCUIApplication, id: String? = nil) {
        for _ in 0..<6 where !element(app, "booru.serversLink").isHittable { app.swipeDown() }
        element(app, "booru.serversLink").tap()
        let edit = id.map { element(app, "booru.editServer." + $0) }
            ?? app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'booru.editServer.'")).firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 5)); edit.tap()
    }
    /// Closes a server's settings and returns to the More tab's top.
    private func closeServerSettings(_ app: XCUIApplication) {
        app.buttons["Cancel"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
    }
    /// The fixture's images are Danbooru's, in its Uncategorized.
    private let uncategorized = "booru.folder.site:https://danbooru.donmai.us"
    private func openSavedImages(_ app: XCUIApplication) {
        let folder = element(app, uncategorized)
        XCTAssertTrue(folder.waitForExistence(timeout: 5))
        folder.tap()
    }
    private func reveal(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        let value = element(app, id)
        for _ in 0..<6 {
            if value.exists && value.isHittable { return value }
            app.swipeUp()
        }
        XCTAssertTrue(value.isHittable, "Missing control: " + id)
        return value
    }
    /// The turn-off sheet keeps "Keep iCloud Sync On" over the end of the page, so scroll until
    /// the control clears it; a tap behind the bar would keep sync on instead.
    private func revealAboveKeep(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        let value = element(app, id), keep = element(app, "icloudOff.keep")
        for _ in 0..<8 {
            if value.exists && value.isHittable && value.frame.maxY < keep.frame.minY { return value }
            app.swipeUp()
        }
        XCTAssertLessThan(value.frame.maxY, keep.frame.minY, "Covered control: " + id)
        return value
    }
    /// A card's menu sits in its corner, so the press names a point on the artwork.
    private func pressArtwork(_ card: XCUIElement) {
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.65)).press(forDuration: 0.7)
    }
    private func assertSaveStatus(_ app: XCUIApplication, _ text: String) {
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", text), object: element(app, "taste.saveStatus"))
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
    }
    /// A retained tab keeps its cards while the other mode's feed is still loading.
    private func firstTasteCard(_ app: XCUIApplication, containing text: String) -> XCUIElement {
        for _ in 0..<40 {
            let card = firstTasteCard(app)
            if text.isEmpty || card.identifier.contains(text) { return card }
            usleep(250_000)
        }
        return firstTasteCard(app)
    }
    private func openEvidence(_ app: XCUIApplication) {
        element(app, "taste.settings").tap()
        element(app, "taste.settings.open").tap()
        element(app, "taste.tuner").tap()
        reveal(app, "taste.evidence").tap()
    }
    /// Walks every onboarding step from the first one.
    private func finishOnboarding(_ app: XCUIApplication) {
        element(app, "onboarding.continue").tap()
        element(app, "onboarding.continue").tap()
        XCTAssertTrue(element(app, "onboarding.tutorial").waitForExistence(timeout: 5))
        element(app, "onboarding.continue").tap()
    }
    private func capture(_ app: XCUIApplication, _ name: String) {
        // UIKit's glass morph can outlive accessibility idleness after tab changes.
        Thread.sleep(forTimeInterval: 1)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }

    private func exitViewer(_ app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)))
    }
    private func firstTasteCard(_ app: XCUIApplication) -> XCUIElement {
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "taste.work."))
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 20))
        return cards.allElementsBoundByIndex.first { $0.isHittable } ?? cards.firstMatch
    }
    private func openMenu(_ app: XCUIApplication) {
        if !element(app, "booru.menuClose").exists {
            let media = element(app, "booru.media")
            XCTAssertTrue(media.waitForExistence(timeout: 5))
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label IN %@", ["ready", "playing", "ended", "error"]), object: element(app, "booru.mediaStatus"))
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed)
            let playback = app.buttons.matching(NSPredicate(format: "label IN %@", ["Play", "재생", "Pause", "일시 정지"])).firstMatch
            if playback.exists {
                // Native video controls expose the playable surface reliably;
                // their remote WebView accessibility frame can be only 10pt tall.
                playback.twoFingerTap()
            } else {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            XCTAssertTrue(element(app, "booru.menuClose").waitForExistence(timeout: 5))
        }
    }

    func testSavedImageOffersSimilarArtStyleSearch() {
        let app = launch(extra: ["--taste-ui-rich"])
        app.tabBars.buttons["Saved"].tap()
        openSavedImages(app)
        let post = element(app, "booru.post.108")
        XCTAssertTrue(post.waitForExistence(timeout: 5))
        post.press(forDuration: 0.8)
        let action = app.buttons["Find works with a similar art style"]
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        action.tap()
        XCTAssertTrue(app.navigationBars["Similar art styles"].waitForExistence(timeout: 5))
        capture(app, "Saved visual similarity search")
        app.buttons["Done"].tap()
    }

    func testSharedServerSelectionAllowsNoneAcrossAllTabs() {
        let app = launch(extra: ["--taste-ui-rich"])
        element(app, "booru.server").tap()
        XCTAssertFalse(app.buttons["Deselect All"].exists)
        XCTAssertFalse(app.buttons["Select All"].exists)
        app.buttons["Danbooru"].tap()
        // The multiselect menu stays open so several servers can be changed together.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.55)).tap()
        XCTAssertTrue(element(app, "booru.noSelection").waitForExistence(timeout: 5))
        // Saved shows the chosen servers' folders, so with none chosen it says so as Explore does.
        app.tabBars.buttons["Saved"].tap()
        XCTAssertTrue(element(app, "booru.noSelection").waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, uncategorized).exists)
        for title in ["Tags", "Smart"] {
            app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title)).firstMatch.tap()
            XCTAssertTrue(element(app, "booru.server").waitForExistence(timeout: 5))
            XCTAssertTrue(element(app, "booru.noSelection").waitForExistence(timeout: 5))
        }
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Settings")).firstMatch.tap()
        XCTAssertTrue(element(app, "booru.server").waitForExistence(timeout: 5))
        element(app, "booru.server").tap()
        app.buttons["Danbooru"].tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.55)).tap()
        capture(app, "Shared server selection")
    }

    func testTasteAnalysisNavigationAndControls() {
        let app = launch()
        let post = element(app, "booru.post.101")
        XCTAssertTrue(post.waitForExistence(timeout: 10))
        post.press(forDuration: 0.7)
        let entry = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Smart")).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 5)); entry.tap()
        XCTAssertTrue(element(app, "taste.dashboard").waitForExistence(timeout: 10))
        XCTAssertEqual(app.sheets.count, 0)
        XCTAssertFalse(app.alerts["Discover your taste"].exists)
        XCTAssertFalse(element(app, "taste.refresh").exists)
        let modeSwitch = element(app, "app.mode")
        XCTAssertLessThan(abs(modeSwitch.frame.midX - app.frame.midX), 20)
        capture(app, "Taste recommendations")
        XCTAssertFalse(element(app, "taste.period").exists)
        app.navigationBars.buttons["Settings"].tap()
        element(app, "taste.settings.weekly").tap()
        XCTAssertTrue(app.staticTexts["Newly saved works"].waitForExistence(timeout: 5))
        capture(app, "Taste weekly report")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let toggle = app.switches["taste.enabled"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        capture(app, "Taste before pause")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertTrue(app.alerts["Turn off taste analysis?"].waitForExistence(timeout: 5))
        app.alerts.buttons["Keep Enabled"].tap()
        XCTAssertEqual(toggle.value as? String, "1")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        app.alerts.buttons["Turn Off"].tap()
        let paused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '0'"), object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [paused], timeout: 5), .completed)
        XCTAssertEqual(toggle.value as? String, "0")
        capture(app, "Taste analysis settings")
        XCTAssertFalse(app.switches["taste.ai"].exists)
    }

    func testTasteCardsDetailsAndEmptyStart() {
        let empty = launch()
        empty.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Smart")).firstMatch.tap()
        XCTAssertTrue(element(empty, "taste.empty").waitForExistence(timeout: 10))
        capture(empty, "AI getting started")
        element(empty, "taste.startExploring").tap()
        XCTAssertTrue(element(empty, "booru.search").waitForExistence(timeout: 5))
        empty.terminate()

        let app = launch(extra: ["--taste-ui-rich"])
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Smart")).firstMatch.tap()
        XCTAssertTrue(firstTasteCard(app).waitForExistence(timeout: 20))
        capture(app, "AI recommendations with works")
        openEvidence(app)
        app.cells.firstMatch.tap()
        XCTAssertTrue(element(app, "taste.tag.detail").waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Your evidence"].exists)
        capture(app, "AI taste evidence")
        for _ in 0..<4 { app.navigationBars.buttons.element(boundBy: 0).tap() }
        app.navigationBars.buttons["Settings"].tap()
        element(app, "taste.settings.weekly").tap()
        XCTAssertTrue(app.staticTexts["Newly saved works"].waitForExistence(timeout: 5))
        capture(app, "AI weekly activity")
    }

    func testTasteFeedRetentionPaginationAndEvidence() {
        let app = launch(extra: ["--taste-ui-rich"])
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Smart")).firstMatch.tap()
        let first = firstTasteCard(app)
        first.tap()
        XCTAssertTrue(element(app, "booru.media").waitForExistence(timeout: 10))
        XCTAssertFalse(element(app, "booru.pointerClose").exists)
        capture(app, "Image viewer with sheet-style dismiss handle")
        openMenu(app)
        let initialState = element(app, "booru.viewerState").label
        XCTAssertTrue(element(app, "booru.next").isEnabled)
        element(app, "booru.next").tap()
        let nextState = element(app, "booru.viewerState").label
        XCTAssertNotEqual(nextState, initialState)
        let mediaReady = expectation(for: NSPredicate(format: "label IN %@", ["ready", "playing", "ended"]), evaluatedWith: element(app, "booru.mediaStatus"))
        wait(for: [mediaReady], timeout: 15)
        XCUIDevice.shared.press(.home); app.activate()
        XCTAssertEqual(element(app, "booru.viewerState").label, nextState)
        XCTAssertTrue(element(app, "privacy.cover").waitForNonExistence(timeout: 3))
        let resumedMedia = expectation(for: NSPredicate(format: "label IN %@", ["ready", "playing", "ended"]), evaluatedWith: element(app, "booru.mediaStatus"))
        wait(for: [resumedMedia], timeout: 15)
        openMenu(app)
        element(app, "booru.previous").tap()
        XCTAssertEqual(element(app, "booru.viewerState").label, initialState)
        element(app, "booru.menuClose").tap()
        exitViewer(app)
        XCTAssertTrue(element(app, "booru.media").waitForNonExistence(timeout: 5))
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        let y = first.frame.minY
        app.tabBars.buttons["Explore"].tap()
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Smart")).firstMatch.tap()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertEqual(first.frame.minY, y, accuracy: 10)
        XCTAssertFalse(app.buttons["Why this work?"].exists)
        openEvidence(app)
        XCTAssertTrue(app.navigationBars["Recommendation evidence"].waitForExistence(timeout: 5))
        for _ in 0..<3 { app.navigationBars.buttons.element(boundBy: 0).tap() }
        let next = reveal(app, "taste.work.221")
        XCTAssertTrue(next.waitForExistence(timeout: 10))
        capture(app, "AI infinite feed second page")
    }

    func testSmartFeedExplainsLearnsAndCanBeTuned() {
        let app = launch(extra: ["--taste-recap-demo"])
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Smart")).firstMatch.tap()
        let first = firstTasteCard(app)
        XCTAssertTrue(first.waitForExistence(timeout: 30))
        XCTAssertTrue(element(app, "taste.lenses").waitForExistence(timeout: 5))
        capture(app, "Smart front page")
        let id = String(first.identifier.dropFirst("taste.work.".count))

        let options = element(app, "taste.more.\(id)")
        options.tap()
        app.buttons["Why this recommendation?"].tap()
        XCTAssertTrue(element(app, "taste.why").waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["What counted"].waitForExistence(timeout: 5))
        capture(app, "Why this recommendation")
        element(app, "taste.why.dismiss").tap()

        XCTAssertTrue(element(app, "taste.undo").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "taste.work.\(id)").waitForNonExistence(timeout: 5))
        capture(app, "Dismissed recommendation with undo")
        element(app, "taste.undo").tap()
        XCTAssertTrue(element(app, "taste.work.\(id)").waitForExistence(timeout: 5))

        options.tap()
        app.buttons["More like this"].tap()
        XCTAssertTrue(element(app, "taste.focus.clear").waitForExistence(timeout: 10))
        capture(app, "Focused feed")
        element(app, "taste.focus.clear").tap()
        XCTAssertTrue(element(app, "taste.focus.clear").waitForNonExistence(timeout: 10))

        element(app, "taste.settings").tap()
        element(app, "taste.settings.open").tap()
        element(app, "taste.tuner").tap()
        XCTAssertTrue(element(app, "taste.tuner.view").waitForExistence(timeout: 5))
        capture(app, "Taste tuner")
        app.swipeUp()
        XCTAssertTrue(app.staticTexts["What your feed has learned"].waitForExistence(timeout: 5))
        element(app, "taste.tuner.apply").tap()
        XCTAssertTrue(element(app, "taste.tuner").waitForExistence(timeout: 10))
    }

    func testTasteMonthlyRecapBannerAndAnalysisExclusions() {
        let app = launch(extra: ["--taste-ui-rich", "--taste-recap-test"])
        XCTAssertTrue(element(app, "taste.recap.open").waitForExistence(timeout: 15))
        for tab in ["Saved", "Tags", "Settings", "Smart"] {
            app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", tab)).firstMatch.tap()
            XCTAssertTrue(element(app, "taste.recap.open").exists)
        }
        capture(app, "Monthly recap banner across tabs")
        element(app, "taste.recap.open").tap()
        XCTAssertTrue(element(app, "recap.story").waitForExistence(timeout: 10))
        capture(app, "Monthly recap cover")
        app.buttons["Next card"].tap()
        app.buttons["Next card"].tap()
        XCTAssertTrue(app.staticTexts["The tags that defined your month"].waitForExistence(timeout: 5))
        capture(app, "Monthly recap taste chart")
        element(app, "recap.story.close").tap()
        XCTAssertTrue(element(app, "taste.monthly").waitForExistence(timeout: 10))
        selectMode(app, "manga")
        XCTAssertTrue(element(app, "recap.latest").waitForExistence(timeout: 5))
        capture(app, "Recap home for comics")
        selectMode(app, "booru")
        XCTAssertTrue(element(app, "recap.latest").waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        XCTAssertFalse(element(app, "taste.recap.open").exists)
        app.navigationBars.buttons["Settings"].tap()
        element(app, "taste.settings.exclusions").tap()
        XCTAssertTrue(app.staticTexts["1girl"].exists)
        element(app, "taste.exclusions.mode").buttons["Comics"].tap()
        XCTAssertTrue(app.staticTexts["female:sole_female"].exists)
        XCTAssertTrue(app.staticTexts["tag:digital"].exists)
        capture(app, "Analysis exclusions by mode")
        let field = element(app, "taste.exclusions.input")
        field.tap(); field.typeText("tag: test")
        element(app, "taste.exclusions.add").tap()
        XCTAssertTrue(app.staticTexts["tag:test"].exists)
        app.terminate()
        let again = launch(extra: ["--taste-ui-rich", "--taste-recap-test"])
        XCTAssertTrue(element(again, "taste.recap.dismiss").waitForExistence(timeout: 10))
        element(again, "taste.recap.dismiss").tap()
        XCTAssertFalse(element(again, "taste.recap.open").exists)
        again.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Settings")).firstMatch.tap()
        XCTAssertFalse(element(again, "taste.recap.open").exists)
    }

    func testRecapStorySharesPrivatelyAndOpensFromSmartTab() {
        let app = launch(extra: ["--taste-recap-demo", "--recap-manual"])
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Smart")).firstMatch.tap()
        XCTAssertTrue(element(app, "recap.entry").waitForExistence(timeout: 20))
        element(app, "recap.entry").tap()
        XCTAssertTrue(element(app, "recap.latest").waitForExistence(timeout: 20))
        capture(app, "Recap home")
        element(app, "recap.latest").tap()
        XCTAssertTrue(element(app, "recap.page.cover").waitForExistence(timeout: 10))
        var pages = 1
        while !element(app, "recap.page.next").exists, pages < 14 { app.buttons["Next card"].tap(); pages += 1 }
        XCTAssertTrue(element(app, "recap.page.next").waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(pages, 8)
        capture(app, "Recap closing page")
        element(app, "recap.next.share").tap()
        XCTAssertTrue(element(app, "recap.share.preview").waitForExistence(timeout: 10))
        XCTAssertEqual(element(app, "recap.share.tags").value as? String, "0")
        capture(app, "Recap share card without artwork")
        element(app, "recap.share.close").tap()
        XCTAssertTrue(element(app, "recap.saved").waitForExistence(timeout: 5))
        element(app, "recap.saved").tap()
        XCTAssertTrue(element(app, "recap.works").waitForExistence(timeout: 10))
        capture(app, "Recap saved works")
    }

    func testRecapStoryTurnsPagesBySwiping() {
        let app = launch(extra: ["--taste-recap-demo", "--recap-manual"])
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Smart")).firstMatch.tap()
        XCTAssertTrue(element(app, "recap.entry").waitForExistence(timeout: 20))
        element(app, "recap.entry").tap()
        XCTAssertTrue(element(app, "recap.latest").waitForExistence(timeout: 20))
        element(app, "recap.latest").tap()
        let story = element(app, "recap.story")
        XCTAssertTrue(element(app, "recap.page.cover").waitForExistence(timeout: 10))
        story.swipeLeft()
        XCTAssertTrue(element(app, "recap.page.numbers").waitForExistence(timeout: 5), "a swipe to the left turns to the next page")
        XCTAssertTrue(element(app, "recap.page.cover").waitForNonExistence(timeout: 5))
        story.swipeRight()
        XCTAssertTrue(element(app, "recap.page.cover").waitForExistence(timeout: 5), "a swipe to the right goes back")
        story.swipeRight()
        XCTAssertTrue(element(app, "recap.page.cover").exists, "the first page stays put")
        capture(app, "Recap after swiping back")
    }

    func testLegacySoloExclusionFiltersActualSoleTagInComicRecommendations() {
        let app = launch(extra: ["--taste-ui-rich", "--taste-sole-exclusion-test", "-manga.showInformationBeforeReading", "YES"])
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Smart")).firstMatch.tap()
        selectMode(app, "manga")
        let card = firstTasteCard(app, containing: "900000"), id = card.identifier
        openEvidence(app)
        XCTAssertTrue(app.staticTexts["female:sample"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["female:sole female"].exists)
        XCTAssertFalse(app.staticTexts["male:sole male"].exists)
        for _ in 0..<3 { app.navigationBars.buttons.element(boundBy: 0).tap() }
        element(app, id).tap()
        XCTAssertTrue(element(app, "content.read").waitForExistence(timeout: 5))
        let bar = app.navigationBars.firstMatch
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)))
        XCTAssertTrue(element(app, "content.read").waitForNonExistence(timeout: 5))
        XCTAssertTrue(element(app, id).isHittable)
        app.navigationBars.buttons["Settings"].tap()
        element(app, "taste.settings.exclusions").tap()
        XCTAssertTrue(app.staticTexts["female:sole_female"].exists)
        XCTAssertFalse(app.staticTexts["female:solo_female"].exists)
        capture(app, "Legacy exclusion spelling corrected to actual sole tag")
    }

    func testExclusionUpdatesRetainedRecommendationEvidenceImmediately() {
        let app = launch(extra: ["--taste-ui-rich"])
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Smart")).firstMatch.tap()
        XCTAssertTrue(firstTasteCard(app).exists)
        let reason = app.staticTexts.matching(NSPredicate(format: "label IN %@", ["scenery", "mountain", "cloud", "river"])).firstMatch
        for _ in 0..<4 where !reason.exists { app.swipeUp() }
        XCTAssertTrue(reason.waitForExistence(timeout: 5))
        let tag = reason.label
        let id = firstTasteCard(app).identifier
        app.navigationBars.buttons["Settings"].tap()
        element(app, "taste.settings.exclusions").tap()
        let field = element(app, "taste.exclusions.input")
        field.tap(); field.typeText(tag)
        element(app, "taste.exclusions.add").tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let retained = element(app, id)
        XCTAssertTrue(retained.waitForExistence(timeout: 5))
        XCTAssertFalse(retained.staticTexts[tag].exists)
        openEvidence(app)
        XCTAssertFalse(app.staticTexts[tag].exists)
        capture(app, "Excluded evidence removed without refreshing works")
    }

    /// Interleaves taps, double taps, drags and tab changes. A control that stops
    /// answering fails here with the iteration and a capture of that moment.
    func testSavedTagOpensInASheetThatClosesWhenPulledDown() {
        let app = launch()
        selectMode(app, "manga")
        app.tabBars.buttons["Tags"].tap()
        let name = element(app, "manga.savedName")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("sample")
        element(app, "manga.saveTag").tap()
        app.swipeDown(velocity: .fast)
        app.swipeDown(velocity: .fast)
        let saved = app.staticTexts["sample"].firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        saved.tap()
        let close = element(app, "content.close")
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        capture(app, "saved tag sheet")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)))
        XCTAssertTrue(close.waitForNonExistence(timeout: 5), "Pulling down must close the sheet")
    }

    func testSavedTagSwipesToAnIconInBothModes() {
        let app = launch()
        for mode in ["manga", "booru"] {
            selectMode(app, mode)
            app.tabBars.buttons["Tags"].tap()
            // Tag study heads the image library's list, so the field may start below the screen.
            let name = reveal(app, mode + ".savedName")
            name.tap()
            name.typeText("sample")
            element(app, mode + ".saveTag").tap()
            app.swipeDown(velocity: .fast)
            app.swipeDown(velocity: .fast)
            let saved = app.staticTexts["sample"].firstMatch
            XCTAssertTrue(saved.waitForExistence(timeout: 5))
            saved.swipeLeft()
            let delete = app.buttons["Delete"].firstMatch
            XCTAssertTrue(delete.waitForExistence(timeout: 5))
            capture(app, mode + " saved tag swipe")
            delete.tap()
            XCTAssertTrue(saved.waitForNonExistence(timeout: 5))
        }
    }

    func testSmartFoldersWorkFromTheCreatePromptAndALongPressInBothModes() {
        let app = launch()
        for (mode, create) in [("manga", "manga.createFolder"), ("booru", "booru.createFolder")] {
            selectMode(app, mode)
            app.tabBars.buttons["Saved"].tap()
            let button = element(app, create)
            XCTAssertTrue(button.waitForExistence(timeout: 5))

            button.tap()
            var prompt = element(app, "folder.namePrompt")
            XCTAssertTrue(prompt.waitForExistence(timeout: 5))
            prompt.textFields.firstMatch.tap(); prompt.textFields.firstMatch.typeText("Plain " + mode)
            prompt.buttons["Create"].firstMatch.tap()
            let plain = app.staticTexts["Plain " + mode].firstMatch
            XCTAssertTrue(plain.waitForExistence(timeout: 5))
            plain.press(forDuration: 1)
            let smart = app.buttons["Smart Folder"].firstMatch
            XCTAssertTrue(smart.waitForExistence(timeout: 5))
            capture(app, mode + " folder menu")
            smart.tap()
            XCTAssertTrue(element(app, "folderRule.smart").waitForExistence(timeout: 5))
            // Where it looks and how it files are tucked under More Options for a newcomer.
            XCTAssertFalse(element(app, "folderRule.sources").exists)
            let tag = element(app, "folderRule.tag")
            tag.tap(); tag.typeText("sample")
            capture(app, mode + " smart folder editor")
            app.swipeUp()
            element(app, "folderRule.more").tap()
            XCTAssertTrue(element(app, "folderRule.sources").waitForExistence(timeout: 2))
            // Comics choose to move or copy; an image is in one folder, so it always moves.
            XCTAssertEqual(element(app, "folderRule.copies").waitForExistence(timeout: 2), mode == "manga")
            capture(app, mode + " smart folder editor, lower half")
            element(app, "folderRule.save").tap()
            let marked = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Smart Folder")).firstMatch
            XCTAssertTrue(marked.waitForExistence(timeout: 5), "A smart folder shows its mark")
            capture(app, mode + " smart folder mark")

            app.staticTexts["Plain " + mode].firstMatch.press(forDuration: 1)
            app.buttons["Smart Folder"].firstMatch.tap()
            let toggle = element(app, "folderRule.smart")
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            XCTAssertEqual(element(app, "folderRule.tag").value as? String, "sample")
            toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
            element(app, "folderRule.save").tap()
            XCTAssertTrue(marked.waitForNonExistence(timeout: 5), "Turning it off removes the mark")

            button.tap()
            prompt = element(app, "folder.namePrompt")
            XCTAssertTrue(prompt.waitForExistence(timeout: 5))
            prompt.textFields.firstMatch.tap(); prompt.textFields.firstMatch.typeText("Named")
            // The prompt's Smart Folder switch turns its button into Next, which opens the tags.
            let switchRow = element(app, "folder.smart")
            switchRow.switches.firstMatch.exists ? switchRow.switches.firstMatch.tap() : switchRow.tap()
            capture(app, mode + " folder prompt")
            element(app, "folder.create").tap()
            let name = element(app, "folderRule.name")
            XCTAssertTrue(name.waitForExistence(timeout: 5))
            XCTAssertEqual(name.value as? String, "Named", "The name typed in the prompt carries over")
            let editorSmart = element(app, "folderRule.smart")
            editorSmart.switches.firstMatch.exists ? editorSmart.switches.firstMatch.tap() : editorSmart.tap()
            XCTAssertTrue(element(app, "folderRule.tag").waitForNonExistence(timeout: 2), "A folder that is not smart asks for no tags")
            XCTAssertTrue(element(app, "folderRule.save").isEnabled, "and saves with just its name")
            app.buttons["Cancel"].firstMatch.tap()
        }
    }

    func testNewFolderFromATagOffersOtherFolders() {
        let app = launch()
        selectMode(app, "manga")
        app.tabBars.buttons["Saved"].tap()
        let create = element(app, "manga.createFolder")
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        create.tap()
        let prompt = element(app, "folder.namePrompt")
        XCTAssertTrue(prompt.waitForExistence(timeout: 5))
        prompt.textFields.firstMatch.tap(); prompt.textFields.firstMatch.typeText("Tagged")
        let smart = element(app, "folder.smart")
        smart.switches.firstMatch.exists ? smart.switches.firstMatch.tap() : smart.tap()
        element(app, "folder.create").tap()
        let more = element(app, "folderRule.more")
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        for _ in 0..<3 where !more.isHittable { app.swipeUp() }
        more.tap()
        let sources = element(app, "folderRule.sources")
        XCTAssertTrue(sources.waitForExistence(timeout: 5))
        XCTAssertTrue(sources.label.contains("Unfiled"), "Only Unfiled works are included by default")
        // The row sits in its own section below the tags, under the keyboard on a phone.
        for _ in 0..<3 where !sources.isHittable { app.swipeUp() }
        sources.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "All Folders")).firstMatch.waitForExistence(timeout: 5))
        capture(app, "smart folder sources menu")
    }

    func testModeSwitchKeepsAnsweringUnderRepeatedInput() {
        let app = launch(extra: ["--taste-ui-rich"])
        let iterations = Int(ProcessInfo.processInfo.environment["TEGNAL_MODE_STRESS"] ?? "") ?? 40
        let tabs = ["Saved", "Explore", "Smart", "Explore"]
        func body(_ mode: String, _ tab: String) -> XCUIElement? {
            switch tab {
            case "Saved": return element(app, mode == "manga" ? "manga.createFolder" : "booru.createFolder")
            case "Explore": return element(app, mode == "manga" ? "content.search" : "booru.search")
            default: return nil
            }
        }
        var mode = "booru", tab = "Explore"
        for index in 0..<iterations {
            if index % 3 == 0 {
                let next = tabs[index / 3 % tabs.count]
                let item = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", next)).firstMatch
                if item.exists && item.isHittable { item.tap(); tab = next }
            }
            let target = mode == "manga" ? "booru" : "manga"
            let control = element(app, "app.mode")
            let started = Date()
            switch index % 7 {
            case 1: dragMode(app, to: target)
            case 3:
                // A second tap lands mid-transition; the guard must absorb it, not wedge.
                control.coordinate(withNormalizedOffset: CGVector(dx: target == "manga" ? 1.0 / 6 : 5.0 / 6, dy: 0.5)).doubleTap()
            case 5:
                tapMode(app, towards: target)
                XCUIDevice.shared.press(.home); app.activate()
            default: tapMode(app, towards: target)
            }
            let settled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value IN %@", modeTitles(target) + modeTitles(mode)), object: control)
            _ = XCTWaiter.wait(for: [settled], timeout: 2)
            var current = modeTitles(target).contains(control.value as? String ?? "") ? target : mode
            if index % 7 != 3, current != target {
                let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value IN %@", modeTitles(target)), object: control)
                if XCTWaiter.wait(for: [changed], timeout: 3) == .completed { current = target } else {
                    capture(app, "Mode switch ignored input at \(index)")
                    let attachment = XCTAttachment(string: app.debugDescription); attachment.lifetime = .keepAlways; add(attachment)
                    tapMode(app, towards: target)
                    let retry = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value IN %@", modeTitles(target)), object: control)
                    let recovered = XCTWaiter.wait(for: [retry], timeout: 5) == .completed
                    XCTFail("Iteration \(index) on \(tab): no response to input, recovered on retry: \(recovered)")
                    return
                }
            }
            mode = current
            if let expected = body(mode, tab), !expected.waitForExistence(timeout: 4) {
                capture(app, "Mode switch lost its screen at \(index)")
                let attachment = XCTAttachment(string: app.debugDescription); attachment.lifetime = .keepAlways; add(attachment)
                XCTFail("Iteration \(index) on \(tab) in \(mode): screen did not appear after \(Date().timeIntervalSince(started))s")
                return
            }
        }
    }

    func testRepeatedModeSwitchingKeepsSelectionAndFeed() {
        let app = launch(extra: ["--taste-ui-rich"])
        app.tabBars.buttons["Saved"].tap()
        selectMode(app, "manga")
        XCTAssertTrue(element(app, "manga.createFolder").waitForExistence(timeout: 5))
        XCTAssertTrue(app.tabBars.buttons["Tags"].exists)
        XCTAssertTrue(app.tabBars.buttons["Settings"].exists)
        selectMode(app, "booru")
        XCTAssertTrue(element(app, "booru.createFolder").waitForExistence(timeout: 5))
        XCTAssertTrue(app.tabBars.buttons["Tags"].exists)
        XCTAssertTrue(app.tabBars.buttons["Settings"].exists, "Both modes call the last tab Settings")
        // Video mode is the same library with the same tabs.
        selectMode(app, "video")
        XCTAssertTrue(element(app, "video.createFolder").waitForExistence(timeout: 5))
        for tab in ["Saved", "Explore", "Tags", "Settings", "Smart"] { XCTAssertTrue(app.tabBars.buttons[tab].exists, "Video mode has the \(tab) tab") }
        selectMode(app, "booru")
        XCTAssertTrue(element(app, "booru.createFolder").waitForExistence(timeout: 5))
        app.tabBars.buttons["Explore"].tap()
        dragMode(app, to: "manga"); assertMode(app, "manga")
        XCTAssertTrue(element(app, "content.search").waitForExistence(timeout: 5))
        dragMode(app, to: "booru"); assertMode(app, "booru")
        XCTAssertTrue(element(app, "booru.post.101").waitForExistence(timeout: 5))
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Smart")).firstMatch.tap()
        let imageID = firstTasteCard(app).identifier
        let sort = element(app, "taste.sort")
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "taste.work."))
        let pick = cards.element(boundBy: 0)
        XCTAssertTrue(reveal(app, "taste.sort").exists)
        XCTAssertLessThan(pick.frame.minY, sort.frame.minY)
        XCTAssertLessThan(sort.frame.maxY, cards.element(boundBy: 3).frame.minY)
        XCTAssertEqual(pick.frame.minX, cards.element(boundBy: 3).frame.minX, accuracy: 1)
        XCTAssertEqual(cards.element(boundBy: 2).frame.maxX, cards.element(boundBy: 4).frame.maxX, accuracy: 1)
        app.swipeDown(); app.swipeDown()
        var comicID: String?
        // The chosen mode sits in the middle: the left third brings the mode before it, the right
        // third the one after. Include a place's edges, its padding, the side of a seam and the
        // icon already chosen.
        selectMode(app, "booru")
        let points: [(CGVector, String)] = [(.init(dx: 0.17, dy: 0.5), "manga"), (.init(dx: 0.83, dy: 0.5), "booru"),
                                            (.init(dx: 0.1, dy: 0.5), "manga"), (.init(dx: 0.83, dy: 0.08), "booru"),
                                            (.init(dx: 0.29, dy: 0.5), "manga"), (.init(dx: 0.71, dy: 0.5), "booru"),
                                            (.init(dx: 0.4, dy: 0.9), "booru")]
        for (point, target) in points {
            let control = element(app, "app.mode")
            control.coordinate(withNormalizedOffset: point).tap()
            assertMode(app, target)
            let card = firstTasteCard(app, containing: target == "manga" ? "900000" : "").identifier
            if target == "manga" {
                XCTAssertTrue(card.contains("900000"))
                if let comicID { XCTAssertEqual(card, comicID) } else { comicID = card }
            } else { XCTAssertEqual(card, imageID) }
        }
        dragMode(app, to: "manga"); assertMode(app, "manga")
        dragMode(app, to: "booru"); assertMode(app, "booru")
        XCTAssertEqual(firstTasteCard(app).identifier, imageID)
        capture(app, "Whole-capsule tapping and repeated mode switching")
    }

    func testTasteComicCardsAndModeRetention() {
        let app = launch(extra: ["--taste-ui-rich", "-manga.showInformationBeforeReading", "YES"])
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Smart")).firstMatch.tap()
        let image = firstTasteCard(app)
        let imageID = image.identifier
        pressArtwork(image)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Saved"), object: image)], timeout: 5), .completed)
        assertSaveStatus(app, "Saved to Favorites")
        pressArtwork(image)
        assertSaveStatus(app, "Favorite removed")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Not favorited"), object: image)], timeout: 5), .completed)
        app.swipeUp()
        let imageAnchor = firstTasteCard(app)
        let imageAnchorID = imageAnchor.identifier, imageY = imageAnchor.frame.minY
        dragMode(app, to: "manga")
        let comic = firstTasteCard(app, containing: "900000")
        XCTAssertTrue(comic.identifier.contains("900000"))
        pressArtwork(comic)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Bookmarked"), object: comic)], timeout: 5), .completed)
        assertSaveStatus(app, "Saved to bookmarks")
        pressArtwork(comic)
        assertSaveStatus(app, "Bookmark removed")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Not bookmarked"), object: comic)], timeout: 5), .completed)
        capture(app, "AI compact comic cards")
        comic.tap()
        XCTAssertTrue(element(app, "content.read").waitForExistence(timeout: 10))
        element(app, "content.read").tap()
        XCTAssertTrue(element(app, "reader.exitHandle").waitForExistence(timeout: 10))
        XCTAssertFalse(element(app, "reader.pointerClose").exists)
        capture(app, "Comic viewer with sheet-style dismiss handle")
        exitViewer(app)
        XCTAssertTrue(element(app, "reader.exitHandle").waitForNonExistence(timeout: 5))
        XCTAssertTrue(element(app, "content.read").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "content.read").isHittable)
        // A second open/close catches stale window gestures and double-dismissals.
        element(app, "content.read").tap()
        XCTAssertTrue(element(app, "reader.exitHandle").waitForExistence(timeout: 5))
        exitViewer(app)
        XCTAssertTrue(element(app, "reader.exitHandle").waitForNonExistence(timeout: 5))
        XCTAssertTrue(element(app, "content.read").isHittable)
        capture(app, "Comic details after reader return")
        element(app, "content.close").tap()
        app.swipeUp()
        let comicAnchor = firstTasteCard(app)
        let comicAnchorID = comicAnchor.identifier, comicY = comicAnchor.frame.minY
        dragMode(app, to: "booru")
        XCTAssertTrue(element(app, imageAnchorID).waitForExistence(timeout: 5))
        XCTAssertEqual(element(app, imageAnchorID).frame.minY, imageY, accuracy: 10)
        XCTAssertTrue(element(app, imageID).exists)
        selectMode(app, "manga")
        XCTAssertTrue(element(app, comicAnchorID).waitForExistence(timeout: 5))
        XCTAssertEqual(element(app, comicAnchorID).frame.minY, comicY, accuracy: 10)
        capture(app, "Comic feed retained after mode switch")
    }

    func testTasteKoreanLargeTextLayout() {
        let app = XCUIApplication()
        app.launchArguments = ["--booru-ui-test", "--taste-ui-rich", "-AppleLanguages", "(ko)", "-AppleLocale", "ko_KR", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "스마트 추천")).firstMatch.tap()
        XCTAssertTrue(firstTasteCard(app).waitForExistence(timeout: 20))
        capture(app, "AI Korean large text")
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "taste.work."))
        for _ in 0..<10 {
            if cards.allElementsBoundByIndex.contains(where: { $0.isHittable }) { break }
            app.swipeUp()
        }
        XCTAssertTrue(firstTasteCard(app).isHittable)
        capture(app, "AI accessible recommendation cards")
    }

    func testLargeAutomaticFillNoticeDismissalPersistsAcrossModes() {
        let app = launch(extra: ["--fill-heat-banner-test"])
        let banner = element(app, "library.fillHeatBanner")
        XCTAssertTrue(banner.waitForExistence(timeout: 5))
        selectMode(app, "manga")
        XCTAssertTrue(banner.waitForExistence(timeout: 5))
        element(app, "library.fillHeatBanner.dismiss").tap()
        XCTAssertFalse(banner.exists)
        selectMode(app, "booru")
        XCTAssertFalse(banner.exists)
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    func testManualFillDoesNotRequireConfirmation() {
        let app = launch()
        selectMode(app, "manga")
        app.tabBars.buttons["Settings"].tap()
        app.settingsRow("settings.libraryManagement").tap()
        reveal(app, "library.fillMissing").tap()
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    func testFillingManyWorksFromAWebsiteThatBlocksBulkReadingAsksFirst() {
        let app = launch(extra: ["--bulk-fill-warning-test"])
        selectMode(app, "manga")
        app.tabBars.buttons["Settings"].tap()
        app.settingsRow("settings.libraryManagement").tap()
        let fill = reveal(app, "library.fillMissing")
        let caption = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "may block your network address")).firstMatch
        XCTAssertTrue(caption.waitForExistence(timeout: 5), "The fill row says why it asks first")
        let warning = app.alerts["Add Another Website First?"]
        fill.tap()
        XCTAssertTrue(warning.waitForExistence(timeout: 5))
        XCTAssertTrue(warning.buttons["Fill Slowly Anyway"].exists)
        warning.buttons["Later"].tap()
        XCTAssertFalse(warning.waitForExistence(timeout: 1))
        // The fill button asks again; adding a website opens the editor.
        reveal(app, "library.fillMissing").tap()
        XCTAssertTrue(warning.waitForExistence(timeout: 5))
        warning.buttons["Add Website"].tap()
        XCTAssertTrue(element(app, "booru.serverURL").waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        XCTAssertFalse(element(app, "booru.serverURL").waitForExistence(timeout: 2))
        XCTAssertFalse(warning.exists, "Closing the editor without a new website doesn't ask again at once")
    }

    func testComicCategoriesOnThumbnailsStartHiddenAndCanBeShown() {
        let app = launch()
        selectMode(app, "manga")
        app.tabBars.buttons["Settings"].tap()
        let toggle = app.settingsRow("settings.showMangaCategories")
        // A partly visible row can sit under the floating tab bar.
        for _ in 0..<4 where toggle.frame.maxY > app.frame.maxY - 140 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)), withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTAssertEqual(toggle.value as? String, "0", "Categories stay off the thumbnails until turned on")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        expectation(for: NSPredicate(format: "value == %@", "1"), evaluatedWith: toggle)
        waitForExpectations(timeout: 5)
        capture(app, "Comic category display setting")
        app.tabBars.buttons["Explore"].tap()
        XCTAssertTrue(element(app, "content.gallery.900000001").waitForExistence(timeout: 10))
        capture(app, "Comic thumbnails with categories")
    }

    func testRefreshingSavedWorkInformationAsksFirst() {
        let app = launch(extra: ["--taste-ui-rich"])
        selectMode(app, "manga")
        app.tabBars.buttons["Settings"].tap()
        app.settingsRow("settings.libraryManagement").tap()
        let refresh = reveal(app, "library.refreshInformation")
        XCTAssertTrue(refresh.isEnabled)
        refresh.tap()
        let confirm = app.buttons.matching(NSPredicate(format: "label IN %@", ["Refresh Information", "다시 받기", "再取得"])).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        capture(app, "Refresh saved work information")
        // The confirmation is a popover, so tapping outside cancels it.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        XCTAssertFalse(confirm.waitForExistence(timeout: 1))
    }

    func testBothModesCallTheLastTabSettingsWithAddonsAsTheirOwnPage() {
        let app = launch()
        XCTAssertTrue(app.tabBars.buttons["Settings"].waitForExistence(timeout: 10), "Image Mode's last tab is Settings, as in Comics Mode")
        app.tabBars.buttons["Settings"].tap()
        for mode in ["booru", "manga"] {
            if mode == "manga" { selectMode(app, mode) }
            let addons = app.settingsRow("settings.addons")
            let above = mode == "manga" ? element(app, "settings.connection")
                : element(app, "booru.poolsLink").exists ? element(app, "booru.poolsLink") : element(app, "booru.challengesLink")
            XCTAssertTrue(addons.isHittable, "Add-ons is a page of Settings' top level")
            XCTAssertEqual(addons.frame.minY, above.frame.maxY, accuracy: 2, "Add-ons sits right under the website or servers")
            capture(app, mode + " add-ons in settings")
            addons.tap()
            XCTAssertTrue(element(app, "addons.installed").waitForExistence(timeout: 5), "Installed Add-ons comes first")
            XCTAssertTrue(element(app, "addons.import").exists)
            XCTAssertLessThan(element(app, "addons.installed").frame.minY, element(app, "addons.import").frame.minY)
            let title = mode == "booru" ? "Image Mode Add-ons" : "Comics Mode Add-ons"
            XCTAssertTrue(app.navigationBars.staticTexts[title].exists, "Each mode's add-ons are named after the mode")
            // Official comics add-ons are listed only in Comics Mode. The list comes from the network, so a missing one is not a failure.
            let comicsOfficial = element(app, "market.row.tegnal.comics-tags-ko")
            if mode == "manga" { _ = comicsOfficial.waitForExistence(timeout: 15) } else { sleep(3); XCTAssertFalse(comicsOfficial.exists) }
            capture(app, mode + " add-ons")
            app.navigationBars.buttons.firstMatch.tap()
        }
    }

    func testBothModesOfferTheSameCombinedJSONBackup() {
        let app = launch()
        app.tabBars.buttons["Settings"].tap()
        for mode in ["booru", "manga"] {
            if mode == "manga" { selectMode(app, mode) }
            app.settingsRow(mode == "booru" ? "booru.libraryManagement" : "settings.libraryManagement").tap()
            let export = reveal(app, "backup.export")
            XCTAssertTrue(export.isEnabled)
            XCTAssertTrue(element(app, "backup.import").isEnabled)
            let description = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "One JSON file backs up both Comics and Image libraries")).firstMatch
            XCTAssertTrue(description.exists)
            capture(app, mode + " unified library backup")
            element(app, "backup.import").tap()
            let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "취소", "キャンセル"])).firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 10))
            cancel.tap()
            export.tap()
            let filename = element(app, "LP.CaptionBar.TopCaption")
            XCTAssertTrue(filename.waitForExistence(timeout: 10))
            XCTAssertEqual(filename.label, "tegnal-backup")
            XCTAssertTrue(element(app, "LP.CaptionBar.BottomCaption").label.contains("JSON"))
            capture(app, mode + " single JSON backup share sheet")
            app.buttons["header.closeButton"].tap()
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }
    }

    func testOrganizedSettingsAndOfflinePrivacyInBothModes() {
        let app = launch()
        app.tabBars.buttons["Settings"].tap()
        for mode in ["booru", "manga"] {
            if mode == "manga" { selectMode(app, "manga") }
            XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 5), "Settings opens on the system search bar and its pages")
            XCTAssertTrue(element(app, "settings.category.browsing").exists)
            capture(app, mode + " settings overview")
            app.settingsRow(mode == "booru" ? "booru.readerSettings" : "settings.reader").tap()
            XCTAssertTrue(element(app, "reader.settingsForm").waitForExistence(timeout: 5), "The viewer's options are a page of Settings")
            XCTAssertFalse(element(app, "reader.settings.done").exists, "A page, not a sheet")
            let remember = app.settingsRow("settings.rememberHistory")
            XCTAssertTrue(remember.isEnabled)
            app.settingsRow("settings.privacyPolicyRow").tap()
            XCTAssertTrue(element(app, "settings.privacyPolicy").waitForExistence(timeout: 5))
            XCTAssertFalse(app.staticTexts["Unable to load privacy policy."].exists)
            XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "TEGNAL Privacy Policy")).firstMatch.exists)
            capture(app, mode + " offline privacy policy")
            app.navigationBars.buttons.element(boundBy: 0).tap()
            let website = app.settingsRow("developer.website")
            XCTAssertTrue(website.isEnabled)
            XCTAssertFalse(element(app, "developer.publisher").exists)
            capture(app, mode + " NextLine support links")
        }
    }

    func testPostReportAndHideControls() {
        let app = launch()
        let post = element(app, "booru.post.101")
        XCTAssertTrue(post.waitForExistence(timeout: 10)); post.tap()
        openMenu(app); element(app, "booru.info").tap()
        reveal(app, "booru.report").tap()
        XCTAssertTrue(element(app, "content.reportEmail").waitForExistence(timeout: 5))
        capture(app, "Report content without sending automatically")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        reveal(app, "booru.hidePost").tap()
        XCTAssertTrue(element(app, "booru.post.102").waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "booru.post.101").exists)
    }

    func testModeSwitchKeepsTabSearchAndLoadedPages() {
        let app = launch()
        let search = element(app, "booru.search")
        search.tap(); search.typeText("scenery mountain\n")
        // Pagination starts when its sentinel appears; a fast response can remove
        // the transient Load More button before automation tries to tap it.
        app.swipeUp()
        XCTAssertTrue(element(app, "booru.post.103").waitForExistence(timeout: 5))
        selectMode(app, "manga")
        XCTAssertTrue(app.tabBars.buttons["Explore"].isSelected)
        XCTAssertTrue(element(app, "content.search").waitForExistence(timeout: 5))
        selectMode(app, "booru")
        XCTAssertTrue(app.tabBars.buttons["Explore"].isSelected)
        XCTAssertEqual(search.value as? String, "scenery mountain")
        XCTAssertTrue(element(app, "booru.post.103").exists)
        let paginatedPost = element(app, "booru.post.103")
        let previousY = paginatedPost.frame.minY
        XCUIDevice.shared.press(.home); app.activate()
        expectation(for: NSPredicate(format: "hittable == true"), evaluatedWith: paginatedPost)
        waitForExpectations(timeout: 10)
        XCTAssertEqual(search.value as? String, "scenery mountain")
        XCTAssertEqual(paginatedPost.frame.minY, previousY, accuracy: 8, "Returning to the app must retain search, loaded pages and scroll position")
        app.tabBars.buttons["Tags"].tap(); selectMode(app, "manga")
        XCTAssertTrue(app.tabBars.buttons["Tags"].isSelected)
        selectMode(app, "booru")
        XCTAssertTrue(app.tabBars.buttons["Tags"].isSelected)
        capture(app, "Mode switch preserves corresponding tab")
    }

    func testHoldTogglesAndFolderMultiSelectionDeletes() {
        let app = launch()
        let card = element(app, "booru.post.101")
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        card.press(forDuration: 0.8)
        XCTAssertTrue(element(app, "booru.favoriteBadge.101").waitForExistence(timeout: 4))
        card.press(forDuration: 0.8)
        XCTAssertFalse(element(app, "booru.favoriteBadge.101").exists)
        card.press(forDuration: 0.8)
        app.tabBars.buttons["Saved"].tap(); openSavedImages(app)
        element(app, "booru.select").tap(); element(app, "booru.post.101").tap()
        element(app, "booru.deleteSelected").tap()
        app.alerts.buttons["Delete"].tap()
        XCTAssertTrue(app.staticTexts["No Favorites"].waitForExistence(timeout: 5))
        capture(app, "Folder selection and deletion")
    }

    func testSavedMultiTagHistoryAndClearConfirmation() {
        let app = launch()
        let search = element(app, "booru.search")
        search.tap(); search.typeText("scenery mountain\n")
        app.tabBars.buttons["Tags"].tap()
        let star = element(app, "history.star.scenery mountain")
        XCTAssertTrue(star.waitForExistence(timeout: 5)); star.tap()
        XCTAssertTrue(app.staticTexts["Saved Searches"].exists)
        element(app, "history.clear").tap()
        XCTAssertTrue(app.alerts["Clear History?"].waitForExistence(timeout: 3))
        app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(star.exists)
        element(app, "history.clear").tap(); app.alerts.buttons["Clear History"].tap()
        XCTAssertFalse(star.exists)
        XCTAssertTrue(app.staticTexts["scenery mountain"].exists)
        capture(app, "Saved query keeps all tags after clearing history")
    }

    func testViewerHoldAutoplayAndCopyID() {
        let app = launch(extra: ["--booru-media-test"])
        element(app, "booru.post.105").tap()
        let status = element(app, "booru.mediaStatus")
        expectation(for: NSPredicate(format: "label == 'playing' OR label == 'ended'"), evaluatedWith: status)
        waitForExpectations(timeout: 12)
        openMenu(app); element(app, "booru.info").tap()
        XCTAssertTrue(element(app, "booru.copyID").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "booru.postID").label.contains("105"))
        capture(app, "Autoplay video details and copy ID")
    }

    /// iCloud lives at the end of Library Management, and backing out of turning it off keeps it on.
    func testICloudDisableWarningAndDeveloperEmail() {
        let app = launch()
        app.tabBars.buttons["Settings"].tap()
        app.settingsRow("booru.libraryManagement").tap()
        let toggle = reveal(app, "settings.icloud")
        XCTAssertEqual(toggle.value as? String, "1")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertTrue(element(app, "icloudOff.keep").waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Turn Off iCloud Sync?"].exists)
        capture(app, "iCloud turn-off losses")
        element(app, "icloudOff.keep").tap()
        XCTAssertTrue(element(app, "icloudOff.keep").waitForNonExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "1")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.settingsRow("developer.email").exists)
        capture(app, "SVG developer identity and contact")
    }

    /// Sync left off from the old onboarding switch asks once, can't be swiped away, and its main
    /// button turns sync back on.
    func testICloudOffReminderTurnsSyncBackOn() {
        let app = XCUIApplication()
        app.launchArguments = ["--booru-ui-test", "--icloud-off-reminder-test", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let keep = element(app, "icloudOff.keep")
        XCTAssertTrue(keep.waitForExistence(timeout: 10))
        XCTAssertEqual(keep.label, "Turn iCloud Sync Back On")
        XCTAssertTrue(app.staticTexts["iCloud Sync Is Off"].exists)
        XCTAssertTrue(element(app, "icloudOff.storage").exists)
        capture(app, "iCloud off reminder")
        app.swipeDown()
        XCTAssertTrue(keep.waitForExistence(timeout: 2), "The reminder closes only by choosing")
        keep.tap()
        XCTAssertTrue(keep.waitForNonExistence(timeout: 5))
        app.tabBars.buttons["Settings"].tap()
        app.settingsRow("booru.libraryManagement").tap()
        XCTAssertEqual(reveal(app, "settings.icloud").value as? String, "1")
    }

    /// Turning sync off waits out the reading time, needs every acknowledgment and a full hold.
    func testICloudTurnOffNeedsEveryStep() {
        let app = launch()
        app.tabBars.buttons["Settings"].tap()
        app.settingsRow("booru.libraryManagement").tap()
        let toggle = reveal(app, "settings.icloud")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertTrue(element(app, "icloudOff.keep").waitForExistence(timeout: 5))
        let forward = revealAboveKeep(app, "icloudOff.continue")
        XCTAssertFalse(forward.isEnabled, "Continue waits for the reading time")
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: forward)
        waitForExpectations(timeout: 15)
        forward.tap()
        XCTAssertTrue(element(app, "icloudOff.backup").waitForExistence(timeout: 5))
        for item in ["deviceOnly", "deletion"] { revealAboveKeep(app, "icloudOff.ack." + item).tap() }
        XCTAssertFalse(revealAboveKeep(app, "icloudOff.continue").isEnabled, "Every acknowledgment is needed")
        revealAboveKeep(app, "icloudOff.ack.otherDevices").tap()
        capture(app, "iCloud turn-off acknowledgments")
        revealAboveKeep(app, "icloudOff.continue").tap()
        let hold = element(app, "icloudOff.hold")
        XCTAssertTrue(hold.waitForExistence(timeout: 5))
        hold.press(forDuration: 2)
        XCTAssertTrue(hold.exists, "Letting go early keeps sync on")
        XCTAssertEqual(toggle.value as? String, "1")
        hold.press(forDuration: 6)
        XCTAssertTrue(hold.waitForNonExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertTrue(element(app, "settings.icloudStatus").label.contains("only on this device"))
        capture(app, "iCloud sync off warning")
    }

    func testImageViewerKeepsCurrentWorkAcrossCompactAndWideViewports() {
        let app = launch()
        element(app, "booru.post.101").tap()
        XCTAssertTrue(element(app, "booru.media").waitForExistence(timeout: 10))
        openMenu(app)
        element(app, "booru.next").tap()
        let state = element(app, "booru.viewerState")
        expectation(for: NSPredicate(format: "label == '102:fit'"), evaluatedWith: state)
        waitForExpectations(timeout: 5)
        element(app, "booru.menuClose").tap()
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = orientation
            XCTAssertTrue(element(app, "booru.media").waitForExistence(timeout: 5))
            XCTAssertEqual(state.label, "102:fit")
            openMenu(app)
            XCTAssertTrue(element(app, "booru.info").isHittable)
            capture(app, orientation == .portrait ? "Image viewer compact viewport" : "Image viewer wide viewport")
            element(app, "booru.menuClose").tap()
        }
    }

    func testLongImageScrollsBeforeTheNextOneAndClosesOnlyFromItsTop() {
        let app = launch(extra: ["--booru-long-image-test"])
        element(app, "booru.post.101").tap()
        XCTAssertTrue(element(app, "booru.media").waitForExistence(timeout: 10))
        func ready() {
            expectation(for: NSPredicate(format: "label == 'ready'"), evaluatedWith: element(app, "booru.mediaStatus"))
            waitForExpectations(timeout: 10)
        }
        ready()
        let state = element(app, "booru.viewerState")
        XCTAssertEqual(state.label, "101:fit")
        let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        right.tap()
        sleep(1)
        XCTAssertEqual(state.label, "101:fit", "A side tap scrolls down the long image first")
        // Pulled down away from its top, the image scrolls back up instead of closing.
        exitViewer(app)
        sleep(1)
        XCTAssertTrue(element(app, "booru.media").exists, "A pull down inside a long image scrolls it")
        for _ in 0..<8 where state.label == "101:fit" { right.tap(); sleep(1) }
        XCTAssertEqual(state.label, "102:fit", "At its end a side tap goes on to the next image")
        ready()
        capture(app, "Long image at its top")
        // A sideways swipe across a tall image goes on at once.
        app.swipeLeft()
        expectation(for: NSPredicate(format: "label != '102:fit'"), evaluatedWith: state)
        waitForExpectations(timeout: 5)
        ready()
        // At its top a pull down closes the viewer.
        exitViewer(app)
        XCTAssertTrue(element(app, "booru.media").waitForNonExistence(timeout: 5))
    }

    func testBottomSwipeOpensImageDetails() {
        let app = launch()
        element(app, "booru.post.101").tap()
        XCTAssertTrue(element(app, "booru.media").waitForExistence(timeout: 10))
        expectation(for: NSPredicate(format: "label == 'ready'"), evaluatedWith: element(app, "booru.mediaStatus"))
        waitForExpectations(timeout: 10)
        let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
        bottom.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)))
        XCTAssertTrue(element(app, "booru.postID").waitForExistence(timeout: 5))
        XCTAssertEqual(element(app, "booru.postID").label, "ID, 101")
        capture(app, "Bottom swipe opens image details")
        app.buttons["Done"].tap()
        XCTAssertTrue(element(app, "booru.media").waitForExistence(timeout: 5))
    }

    func testModesFavoritesServersAndNotesAreIsolated() {
        let app = launch()
        let card = element(app, "booru.post.101")
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        capture(app, "Booru Explore")
        card.press(forDuration: 0.7)
        XCTAssertEqual(card.value as? String, "Saved")
        XCTAssertFalse(app.buttons["Save to Folder"].exists)
        XCTAssertFalse(element(app, "booru.media").exists)
        card.press(forDuration: 0.7)
        XCTAssertEqual(card.value as? String, "Not favorited")
        XCTAssertEqual(element(app, "booru.saveStatus").label, "Favorite removed")
        card.press(forDuration: 0.7)
        XCTAssertEqual(element(app, "booru.saveStatus").label, "Saved to Favorites")
        card.tap()
        XCTAssertTrue(element(app, "booru.media").waitForExistence(timeout: 10))
        let note = app.webViews.buttons["Note 1"].firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 10)); note.tap()
        XCTAssertTrue(app.staticTexts["A mountain in the morning."].waitForExistence(timeout: 5))
        element(app, "booru.noteClose").tap()
        openMenu(app)
        XCTAssertEqual(element(app, "booru.favorite").label, "Remove Favorite")
        element(app, "booru.favorite").tap()
        XCTAssertEqual(element(app, "booru.favorite").label, "Add Favorite")
        element(app, "booru.favorite").tap()
        XCTAssertEqual(element(app, "booru.favorite").label, "Remove Favorite")
        element(app, "booru.info").tap()
        app.swipeUp()
        XCTAssertTrue(app.staticTexts["A mountain in the morning."].waitForExistence(timeout: 10))
        capture(app, "Booru details and notes")
        app.buttons["Done"].tap()
        element(app, "booru.close").tap()
        XCTAssertEqual(card.value as? String, "Saved")
        app.tabBars.buttons["Saved"].tap()
        openSavedImages(app)
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertEqual(card.value as? String ?? "", "")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.tabBars.buttons["Explore"].tap()
        element(app, "booru.server").tap()
        app.buttons["Gelbooru"].tap()
        app.buttons["Danbooru"].tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)).tap()
        app.tabBars.buttons["Saved"].tap()
        openSavedImages(app)
        XCTAssertTrue(card.waitForExistence(timeout: 5), "Saved works remain visible regardless of the selected exploration server")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        selectMode(app, "manga")
        XCTAssertTrue(app.tabBars.buttons["Saved"].waitForExistence(timeout: 5))
        XCTAssertFalse(card.exists)
        capture(app, "Manga mode remains separate")
        selectMode(app, "booru")
        app.tabBars.buttons["Saved"].tap()
        openSavedImages(app)
        XCTAssertTrue(card.waitForExistence(timeout: 5))
    }

    func testSearchSuggestionsScrollAndClearingDoesNotSubmit() {
        let app = launch(extra: ["--booru-long-suggestions"])
        let search = element(app, "booru.search")
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap(); search.typeText("sc")
        let first = element(app, "booru.suggestion.sc_00")
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        let panel = element(app, "search.suggestions")
        XCTAssertTrue(panel.exists)
        panel.swipeUp()
        let last = element(app, "booru.suggestion.sc_11")
        XCTAssertTrue(last.isHittable)
        capture(app, "Image search scrollable autocomplete")
        last.tap()
        app.buttons["Clear Search"].tap()
        search.typeText("empty\n")
        XCTAssertTrue(app.staticTexts["No Posts"].waitForExistence(timeout: 5))
        search.tap(); app.buttons["Clear Search"].tap()
        XCTAssertFalse(element(app, "booru.post.101").exists)
        search.typeText("\n")
        XCTAssertTrue(element(app, "booru.post.101").waitForExistence(timeout: 5))
    }

    func testAutocompleteHistoryPaginationAndPools() {
        let app = launch()
        XCTAssertTrue(element(app, "booru.post.101").waitForExistence(timeout: 10))
        let search = element(app, "booru.search")
        search.tap(); search.typeText("sc")
        let suggestion = element(app, "booru.suggestion.scenery")
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
        suggestion.tap()
        XCTAssertEqual(search.value as? String, "scenery ")
        search.typeText("\n")
        XCTAssertTrue(element(app, "booru.post.101").waitForExistence(timeout: 5))
        app.swipeUp()
        XCTAssertTrue(element(app, "booru.post.103").waitForExistence(timeout: 5))
        app.tabBars.buttons["Tags"].tap()
        app.swipeUp()
        XCTAssertTrue(element(app, "booru.savedHistory.scenery").waitForExistence(timeout: 5))
        app.tabBars.buttons["Settings"].tap()
        element(app, "booru.poolsLink").tap()
        let pool = element(app, "booru.pool.77")
        XCTAssertTrue(pool.waitForExistence(timeout: 5)); pool.tap()
        XCTAssertTrue(element(app, "booru.post.102").waitForExistence(timeout: 5))
        capture(app, "Booru ordered pool")
    }

    func testBlacklistAndCustomServerValidation() {
        let app = launch()
        XCTAssertTrue(element(app, "booru.post.101").waitForExistence(timeout: 10))
        app.tabBars.buttons["Settings"].tap()
        openServerSettings(app)
        reveal(app, "booru.blacklist").tap()
        let rules = element(app, "booru.blacklistText")
        XCTAssertTrue(rules.waitForExistence(timeout: 5)); rules.tap(); rules.typeText("scenery")
        element(app, "booru.blacklistSave").tap()
        closeServerSettings(app)
        app.tabBars.buttons["Explore"].tap()
        XCTAssertTrue(element(app, "booru.post.102").waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "booru.post.101").exists)
        app.tabBars.buttons["Settings"].tap()
        for _ in 0..<6 where !element(app, "booru.serversLink").isHittable { app.swipeDown() }
        element(app, "booru.serversLink").tap()
        element(app, "booru.addServer").tap()
        element(app, "booru.serverURL").tap(); element(app, "booru.serverURL").typeText("https://example.com")
        element(app, "website.mode").tap(); app.buttons["Images"].tap()
        element(app, "booru.serverEngine").tap(); app.buttons["Dan"].tap()
        reveal(app, "booru.serverOptions").tap()
        element(app, "booru.serverName").tap(); element(app, "booru.serverName").typeText("My Booru")
        element(app, "booru.serverSave").tap()
        XCTAssertTrue(app.staticTexts["example.com"].waitForExistence(timeout: 5), "Servers are listed by their address")
        capture(app, "Custom server configured")
        app.tabBars.buttons["Explore"].tap()
        XCTAssertTrue(element(app, "booru.post.101").waitForExistence(timeout: 5))
    }

    func testNetworkErrorCanBeRetried() {
        let app = launch(extra: ["--booru-initial-error"])
        let retry = element(app, "content.retry")
        XCTAssertTrue(retry.waitForExistence(timeout: 10)); retry.tap()
        XCTAssertTrue(element(app, "booru.post.101").waitForExistence(timeout: 10))
    }

    func testViewerContinuesAcrossPagesAndResumesCurrentPost() {
        let app = launch()
        let first = element(app, "booru.post.101")
        XCTAssertTrue(first.waitForExistence(timeout: 10)); first.tap()
        openMenu(app)
        let next = element(app, "booru.next")
        next.tap()
        let state = element(app, "booru.viewerState")
        expectation(for: NSPredicate(format: "label == '102:fit'"), evaluatedWith: state)
        waitForExpectations(timeout: 10)
        next.tap()
        expectation(for: NSPredicate(format: "label == '103:fit'"), evaluatedWith: state)
        waitForExpectations(timeout: 10)
        XCUIDevice.shared.press(.home)
        app.activate()
        expectation(for: NSPredicate(format: "label == '103:fit'"), evaluatedWith: state)
        waitForExpectations(timeout: 10)
        capture(app, "Viewer resumes paginated current image")
        openMenu(app)
        element(app, "booru.previous").tap()
        expectation(for: NSPredicate(format: "label == '102:fit'"), evaluatedWith: state)
        waitForExpectations(timeout: 10)
        element(app, "booru.close").tap()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
    }

    func testAnimatedGIFAndVideoLoadOnDevice() {
        let app = launch(extra: ["--booru-media-test"])
        let gif = element(app, "booru.post.104")
        XCTAssertTrue(gif.waitForExistence(timeout: 10)); gif.tap()
        let status = element(app, "booru.mediaStatus")
        expectation(for: NSPredicate(format: "label == 'ready'"), evaluatedWith: status)
        waitForExpectations(timeout: 15)
        capture(app, "Animated GIF loaded")
        openMenu(app)
        element(app, "booru.close").tap()
        element(app, "booru.post.105").tap()
        expectation(for: NSPredicate(format: "label == 'playing' OR label == 'ended'"), evaluatedWith: status)
        waitForExpectations(timeout: 15)
        capture(app, "MP4 playback verified")
        XCUIDevice.shared.press(.home); app.activate()
        expectation(for: NSPredicate(format: "label == 'playing' OR label == 'ended'"), evaluatedWith: status)
        waitForExpectations(timeout: 15)
        let playback = app.buttons.matching(NSPredicate(format: "label IN %@", ["Play", "재생", "Pause", "일시 정지"])).firstMatch
        XCTAssertTrue(playback.waitForExistence(timeout: 5))
        playback.twoFingerTap()
        XCTAssertTrue(element(app, "booru.close").waitForExistence(timeout: 5))
        element(app, "booru.close").tap()
        XCTAssertTrue(gif.waitForExistence(timeout: 5))
    }

    func testViewerFavoritesAtBothScreenEdgesWithoutChangingImage() {
        let app = launch()
        let first = element(app, "booru.post.101")
        XCTAssertTrue(first.waitForExistence(timeout: 10)); first.tap()
        let media = element(app, "booru.media"), state = element(app, "booru.viewerState")
        XCTAssertTrue(state.waitForExistence(timeout: 10))
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'ready'"), object: element(app, "booru.mediaStatus"))
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed)
        for (x, label) in [(0.06, "Remove Favorite"), (0.94, "Add Favorite")] {
            media.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.65)).press(forDuration: 0.8)
            XCTAssertEqual(state.label, "101:fit")
            openMenu(app)
            XCTAssertEqual(element(app, "booru.favorite").label, label)
            element(app, "booru.menuClose").tap()
        }
    }

    func testGoldRestrictedImageIsSkippedWithoutErrorAndRemovedFromCurrentFeed() {
        let app = launch(extra: ["--booru-gold-test"])
        let first = element(app, "booru.post.101")
        XCTAssertTrue(first.waitForExistence(timeout: 10)); first.tap()
        openMenu(app)
        element(app, "booru.next").tap()
        let state = element(app, "booru.viewerState")
        expectation(for: NSPredicate(format: "label == '102:fit'"), evaluatedWith: state)
        waitForExpectations(timeout: 10)
        expectation(for: NSPredicate(format: "label == 'ready'"), evaluatedWith: element(app, "booru.mediaStatus"))
        waitForExpectations(timeout: 10)
        XCTAssertFalse(app.staticTexts["Unable to Load"].exists)
        XCTAssertFalse(element(app, "booru.toast").exists)
        openMenu(app)
        element(app, "booru.previous").tap()
        expectation(for: NSPredicate(format: "label == '101:fit'"), evaluatedWith: state)
        waitForExpectations(timeout: 10)
        element(app, "booru.close").tap()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "booru.post.12403879").exists)
        XCTAssertTrue(element(app, "booru.post.102").exists)
    }

    func testJumpingToCurrentViewerPageKeepsReadyMediaAndNotes() {
        let app = launch()
        let first = element(app, "booru.post.101")
        XCTAssertTrue(first.waitForExistence(timeout: 10)); first.tap()
        let status = element(app, "booru.mediaStatus")
        expectation(for: NSPredicate(format: "label == 'ready'"), evaluatedWith: status)
        waitForExpectations(timeout: 10)
        let note = app.webViews.buttons["Note 1"].firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 10))
        openMenu(app)
        element(app, "booru.position").tap()
        let jump = app.alerts["Go to Page"]
        XCTAssertTrue(jump.waitForExistence(timeout: 5))
        XCTAssertEqual(jump.textFields.firstMatch.value as? String, "1")
        jump.buttons["Go"].tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: jump)
        waitForExpectations(timeout: 5)
        XCTAssertEqual(status.label, "ready")
        XCTAssertEqual(element(app, "booru.viewerState").label, "101:fit")
        XCTAssertTrue(element(app, "booru.menuClose").exists, "A same-page jump preserves the reader menu")
        element(app, "booru.menuClose").tap()
        XCTAssertTrue(note.waitForExistence(timeout: 5), "A same-page jump preserves loaded notes")
    }

    func testViewerGesturesAndIndependentSettings() {
        let app = launch()
        let first = element(app, "booru.post.101")
        XCTAssertTrue(first.waitForExistence(timeout: 10)); first.tap()
        let media = element(app, "booru.media")
        let state = element(app, "booru.viewerState")
        XCTAssertTrue(state.waitForExistence(timeout: 10))
        // A tap before the image is ready is not a tap on the image.
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'ready'"), object: element(app, "booru.mediaStatus"))
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed)
        media.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.6)).tap()
        expectation(for: NSPredicate(format: "label == '102:fit'"), evaluatedWith: state); waitForExpectations(timeout: 5)
        media.swipeRight()
        expectation(for: NSPredicate(format: "label == '101:fit'"), evaluatedWith: state); waitForExpectations(timeout: 5)
        media.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).press(forDuration: 0.7)
        openMenu(app)
        XCTAssertEqual(element(app, "booru.favorite").label, "Remove Favorite")
        element(app, "booru.menuClose").tap()
        media.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).doubleTap()
        expectation(for: NSPredicate(format: "label == '101:zoomed'"), evaluatedWith: state); waitForExpectations(timeout: 5)
        media.swipeDown()
        XCTAssertTrue(state.exists)
        media.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.8)).doubleTap()
        expectation(for: NSPredicate(format: "label == '101:fit'"), evaluatedWith: state); waitForExpectations(timeout: 5)
        openMenu(app)
        capture(app, "Unified Booru reader menu")
        element(app, "booru.readerSettings").tap()
        let rtl = element(app, "reader.settings.rtl")
        rtl.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(rtl.value as? String, "1")
        element(app, "reader.settings.done").tap()
        element(app, "booru.menuClose").tap()
        media.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.6)).tap()
        expectation(for: NSPredicate(format: "label == '102:fit'"), evaluatedWith: state); waitForExpectations(timeout: 5)
        media.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.45)).press(forDuration: 0.05, thenDragTo: media.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.85)))
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: state); waitForExpectations(timeout: 5)
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        selectMode(app, "manga")
        app.tabBars.buttons["Settings"].tap()
        app.openSettingsPage("viewer")
        XCTAssertEqual(app.settingsRow("reader.settings.rtl").value as? String, "0")
    }

    /// Image Quality and Thumbnail Quality are one picker each, in place of the two old switches.
    func testImageQualityAndThumbnailQualityArePickersInSettings() {
        let app = launch()
        XCTAssertTrue(element(app, "booru.post.101").waitForExistence(timeout: 10))
        app.tabBars.buttons["Settings"].tap()
        app.openSettingsPage("viewer")
        let viewer = app.settingsRow("reader.settings.imageQuality")
        XCTAssertTrue(viewer.exists)
        XCTAssertFalse(element(app, "reader.settings.reducedData").exists, "Reduce Image Data Further is gone")
        viewer.tap()
        let highest = app.buttons["Highest"]
        XCTAssertTrue(highest.waitForExistence(timeout: 5)); XCTAssertTrue(app.buttons["Original"].exists)
        highest.tap()
        XCTAssertTrue(app.staticTexts["Highest"].waitForExistence(timeout: 5), "the row shows the level chosen")
        capture(app, "Image Quality in the image viewer settings")
        app.terminate()
        // Opened as the appearance test opens it.
        let again = launch(extra: ["--challenge-scroll-test"])
        again.tabBars.buttons["Settings"].tap()
        again.openSettingsPage("appearance")
        again.settingsRow("settings.thumbnailQuality").tap()
        XCTAssertTrue(again.buttons["High"].waitForExistence(timeout: 5))
        XCTAssertFalse(again.buttons["Original"].exists, "the grid offers every level but Original")
    }

    func testImageExploreHeaderAndSearchAcrossAppearances() {
        let app = launch(extra: ["--challenge-scroll-test"])
        for title in ["Light Mode", "Dark Mode"] {
            app.tabBars.buttons["Settings"].tap()
            app.openSettingsPage("appearance")
            let theme = app.buttons[title]
            XCTAssertTrue(theme.waitForExistence(timeout: 5))
            theme.tap()
            let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: theme)
            XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed)
            app.tabBars.buttons["Explore"].tap()
            XCTAssertTrue(element(app, "booru.post.101").waitForExistence(timeout: 10))
            capture(app, title + " image Explore top")
            app.swipeUp()
            XCTAssertTrue(element(app, "app.mode").isHittable)
            XCTAssertTrue(element(app, "booru.server").isHittable)
            capture(app, title + " image Explore scrolled header")
            app.swipeDown()
            XCTAssertTrue(element(app, "booru.search").isHittable)
        }
    }

    func testKoreanRootHeaders() {
        let app = XCUIApplication()
        app.launchArguments = ["--booru-ui-test", "-AppleLanguages", "(ko)", "-AppleLocale", "ko_KR"]
        app.launch()
        app.tabBars.buttons.element(boundBy: 1).tap()
        XCTAssertTrue(element(app, "booru.post.101").waitForExistence(timeout: 10))
        for index in 0..<4 {
            app.tabBars.buttons.element(boundBy: index).tap()
            let mode = element(app, "app.mode")
            XCTAssertTrue(mode.exists)
            XCTAssertLessThan(mode.frame.maxY, 130)
            XCTAssertEqual(mode.frame.height, 44, accuracy: 2)
            capture(app, "Korean Booru tab \(index)")
        }
        selectMode(app, "manga")
        for index in 0..<4 {
            app.tabBars.buttons.element(boundBy: index).tap()
            let mode = element(app, "app.mode")
            XCTAssertTrue(mode.exists)
            XCTAssertLessThan(mode.frame.maxY, 130)
            XCTAssertEqual(mode.frame.height, 44, accuracy: 2)
            capture(app, "Korean Manga tab \(index)")
        }
    }

    func testImportDataIsItsOwnSettingsPageWithTheOnboardingScreen() {
        let app = launch()
        app.tabBars.buttons["Settings"].tap()
        XCTAssertFalse(element(app, "booru.serverMenu").exists)
        app.openSettingsPage("importData")
        XCTAssertTrue(element(app, "onboarding.appImport").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "onboarding.websiteImport").exists)
        capture(app, "Import Data page")
    }

    func testUsageIsASettingsPageNearTheTop() {
        let app = launch()
        app.tabBars.buttons["Settings"].tap()
        app.openSettingsPage("usage")
        XCTAssertTrue(element(app, "usage.dashboard").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "usage.area.image").exists)
        capture(app, "Usage page")
        app.swipeUp(); capture(app, "Usage page, areas")
        app.swipeUp(); app.swipeUp(); capture(app, "Usage page, library")
    }

    func testDeveloperLogoUpdatesBetweenLightAndDarkAppearance() {
        let app = launch()
        selectMode(app, "manga")
        app.tabBars.buttons["Settings"].tap()
        for (index, title) in ["Dark Mode", "Light Mode", "Dark Mode"].enumerated() {
            app.openSettingsPage("appearance")
            let theme = app.buttons[title]
            for _ in 0..<8 {
                if theme.exists && theme.isHittable { break }
                app.swipeDown()
            }
            XCTAssertTrue(theme.isHittable)
            theme.tap()
            let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: theme)
            XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed)
            XCTAssertTrue(app.settingsRow("developer.website").isHittable)
            XCTAssertTrue(element(app, "developer.logo").exists)
            capture(app, "Developer SVG \(index) \(title)")
        }
    }

    func testMoreValidationAndCookieSettings() {
        let app = launch()
        XCTAssertTrue(element(app, "booru.post.101").waitForExistence(timeout: 10))
        app.tabBars.buttons["Settings"].tap()
        let servers = element(app, "booru.serversLink"), pools = element(app, "booru.poolsLink"), browsing = element(app, "settings.category.browsing")
        XCTAssertTrue(servers.waitForExistence(timeout: 5))
        XCTAssertLessThan(servers.frame.minY, pools.frame.minY)
        // The servers and the places they lead come first, then Settings' pages.
        if pools.exists, browsing.exists { XCTAssertLessThan(pools.frame.minY, browsing.frame.minY) }
        XCTAssertFalse(element(app, "booru.settingsLink").exists)
        capture(app, "Booru More with inline settings")
        XCTAssertFalse(element(app, "booru.validate").exists, "A server's check lives in its own settings")
        openServerSettings(app)
        reveal(app, "booru.validate").tap()
        XCTAssertTrue(app.webViews.staticTexts["Validation browser is ready."].waitForExistence(timeout: 10))
        capture(app, "Validate Client")
        element(app, "booru.validationDone").tap()
        reveal(app, "booru.cookies").tap()
        XCTAssertTrue(app.staticTexts["No Cookies"].waitForExistence(timeout: 5))
        element(app, "booru.resetCookies").tap()
        app.sheets.buttons["Reset Cookies"].tap()
        XCTAssertTrue(app.staticTexts["No Cookies"].exists)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        closeServerSettings(app)
        XCTAssertTrue(app.settingsRow("developer.website").isHittable)
        XCTAssertTrue(element(app, "developer.logo").exists)
        XCTAssertTrue(app.settingsRow("developer.community").isHittable)
        capture(app, "Booru developer and community")
        selectMode(app, "manga")
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.settingsRow("developer.website").isHittable)
        XCTAssertTrue(element(app, "developer.logo").exists)
        XCTAssertTrue(app.settingsRow("developer.community").isHittable)
        capture(app, "Manga developer and community")
    }

    func testMultiServerExploreAndFolderFavorites() {
        let app = launch(extra: ["--booru-multi-test"])
        XCTAssertTrue(element(app, "booru.post.101").waitForExistence(timeout: 10))
        element(app, "booru.server").tap(); app.buttons["Gelbooru"].tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)).tap()
        XCTAssertTrue(element(app, "booru.post.1101").waitForExistence(timeout: 10))
        XCTAssertTrue(element(app, "booru.post.101").exists)
        capture(app, "Multi-server Explore")
        app.tabBars.buttons["Saved"].tap()
        element(app, "booru.createFolder").tap()
        // With two servers chosen, a new folder goes to one of them, or is global.
        XCTAssertTrue(element(app, "booru.createFolder.global").waitForExistence(timeout: 5))
        element(app, "booru.createFolder.gelbooru").tap()
        let alert = element(app, "folder.namePrompt")
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        let name = alert.textFields.firstMatch
        capture(app, "Booru folder name before entry")
        XCTAssertEqual(name.frame.midX, alert.frame.midX, accuracy: 3, "Folder input should be centered within the alert")
        XCTAssertTrue(name.exists); name.tap(); name.typeText("Landscapes")
        capture(app, "Booru folder name after entry")
        alert.buttons["Create"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Landscapes, 0 items"].exists || app.staticTexts["Landscapes"].waitForExistence(timeout: 5))
        app.tabBars.buttons["Explore"].tap()
        element(app, "booru.post.1101").tap(); openMenu(app)
        element(app, "booru.folder").tap()
        // Gelbooru's own folders and the global ones are offered for Gelbooru's image.
        XCTAssertTrue(app.buttons.containing(.staticText, identifier: "Landscapes").firstMatch.waitForExistence(timeout: 5))
        element(app, "booru.pickFolder.create").tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        XCTAssertEqual(name.frame.midX, alert.frame.midX, accuracy: 3)
        name.typeText("Discarded from picker")
        alert.buttons["Cancel"].firstMatch.tap()
        // Choosing the folder saves the image there.
        app.buttons.containing(.staticText, identifier: "Landscapes").firstMatch.tap()
        element(app, "booru.close").tap()
        app.tabBars.buttons["Saved"].tap()
        capture(app, "Booru folder library")
        app.buttons.containing(.staticText, identifier: "Landscapes").firstMatch.tap()
        XCTAssertTrue(element(app, "booru.post.1101").waitForExistence(timeout: 5))
        element(app, "booru.server").tap(); app.buttons["Gelbooru"].tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)).tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        // Gelbooru's folders leave Saved when it is no longer chosen.
        XCTAssertTrue(element(app, "booru.folder.site:https://danbooru.donmai.us").waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons.containing(.staticText, identifier: "Landscapes").firstMatch.exists)
    }

    func testFolderNamePromptsAlignAndResetAcrossModes() {
        let app = launch()
        selectMode(app, "manga")
        app.tabBars.buttons["Settings"].tap()
        app.settingsRow("settings.onboarding").tap()
        XCTAssertTrue(element(app, "onboarding.addServer").waitForExistence(timeout: 10))
        element(app, "onboarding.continue").tap()
        XCTAssertTrue(element(app, "onboarding.websiteImport").waitForExistence(timeout: 5))
        element(app, "onboarding.continue").tap()
        XCTAssertTrue(element(app, "onboarding.tutorial").waitForExistence(timeout: 5))
        element(app, "onboarding.continue").tap()
        XCTAssertTrue(app.tabBars.buttons["Saved"].waitForExistence(timeout: 5))
        // Replay Onboarding is on the Help page since Settings has pages (7d91e67); the mode switch is on the top level.
        app.openSettingsTop()

        for (mode, button) in [("booru", "booru.createFolder"), ("manga", "manga.createFolder")] {
            selectMode(app, mode)
            app.tabBars.buttons["Saved"].tap()
            let createFolder = element(app, button)
            XCTAssertTrue(createFolder.waitForExistence(timeout: 5)); createFolder.tap()
            let alert = element(app, "folder.namePrompt")
            XCTAssertTrue(alert.waitForExistence(timeout: 5))
            let name = alert.textFields.firstMatch
            XCTAssertEqual(name.frame.midX, alert.frame.midX, accuracy: 3)
            XCTAssertFalse(alert.buttons["Create"].firstMatch.isEnabled)
            name.typeText("Discarded")
            alert.buttons["Cancel"].firstMatch.tap()
            createFolder.tap()
            XCTAssertTrue(alert.waitForExistence(timeout: 5))
            XCTAssertFalse(alert.buttons["Create"].firstMatch.isEnabled)
            XCTAssertFalse((name.value as? String ?? "").contains("Discarded"))
            name.typeText(mode + " Collection")
            capture(app, mode + " aligned folder name prompt")
            alert.buttons["Create"].firstMatch.tap()
            XCTAssertTrue(app.staticTexts[mode + " Collection"].waitForExistence(timeout: 5))
        }
    }

    func testImportedFavoritesRemainMarkedWhenReturningToExplore() {
        let app = launch(extra: ["--booru-import-test", "--booru-import-badge-test"])
        XCTAssertTrue(element(app, "booru.post.201").waitForExistence(timeout: 10))
        app.tabBars.buttons["Settings"].tap()
        app.openSettingsPage("importData")
        reveal(app, "onboarding.appImport").tap()
        reveal(app, "otherAppFile.choose").tap()
        reveal(app, "booru.import.confirm").tap()
        XCTAssertTrue(element(app, "booru.import.result").waitForExistence(timeout: 10))
        app.tabBars.buttons["Explore"].tap()
        let cards = app.descendants(matching: .any).matching(identifier: "booru.post.201")
        expectation(for: NSPredicate(format: "count == 2"), evaluatedWith: cards)
        waitForExpectations(timeout: 10)
        for card in cards.allElementsBoundByIndex { XCTAssertEqual(card.value as? String, "Saved") }
        capture(app, "Imported favorite badges in Explore")
    }

    func testRestoredImportedFavoriteBadgesAfterAppRelaunch() {
        let app = launch(extra: ["--booru-restored-badge-test", "--booru-badge-seed"])
        for pass in 0..<2 {
            let cards = app.descendants(matching: .any).matching(identifier: "booru.post.5194309")
            expectation(for: NSPredicate(format: "count == 2"), evaluatedWith: cards)
            waitForExpectations(timeout: 10)
            for card in cards.allElementsBoundByIndex { XCTAssertEqual(card.value as? String, "Saved") }
            capture(app, "Restored 5194309 badges pass \(pass)")
            if pass == 0 {
                app.terminate()
                app.launchArguments.removeAll { $0 == "--booru-badge-seed" }
                app.launch()
                app.tabBars.buttons["Explore"].tap()
            }
        }
        let card = element(app, "booru.post.5194309")
        card.press(forDuration: 0.8)
        XCTAssertEqual(card.value as? String, "Not favorited")
        card.press(forDuration: 0.8)
        XCTAssertEqual(card.value as? String, "Saved")
    }

    func testBothModesCanRenameFolders() {
        let app = launch(extra: ["--folder-edit-test"])
        app.tabBars.buttons["Saved"].tap()
        for mode in ["booru", "manga"] {
            if mode == "manga" { selectMode(app, "manga") }
            element(app, mode + ".createFolder").tap()
            let input = element(app, mode == "booru" ? "booru.folderName" : "folder.name")
            XCTAssertTrue(input.waitForExistence(timeout: 5)); input.tap(); input.typeText("Before Rename")
            app.buttons["Create"].tap()
            let folder = app.staticTexts["Before Rename"].firstMatch
            XCTAssertTrue(folder.waitForExistence(timeout: 5)); folder.press(forDuration: 0.8)
            app.buttons["Rename Folder"].tap()
            let rename = element(app, "folder.rename")
            XCTAssertTrue(rename.waitForExistence(timeout: 5)); rename.tap()
            rename.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Before Rename".count) + "Renamed Folder")
            app.buttons["Save"].tap()
            XCTAssertTrue(app.staticTexts["Renamed Folder"].firstMatch.waitForExistence(timeout: 5))
            capture(app, mode + " renamed folder")
        }
    }

    func testAnimeBoxesImportPreviewAndFolders() {
        let app = launch(extra: ["--booru-import-test"])
        XCTAssertTrue(element(app, "booru.post.101").waitForExistence(timeout: 10))
        app.tabBars.buttons["Settings"].tap()
        app.openSettingsPage("importData")
        reveal(app, "onboarding.appImport").tap()
        reveal(app, "otherAppFile.choose").tap()
        XCTAssertTrue(app.staticTexts["Backup Contents"].waitForExistence(timeout: 5))
        capture(app, "Anime Boxes import preview")
        for _ in 0..<3 where !element(app, "booru.import.confirm").isHittable { app.swipeUp() }
        element(app, "booru.import.confirm").tap()
        XCTAssertTrue(element(app, "booru.import.result").waitForExistence(timeout: 10))
        XCTAssertTrue(element(app, "booru.import.result").label.contains("2 favorites added"))
        app.tabBars.buttons["Saved"].tap()
        XCTAssertTrue(element(app, "booru.folder.site:https://danbooru.donmai.us").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "booru.folder.site:https://gelbooru.com").exists)
        // Each server's image is in that server's own Uncategorized.
        for folder in ["booru.folder.site:https://danbooru.donmai.us", "booru.folder.site:https://gelbooru.com"] {
            element(app, folder).tap()
            XCTAssertTrue(element(app, "booru.post.201").waitForExistence(timeout: 5))
            XCTAssertEqual(app.buttons.matching(identifier: "booru.post.201").count, 1)
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }
        capture(app, "Imported favorites organized by server")
    }

    func testDenseGridsAndHiddenComicMetadataStayInTheirOwnMode() {
        let app = launch(extra: ["--taste-ui-rich"])
        func setSwitch(_ id: String, to enabled: Bool) {
            let control = reveal(app, id)
            // A partly visible row can overlap the floating tab bar.
            for _ in 0..<6 {
                let tooLow = control.frame.maxY > app.frame.maxY - 140
                let tooHigh = control.frame.minY < 200
                if !tooLow && !tooHigh { break }
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: tooLow ? 0.7 : 0.4))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: tooLow ? 0.55 : 0.55))
                start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
            }
            if control.value as? String != (enabled ? "1" : "0") {
                control.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
            }
            expectation(for: NSPredicate(format: "value == %@", enabled ? "1" : "0"), evaluatedWith: control)
            waitForExpectations(timeout: 5)
        }
        app.tabBars.buttons["Settings"].tap()
        app.settingsRow("settings.gridColumns").buttons["5"].tap()
        app.settingsRow("settings.folderColumns").buttons["5"].tap()
        setSwitch("settings.noGridPadding", to: true)
        XCTAssertFalse(element(app, "settings.showMangaTitles").exists)
        app.tabBars.buttons["Explore"].tap()
        let first = element(app, "booru.post.101"), second = element(app, "booru.post.102")
        XCTAssertTrue(first.waitForExistence(timeout: 10)); XCTAssertTrue(second.waitForExistence(timeout: 10))
        XCTAssertEqual(first.frame.minX, 0, accuracy: 1)
        XCTAssertEqual(first.frame.maxX, second.frame.minX, accuracy: 1)
        capture(app, "Five-column image grid without spacing")
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Smart")).firstMatch.tap()
        XCTAssertLessThanOrEqual(firstTasteCard(app).frame.width, app.frame.width / 5 + 1)
        capture(app, "Dense image recommendations")
        app.tabBars.buttons["Saved"].tap()
        capture(app, "Dense image folders")
        selectMode(app, "manga")
        app.tabBars.buttons["Settings"].tap()
        let comicsSpacing = app.settingsRow("settings.noGridPadding")
        XCTAssertEqual(comicsSpacing.value as? String, "0")
        app.settingsRow("settings.gridColumns").buttons["5"].tap()
        app.settingsRow("settings.folderColumns").buttons["5"].tap()
        setSwitch("settings.noGridPadding", to: true)
        setSwitch("settings.showMangaTitles", to: false)
        setSwitch("settings.showMangaArtists", to: false)
        capture(app, "Comic density and hidden metadata preferences")
        app.tabBars.buttons["Explore"].tap()
        let comic = element(app, "content.gallery.900000001")
        XCTAssertTrue(comic.waitForExistence(timeout: 10))
        XCTAssertEqual(comic.frame.minX, 0, accuracy: 1)
        XCTAssertEqual(comic.frame.height, comic.frame.width / 0.72, accuracy: 2)
        capture(app, "Five-column comic covers without metadata")
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Smart")).firstMatch.tap()
        XCTAssertLessThanOrEqual(firstTasteCard(app).frame.width, app.frame.width / 5 + 1)
        capture(app, "Dense comic recommendations without metadata")
        app.tabBars.buttons["Saved"].tap()
        capture(app, "Dense comic folders")
        selectMode(app, "booru")
        app.tabBars.buttons["Settings"].tap()
        XCTAssertEqual(app.settingsRow("settings.noGridPadding").value as? String, "1")
    }

    func testMangaDefaultTagsAndGridSettingsStayInTheirMode() {
        let app = launch()
        XCTAssertTrue(element(app, "booru.post.101").waitForExistence(timeout: 10))
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.settingsRow("settings.gridColumns").buttons["3"].isSelected)
        element(app, "settings.gridColumns").buttons["4"].tap()
        selectMode(app, "manga")
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.settingsRow("settings.gridColumns").buttons["2"].isSelected)
        app.settingsRow("manga.defaultTagsSettings").tap()
        let included = element(app, "manga.defaultTags"), excluded = element(app, "manga.defaultExcludedTags")
        XCTAssertTrue(included.waitForExistence(timeout: 5)); included.tap(); included.typeText("tag:scenery")
        excluded.tap(); excluded.typeText("tag:spoilers")
        capture(app, "Manga default search tags")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        selectMode(app, "booru")
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.settingsRow("settings.gridColumns").buttons["4"].isSelected)
    }

    /// Translate starts AI translation by default, as in the comics reader; the switch under the
    /// image picks the standard one.
    private func startStandardTranslation(_ app: XCUIApplication) {
        openMenu(app); element(app, "booru.translate").tap()
        let standard = app.buttons["Standard"]
        XCTAssertTrue(standard.waitForExistence(timeout: 10))
        if !standard.isSelected { standard.tap() }
        XCTAssertTrue(element(app, "reader.translation.retry").waitForExistence(timeout: 10))
    }

    func testBooruTranslateStartsAITranslationWithASwitchUnderTheImage() {
        let app = launch()
        let card = element(app, "booru.post.101")
        XCTAssertTrue(card.waitForExistence(timeout: 10)); card.tap()
        openMenu(app); element(app, "booru.translate").tap()
        let ai = app.buttons["AI"], standard = app.buttons["Standard"], off = app.buttons["Off"]
        XCTAssertTrue(ai.waitForExistence(timeout: 10), "Translating shows the mode switch under the image")
        XCTAssertTrue(ai.isSelected, "AI translation is the default")
        XCTAssertFalse(element(app, "reader.original").exists, "AI translation stays in the viewer")
        let retry = element(app, "reader.translation.retry")
        XCTAssertTrue(retry.exists)
        XCTAssertEqual(retry.label, "Retry Translation")
        XCTAssertEqual(retry.frame.midX, app.frame.midX, accuracy: 2)
        XCTAssertLessThan(retry.frame.midY, app.frame.height * 0.2)
        XCTAssertFalse(element(app, "reader.translation.toggle").exists)
        capture(app, "Booru AI translation with its mode switch")
        off.tap()
        XCTAssertTrue(ai.exists, "The switch stays under the image after Off")
        openMenu(app)
        XCTAssertEqual(element(app, "booru.translate").label, "Stop Translating")
        element(app, "booru.translate").tap()
        XCTAssertTrue(ai.waitForNonExistence(timeout: 5), "Stop Translating closes the switch")
        openMenu(app); element(app, "booru.translate").tap()
        XCTAssertTrue(ai.waitForExistence(timeout: 10))
        standard.tap()
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        XCTAssertEqual(retry.frame.midX, app.frame.midX, accuracy: 2)
        XCTAssertLessThan(retry.frame.midY, app.frame.height * 0.2)
        XCTAssertFalse(element(app, "reader.original").exists)
        // Live Text may present its own sheet when translation opens.
        if !off.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        }
        XCTAssertTrue(off.isHittable)
        off.tap()
        XCTAssertTrue(retry.waitForNonExistence(timeout: 5))
        XCTAssertTrue(off.isSelected)
        // Leave the next run on the default.
        XCTAssertTrue(ai.waitForExistence(timeout: 5)); ai.tap()
    }

    func testBooruUsesAppleImageTranslation() {
        let app = launch()
        let card = element(app, "booru.post.101")
        XCTAssertTrue(card.waitForExistence(timeout: 10)); card.tap()
        startStandardTranslation(app)
        XCTAssertTrue(element(app, "reader.translation.canvas").waitForExistence(timeout: 30))
        let canvas = element(app, "reader.translation.canvas")
        XCTAssertGreaterThan(canvas.frame.height, app.frame.height * 0.8)
        XCTAssertGreaterThan(canvas.frame.width, app.frame.width * 0.9)
        capture(app, "Booru Apple image translation")
        app.buttons["Off"].tap()
        XCTAssertTrue(element(app, "booru.media").waitForExistence(timeout: 5))
    }

    func testManualOnboardingImportsAndSwitchTutorial() {
        let app = launch(extra: ["--onboarding-test", "--booru-import-test"])
        XCTAssertTrue(element(app, "onboarding.addServer").waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["danbooru.donmai.us"].exists)
        XCTAssertFalse(app.staticTexts["Safebooru"].exists)
        XCTAssertFalse(app.buttons["Validate Client Danbooru"].exists)
        XCTAssertFalse(element(app, "onboarding.chooseImport").exists)
        XCTAssertFalse(element(app, "onboarding.appImport").exists)
        capture(app, "Unified onboarding addresses")
        element(app, "onboarding.continue").tap()
        XCTAssertTrue(element(app, "onboarding.websiteImport").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "onboarding.appImport").exists)
        capture(app, "Unified onboarding both imports")
        element(app, "onboarding.appImport").tap()
        XCTAssertTrue(element(app, "otherAppFile.choose").waitForExistence(timeout: 5))
        capture(app, "Unified onboarding another app import")
        element(app, "otherAppFile.choose").tap()
        XCTAssertTrue(app.staticTexts["Backup Contents"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(element(app, "otherAppFile.choose").waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        element(app, "onboarding.websiteImport").tap()
        XCTAssertTrue(element(app, "websiteImport").waitForExistence(timeout: 5))
        capture(app, "Unified onboarding website import")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        element(app, "onboarding.continue").tap()
        XCTAssertTrue(element(app, "onboarding.tutorial").waitForExistence(timeout: 5))
        selectMode(app, "manga")
        XCTAssertTrue(app.staticTexts["Comics Mode"].waitForExistence(timeout: 5))
        selectMode(app, "booru")
        capture(app, "Unified onboarding switch tutorial")
        selectMode(app, "manga")
        element(app, "onboarding.continue").tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: element(app, "onboarding.tutorial"))
        waitForExpectations(timeout: 5)
        XCTAssertTrue(app.tabBars.buttons["Settings"].waitForExistence(timeout: 5))
        assertMode(app, "booru")
        XCTAssertFalse(element(app, "comics.enterAddress").exists)
        selectMode(app, "manga")
        XCTAssertTrue(element(app, "comics.enterAddress").waitForExistence(timeout: 5))
        capture(app, "Comics requires explicit website setup")
        selectMode(app, "booru")
        XCTAssertTrue(app.tabBars.buttons["Settings"].waitForExistence(timeout: 5))
    }

    func testKoreanComicsPoolConnectionCardAndSavedTab() {
        let app = XCUIApplication()
        app.launchArguments = ["--booru-ui-test", "--comics-setup-test", "-AppleLanguages", "(ko)", "-AppleLocale", "ko_KR"]
        app.launch()
        app.tabBars.buttons["탐색"].tap()
        selectMode(app, "manga")
        XCTAssertTrue(element(app, "booru.pool.77").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "comics.enterAddress").isHittable)
        XCTAssertTrue(element(app, "comics.importMangaViewer").isHittable)
        capture(app, "Korean comics pool setup")
        app.tabBars.buttons["저장"].tap()
        XCTAssertTrue(element(app, "comics.connectionCard").waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["콘텐츠를 표시할 수 없습니다"].exists)
        XCTAssertTrue(element(app, "manga.createFolder").isEnabled)
        capture(app, "Korean disconnected comics library")
        element(app, "comics.importMangaViewer").tap()
        XCTAssertTrue(app.buttons["완료"].waitForExistence(timeout: 5))
        capture(app, "Korean MangaViewer import sheet")
    }

    func testDisconnectedComicsCanUseLocalFoldersBeforeConnectingReader() {
        let app = launch(extra: ["--comics-setup-test", "--no-sites-test", "--comics-local-library-test"])
        selectMode(app, "manga")
        app.tabBars.buttons["Saved"].tap()
        XCTAssertTrue(element(app, "manga.createFolder").isEnabled)
        let folder = app.staticTexts["Offline library"]
        XCTAssertTrue(folder.waitForExistence(timeout: 5)); folder.tap()
        let work = element(app, "works.card.900000001")
        XCTAssertTrue(work.waitForExistence(timeout: 5)); work.tap()
        XCTAssertTrue(element(app, "comics.enterAddress").waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "reader.canvas").exists)
        element(app, "content.close").tap()
        XCTAssertTrue(work.waitForExistence(timeout: 5))
    }

    func testDisconnectedComicsKeepsTabsAndOffersMangaViewerImport() {
        let app = launch(extra: ["--comics-setup-test", "--no-sites-test"])
        selectMode(app, "manga")
        capture(app, "Disconnected comics before import")
        XCTAssertTrue(element(app, "comics.enterAddress").waitForExistence(timeout: 5))
        XCTAssertTrue(app.tabBars.buttons["Explore"].isSelected)
        element(app, "comics.importMangaViewer").tap()
        XCTAssertTrue(element(app, "otherApp.chooseFile").waitForExistence(timeout: 5), "One button takes every kind of file from another comics viewer")
        XCTAssertFalse(app.staticTexts["Backup & Restore"].exists)
        capture(app, "MangaViewer import from disconnected comics")
        app.buttons["Done"].tap()
        app.tabBars.buttons["Tags"].tap()
        XCTAssertTrue(app.tabBars.buttons["Tags"].isSelected)
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(element(app, "settings.connection").waitForExistence(timeout: 5))
    }

    func testComicsShowsImagePoolsUntilComicsWebsiteIsConnected() {
        let app = launch(extra: ["--comics-setup-test"])
        selectMode(app, "manga")
        XCTAssertTrue(element(app, "comics.connectionCard").waitForExistence(timeout: 5))
        XCTAssertTrue(app.tabBars.buttons["Explore"].isSelected)
        let pool = element(app, "booru.pool.77")
        XCTAssertTrue(pool.waitForExistence(timeout: 10))
        XCTAssertFalse(element(app, "booru.pool.78").exists)
        capture(app, "Comics mode image pools and connection card")
        pool.tap()
        let post = element(app, "booru.post.101")
        XCTAssertTrue(post.waitForExistence(timeout: 5)); post.tap()
        XCTAssertTrue(element(app, "booru.media").waitForExistence(timeout: 5))
        openMenu(app); element(app, "booru.close").tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        element(app, "comics.enterAddress").tap()
        let input = element(app, "booru.serverURL")
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap(); input.typeText("catalog.example")
        XCTAssertTrue(waitForDetectedMode(app, ""))
        element(app, "booru.serverSave").tap()
        XCTAssertTrue(element(app, "content.search").waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "comics.connectionCard").exists)
        XCTAssertTrue(app.tabBars.buttons["Explore"].isSelected)
    }

    func testComicsConnectionGateAndInvalidAddress() {
        let app = launch(extra: ["--comics-setup-test"])
        selectMode(app, "manga")
        XCTAssertTrue(element(app, "comics.enterAddress").waitForExistence(timeout: 5))
        element(app, "comics.enterAddress").tap()
        let input = element(app, "booru.serverURL")
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap(); input.typeText("not-a-domain")
        XCTAssertFalse(element(app, "booru.serverSave").isEnabled)
        input.tap()
        input.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "not-a-domain".count) + "catalog.example")
        XCTAssertTrue(waitForDetectedMode(app, ""))
        element(app, "booru.serverSave").tap()
        XCTAssertTrue(app.tabBars.buttons["Explore"].waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "comics.enterAddress").exists)
        selectMode(app, "booru")
        XCTAssertTrue(app.tabBars.buttons["Explore"].isSelected)
        selectMode(app, "manga")
        XCTAssertTrue(app.tabBars.buttons["Explore"].isSelected)
    }

    func testNestedSetupSheetsKeepSharedStateAcrossModes() {
        let app = launch()
        // iPad's floating tabs are exposed as cells on recent system versions.
        func openTab(_ title: String) {
            app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title)).firstMatch.tap()
        }
        openTab("Settings")
        for (index, mode) in ["booru", "manga", "booru"].enumerated() {
            selectMode(app, mode)
            if mode == "manga" { openTab("Settings") }
            app.settingsRow("settings.onboarding").tap()
            XCTAssertTrue(element(app, "onboarding.addServer").waitForExistence(timeout: 5))
            if index > 0 { XCTAssertTrue(app.staticTexts["sample.booru.org"].exists) }
            element(app, "onboarding.addServer").tap()
            let address = element(app, "booru.serverURL")
            XCTAssertTrue(address.waitForExistence(timeout: 5))
            if index == 0 {
                address.tap(); address.typeText("https://sample.booru.org")
                element(app, "booru.serverSave").tap()
            } else {
                app.buttons["Cancel"].tap()
            }
            XCTAssertTrue(app.staticTexts["sample.booru.org"].waitForExistence(timeout: 5))
            app.buttons["Done"].tap()
            // Replay Onboarding is on the Help page since Settings has pages (7d91e67); the mode switch is on the top level.
            app.openSettingsTop()
            XCTAssertTrue(element(app, "app.mode").waitForExistence(timeout: 5))
            assertMode(app, mode)
        }
    }

    func testOnboardingAddsManualOldGelbooruAddress() {
        let app = launch(extra: ["--onboarding-test"])
        element(app, "onboarding.addServer").tap()
        let address = element(app, "booru.serverURL")
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        address.tap(); address.typeText("https://sample.booru.org")
        XCTAssertTrue(app.staticTexts["old Gel"].exists, "Image types go by short names")
        element(app, "booru.serverSave").tap()
        XCTAssertTrue(app.staticTexts["sample.booru.org"].waitForExistence(timeout: 5))
        element(app, "onboarding.continue").tap()
        XCTAssertTrue(element(app, "onboarding.websiteImport").waitForExistence(timeout: 5))
    }

    func testOnboardingConnectsComicsWithoutAddingAnImageServer() {
        let app = launch(extra: ["--onboarding-test", "-AppleLanguages", "(ko)", "-AppleLocale", "ko_KR"])
        capture(app, "Concise onboarding setup")
        element(app, "onboarding.addServer").tap()
        let address = element(app, "booru.serverURL")
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        address.tap(); address.typeText("https://comics.example/")
        element(app, "website.mode").tap(); app.buttons["만화"].tap()
        XCTAssertTrue(app.staticTexts["만화"].exists)
        XCTAssertTrue(element(app, "website.type").exists, "Comics websites list their kinds")
        capture(app, "Comics address in initial connection")
        element(app, "booru.serverSave").tap()
        XCTAssertTrue(element(app, "onboarding.comicsConnected").waitForExistence(timeout: 5))
        element(app, "onboarding.continue").tap()
        capture(app, "Concise onboarding imports")
        element(app, "onboarding.continue").tap()
        capture(app, "Concise onboarding mode tutorial")
        element(app, "onboarding.continue").tap()
        assertMode(app, "manga")
        XCTAssertTrue(app.tabBars.buttons["설정"].waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "comics.enterAddress").exists)
    }

    func testFirstRunOnboardingAsksNoStartingMode() {
        let app = launch(extra: ["--onboarding-test"])
        element(app, "onboarding.continue").tap()
        XCTAssertTrue(element(app, "onboarding.websiteImport").waitForExistence(timeout: 5))
        element(app, "onboarding.continue").tap()
        XCTAssertTrue(element(app, "onboarding.tutorial").waitForExistence(timeout: 5), "The tutorial follows the imports")
        XCTAssertFalse(element(app, "onboarding.mode").exists)
        element(app, "onboarding.continue").tap()
        XCTAssertTrue(app.tabBars.buttons["Saved"].waitForExistence(timeout: 5))
    }

    func testEmptyLibraryCanConnectWithOnlyAnAddress() {
        let app = launch(extra: ["--onboarding-test"])
        finishOnboarding(app)
        XCTAssertTrue(element(app, "booru.setupAddress").waitForExistence(timeout: 5))
        capture(app, "No default sites - useful empty library")
        app.tabBars.buttons["Explore"].tap()
        XCTAssertFalse(app.staticTexts["No Posts"].exists)
        element(app, "booru.setupAddress").tap()
        let address = element(app, "booru.serverURL")
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "booru.serverSave").isEnabled)
        address.tap(); address.typeText("safebooru.org")
        XCTAssertTrue(app.staticTexts["Gelbooru"].exists)
        capture(app, "Address only server setup")
        element(app, "booru.serverSave").tap()
        XCTAssertTrue(app.tabBars.buttons["Explore"].isSelected)
        XCTAssertFalse(element(app, "booru.setupAddress").exists)
        XCTAssertTrue(element(app, "booru.post.101").waitForExistence(timeout: 10))
    }

    func testSkippedOnboardingAutoDetectsDocumentCatalogFromTheInitialAddressForm() {
        let app = launch(extra: ["--onboarding-test"])
        finishOnboarding(app)
        XCTAssertTrue(element(app, "booru.setupAddress").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "website.modeGuide").exists)
        element(app, "booru.setupAddress").tap()
        let address = element(app, "booru.serverURL")
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        address.tap(); address.typeText("https://catalog.example")
        XCTAssertTrue(waitForDetectedMode(app, "Comics Mode"))
        element(app, "booru.serverSave").tap()
        assertMode(app, "manga")
        app.tabBars.buttons["Explore"].tap()
        XCTAssertTrue(element(app, "content.search").waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "comics.connectionCard").exists)
    }

    func testBothModesShareTheConnectionScreenAndBothImportOptions() {
        let app = launch(extra: ["--comics-setup-test", "--no-sites-test"])
        let boxes = element(app, "booru.setupImport")
        let other = reveal(app, "website.importMangaViewer")
        XCTAssertLessThan(boxes.frame.minY, other.frame.minY)
        other.tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        selectMode(app, "manga")
        XCTAssertTrue(app.staticTexts["Connect a Website"].waitForExistence(timeout: 5))
        let comicsImport = reveal(app, "comics.importMangaViewer")
        XCTAssertLessThan(element(app, "booru.setupImport").frame.minY, comicsImport.frame.minY)
        comicsImport.tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        let connect = element(app, "comics.enterAddress")
        for _ in 0..<5 where !connect.isHittable { app.swipeDown() }
        connect.tap()
        let address = element(app, "booru.serverURL")
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        address.tap(); address.typeText("sample.booru.org")
        element(app, "booru.serverSave").tap()
        assertMode(app, "booru")
        app.tabBars.buttons["Explore"].tap()
        XCTAssertTrue(element(app, "booru.post.101").waitForExistence(timeout: 10))
        capture(app, "Shared connection form selects image mode from comics")
    }

    func testFirstUseModeSwitchCyclesColorsAndStopsAfterUserSwitches() {
        let app = launch(extra: ["--onboarding-test", "--mode-hint-test"])
        finishOnboarding(app)
        let control = element(app, "app.mode")
        XCTAssertTrue(control.waitForExistence(timeout: 5))
        var initial = (count: 0, color: [0, 0, 0])
        let brightCue = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let sample = self.switchAccent(control)
            if sample.count > 100 { initial = sample; return true }
            return false
        }, object: control)
        XCTAssertEqual(XCTWaiter.wait(for: [brightCue], timeout: 5), .completed)
        XCTAssertGreaterThan(initial.count, 100)
        if !UIAccessibility.isReduceMotionEnabled {
            let changesColor = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                let current = self.switchAccent(control)
                return current.count > 100 && zip(initial.color, current.color).reduce(0) { $0 + abs($1.0 - $1.1) } > 40
            }, object: control)
            XCTAssertEqual(XCTWaiter.wait(for: [changesColor], timeout: 6), .completed)
        }
        capture(app, "First-use mode switch color cue")
        selectMode(app, currentMode(app) == "manga" ? "booru" : "manga")
        let cueReturns = expectation(for: NSPredicate { _, _ in self.switchAccent(control).count > initial.count / 2 }, evaluatedWith: control)
        cueReturns.isInverted = true
        waitForExpectations(timeout: 3)
        capture(app, "Mode cue stopped after first manual switch")
    }

    private func switchAccent(_ control: XCUIElement) -> (count: Int, color: [Int]) {
        guard let image = control.screenshot().image.cgImage else { return (0, [0, 0, 0]) }
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        var count = 0, color = [0, 0, 0]
        for offset in stride(from: 0, to: bytes.count, by: 4) {
            let rgb = (0..<3).map { Int(bytes[offset + $0]) }
            // The chosen mode's own icon is lit yellow (amber on light glass); it is not part of the cue.
            let lit = rgb[0] > rgb[2] + 80 && rgb[1] > rgb[2] + 50 && rgb[0] - rgb[1] < 75
            if !lit, rgb.max()! - rgb.min()! > 20, rgb.max()! > 100 {
                count += 1
                for channel in 0..<3 { color[channel] += rgb[channel] }
            }
        }
        return (count, color.map { $0 / max(1, count) })
    }

    func testOnboardingAutoDetectsDocumentCatalogAndKeepsItsModeAfterFinishing() {
        let app = launch(extra: ["--onboarding-test"])
        XCTAssertTrue(element(app, "website.modeGuide").waitForExistence(timeout: 5))
        element(app, "onboarding.addServer").tap()
        let address = element(app, "booru.serverURL")
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        address.tap(); address.typeText("catalog.example")
        XCTAssertTrue(waitForDetectedMode(app, "Comics Mode"))
        element(app, "booru.serverSave").tap()
        XCTAssertTrue(element(app, "onboarding.comicsConnected").waitForExistence(timeout: 5))
        finishOnboarding(app)
        assertMode(app, "manga")
        app.tabBars.buttons["Explore"].tap()
        XCTAssertTrue(element(app, "content.search").waitForExistence(timeout: 5))
        selectMode(app, "booru")
        XCTAssertTrue(element(app, "booru.setupAddress").waitForExistence(timeout: 5), "A comics website must not become an image server")
    }

    func testConnectionHelpForUnknownAndUnreachableWebsitesCanRetryWithoutEditingAddress() {
        let app = launch(extra: ["--onboarding-test"])
        XCTAssertFalse(element(app, "onboarding.chooseImport").exists)
        element(app, "onboarding.addServer").tap()
        let address = element(app, "booru.serverURL")
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "website.connectionHelp").exists)
        address.tap(); address.typeText("unknown.example")
        // A website of no known kind is not assumed to be anything: its mode is picked by hand.
        XCTAssertTrue(element(app, "website.unrecognized").waitForExistence(timeout: 15))
        let help = element(app, "website.connectionHelp")
        XCTAssertFalse(help.exists)
        XCTAssertFalse(element(app, "booru.serverSave").isEnabled)
        element(app, "website.mode").tap(); app.buttons["Comics"].tap()
        XCTAssertTrue(element(app, "website.type").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "booru.serverSave").isEnabled)
        app.buttons["Cancel"].tap()

        element(app, "onboarding.addServer").tap()
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        address.tap(); address.typeText("retry.example")
        XCTAssertTrue(help.waitForExistence(timeout: 5))
        XCTAssertTrue(help.label.contains("VPN or HTTPS bypass"))
        // Nothing is assumed about a website that never answered; Try Again looks once more.
        XCTAssertFalse(element(app, "booru.serverSave").isEnabled)
        capture(app, "First connection network guidance")
        reveal(app, "website.retryDetection").tap()
        XCTAssertTrue(waitForDetectedMode(app, "Comics Mode"))
        XCTAssertTrue(help.waitForNonExistence(timeout: 5))
        XCTAssertTrue(element(app, "booru.serverSave").isEnabled)
        app.buttons["Cancel"].tap()
        element(app, "onboarding.continue").tap()
        XCTAssertTrue(element(app, "onboarding.appImport").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "onboarding.websiteImport").exists)
    }

    func testChangingTheAddressRejectsAStaleComicsDetection() {
        let app = launch(extra: ["--onboarding-test"])
        element(app, "onboarding.addServer").tap()
        let address = element(app, "booru.serverURL")
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        address.tap(); address.typeText("delayed.example")
        XCTAssertTrue(element(app, "website.detecting").waitForExistence(timeout: 5))
        address.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "delayed.example".count) + "sample.booru.org")
        XCTAssertTrue(waitForDetectedMode(app, "Image Mode"))
        let mode = element(app, "website.mode")
        let stale = expectation(for: NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", "Comics", "Comics"), evaluatedWith: mode)
        stale.isInverted = true
        waitForExpectations(timeout: 2.5)
        XCTAssertTrue(waitForDetectedMode(app, "Image Mode"))
        element(app, "booru.serverSave").tap()
        finishOnboarding(app)
        assertMode(app, "booru")
    }

    func testImageModeDetectsComicsAddressAndSwitchesModes() {
        let app = launch(extra: ["--comics-setup-test"])
        assertMode(app, "booru")
        app.tabBars.buttons["Settings"].tap()
        element(app, "booru.serversLink").tap()
        element(app, "booru.addServer").tap()
        let address = element(app, "booru.serverURL")
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        address.tap(); address.typeText("https://indexed.example/")
        XCTAssertTrue(waitForDetectedMode(app, "Comics Mode"))
        XCTAssertFalse(element(app, "booru.serverOptions").exists)
        element(app, "booru.serverSave").tap()
        assertMode(app, "manga")
        app.tabBars.buttons["Explore"].tap()
        XCTAssertTrue(element(app, "content.search").waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "comics.connectionCard").exists)
        selectMode(app, "booru")
        app.tabBars.buttons["Settings"].tap()
        if !element(app, "booru.addServer").exists { element(app, "booru.serversLink").tap() }
        XCTAssertTrue(element(app, "booru.addServer").waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["indexed.example"].exists, "A comics connection must not become an image server")
    }

    func testRapidModeSwitchingKeepsTheDisplayedLibraryAndThumbInSync() {
        let app = launch()
        let control = element(app, "app.mode")
        for round in 0..<6 {
            // Bursts of taps on alternating sides walk the row back and forth across every mode.
            let side = control.coordinate(withNormalizedOffset: CGVector(dx: round.isMultiple(of: 2) ? 1.0 / 6 : 5.0 / 6, dy: 0.5))
            side.doubleTap(); side.doubleTap()
            let mode = control.value as? String ?? ""
            XCTAssertTrue(modeOrder.contains { modeTitles($0).contains(mode) })
            XCTAssertTrue(app.tabBars.buttons["Tags"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.tabBars.buttons["Settings"].exists, "Every mode calls the last tab Settings")
        }
        selectMode(app, "manga")
        app.tabBars.buttons["Explore"].tap()
        XCTAssertTrue(element(app, "content.search").waitForExistence(timeout: 10))
        capture(app, "Stable mode after rapid alternating taps")
        selectMode(app, "booru")
        XCTAssertTrue(element(app, "booru.post.101").waitForExistence(timeout: 10))
    }

    func testModeSwitchSlidesBetweenLibraries() {
        let app = launch()
        let mode = element(app, "app.mode")
        mode.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.05,
            thenDragTo: mode.coordinate(withNormalizedOffset: CGVector(dx: 1.0 / 6, dy: 0.5)))
        XCTAssertTrue(app.tabBars.buttons["Settings"].waitForExistence(timeout: 5))
        mode.coordinate(withNormalizedOffset: CGVector(dx: 1.0 / 6, dy: 0.5)).press(forDuration: 0.05,
            thenDragTo: mode.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
        XCTAssertTrue(app.tabBars.buttons["Settings"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.tabBars.buttons.element(boundBy: 0).label, "Saved")
    }

    func testSearchWithoutRatingSelectorAndBrowserFallbackSettings() {
        let app = launch()
        XCTAssertFalse(element(app, "booru.rating").exists)
        app.tabBars.buttons["Settings"].tap()
        let browserToggle = app.settingsRow("booru.browserToggle")
        browserToggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(browserToggle.value as? String, "1")
        app.tabBars.buttons["Explore"].tap()
        XCTAssertTrue(element(app, "booru.nativeGrid").waitForExistence(timeout: 10))
        XCTAssertTrue(app.webViews.staticTexts["Validation browser is ready."].waitForExistence(timeout: 10))
        capture(app, "Booru embedded browser fallback")
        app.tabBars.buttons["Saved"].tap(); app.tabBars.buttons["Explore"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Validation browser is ready."].waitForExistence(timeout: 10))
        element(app, "booru.nativeGrid").tap()
        XCTAssertTrue(element(app, "booru.post.101").waitForExistence(timeout: 5))
    }

    func testLiveLegacyGalleryWithoutGeneratedFilters() throws {
        guard ProcessInfo.processInfo.environment["TEGNAL_BOORU_LIVE_TESTS"] == "1",
              let address = ProcessInfo.processInfo.environment["TEGNAL_LEGACY_SERVERS"]?.split(separator: ",").first,
              address.hasPrefix("https://") else { throw XCTSkip("Opt-in legacy server required") }
        let app = XCUIApplication()
        app.launchArguments = ["--booru-live-ui-test", "--booru-legacy-address", String(address), "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch(); app.tabBars.buttons["Settings"].tap()
        openServerSettings(app)
        reveal(app, "booru.validate").tap()
        XCTAssertTrue(element(app, "booru.validationWeb").waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 8)
        element(app, "booru.validationDone").tap(); closeServerSettings(app); app.tabBars.buttons["Explore"].tap()
        XCTAssertFalse(element(app, "booru.rating").exists)
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'booru.post.'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 40), "Legacy public gallery should load without a rating condition")
        card.tap()
        expectation(for: NSPredicate(format: "label == 'ready'"), evaluatedWith: element(app, "booru.mediaStatus"))
        waitForExpectations(timeout: 35)
    }

    func testLiveGelbooruPublicGalleryAfterValidation() throws {
        guard ProcessInfo.processInfo.environment["TEGNAL_BOORU_LIVE_TESTS"] == "1" else { throw XCTSkip("Opt-in network UI test") }
        let app = XCUIApplication()
        app.launchArguments = ["--booru-live-ui-test", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch(); app.tabBars.buttons["Explore"].tap()
        element(app, "booru.server").tap(); app.buttons["Gelbooru"].tap(); app.buttons["Safebooru"].tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)).tap()
        let search = element(app, "booru.search")
        search.tap(); search.typeText("landscape rating:general"); app.keyboards.buttons["Search"].tap()
        app.tabBars.buttons["Settings"].tap()
        openServerSettings(app, id: "gelbooru")
        reveal(app, "booru.validate").tap()
        XCTAssertTrue(element(app, "booru.validationWeb").waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 8)
        XCTAssertFalse(app.staticTexts["Unable to Load"].exists, "The visible validation page itself must connect")
        element(app, "booru.validationDone").tap(); closeServerSettings(app); app.tabBars.buttons["Explore"].tap()
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'booru.post.'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 40), "Public Gelbooru gallery must load without an API key")
        card.tap()
        expectation(for: NSPredicate(format: "label == 'ready'"), evaluatedWith: element(app, "booru.mediaStatus"))
        waitForExpectations(timeout: 35)
        capture(app, "Gelbooru live landscape viewer")
    }

    func testLiveReportedGelbooruPostAfterValidation() throws {
        guard ProcessInfo.processInfo.environment["TEGNAL_BOORU_LIVE_TESTS"] == "1" else { throw XCTSkip("Opt-in network UI test") }
        let app = XCUIApplication()
        app.launchArguments = ["--booru-live-ui-test", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch(); app.tabBars.buttons["Explore"].tap()
        element(app, "booru.server").tap(); app.buttons["Gelbooru"].tap(); app.buttons["Safebooru"].tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)).tap()
        let search = element(app, "booru.search")
        search.tap(); search.typeText("id:15029425"); app.keyboards.buttons["Search"].tap()
        app.tabBars.buttons["Settings"].tap()
        openServerSettings(app, id: "gelbooru")
        reveal(app, "booru.validate").tap()
        XCTAssertTrue(element(app, "booru.validationWeb").waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 8)
        XCTAssertFalse(app.staticTexts["Unable to Load"].exists, "The visible validation page itself must connect")
        element(app, "booru.validationDone").tap(); closeServerSettings(app); app.tabBars.buttons["Explore"].tap()
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'booru.post.'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 40), "Public Gelbooru gallery must load without an API key")
        XCTAssertTrue(element(app, "booru.post.15029425").exists)
        element(app, "booru.post.15029425").tap()
        let status = element(app, "booru.mediaStatus")
        expectation(for: NSPredicate(format: "value != 'unresolved'"), evaluatedWith: status)
        waitForExpectations(timeout: 45)
        let attachment = XCTAttachment(string: status.value as? String ?? "No original URL")
        attachment.name = "Resolved reported media URL"; attachment.lifetime = .keepAlways; add(attachment)
        expectation(for: NSPredicate(format: "label == 'ready' OR label == 'playing'"), evaluatedWith: status)
        waitForExpectations(timeout: 45)
        Thread.sleep(forTimeInterval: 5)
        XCTAssertTrue(["ready", "playing"].contains(status.label), "Original media must remain loaded after resolution")
        capture(app, "Gelbooru reported post 15029425 viewer")
    }

    func testPopularSortAndDanbooruAccountGuidance() {
        let app = launch(extra: ["--booru-tag-limit-test"])
        XCTAssertEqual(app.tabBars.buttons.element(boundBy: 0).label, "Saved")
        XCTAssertEqual(app.tabBars.buttons.element(boundBy: 1).label, "Explore")
        element(app, "booru.sort").tap()
        XCTAssertTrue(app.buttons["Popular · Favorites"].exists)
        XCTAssertTrue(app.buttons["Popular · Trending"].exists)
        app.buttons["Popular · Score"].tap()
        XCTAssertTrue(element(app, "booru.sort").label.contains("Popular"))
        let search = element(app, "booru.search")
        search.tap(); search.typeText("scenery mountain\n")
        let account = element(app, "booru.accountSettings")
        XCTAssertTrue(account.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Gelbooru does not have this two-tag limit.")).firstMatch.exists)
        capture(app, "Danbooru tag limit account guidance")
        account.tap()
        XCTAssertTrue(app.secureTextFields["API Key"].waitForExistence(timeout: 5))
    }

    func testLanguageSettingsAndOnboardingReplay() {
        let app = launch()
        app.tabBars.buttons["Settings"].tap()
        app.settingsRow("settings.translationLanguage").tap()
        XCTAssertTrue(element(app, "translation.language.system").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "translation.language.system").isSelected)
        reveal(app, "translation.language.en").tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.settingsRow("settings.appLanguage").tap()
        app.buttons["한국어"].tap()
        XCTAssertTrue(app.tabBars.buttons["저장"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.tabBars.buttons.element(boundBy: 2).label, "태그")
        // Image Mode's last tab is Settings (설정), not More, since 6d50549.
        app.tabBars.buttons["설정"].tap()
        app.settingsRow("settings.translationLanguage").tap()
        XCTAssertTrue(reveal(app, "translation.language.en").isSelected)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.settingsRow("settings.onboarding").tap()
        XCTAssertTrue(element(app, "onboarding.addServer").waitForExistence(timeout: 5))
        capture(app, "Korean replay onboarding")
        // A settings replay remains dismissible without changing the user's library.
        app.buttons["완료"].tap()
        // Replay Onboarding is on the Help page since Settings has pages (7d91e67); the mode switch is on the top level.
        app.openSettingsTop()
        selectMode(app, "manga")
        app.tabBars.buttons["설정"].tap()
        app.settingsRow("settings.translationLanguage").tap()
        XCTAssertTrue(element(app, "translation.language.system").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "translation.language.system").isSelected)
    }

    func testExplicitTranslationLanguageUsesAppleTranslation() throws {
        let app = launch()
        app.tabBars.buttons["Settings"].tap()
        app.settingsRow("settings.translationLanguage").tap()
        reveal(app, "translation.language.en").tap()
        app.tabBars.buttons["Explore"].tap()
        let card = element(app, "booru.post.101")
        XCTAssertTrue(card.waitForExistence(timeout: 5)); card.tap()
        startStandardTranslation(app)
        let text = element(app, "reader.translation.text.0")
        // Apple may ask to download a language the first time this device uses it.
        if app.buttons["Continue"].waitForExistence(timeout: 3) { app.buttons["Continue"].tap() }
        guard text.waitForExistence(timeout: 45) else {
            #if targetEnvironment(simulator)
            // Apple Translation tells a simulator it is not supported on virtual devices.
            throw XCTSkip("Apple Translation cannot translate on a simulator")
            #else
            XCTFail("The page was not translated"); return
            #endif
        }
        XCTAssertTrue(text.label.lowercased().contains("weather") || text.label.lowercased().contains("day"))
        capture(app, "Explicit English translation")
        app.buttons["Off"].tap()
        XCTAssertTrue(element(app, "booru.media").waitForExistence(timeout: 5))
    }

    func testLiveDanbooruValidationBrowser() throws {
        guard ProcessInfo.processInfo.environment["TEGNAL_BOORU_LIVE_TESTS"] == "1" else { throw XCTSkip("Opt-in network UI test") }
        let app = XCUIApplication()
        app.launchArguments = ["--booru-live-ui-test", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        app.tabBars.buttons["Explore"].tap()
        XCTAssertTrue(element(app, "booru.server").waitForExistence(timeout: 10))
        element(app, "booru.server").tap(); app.buttons["Danbooru"].tap(); app.buttons["Safebooru"].tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)).tap()
        let search = element(app, "booru.search")
        search.tap(); search.typeText("rating:g landscape"); app.keyboards.buttons["Search"].tap()
        app.tabBars.buttons["Settings"].tap()
        openServerSettings(app, id: "danbooru")
        reveal(app, "booru.validate").tap()
        XCTAssertTrue(element(app, "booru.validationWeb").waitForExistence(timeout: 10))
        let error = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@ OR label BEGINSWITH %@", "Unable to connect securely.", "The server interrupted the connection.")).firstMatch
        if error.waitForExistence(timeout: 8) {
            throw XCTSkip("The live validation page could not connect on this device network")
        }
        element(app, "booru.validationDone").tap()
        closeServerSettings(app)
        app.tabBars.buttons["Explore"].tap()
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'booru.post.'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 35), "Explore must load through the retained validation browser")
        app.buttons["Clear Search"].tap()
        let ratingQuery = element(app, "booru.search")
        ratingQuery.tap(); ratingQuery.typeText("rating:general"); app.keyboards.buttons["Search"].tap()
        element(app, "booru.sort").tap(); app.buttons["Popular · Score"].tap()
        XCTAssertTrue(card.waitForExistence(timeout: 40), "Danbooru score sorting must recover from server timeouts")
        capture(app, "Danbooru score exploration after browser validation")
    }

    func testLiveDanbooruPoolsAfterValidation() throws {
        guard ProcessInfo.processInfo.environment["TEGNAL_BOORU_LIVE_TESTS"] == "1" else { throw XCTSkip("Opt-in network UI test") }
        let app = XCUIApplication()
        app.launchArguments = ["--booru-live-ui-test", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch(); app.tabBars.buttons["Explore"].tap()
        element(app, "booru.server").tap(); app.buttons["Danbooru"].tap(); app.buttons["Safebooru"].tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)).tap()
        app.tabBars.buttons["Settings"].tap()
        openServerSettings(app, id: "danbooru")
        reveal(app, "booru.validate").tap()
        XCTAssertTrue(element(app, "booru.validationWeb").waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 8)
        element(app, "booru.validationDone").tap()
        closeServerSettings(app)
        for _ in 0..<6 {
            if element(app, "booru.poolsLink").isHittable { break }
            app.swipeDown()
        }
        element(app, "booru.poolsLink").tap()
        let pool = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'booru.pool.'")).firstMatch
        XCTAssertTrue(pool.waitForExistence(timeout: 90), "Pool summaries must load in the validated browser")
        capture(app, "Danbooru live pool list after validation")
    }

    func testLiveSafebooruImageAndZoom() throws {
        guard ProcessInfo.processInfo.environment["TEGNAL_BOORU_LIVE_TESTS"] == "1" else { throw XCTSkip("Opt-in network UI test") }
        let app = XCUIApplication()
        app.launchArguments = ["--booru-live-ui-test", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        app.tabBars.buttons["Explore"].tap()
        let search = element(app, "booru.search")
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap(); search.typeText("landscape"); app.keyboards.buttons["Search"].tap()
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'booru.post.'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 30))
        capture(app, "Safebooru live landscape search")
        card.tap()
        let status = element(app, "booru.mediaStatus")
        expectation(for: NSPredicate(format: "label == 'ready'"), evaluatedWith: status)
        waitForExpectations(timeout: 30)
        let media = element(app, "booru.media")
        media.pinch(withScale: 2, velocity: 1)
        expectation(for: NSPredicate(format: "label ENDSWITH %@", ":zoomed"), evaluatedWith: element(app, "booru.viewerState")); waitForExpectations(timeout: 5)
        capture(app, "Safebooru live image zoom")
        XCTAssertFalse(app.staticTexts["Unable to Load"].exists)
    }
}
