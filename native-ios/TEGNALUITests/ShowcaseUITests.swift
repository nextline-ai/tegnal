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
        let scenes: [Scene]
    }

    func testShowcase() throws {
        let path = ProcessInfo.processInfo.environment["SHOWCASE_PLAN"]
        try XCTSkipUnless(path != nil, "Run by the showcase capture script only")
        let plan = try JSONDecoder().decode(Plan.self, from: Data(contentsOf: URL(fileURLWithPath: path!)))
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        var failed: [String] = []
        for scene in plan.scenes {
            let app = XCUIApplication()
            let locale = ["ko": "ko_KR", "ja": "ja_JP"][plan.language] ?? "en_US"
            app.launchArguments = scene.args + ["--showcase=\(scene.id)", "--showcase-language=\(plan.language)", "--showcase-theme=\(plan.theme)",
                                                "-AppleLanguages", "(\(plan.language))", "-AppleLocale", locale]
                + (plan.assets.map { ["--showcase-assets=\($0)"] } ?? [])
            app.launch()
            let steps = Steps(app: app, language: plan.language)
            if steps.run(scene.id) { shot(app, scene.id) } else { failed.append(scene.id); shot(app, "failed-" + scene.id) }
            app.terminate()
        }
        XCTAssertTrue(failed.isEmpty, "Scenes that did not reach their screen: \(failed)")
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        // An open iPhone Duo lights its large inner screen while `main` stays the dark outer one: take the largest screen.
        let shots = XCUIScreen.screens.map { $0.screenshot() }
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

    private static let words: [String: [String: String]] = [
        "Explore": ["ko": "탐색", "ja": "探索"], "Saved": ["ko": "저장", "ja": "保存"],
        "Tags": ["ko": "태그", "ja": "タグ"], "More": ["ko": "더보기", "ja": "その他"],
    ]
    private func word(_ english: String) -> String { Self.words[english]?[language] ?? english }
    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func wait(_ id: String, _ timeout: TimeInterval = 10) -> Bool { element(id).waitForExistence(timeout: timeout) }
    private func settle(_ seconds: TimeInterval = 1) { Thread.sleep(forTimeInterval: seconds) }
    private func tab(_ english: String) -> Bool {
        let name = word(english)
        let tab = app.tabBars.buttons[name]
        let button = tab.waitForExistence(timeout: 5) ? tab : app.buttons.matching(NSPredicate(format: "label == %@", name)).allElementsBoundByIndex.first(where: \.isHittable)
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
            // Past the cover to the first page: an edge tap turns it (left for right-to-left works, right for the rest).
            // A wide screen (iPad on its side, an open iPhone Duo) shows two pages at once, the cover with page 1, so this
            // looks at every page on screen and turns until the cover is no longer one of them.
            let images = app.images.matching(identifier: "reader.image")
            func visible() -> [XCUIElement] {  // the pages on screen; the pager keeps its neighbours loaded off to the side
                images.allElementsBoundByIndex.filter { $0.exists && $0.frame.intersection(app.frame).width > 50 }.sorted { $0.frame.minX < $1.frame.minX }
            }
            func showing() -> Set<String> { Set(visible().map(\.label)) }
            let cover = showing()
            // Taps land on the outer edge of the rightmost, then the leftmost page on screen, by the page's own frame: on an
            // open iPhone Duo a tap placed by the app's normalized frame did not reach the viewer.
            for right in [true, false] where showing() == cover {
                guard let page = right ? visible().last : visible().first else { break }
                page.coordinate(withNormalizedOffset: CGVector(dx: right ? 0.92 : 0.08, dy: 0.5)).tap(); settle(1.5)
            }
            guard !showing().isEmpty, showing().isDisjoint(with: cover) else { return false }
            if element("reader.menu.close").exists, element("reader.menu.close").isHittable { element("reader.menu.close").tap() }
            settle(1); return true
        case "video-feed":
            guard tab("Explore"), wait("video.card.showcase-v08", 20) else { return false }
            settle(3); return true
        case "video-player":
            guard tab("Explore"), wait("video.card.showcase-v08", 20) else { return false }
            element("video.card.showcase-v08").tap()
            guard wait("video.player", 10) else { return false }
            settle(4); return true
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
