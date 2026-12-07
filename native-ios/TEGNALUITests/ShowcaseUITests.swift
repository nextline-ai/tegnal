import XCTest

/// Showcase capture (`native-ios/scripts/showcase/capture.py`): takes each scene of a plan in one language and theme.
/// Skipped unless the capture script hands it a plan, so the UI test plan never runs it.
///
/// The plan is a JSON file on the Mac named by `SHOWCASE_PLAN` (`TEST_RUNNER_SHOWCASE_PLAN` for xcodebuild):
/// `{"language": "ko", "theme": "dark", "assets": "/abs/folder", "scenes": [{"id": "image-explore", "args": ["--booru-ui-test"]}]}`.
/// Each scene's screenshot is attached under its id; the script exports and names them.
final class ShowcaseUITests: XCTestCase {
    private struct Plan: Decodable {
        struct Scene: Decodable { let id: String; let args: [String] }
        let language: String
        let theme: String
        let assets: String?
        /// An iPhone Duo's hinge: "open" lights the large inner screen, "closed" the outer one.
        let posture: String?
        /// "landscape" turns the device on its side for layout reviews; portrait otherwise.
        let orientation: String?
        let scenes: [Scene]
    }

    func testShowcase() throws {
        let path = ProcessInfo.processInfo.environment["SHOWCASE_PLAN"]
        try XCTSkipUnless(path != nil, "Run by the showcase capture script only")
        let plan = try JSONDecoder().decode(Plan.self, from: Data(contentsOf: URL(fileURLWithPath: path!)))
        continueAfterFailure = true
        XCUIDevice.shared.orientation = plan.orientation == "landscape" ? .landscapeLeft : .portrait
        var failed: [String] = []
        for scene in plan.scenes {
            let app = XCUIApplication()
            let locale = ["ko": "ko_KR", "ja": "ja_JP"][plan.language] ?? "en_US"
            app.launchArguments = scene.args + ["--showcase=\(scene.id)", "--showcase-language=\(plan.language)", "--showcase-theme=\(plan.theme)",
                                                "-AppleLanguages", "(\(plan.language))", "-AppleLocale", locale]
                + (plan.assets.map { ["--showcase-assets=\($0)"] } ?? [])
            app.launch()
            // Scenes recorded as video note when their part of the screen recording starts and ends (capture.py cuts it).
            let marks = URL(fileURLWithPath: path! + ".marks")
            let steps = Steps(app: app, language: plan.language) { name in
                let line = "\(scene.id) \(name) \(Date().timeIntervalSince1970)\n"
                if let handle = try? FileHandle(forWritingTo: marks) { handle.seekToEndOfFile(); handle.write(Data(line.utf8)); try? handle.close() }
                else { try? Data(line.utf8).write(to: marks) }
            }
            let inner = plan.posture == "open"
            if steps.run(scene.id) { shot(app, scene.id, inner: inner) } else { failed.append(scene.id); shot(app, "failed-" + scene.id, inner: inner) }
            app.terminate()
        }
        XCTAssertTrue(failed.isEmpty, "Scenes that did not reach their screen: \(failed)")
    }

    private func shot(_ app: XCUIApplication, _ name: String, inner: Bool) {
        // An open iPhone Duo lights its large inner screen while `main` stays the dark outer one: take the largest screen.
        // Closed, the inner screen is the dark one, so `main` it is.
        let shots = inner ? XCUIScreen.screens.map { $0.screenshot() } : []
        let screenshot = shots.max { $0.image.size.width * $0.image.size.height < $1.image.size.width * $1.image.size.height } ?? XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "showcase:" + name; attachment.lifetime = .keepAlways; add(attachment)
        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = "hierarchy:" + name; hierarchy.lifetime = .keepAlways; add(hierarchy)
    }
}

/// How to reach each scene's screen. A scene returns false when its screen did not come up; the capture goes on with the next.
private struct Steps {
    let app: XCUIApplication
    let language: String
    /// Notes a moment of a recorded scene: "start" and "end" bound the video capture.py keeps.
    let mark: (String) -> Void

    private static let words: [String: [String: String]] = [
        "Explore": ["ko": "탐색", "ja": "探索"], "Saved": ["ko": "저장", "ja": "保存"],
        "Tags": ["ko": "태그", "ja": "タグ"], "More": ["ko": "더보기", "ja": "その他"],
        "Settings": ["ko": "설정", "ja": "設定"], "Chats": ["ko": "채팅", "ja": "チャット"],
    ]
    private func word(_ english: String) -> String { Self.words[english]?[language] ?? english }
    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func wait(_ id: String, _ timeout: TimeInterval = 10) -> Bool { element(id).waitForExistence(timeout: timeout) }
    private func settle(_ seconds: TimeInterval = 1) { Thread.sleep(forTimeInterval: seconds) }
    /// The comics reader's pages on screen, left to right; the pager keeps its neighbours loaded off to the side.
    private func visiblePages() -> [XCUIElement] {
        app.images.matching(identifier: "reader.image").allElementsBoundByIndex
            .filter { $0.exists && $0.frame.intersection(app.frame).width > 50 }.sorted { $0.frame.minX < $1.frame.minX }
    }
    /// Turns the comics reader one page (or spread) on: an edge tap, left for right-to-left works, right for the rest.
    /// A wide screen (iPad on its side, an open iPhone Duo) shows two pages at once, so this looks at every page on screen
    /// and turns until none of them is still there. Taps land on the outer edge of the rightmost, then the leftmost page,
    /// by the page's own frame: on an open iPhone Duo a tap placed by the app's normalized frame did not reach the viewer.
    private func turnPage() -> Bool {
        func showing() -> Set<String> { Set(visiblePages().map(\.label)) }
        let before = showing()
        for right in [true, false] where showing() == before {
            guard let page = right ? visiblePages().last : visiblePages().first else { break }
            // Near the screen's edge, placed from the page's own frame: a page shown alone (a cover on a wide screen) sits in
            // the middle, where its own edge is the menu's zone rather than the page turn's.
            let x = right ? app.frame.maxX - 30 : app.frame.minX + 30
            page.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: x - page.frame.minX, dy: 0)).tap(); settle(1.5)
        }
        return !showing().isEmpty && showing().isDisjoint(with: before)
    }
    /// Waits (as long as the simulator's recognizer takes) until a translated line shows on the page.
    private func translated(_ text: String) -> Bool {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'reader.translation.text.' AND label == %@", text))
            .firstMatch.waitForExistence(timeout: 60)
    }
    /// Opens the comics reader's menu with a tap in the middle of the page.
    private func menu() {
        // Two pages side by side: just inside the right one, which is still the middle of the spread (not the gap).
        let pages = visiblePages()
        guard !element("reader.translate").exists, let page = pages.count > 1 ? pages[1] : pages.first else { return }
        page.coordinate(withNormalizedOffset: CGVector(dx: pages.count > 1 ? 0.04 : 0.5, dy: 0.5)).tap()
    }
    private func tab(_ english: String) -> Bool {
        let name = word(english)
        let tab = app.tabBars.buttons[name]
        let label = NSPredicate(format: "label == %@", name)
        // A wide iPad window on its side shows the tabs as a sidebar, whose rows are cells rather than buttons.
        let button = tab.waitForExistence(timeout: 5) ? tab : app.buttons.matching(label).allElementsBoundByIndex.first(where: \.isHittable)
            ?? app.cells.matching(label).allElementsBoundByIndex.first(where: \.isHittable)
            ?? app.collectionViews.cells.containing(.staticText, identifier: name).allElementsBoundByIndex.first(where: \.isHittable)
        guard let button, button.exists else { return false }
        button.tap(); return true
    }
    /// Waits until the open image says it has drawn.
    private func imageReady() -> Bool {
        let status = element("booru.mediaStatus")
        guard status.waitForExistence(timeout: 10) else { return false }
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'ready'"), object: status)
        return XCTWaiter.wait(for: [ready], timeout: 10) == .completed
    }

    func run(_ scene: String) -> Bool {
        switch scene {
        case "home":
            settle(4); return true
        case "image-library":
            guard wait("booru.createFolder", 15) else { return false }
            settle(2); return true
        case "image-explore":
            guard wait("booru.createFolder", 15), tab("Explore"), wait("booru.post.1004") else { return false }
            settle(1.5); return true
        case "image-viewer":
            guard wait("booru.createFolder", 15), tab("Explore"), wait("booru.post.1004") else { return false }
            element("booru.post.1004").tap()
            guard imageReady() else { return false }
            settle(0.5); return true
        case "image-search":
            guard wait("booru.createFolder", 15), tab("Explore") else { return false }
            let search = app.textFields["booru.search"]
            guard search.waitForExistence(timeout: 5) else { return false }
            search.tap()
            guard wait("history.clear", 5) else { return false }
            settle(1); return true
        case "image-organize":
            guard wait("booru.createFolder", 15) else { return false }
            // The first folder the library shows.
            let folder = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'booru.folder.'")).firstMatch
            guard folder.waitForExistence(timeout: 5) else { return false }
            folder.tap()
            guard wait("booru.select", 5) else { return false }
            element("booru.select").tap()
            let posts = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'booru.post.'")).allElementsBoundByIndex
            for post in posts.prefix(3) where post.isHittable { post.tap() }
            settle(0.8); return true
        case "comics-feed":
            guard wait("content.gallery.990000001", 20) else { return false }
            settle(3); return true
        case "comics-reader":
            // 「しおかぜ喫茶の朝 1」, one page past its cover: the work's first page.
            guard wait("content.gallery.990000003", 20) else { return false }
            element("content.gallery.990000003").tap()
            if wait("content.read", 5) { element("content.read").tap() }
            guard wait("reader.image", 10) else { return false }
            settle(1.5)
            guard turnPage() else { return false }
            if element("reader.menu.close").exists, element("reader.menu.close").isHittable { element("reader.menu.close").tap() }
            settle(1); return true
        case "comics-detail":
            // The work information of 「しおかぜ喫茶の朝 1」, for layout reviews.
            guard wait("content.gallery.990000003", 20) else { return false }
            element("content.gallery.990000003").tap()
            guard wait("content.read", 10) else { return false }
            settle(3); return true
        case "comics-translation":
            // The whole of AI translation, recorded: the feed, the work, its first page, Translate, each step of the page
            // arriving (blocks found, lettering read and erased, Korean set in), then the next page. The last screen is the shot.
            guard wait("content.gallery.990000003", 20) else { return false }
            settle(2); mark("start"); settle(1.5)
            element("content.gallery.990000003").tap()
            guard wait("content.read", 10) else { return false }
            settle(2); element("content.read").tap()
            guard wait("reader.image", 10) else { return false }
            settle(0.6)
            // One page on screen: past the cover to page 1. Two (a wide screen): the cover and page 1 are already there.
            if visiblePages().count == 1 {
                guard turnPage() else { return false }
                settle(0.6)
            }
            menu()
            guard wait("reader.translate", 5) else { return false }
            settle(0.8)
            element("reader.translate").tap()
            guard translated("좋아, 오늘도 힘내자!") else { return false }
            settle(3)
            guard turnPage() else { return false }
            guard translated("어서 오세요!") else { return false }
            settle(3.5)
            mark("end")
            return true
        case "video-feed":
            guard tab("Explore"), wait("video.card.showcase-v08", 20) else { return false }
            settle(3); return true
        case "video-player":
            guard tab("Explore"), wait("video.card.showcase-v08", 20) else { return false }
            element("video.card.showcase-v08").tap()
            guard wait("video.player", 10) else { return false }
            settle(4); return true
        case "settings":
            guard wait("booru.createFolder", 15), tab("Settings"), wait("settings.category.browsing") else { return false }
            settle(2); return true
        case "chat-threads":
            guard wait("booru.createFolder", 15), tab("Settings"), wait("booru.chatLink") else { return false }
            element("booru.chatLink").tap()
            guard wait("chat.area", 10), tab("Chats") else { return false }
            settle(3); return true
        case "lab-deck":
            guard wait("lab.rate", 15) else { return false }
            settle(1.5); return true
        case "study-path":
            // The path's stops are what the scene shows; the dock's own identifier is not always exposed under a sheet.
            let stop = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'study.node.'")).firstMatch
            guard stop.waitForExistence(timeout: 15) else { return false }
            settle(1.5); return true
        default:
            XCTFail("No steps for scene \(scene)"); return false
        }
    }
}
