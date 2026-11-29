import XCTest
import SwiftUI
import CoreImage
@testable import TEGNAL

final class AppPresentationTests: XCTestCase {
    @MainActor func testMangaExitMovesTheWholeSavedAndRecommendationContainerAndDismissesOnce() async throws {
        let preferences = ReaderPreferences.defaults
        let previousHelp = preferences.object(forKey: "reader.helpHidden")
        preferences.set(true, forKey: "reader.helpHidden")
        defer { preferences.set(previousHelp, forKey: "reader.helpHidden") }
        let env = AppEnvironment.preview(), source = FixtureContentSource()
        let state = PresentationProbeState()
        var closed = 0
        let previous = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first(where: \.isKeyWindow)
        let window = try show(Color.green.ignoresSafeArea()
            .appFullScreenCover(isPresented: Binding(get: { state.cover }, set: { state.cover = $0 }), onDismiss: { state.dismissals += 1 }) {
                // Saved and Smart Recommendations both enter through this
                // navigation-wrapped root, unlike Explore's direct session.
                NativeContentView(initialUrl: MangaUrls.readerUrl(for: 900000001), source: source, savesProgress: false,
                                  willCloseManga: { _ in closed += 1 })
            }.environment(env).environment(env.booru))
        defer { window.rootViewController?.dismiss(animated: false); window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        state.cover = true
        try await wait { window.rootViewController?.presentedViewController?.view.window != nil }
        let modal = try XCTUnwrap(window.rootViewController?.presentedViewController)
        func exitGesture(in view: UIView) -> ExitGestureView? {
            if let view = view as? ExitGestureView { return view }
            return view.subviews.lazy.compactMap { exitGesture(in: $0) }.first
        }
        let gesture = try XCTUnwrap(exitGesture(in: modal.view))
        XCTAssertTrue(gesture.movesContainer)
        var responder: UIResponder? = gesture
        while responder != nil && !(responder is UIViewController) { responder = responder?.next }
        let owner = try XCTUnwrap(responder as? UIViewController)
        let surface = ReaderExitSurface.view(for: owner, movesContainer: gesture.movesContainer)
        XCTAssertTrue(surface === modal.view, "Do not leave the outer navigation container behind")
        let motion = ReaderExitMotion(); motion.begin(surface, snapshot: true); motion.update(distance: 180)
        defer { motion.restore() }
        assertGreenPresenter(in: window)
        motion.finish(distance: window.bounds.height) { ReaderInteractiveExit.complete { gesture.exit() } }
        try await wait { window.rootViewController?.presentedViewController == nil }
        XCTAssertEqual(closed, 1); XCTAssertEqual(state.dismissals, 1); XCTAssertFalse(state.cover)
    }

    @MainActor func testImageViewerDragExposesThePresentingScreenInsteadOfABlackBackdrop() async throws {
        let preferences = ReaderPreferences.booruDefaults, previousHelp = preferences.object(forKey: "reader.helpHidden")
        preferences.set(true, forKey: "reader.helpHidden"); defer { preferences.set(previousHelp, forKey: "reader.helpHidden") }
        let env = AppEnvironment.preview(), state = PresentationProbeState(), server = BooruServer.presets[0]
        env.mode = .booru; try env.booru.saveServer(server)
        var post = BooruFixtureSource.post(101, server: server)
        let png = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).pngData { context in
            UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        }
        let dataURL = URL(string: "data:image/png;base64," + png.base64EncodedString())!
        post.fileURL = dataURL; post.sampleURL = dataURL; post.previewURL = dataURL
        let previous = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first(where: \.isKeyWindow)
        let window = try show(Color.green.ignoresSafeArea()
            .appFullScreenCover(isPresented: Binding(get: { state.cover }, set: { state.cover = $0 })) {
                BooruPostView(post: post, posts: [post], server: server, source: BooruFixtureSource())
            }.environment(env).environment(env.booru))
        defer { window.rootViewController?.dismiss(animated: false); window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        state.cover = true
        try await wait { window.rootViewController?.presentedViewController?.view.window != nil }
        let controller = try XCTUnwrap(window.rootViewController?.presentedViewController)
        let surface = ReaderExitSurface.view(for: controller, movesContainer: true)
        let frame = surface.frame, safeArea = surface.safeAreaInsets
        let motion = ReaderExitMotion()
        motion.begin(surface, snapshot: true)
        defer { motion.restore() }
        XCTAssertFalse(motion.surface === surface, "Move the compositor replica without changing the hosting layout")
        XCTAssertTrue(surface.isHidden)
        for distance: CGFloat in [40, 180, 120, 180] {
            motion.update(distance: distance)
            surface.layoutIfNeeded()
            XCTAssertEqual(surface.frame, frame, "Dragging must not resize the navigation/WebKit container")
            XCTAssertEqual(surface.safeAreaInsets, safeArea)
            XCTAssertEqual(motion.surface?.transform.ty, distance)
        }
        assertGreenPresenter(in: window)
        motion.restore()
        XCTAssertFalse(surface.isHidden)
        XCTAssertNil(motion.surface)
    }

    @MainActor private func assertGreenPresenter(in window: UIWindow, file: StaticString = #filePath, line: UInt = #line) {
        let screenshot = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        guard let image = screenshot.cgImage else { return XCTFail("Missing rendered image", file: file, line: line) }
        let scale = CGFloat(image.width) / window.bounds.width
        let sample = CGRect(x: CGFloat(image.width) / 2, y: CGFloat(image.height) - 100 * scale, width: 1, height: 1)
        var pixel = [UInt8](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { bytes in
            CIContext().render(CIImage(cgImage: image), toBitmap: bytes.baseAddress!, rowBytes: 4, bounds: sample, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        }
        XCTAssertGreaterThan(Int(pixel[1]), Int(pixel[0]) + 30, "The exposed area must show the green presenting screen, not a black cover")
        XCTAssertGreaterThan(Int(pixel[1]), Int(pixel[2]) + 30)
    }

    @MainActor func testUnanimatedHideRemovesPrivacyCoverImmediately() {
        let manager = PrivacyCoverManager(), window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 640))
        window.rootViewController = UIViewController()
        manager.show(in: [window])
        XCTAssertTrue(window.subviews.contains { $0.accessibilityIdentifier == "privacy.cover" })
        var finished = false
        manager.hide(animated: false) { finished = true }
        XCTAssertTrue(finished)
        XCTAssertFalse(window.subviews.contains { $0.accessibilityIdentifier == "privacy.cover" })
    }

    @MainActor func testDetachedModalRootSuppliesModelsBeforeRenderingRealScreens() async throws {
        let env = AppEnvironment.preview()
        for screen in [AnyView(OnboardingView()), AnyView(WebsiteConnectionEditor(server: nil)), AnyView(DownloadsSheet(mode: .booru))] {
            let state = PresentationProbeState()
            // Deliberately no environment on the host. A newly created modal
            // must not need inherited values before evaluating its content.
            let root = AppPresentationRoot(environment: env, content: VStack {
                PresentationModelProbe(name: "detached", expected: env, state: state)
                screen
            })
            let window = try show(root)
            defer { window.isHidden = true; window.rootViewController = nil }
            try await wait { state.seen.contains("detached") }
            XCTAssertTrue(state.identitiesMatch)
        }
    }

    @MainActor func testModalBindingsDismissalAndNestedRootsKeepOriginalModels() async throws {
        let env = AppEnvironment.preview(), state = PresentationProbeState()
        let window = try show(PresentationHarness(state: state, expected: env).environment(env).environment(env.booru))
        defer { window.isHidden = true; window.rootViewController = nil }

        state.sheet = true
        try await wait { state.seen.contains("sheet") }
        state.nested = true
        try await wait { state.seen.contains("nested") }
        XCTAssertTrue(state.identitiesMatch)
        state.dismiss["nested"]?()
        try await wait { !state.nested && state.dismissals == 1 }
        XCTAssertTrue(state.sheet, "Dismissing a nested cover must leave its presenting sheet open")
        state.sheet = false
        try await wait { state.dismissals == 2 }

        state.sheetItem = .init(id: "sheet-item")
        try await wait { state.seen.contains("sheet-item") }
        state.dismiss["sheet-item"]?()
        try await wait { state.sheetItem == nil && state.dismissals == 3 }

        env.mode = .manga
        state.cover = true
        try await wait { state.seen.contains("cover") }
        state.dismiss["cover"]?()
        try await wait { !state.cover && state.dismissals == 4 }

        state.coverItem = .init(id: "cover-item")
        try await wait { state.seen.contains("cover-item") }
        state.dismiss["cover-item"]?()
        try await wait { state.coverItem == nil && state.dismissals == 5 }
        XCTAssertTrue(state.identitiesMatch)
        XCTAssertEqual(state.seen, ["sheet", "nested", "sheet-item", "cover", "cover-item"])
    }

    @MainActor private func show<Content: View>(_ content: Content) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: content)
        window.makeKeyAndVisible()
        window.rootViewController?.view.layoutIfNeeded()
        return window
    }

    @MainActor private func wait(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition(), "Presentation did not reach the expected state", file: file, line: line)
        // onAppear precedes UIKit's presentation animation completion. A
        // dismiss during that transition can be ignored by the system.
        try await Task.sleep(for: .milliseconds(800))
    }
}

@MainActor @Observable private final class PresentationProbeState {
    struct Item: Identifiable { let id: String }
    var sheet = false
    var nested = false
    var cover = false
    var sheetItem: Item?
    var coverItem: Item?
    var seen: Set<String> = []
    var identitiesMatch = true
    var dismissals = 0
    @ObservationIgnored var dismiss: [String: () -> Void] = [:]
}

private struct PresentationModelProbe: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(BooruStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let name: String
    let expected: AppEnvironment
    let state: PresentationProbeState
    var body: some View {
        // Read both required environment values during body evaluation, the
        // stage that trapped in the external tester's build 16 crash.
        let sameModels = environment === expected && store === expected.booru
        Text(name).frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear {
                state.identitiesMatch = state.identitiesMatch && sameModels
                state.seen.insert(name)
                state.dismiss[name] = { dismiss() }
            }
    }
}

private struct PresentationHarness: View {
    @Bindable var state: PresentationProbeState
    let expected: AppEnvironment
    var body: some View {
        Color.clear
            .appSheet(isPresented: $state.sheet, onDismiss: { state.dismissals += 1 }) {
                probe("sheet")
                    .appFullScreenCover(isPresented: $state.nested, onDismiss: { state.dismissals += 1 }) { probe("nested") }
            }
            .appSheet(item: $state.sheetItem, onDismiss: { state.dismissals += 1 }) { probe($0.id) }
            .appFullScreenCover(isPresented: $state.cover, onDismiss: { state.dismissals += 1 }) { probe("cover") }
            .appFullScreenCover(item: $state.coverItem, onDismiss: { state.dismissals += 1 }) { probe($0.id) }
    }
    private func probe(_ name: String) -> some View {
        PresentationModelProbe(name: name, expected: expected, state: state)
    }
}

/// The accessibility fixes that are logic: colours that must reach a contrast ratio, the way VoiceOver turns pages,
/// and the names read for folder colours.
final class AccessibilityTests: XCTestCase {
    func testContrastRatioMatchesTheWCAGFormula() {
        XCTAssertEqual(ContrastRatio.between("FFFFFF", "000000"), 21, accuracy: 0.01)
        XCTAssertEqual(ContrastRatio.between("FF8F00", "FFFFFF"), 2.29, accuracy: 0.01)
    }

    func testLearningModeWordsReachFourAndAHalfToOne() {
        // Grey words on the page, on cards and on the sunken track, in both appearances.
        for background in ["F6F4FF", "FFFFFF", "ECE8FB"] {
            XCTAssertGreaterThanOrEqual(ContrastRatio.between(StudyTheme.Hex.mutedLight, background), 4.5, background)
        }
        XCTAssertGreaterThanOrEqual(ContrastRatio.between(StudyTheme.Hex.mutedDark, "1F1C3D"), 4.5)
        // White on the primary purple, dark ink on each bright fill.
        XCTAssertGreaterThanOrEqual(ContrastRatio.between("FFFFFF", StudyTheme.Hex.primary), 4.5)
        for fill in StudyTheme.Hex.bright {
            XCTAssertGreaterThanOrEqual(ContrastRatio.between(StudyTheme.Hex.onBright, fill), 4.5, fill)
        }
        for text in [StudyTheme.Hex.goldTextLight, StudyTheme.Hex.goodTextLight, StudyTheme.Hex.badTextLight] {
            XCTAssertGreaterThanOrEqual(ContrastRatio.between(text, "FFFFFF"), 4.5, text)
            XCTAssertGreaterThanOrEqual(ContrastRatio.between(text, "F6F4FF"), 4.5, text)
        }
    }

    func testLabAndVideoWordsReachFourAndAHalfToOne() {
        for text in [LabPalette.Hex.passLight, LabPalette.Hex.failLight, LabPalette.Hex.gaugeLight] {
            XCTAssertGreaterThanOrEqual(ContrastRatio.between(text, "ECE9E2"), 4.5, text)
            XCTAssertGreaterThanOrEqual(ContrastRatio.between(text, "F2F2F2"), 4.5, text)
        }
        XCTAssertGreaterThanOrEqual(ContrastRatio.between(VideoStyle.accentTextHex.light, "FFFFFF"), 4.5)
        XCTAssertGreaterThanOrEqual(ContrastRatio.between(VideoStyle.accentTextHex.dark, "000000"), 4.5)
    }

    func testShopKindLabelsAreShadedUntilTheyRead() {
        for hex in LabShopStyle.kindColors.values {
            let light = ContrastRatio.readable(hex, on: LabShopStyle.surfaceLight, darker: true)
            let dark = ContrastRatio.readable(hex, on: LabShopStyle.surfaceDark, darker: false)
            XCTAssertGreaterThanOrEqual(ContrastRatio.between(light, LabShopStyle.surfaceLight), 4.5, hex)
            XCTAssertGreaterThanOrEqual(ContrastRatio.between(dark, LabShopStyle.surfaceDark), 4.5, hex)
        }
        // A colour that already reads is left as it is.
        XCTAssertEqual(ContrastRatio.readable("3A3A3C", on: "F2F2F2", darker: true), "3A3A3C")
    }

    func testThreeFingerSwipesTurnPagesTheWayThePagesRun() {
        typealias Paging = ReaderAccessiblePaging
        XCTAssertEqual(Paging.step(for: .left, vertical: false, rtl: false), 1)
        XCTAssertEqual(Paging.step(for: .right, vertical: false, rtl: false), -1)
        // Right to left, the next page lies to the left: a swipe right brings it in.
        XCTAssertEqual(Paging.step(for: .right, vertical: false, rtl: true), 1)
        XCTAssertEqual(Paging.step(for: .left, vertical: false, rtl: true), -1)
        XCTAssertEqual(Paging.step(for: .up, vertical: true, rtl: false), 1)
        XCTAssertEqual(Paging.step(for: .down, vertical: true, rtl: true), -1)
        XCTAssertNil(Paging.step(for: .up, vertical: false, rtl: false))
        XCTAssertNil(Paging.step(for: .left, vertical: true, rtl: false))
        XCTAssertEqual(Paging.step(for: .next, vertical: false, rtl: true), 1)
    }

    func testEveryFolderColourHasAName() {
        XCTAssertEqual(FolderPalette.names.count, FolderPalette.colors.count)
        for color in FolderPalette.colors { XCTAssertNotNil(FolderPalette.name(color)) }
        XCTAssertNil(FolderPalette.name(0xFF123456))
    }
}
