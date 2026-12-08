import XCTest
import SwiftUI
import GRDB
@testable import TEGNAL

final class GridLayoutTests: XCTestCase {
    @MainActor func testTagListRowsAndTagFit() {
        XCTAssertEqual(ArtworkGridGeometry.rows(width: 390, accessibility: false).count, 1)
        XCTAssertEqual(ArtworkGridGeometry.rows(width: 390, accessibility: false).cellWidth, 358)
        XCTAssertEqual(ArtworkGridGeometry.rows(width: 834, accessibility: false).count, 2)
        XCTAssertEqual(ArtworkGridGeometry.rows(width: 834, accessibility: true).count, 1)
        XCTAssertEqual(ComicsTagRow.shown(widths: [40, 40, 40], available: 100, spacing: 4, more: 30, lines: 2), 3)
        // The "+N" takes a place of its own.
        XCTAssertEqual(ComicsTagRow.shown(widths: [60, 60, 60, 60], available: 100, spacing: 4, more: 30, lines: 2), 2)
        XCTAssertEqual(ComicsTagRow.shown(widths: [300], available: 100, spacing: 4, more: 30, lines: 1), 1)
        let saved = Set([ComicsTagRow.key(2, "full color")])
        let chips = ComicsTagRow.chips(["female:long_hair", "tag:full_color", "artist:someone", "language:korean", "series:story"], saved: saved)
        XCTAssertEqual(chips.map(\.name), ["full color", "story", "long hair"])
        XCTAssertEqual(chips.map(\.saved), [true, false, false])
        XCTAssertEqual(chips[2].text, "long hair")
    }

    @MainActor func testOneComicsColumnIsTheTagListUnlessLegacy() throws {
        let suite = "single-column-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let database = try AppDatabase.inMemory(), store = try BooruStore()
        let env = AppEnvironment(database: database, browserPreferences: defaults, booru: store)
        env.mode = .manga
        XCTAssertFalse(env.mangaListsTags)
        env.gridColumns = 1
        XCTAssertTrue(env.mangaListsTags)
        XCTAssertEqual(env.thumbnailColumns(for: .manga), 0)
        env.mangaUsesLegacySingleColumn = true
        XCTAssertFalse(env.mangaListsTags)
        XCTAssertEqual(env.thumbnailColumns(for: .manga), 1)
        env.mangaListsTags = true
        XCTAssertFalse(env.mangaUsesLegacySingleColumn)
        env.gridColumns = 2
        XCTAssertFalse(env.mangaListsTags)
        XCTAssertFalse(env.showsMangaCategories)
        env.gridColumns = 1
        XCTAssertTrue(env.showsMangaCategories)
        env.showsMangaCategories = false
        XCTAssertFalse(env.showsMangaCategories)
        env.gridColumns = 0
        env.showsMangaCategories = true
        env.gridColumns = 1
        XCTAssertFalse(env.showsMangaCategories)
    }

    func testShortWorksOnlyTakeTheRowsTheyFill() {
        XCTAssertEqual(GalleryPreviewLayout.filledRows(total: 3, columns: 4, rows: 5), 1)
        XCTAssertEqual(GalleryPreviewLayout.filledRows(total: 9, columns: 4, rows: 5), 3)
        XCTAssertEqual(GalleryPreviewLayout.filledRows(total: 200, columns: 4, rows: 5), 5)
        XCTAssertEqual(GalleryPreviewLayout.filledRows(total: 0, columns: 4, rows: 5), 1)
    }

    @MainActor func testDiscordInvitationCadenceAndDismissalPersistAcrossSettingsAndRelaunch() throws {
        let suite = "discord-invitation-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let database = try AppDatabase.inMemory(), store = try BooruStore()
        func environment() -> AppEnvironment { AppEnvironment(database: database, browserPreferences: defaults, booru: store) }
        let now = Date(timeIntervalSince1970: 1_800_000_000), day: TimeInterval = 86400
        // Ignore the earlier implementation's display date, which could be consumed offscreen.
        defaults.set(now.addingTimeInterval(3 * day).timeIntervalSince1970, forKey: "discord.invitation.nextShow")
        let prepared = environment()
        prepared.presentDiscordInvitationIfDue(at: now)
        XCTAssertTrue(prepared.discordInvitationVisible)
        // Preparing a screen alone must not consume an unseen invitation.
        let env = environment()
        env.presentDiscordInvitationIfDue(at: now)
        XCTAssertTrue(env.discordInvitationVisible)
        env.recordDiscordInvitationDisplay(at: now)
        // Navigating between settings keeps the current invitation visible and its date unchanged.
        env.presentDiscordInvitationIfDue(at: now.addingTimeInterval(day))
        env.recordDiscordInvitationDisplay(at: now.addingTimeInterval(day))
        XCTAssertTrue(env.discordInvitationVisible)
        let beforeDue = environment()
        beforeDue.presentDiscordInvitationIfDue(at: now.addingTimeInterval(3 * day - 1))
        XCTAssertFalse(beforeDue.discordInvitationVisible)
        let relaunched = environment()
        relaunched.presentDiscordInvitationIfDue(at: now.addingTimeInterval(3 * day))
        XCTAssertTrue(relaunched.discordInvitationVisible)
        relaunched.recordDiscordInvitationDisplay(at: now.addingTimeInterval(3 * day))
        relaunched.dismissDiscordInvitation(at: now.addingTimeInterval(3 * day))
        XCTAssertFalse(relaunched.discordInvitationVisible)
        relaunched.presentDiscordInvitationIfDue(at: now.addingTimeInterval(4 * day))
        XCTAssertFalse(relaunched.discordInvitationVisible)
        let afterDismissal = environment()
        afterDismissal.presentDiscordInvitationIfDue(at: now.addingTimeInterval(10 * day - 1))
        XCTAssertFalse(afterDismissal.discordInvitationVisible)
        afterDismissal.presentDiscordInvitationIfDue(at: now.addingTimeInterval(10 * day))
        XCTAssertTrue(afterDismissal.discordInvitationVisible)
    }

    func testPreviewPaginationKeepsFiveRowsRegardlessOfColumnCountAndCoversEveryPage() {
        for columns in [1, 2, 6, 10] {
            let count = GalleryPreviewLayout.pageCount(total: 123, columns: columns, rows: 5)
            let ranges = (0..<count).map { GalleryPreviewLayout.pageRange($0, total: 123, columns: columns, rows: 5) }
            XCTAssertEqual(ranges.first?.count, columns * 5)
            XCTAssertTrue(ranges.allSatisfy { $0.count <= columns * 5 })
            XCTAssertEqual(ranges.flatMap(Array.init), Array(0..<123), "Changing columns must not skip or duplicate artwork pages")
            let geometry = ArtworkGridGeometry(width: 390, columns: columns, removesPadding: false, maximumColumns: 10)
            XCTAssertEqual(GalleryPreviewLayout.height(rows: 5, geometry: geometry),
                           geometry.cellWidth / 0.72 * 5 + geometry.spacing * 4 + geometry.margin * 2, accuracy: 0.001)
        }
        XCTAssertEqual(GalleryPreviewLayout.pageRange(1, total: 123, columns: 4, rows: 3), 12..<24)
        XCTAssertEqual(GalleryPreviewLayout.pageRange(99, total: 123, columns: 4, rows: 3), 123..<123)
    }

    @MainActor func testModeContainerConnectsOnlyTheSelectedTreeAndRetainsEachHost() async throws {
        let controller = RetainedModeController()
        let manga = AnyView(NavigationStack { Text("Comics") }), booru = AnyView(NavigationStack { Text("Images") })
        func show(_ mode: AppMode) async {
            controller.update(mode: mode, manga: manga, booru: booru)
            await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        }
        await show(.manga)
        let mangaHost = try XCTUnwrap(controller.children.first)
        await show(.booru)
        let booruHost = try XCTUnwrap(controller.children.first)
        XCTAssertNil(mangaHost.parent)
        XCTAssertNil(mangaHost.view.superview)
        for mode: AppMode in [.manga, .booru, .manga, .booru] {
            await show(mode)
            let expected = mode == .manga ? mangaHost : booruHost
            let inactive = mode == .manga ? booruHost : mangaHost
            XCTAssertEqual(controller.children.count, 1, "An inactive navigation tree must not keep owning the toolbar")
            XCTAssertTrue(controller.children.first === expected)
            XCTAssertTrue(expected.view.superview === controller.view)
            XCTAssertTrue(expected.view.isUserInteractionEnabled)
            XCTAssertFalse(expected.view.isHidden)
            XCTAssertNil(inactive.parent)
            XCTAssertNil(inactive.view.superview)
        }
        controller.update(mode: .manga, manga: manga, booru: booru)
        await show(.booru)
        XCTAssertTrue(controller.children.first === booruHost, "Queued updates must apply only the latest requested mode")
    }

    @MainActor func testModeSlideKeepsChromeFixedAndPanelsJoinedDuringReversal() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene), controller = RetainedModeController()
        window.rootViewController = controller; window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        func screen(_ title: String, color: Color) -> AnyView {
            AnyView(TabView {
                NavigationStack {
                    color.ignoresSafeArea().overlay(Text(title))
                        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                }.tabItem { Label("Saved", systemImage: "folder") }
            })
        }
        let manga = screen("Comics", color: .blue), booru = screen("Images", color: .orange)
        func descendant(_ root: UIView, identifier: String) -> UIView? {
            if root.accessibilityIdentifier == identifier { return root }
            return root.subviews.lazy.compactMap { descendant($0, identifier: identifier) }.first
        }
        func visibleBars(_ root: UIView) -> [UIView] {
            guard !root.isHidden, root.alpha > 0.01 else { return [] }
            if root is UINavigationBar || root is UITabBar { return [root] }
            return root.subviews.flatMap(visibleBars)
        }
        func show(_ mode: AppMode) async {
            controller.update(mode: mode, manga: manga, booru: booru)
            await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        }
        func assertOpaqueScreen() {
            XCTAssertEqual(controller.children.count, 1, "The outgoing screen must be frozen rather than keeping two live glass trees")
            let opacities = controller.children.map { child in
                child.view.layer.presentation().map { CGFloat($0.opacity) } ?? child.view.alpha
            }
            XCTAssertGreaterThanOrEqual(opacities.max() ?? 0, 0.999, "A transition must never fade both screens toward black")
        }
        await show(.booru)
        let original = try XCTUnwrap(controller.children.first)
        try await Task.sleep(for: .milliseconds(40))
        await show(.manga)
        let incoming = try XCTUnwrap(controller.children.first { $0 !== original })
        func assertSlide(to mode: AppMode) throws {
            assertOpaqueScreen()
            XCTAssertEqual(controller.children.first?.view.transform, .identity, "The live bars must stay fixed")
            guard !UIAccessibility.isReduceMotionEnabled else { return }
            let stage = try XCTUnwrap(descendant(controller.view, identifier: "mode.transition.body"))
            let outgoing = try XCTUnwrap(stage.subviews.first { $0.accessibilityIdentifier == "mode.transition.outgoing" })
            let incoming = try XCTUnwrap(stage.subviews.first { $0.accessibilityIdentifier == "mode.transition.incoming" })
            let oldFrame = try XCTUnwrap(outgoing.layer.presentation()).frame
            let newFrame = try XCTUnwrap(incoming.layer.presentation()).frame
            let bodyFrame = stage.convert(stage.bounds, to: controller.view)
            XCTAssertEqual(bodyFrame.maxY, controller.view.bounds.maxY, accuracy: 0.5, "Content behind and below the floating dock must also slide")
            let bars = visibleBars(controller.children[0].view)
            let dock = try XCTUnwrap(bars.first { $0 is UITabBar })
            XCTAssertFalse(dock.isDescendant(of: stage), "Keep the real dock outside the moving snapshots")
            XCTAssertEqual(bodyFrame.minY, controller.view.bounds.minY, accuracy: 0.5, "The background behind the top controls must also slide")
            XCTAssertTrue(bars.contains { $0 is UINavigationBar })
            for bar in bars {
                var barBranch = bar
                while let parent = barBranch.superview, !stage.isDescendant(of: parent) { barBranch = parent }
                let common = try XCTUnwrap(barBranch.superview)
                var bodyBranch = stage
                while bodyBranch.superview !== common, let parent = bodyBranch.superview { bodyBranch = parent }
                let barIndex = try XCTUnwrap(common.subviews.firstIndex(of: barBranch))
                let bodyIndex = try XCTUnwrap(common.subviews.firstIndex(of: bodyBranch))
                XCTAssertGreaterThan(barIndex, bodyIndex, "Real navigation/tab controls must stay above the moving background")
            }
            XCTAssertTrue(stage.clipsToBounds)
            XCTAssertEqual(outgoing.alpha, 1); XCTAssertEqual(incoming.alpha, 1)
            if mode == .manga {
                XCTAssertLessThan(newFrame.minX, 0, "Comics must enter from the left")
                XCTAssertGreaterThan(oldFrame.minX, 0)
                XCTAssertEqual(newFrame.maxX, oldFrame.minX, accuracy: 0.5, "Panels must share one edge with no blank gap")
            } else {
                XCTAssertGreaterThan(newFrame.minX, 0, "Images must enter from the right")
                XCTAssertLessThan(oldFrame.minX, 0)
                XCTAssertEqual(oldFrame.maxX, newFrame.minX, accuracy: 0.5)
            }
        }
        func waitForPanels() async throws {
            guard !UIAccessibility.isReduceMotionEnabled else { return }
            for _ in 0..<100 {
                let stage = descendant(controller.view, identifier: "mode.transition.body")
                if stage?.subviews.contains(where: { $0.accessibilityIdentifier == "mode.transition.incoming" }) == true {
                    try await Task.sleep(for: .milliseconds(25))
                    return
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTFail("The mounted body must begin its slide after display preparation")
        }
        try await waitForPanels()
        try assertSlide(to: .manga)
        XCTAssertEqual(incoming.view.alpha, 1)
        await show(.booru)
        try await waitForPanels()
        try assertSlide(to: .booru)
        for _ in 0..<7 { try await Task.sleep(for: .milliseconds(40)); assertOpaqueScreen() }
        XCTAssertNil(descendant(controller.view, identifier: "mode.transition.body"))
        XCTAssertEqual(controller.children.count, 1)
        XCTAssertTrue(controller.children.first === original)
        XCTAssertTrue(original.view.isUserInteractionEnabled)
    }

    func testPreviewColumnsFollowTwiceTheResolvedArtworkColumnsOrAnExplicitChoice() {
        for width: CGFloat in [280, 390, 678, 1024, 1280] {
            for columns in 0...5 {
                let artwork = ArtworkGridGeometry(width: width, columns: ArtworkGridGeometry.columns(chosen: columns, width: width),
                                                  minimum: ArtworkGridGeometry.artworkMinimum(width: width), removesPadding: false, maximumColumns: 12)
                XCTAssertEqual(GalleryPreviewLayout.columns(width: width, artworkColumns: columns, previewColumns: 0,
                                                            removesArtworkPadding: false), min(16, artwork.count * 2))
                XCTAssertEqual(GalleryPreviewLayout.columns(width: width, artworkColumns: columns, previewColumns: 6,
                                                            removesArtworkPadding: false), 6)
            }
        }
    }

    func testAutomaticPagesPerViewShowsTwoPagesWhenTheViewerIsWiderThanTall() {
        let paged = ReaderMode.horizontal.rawValue
        XCTAssertEqual(ReaderLayout.automatic, 0)
        XCTAssertEqual(ReaderLayout.resolved(0, size: CGSize(width: 402, height: 874), mode: paged), 1, "A phone held upright")
        XCTAssertEqual(ReaderLayout.resolved(0, size: CGSize(width: 1032, height: 1376), mode: paged), 1, "An iPad held upright")
        XCTAssertEqual(ReaderLayout.resolved(0, size: CGSize(width: 1376, height: 1032), mode: paged), 2, "An iPad on its side")
        XCTAssertEqual(ReaderLayout.resolved(0, size: CGSize(width: 678, height: 466), mode: ReaderMode.vertical.rawValue), 2, "An iPhone Duo on its side")
        XCTAssertEqual(ReaderLayout.resolved(0, size: CGSize(width: 1376, height: 1032), mode: ReaderMode.continuous.rawValue), 1,
                       "Continuous Scroll keeps long strips one to a row")
        XCTAssertEqual(ReaderLayout.resolved(0, size: .zero, mode: paged), 1)
        // A chosen number stays as chosen.
        XCTAssertEqual(ReaderLayout.resolved(1, size: CGSize(width: 1376, height: 1032), mode: paged), 1)
        XCTAssertEqual(ReaderLayout.resolved(3, size: CGSize(width: 402, height: 874), mode: paged), 3)
        XCTAssertEqual(ReaderLayout.resolved(9, size: CGSize(width: 402, height: 874), mode: paged), 4)
    }

    func testArtworkGrowsGentlyOnLargerScreensAndChosenColumnsFollowIt() {
        func automatic(_ width: CGFloat) -> Int {
            ArtworkGridGeometry(width: width, columns: 0, minimum: ArtworkGridGeometry.artworkMinimum(width: width), removesPadding: false).count
        }
        // Phones and an iPhone Duo either way up keep their two or three phone-sized columns.
        XCTAssertEqual(automatic(382), 2)
        XCTAssertEqual(automatic(402), 2)
        XCTAssertEqual(automatic(440), 2)
        XCTAssertEqual(automatic(600), 3)
        // An iPad shows three larger cards upright, three beside its sidebar and four on its side.
        XCTAssertEqual(automatic(744), 3)
        XCTAssertEqual(automatic(1032), 3)
        XCTAssertEqual(automatic(1056), 3)
        XCTAssertEqual(automatic(1376), 4)
        let tablet = ArtworkGridGeometry(width: 1032, columns: 0, minimum: ArtworkGridGeometry.artworkMinimum(width: 1032), removesPadding: false)
        let phone = ArtworkGridGeometry(width: 402, columns: 0, removesPadding: false)
        XCTAssertGreaterThan(tablet.cellWidth, phone.cellWidth * 1.5, "Cards grow with the screen")
        // A chosen number stays as chosen up to an iPhone Duo on its side.
        for width: CGFloat in [320, 390, 440, 466, 600] {
            for chosen in 1...5 { XCTAssertEqual(ArtworkGridGeometry.columns(chosen: chosen, width: width), chosen) }
        }
        XCTAssertEqual(ArtworkGridGeometry.columns(chosen: 0, width: 1376), 0, "Automatic already fits the width")
        // Wider, it keeps its balance against Automatic, which shows two on a phone.
        XCTAssertEqual(ArtworkGridGeometry.columns(chosen: 2, width: 1032), 3)
        XCTAssertEqual(ArtworkGridGeometry.columns(chosen: 3, width: 1032), 5)
        XCTAssertEqual(ArtworkGridGeometry.columns(chosen: 1, width: 1376), 2)
        XCTAssertEqual(ArtworkGridGeometry.columns(chosen: 4, width: 1376), 8)
        XCTAssertEqual(ArtworkGridGeometry.columns(chosen: 5, width: 2400), 12, "Never more than twelve columns")
        // Folders keep their own, larger minimum.
        XCTAssertEqual(ArtworkGridGeometry.columns(chosen: 2, width: 1032, minimum: 240), 3)
    }

    func testDensePreviewUsesTheSameProportionalSpacingAndCornersAsArtwork() {
        let regular = ArtworkGridGeometry(width: 390, columns: 2, removesPadding: false)
        let preview = ArtworkGridGeometry(width: 390, columns: 6, removesPadding: false, maximumColumns: 10)
        XCTAssertEqual(preview.count, 6)
        XCTAssertGreaterThan(preview.spacing, 0); XCTAssertLessThan(preview.spacing, regular.spacing)
        XCTAssertGreaterThan(preview.margin, 0); XCTAssertLessThan(preview.margin, regular.margin)
        let style = ArtworkCellStyle(width: preview.cellWidth)
        XCTAssertEqual(preview.spacing, style.inset(14), accuracy: 0.001)
        XCTAssertEqual(preview.margin, style.inset(16), accuracy: 0.001)
        XCTAssertEqual(style.radius(12), preview.cellWidth / 160 * 12, accuracy: 0.001)
        let noPadding = ArtworkGridGeometry(width: 390, columns: 6, removesPadding: true, maximumColumns: 10)
        XCTAssertEqual(noPadding.spacing, 0); XCTAssertEqual(noPadding.margin, 0)
        XCTAssertEqual(ArtworkCellStyle(width: noPadding.cellWidth, removesPadding: true).radius(12), 0)
    }

    @MainActor func testPreviewColumnPreferenceDefaultsToAutomaticAndPersistsIndependently() throws {
        let suite = "preview-density-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let database = try AppDatabase.inMemory(), store = try BooruStore()
        let env = AppEnvironment(database: database, browserPreferences: defaults, booru: store)
        XCTAssertEqual(env.mangaPreviewColumns, 0)
        XCTAssertEqual(env.mangaPreviewRows, 5)
        env.mode = .manga; env.gridColumns = 3; env.mangaPreviewColumns = 6; env.mangaPreviewRows = 7
        let restored = AppEnvironment(database: database, browserPreferences: defaults, booru: store)
        XCTAssertEqual(restored.mangaPreviewColumns, 6)
        XCTAssertEqual(restored.mangaPreviewRows, 7)
        XCTAssertEqual(restored.gridColumns(for: .manga), 3)
        restored.mangaPreviewColumns = 100; XCTAssertEqual(restored.mangaPreviewColumns, 10)
        restored.mangaPreviewColumns = -1; XCTAssertEqual(restored.mangaPreviewColumns, 0)
        restored.mangaPreviewRows = 100; XCTAssertEqual(restored.mangaPreviewRows, 10)
        restored.mangaPreviewRows = -1; XCTAssertEqual(restored.mangaPreviewRows, 1)
    }

    /// Observation notifies before the value is stored. A view updated inside that
    /// notification reads the old mode, and nothing used to tell it about the new one.
    /// The root then kept showing one library while the switch refused all input.
    @MainActor func testModeReachesAnObserverThatRereadsDuringTheChangeNotification() {
        let env = AppEnvironment.preview()
        env.mode = .booru
        let reader = ModeReader(env)
        env.mode = .manga
        XCTAssertEqual(reader.seen, .manga)
        env.mode = .booru
        XCTAssertEqual(reader.seen, .booru)
    }

    @MainActor func testModeSwitchCoalescesOverlappingUserInteractions() {
        let motion = AppModeSwitchMotion()
        let now = ContinuousClock().now
        XCTAssertTrue(motion.acceptInteraction(at: now))
        XCTAssertFalse(motion.acceptInteraction(at: now.advanced(by: .milliseconds(60))))
        XCTAssertFalse(motion.acceptInteraction(at: now.advanced(by: .milliseconds(180))))
        XCTAssertTrue(motion.acceptInteraction(at: now.advanced(by: .milliseconds(230))))
        XCTAssertFalse(motion.acceptInteraction(at: now.advanced(by: .milliseconds(280))))
    }

    @MainActor func testModeSwitchShowsATappedChoiceAtOnceAndChangesTheLibraryOnceAfterTheRowHasMoved() async throws {
        let motion = AppModeSwitchMotion()
        var committed: [AppMode] = []
        motion.choose(.booru) { committed.append($0) }
        XCTAssertEqual(motion.chosen, .booru)
        XCTAssertTrue(committed.isEmpty, "The library waits for the row")
        // A second tap before the library changed replaces the first: only the last one lands.
        motion.choose(.video) { committed.append($0) }
        try await Task.sleep(for: AppModeSwitchMotion.commitDelay + .milliseconds(150))
        XCTAssertEqual(committed, [.video])
        XCTAssertNil(motion.chosen)
        // A choice that is called off never reaches the library.
        motion.choose(.manga) { committed.append($0) }
        motion.cancelChoice()
        try await Task.sleep(for: AppModeSwitchMotion.commitDelay + .milliseconds(150))
        XCTAssertEqual(committed, [.video])
    }

    @MainActor func testModeSwitchKeepsTheBarsOtherItemsAwayUntilADraggedChoiceHasLanded() async throws {
        let motion = AppModeSwitchMotion()
        motion.expand(true)
        XCTAssertTrue(motion.sidesAway)
        motion.returnSides()
        XCTAssertTrue(motion.sidesAway, "Not while the row is held")
        // Let go on the same mode: they come back at once.
        motion.expand(false); motion.returnSides()
        XCTAssertFalse(motion.sidesAway)
        // Let go on another mode: they wait for the library to change and slide in.
        motion.expand(true); motion.expand(false)
        var committed = false
        motion.choose(.booru, after: .milliseconds(50)) { _ in committed = true }
        motion.returnSides()
        XCTAssertTrue(motion.sidesAway)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertTrue(committed)
        XCTAssertTrue(motion.sidesAway, "The library is still sliding in")
        try await Task.sleep(for: .milliseconds(Int(AppModeSwitchTransition.librarySeconds * 1000) + 200))
        XCTAssertFalse(motion.sidesAway)
    }

    @MainActor func testModeSwitchDragSettlesWhereItIsLetGo() {
        let step = AppModeSwitchMotion.step
        // Let go over the middle of three, still moving: it stays in the middle, never carried on to the last.
        XCTAssertEqual(AppModeSwitchMotion.mode(from: 0, released: step, predicted: step * 1.8), .booru)
        XCTAssertEqual(AppModeSwitchMotion.mode(from: step * 2, released: step, predicted: 0), .booru)
        // Dragged all the way: the last place.
        XCTAssertEqual(AppModeSwitchMotion.mode(from: 0, released: step * 1.7, predicted: step * 3), .video)
        // A short flick that never left its place moves one place on, and no further.
        XCTAssertEqual(AppModeSwitchMotion.mode(from: 0, released: step * 0.3, predicted: step * 2.4), .booru)
        XCTAssertEqual(AppModeSwitchMotion.mode(from: step, released: step * 0.8, predicted: -step), .manga)
        // A nudge goes nowhere, and the ends hold.
        XCTAssertEqual(AppModeSwitchMotion.mode(from: step, released: step * 1.2, predicted: step * 1.3), .booru)
        XCTAssertEqual(AppModeSwitchMotion.mode(from: step * 2, released: step * 2.4, predicted: step * 4), .video)
        // Two places, as the statistics and the tutorial show them.
        let pair: [AppMode] = [.manga, .booru]
        XCTAssertEqual(AppModeSwitchMotion.mode(from: 0, released: step * 0.9, predicted: step * 3, in: pair), .booru)
        XCTAssertEqual(AppModeSwitchMotion.mode(from: step, released: step * 0.7, predicted: -step, in: pair), .manga)
    }

    @MainActor func testModeThumbHandoffKeepsOneContinuousMotionAndIgnoresStaleCompletion() throws {
        let motion = AppModeSwitchMotion(), start = ContinuousClock.now
        motion.prepare(for: .manga)
        motion.move(to: .booru, reducedMotion: false, at: start)
        let first = try XCTUnwrap(motion.transition)
        var previous: CGFloat = 0
        for milliseconds in stride(from: 0, through: 240, by: 20) {
            let now = start.advanced(by: .milliseconds(milliseconds))
            let outgoing = motion.position(for: .manga, at: now)
            let incoming = motion.position(for: .booru, at: now)
            XCTAssertEqual(outgoing, incoming, accuracy: 0.001, "Both toolbars must draw the same bubble during the fade")
            XCTAssertGreaterThanOrEqual(incoming, previous)
            XCTAssertTrue((0...44).contains(incoming))
            previous = incoming
        }
        let handoff = start.advanced(by: .milliseconds(80))
        motion.prepare(for: .booru)
        motion.move(to: .booru, reducedMotion: false, at: handoff)
        XCTAssertEqual(motion.transition?.id, first.id, "An incoming toolbar must not restart the animation")
        let reversal = start.advanced(by: .milliseconds(140))
        let position = motion.position(for: .booru, at: reversal)
        motion.move(to: .manga, reducedMotion: false, at: reversal)
        let second = try XCTUnwrap(motion.transition)
        XCTAssertEqual(motion.position(for: .manga, at: reversal), position, accuracy: 0.001)
        motion.finish(first.id)
        XCTAssertEqual(motion.transition?.id, second.id)
        XCTAssertEqual(motion.position(for: .manga, at: second.deadline), 0, accuracy: 0.001)
        motion.finish(second.id)
        XCTAssertEqual(motion.position(for: .manga), 0)
        motion.move(to: .booru, reducedMotion: true)
        XCTAssertNil(motion.transition)
        XCTAssertEqual(motion.position(for: .booru), 44)
    }

    @MainActor func testDensityPreferencesPersistIndependentlyAndDefaultToVisibleMetadata() throws {
        let suite = "density-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let database = try AppDatabase.inMemory(), store = try BooruStore()
        let env = AppEnvironment(database: database, browserPreferences: defaults, booru: store)
        XCTAssertTrue(env.showsMangaTitles); XCTAssertTrue(env.showsMangaArtists)
        env.mode = .manga; XCTAssertFalse(env.removesGridPadding)
        env.removesGridPadding = true; env.showsMangaTitles = false; env.showsMangaArtists = false
        env.mode = .booru; XCTAssertFalse(env.removesGridPadding)
        env.gridColumns = 5
        let restored = AppEnvironment(database: database, browserPreferences: defaults, booru: store)
        XCTAssertFalse(restored.removesGridPadding(for: .booru)); XCTAssertTrue(restored.removesGridPadding(for: .manga))
        XCTAssertFalse(restored.showsMangaTitles); XCTAssertFalse(restored.showsMangaArtists)
        XCTAssertEqual(restored.gridColumns(for: .booru), 5)
    }

    @MainActor func testRealGridShrinksMarginsAndBecomesEdgeToEdgeInBothModes() async throws {
        let env = AppEnvironment.preview()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        var baselineMargin: CGFloat = 0
        for mode in [AppMode.manga, .booru] {
            for (columns, dense) in [(2, false), (5, false), (5, true)] {
                env.mode = mode; env.gridColumns = columns; env.removesGridPadding = dense
                var frames: [Int: CGRect] = [:]
                let host = UIHostingController(rootView: DensityGridProbe(mode: mode) { frames[$0] = $1 }.environment(env).frame(width: 390, height: 900))
                let window = UIWindow(windowScene: scene); window.rootViewController = host; window.makeKeyAndVisible()
                defer { window.isHidden = true; window.rootViewController = nil }
                host.view.layoutIfNeeded(); try await Task.sleep(for: .milliseconds(120)); host.view.layoutIfNeeded()
                let first = try XCTUnwrap(frames[0]), next = try XCTUnwrap(frames[1])
                let row = frames.values.filter { abs($0.minY - first.minY) < 1 }
                XCTAssertEqual(row.count, columns)
                if columns == 2 { baselineMargin = first.minX }
                else if !dense {
                    XCTAssertGreaterThan(first.minX, 0); XCTAssertLessThan(first.minX, baselineMargin)
                    XCTAssertLessThan(next.minX - first.maxX, 14)
                } else {
                    XCTAssertEqual(first.minX, 0, accuracy: 0.6)
                    XCTAssertEqual(next.minX, first.maxX, accuracy: 0.6)
                    XCTAssertEqual(row.map(\.maxX).max()!, 390, accuracy: 0.6)
                }
            }
        }
    }

    @MainActor func testRenderedGalleryMetadataShrinksAndCanBeRemovedWithoutEmptySpace() {
        func size(_ width: CGFloat, titles: Bool = true, artists: Bool = true) -> CGSize {
            let style = ArtworkCellStyle(width: width, showsTitle: titles, showsArtists: artists)
            let view = GalleryCardLayout(title: "A sample title that wraps across two lines", artists: "Example artist", language: "") { Color.blue }.environment(\.artworkCellStyle, style)
            return UIHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: 2000))
        }
        let normal = size(170).height - 170 / 0.72
        let small = size(65).height - 65 / 0.72
        XCTAssertLessThan(small, normal)
        XCTAssertEqual(size(65, titles: false, artists: false).height, 65 / 0.72, accuracy: 0.6)
        XCTAssertGreaterThan(size(65, titles: false).height, 65 / 0.72)
        XCTAssertGreaterThan(size(65, artists: false).height, 65 / 0.72)
    }

    @MainActor func testLocalThumbnailsDecodeOnceOffTheRenderingPathAndRespectPixelLimit() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let data = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 2400), format: format).pngData { context in
            UIColor.red.setFill(); context.fill(CGRect(x: 0, y: 0, width: 1200, height: 2400))
        }
        try data.write(to: url)
        let cache = LocalThumbnailCache(maximumPixelSize: 160)
        // View evaluation must not synchronously read and decode even a valid file.
        XCTAssertNil(cache.image(forPath: url.path))
        let images = await withTaskGroup(of: UIImage?.self) { group in
            for _ in 0..<20 { group.addTask { await cache.load(forPath: url.path) } }
            var results: [UIImage] = []
            for await image in group { if let image { results.append(image) } }
            return results
        }
        let image = try XCTUnwrap(images.first)
        XCTAssertEqual(images.count, 20)
        XCTAssertTrue(images.allSatisfy { $0 === image }, "Concurrent cells share one decoded image")
        XCTAssertEqual(image.cgImage?.width, 80)
        XCTAssertEqual(image.cgImage?.height, 160)
        XCTAssertTrue(cache.image(forPath: url.path) === image)

        cache.invalidate(path: url.path)
        XCTAssertNil(cache.image(forPath: url.path))
        let refreshed = await cache.load(forPath: url.path)
        XCTAssertNotNil(refreshed)
        XCTAssertFalse(refreshed === image)
        cache.clear()
        XCTAssertNil(cache.image(forPath: url.path))
    }

    @MainActor func testVisibleThumbnailReloadsWhenTheSameFileIsReplaced() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url); LocalThumbnailCache.shared.invalidate(path: url.path) }
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        func writeImage(width: CGFloat, height: CGFloat) throws {
            try UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).pngData { context in
                UIColor.blue.setFill(); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            }.write(to: url, options: .atomic)
        }
        try writeImage(width: 80, height: 160)
        let imageView = UIImageView()
        let view = LocalThumbnailView(path: url.path) { image in
            LocalThumbnailProbe(image: image, imageView: imageView)
        }
        let host = UIHostingController(rootView: view)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        // Observe what the hosted view actually displays. Fulfilling an
        // expectation inside onChange and immediately invalidating the file
        // can trigger SwiftUI's per-frame onChange limit in this test harness.
        func waitForDisplayedWidth(_ width: CGFloat) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while imageView.image?.size.width != width && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(imageView.image?.size.width, width)
        }
        try await waitForDisplayedWidth(80)
        try writeImage(width: 160, height: 80)
        LocalThumbnailCache.shared.invalidate(path: url.path)
        try await waitForDisplayedWidth(160)
        XCTAssertTrue(imageView.image === LocalThumbnailCache.shared.image(forPath: url.path))
    }

    func testLocalThumbnailFailuresDoNotPoisonLaterLoads() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        let cache = LocalThumbnailCache()
        let missing = await cache.load(forPath: url.path)
        XCTAssertNil(missing)
        let invalid = Data("not an image".utf8)
        try invalid.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let corrupt = await cache.load(forPath: url.path)
        XCTAssertNil(corrupt)
    }

    @MainActor func testCancelingLastThumbnailConsumerSkipsQueuedDecodeAndRemainsRetryable() async throws {
        let url = try makeThumbnailFixture()
        defer { try? FileManager.default.removeItem(at: url) }
        let queue = OperationQueue(); queue.isSuspended = true
        defer { queue.isSuspended = false }
        let cache = LocalThumbnailCache(decodeQueue: queue)
        let cancelled = expectation(description: "Cancelled cell returns before decoder runs")
        let caller = Task {
            let image = await cache.load(forPath: url.path)
            XCTAssertNil(image)
            cancelled.fulfill()
        }
        await waitForThumbnailConsumers(1, cache: cache, path: url.path)
        caller.cancel()
        await fulfillment(of: [cancelled], timeout: 3)
        XCTAssertEqual(cache.pendingConsumerCount(forPath: url.path), 0)
        XCTAssertTrue(queue.operations.allSatisfy(\.isCancelled), "Offscreen queued files must not be decoded")
        XCTAssertNil(cache.image(forPath: url.path))

        queue.isSuspended = false
        let returningCellImage = await cache.load(forPath: url.path)
        XCTAssertNotNil(returningCellImage, "A cancelled request must not poison the same path")
    }

    @MainActor func testCancelingOneThumbnailConsumerKeepsSharedDecodeAlive() async throws {
        let url = try makeThumbnailFixture()
        defer { try? FileManager.default.removeItem(at: url) }
        let queue = OperationQueue(); queue.isSuspended = true
        defer { queue.isSuspended = false }
        let cache = LocalThumbnailCache(decodeQueue: queue)
        let cancelled = expectation(description: "First consumer cancels independently")
        let first = Task {
            let image = await cache.load(forPath: url.path)
            XCTAssertNil(image)
            cancelled.fulfill()
        }
        let visible = Task { await cache.load(forPath: url.path) }
        await waitForThumbnailConsumers(2, cache: cache, path: url.path)
        XCTAssertEqual(queue.operationCount, 1, "Both cells must share one queued decode")
        first.cancel()
        await fulfillment(of: [cancelled], timeout: 3)
        XCTAssertEqual(cache.pendingConsumerCount(forPath: url.path), 1)
        XCTAssertFalse(try XCTUnwrap(queue.operations.first).isCancelled)

        queue.isSuspended = false
        let image = await visible.value
        XCTAssertNotNil(image)
        XCTAssertTrue(image === cache.image(forPath: url.path))
    }

    @MainActor private func makeThumbnailFixture() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let data = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 80), format: format).pngData { context in
            UIColor.blue.setFill(); context.fill(CGRect(x: 0, y: 0, width: 40, height: 80))
        }
        try data.write(to: url)
        return url
    }

    private func waitForThumbnailConsumers(_ count: Int, cache: LocalThumbnailCache, path: String) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while cache.pendingConsumerCount(forPath: path) != count && ContinuousClock.now < deadline {
            await Task.yield()
        }
        XCTAssertEqual(cache.pendingConsumerCount(forPath: path), count)
    }

    func testObservedLibrarySnapshotsIncludeThumbnailAndFolderEdits() async throws {
        let database = try AppDatabase.inMemory()
        let folder = try database.createFolder(name: "Snapshot test")
        let folderID = try XCTUnwrap(folder.id)
        _ = try database.upsertWork(galleryId: 42, folderId: folderID, title: "Original")
        let observation = ValueObservation.tracking { db in
            try (AppDatabase.fetchWorks(db, folderId: folderID), AppDatabase.fetchFolders(db), AppDatabase.fetchFolderPreviews(db))
        }
        var values = observation.values(in: database.dbWriter).makeAsyncIterator()
        let initial = try await values.next()
        XCTAssertEqual(initial?.0.first?.galleryId, 42)
        XCTAssertEqual(initial?.2[folderID]?.first?.galleryId, 42)

        try database.setThumb(galleryId: 42, status: "gone")
        let thumbnail = try await values.next()
        XCTAssertEqual(thumbnail?.0.first?.thumbStatus, "gone")
        XCTAssertEqual(thumbnail?.2[folderID]?.first?.thumbStatus, "gone")

        try database.setFolderColor(id: folderID, color: 0xFF123456)
        let recolored = try await values.next()
        XCTAssertEqual(recolored?.0.first?.folders.first?.color, 0xFF123456)
        XCTAssertEqual(recolored?.1.first { $0.id == folderID }?.color, 0xFF123456)

        try database.deleteWork(galleryId: 42)
        let removed = try await values.next()
        XCTAssertTrue(removed?.0.isEmpty == true)
        XCTAssertEqual(removed?.1.first { $0.id == folderID }?.workCount, 0)
        XCTAssertNil(removed?.2[folderID])
    }

    func testLargeLibrariesLoadFolderMembershipWithoutPerWorkSQLParameters() throws {
        let database = try AppDatabase.inMemory()
        let folderID = try XCTUnwrap(try database.listFolders().first?.id)
        let count = 32_770
        try database.dbWriter.write { db in
            try db.execute(sql: """
                WITH RECURSIVE ids(value) AS (
                    SELECT 1 UNION ALL SELECT value + 1 FROM ids WHERE value < ?
                )
                INSERT INTO works (gallery_id, title, bookmarked_at)
                SELECT value, 'Work ' || value, '2026-10-18' FROM ids
                """, arguments: [count])
            try db.execute(sql: "INSERT INTO folder_works (folder_id, work_id, added_at) SELECT ?, id, bookmarked_at FROM works", arguments: [folderID])
        }
        let works = try database.listWorks(folderId: folderID)
        XCTAssertEqual(works.count, count)
        XCTAssertTrue(works.allSatisfy { $0.folders.first?.id == folderID })
        XCTAssertEqual(try database.listWorks(query: "Work 32770").map(\.galleryId), [32770])
    }

    @MainActor func testAutomaticAndManualColumnsFollowContainerWidth() async throws {
        // Render the real shared grid at phone, split-window, and full iPad/Mac widths.
        for (width, setting, minimum, expected) in [(390.0, 0, 160.0, 2), (768, 0, 160, 4), (1024, 0, 160, 5), (1366, 0, 160, 7), (390, 3, 160, 3), (1024, 2, 160, 2), (768, 0, 240, 2), (1024, 0, 240, 3), (1366, 0, 240, 5)] {
            var frames: [Int: CGRect] = [:]
            let view = GridProbe(columns: setting, minimum: minimum) { frames = $0 }.frame(width: width, height: 900)
            let host = UIHostingController(rootView: view)
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
            let window = UIWindow(windowScene: scene)
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil }
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            host.view.layoutIfNeeded()
            let first = try XCTUnwrap(frames[0], "width \(width)")
            let row = frames.values.filter { abs($0.minY - first.minY) < 1 }
            XCTAssertEqual(row.count, expected, "width \(width), setting \(setting)")
            XCTAssertTrue(frames.values.allSatisfy { $0.minX >= 15 && $0.maxX <= width - 15 })
        }
    }

    /// Saved's folder tiles are squares in every mode, their names inside the square.
    @MainActor func testFolderTilesAreSquareAtEveryWidth() throws {
        let folder = try XCTUnwrap(try AppDatabase.inMemory().listFolders().first)
        let host = UIHostingController(rootView: FolderBentoCardView(folder: folder))
        for width: CGFloat in [120, 180, 240, 360] {
            let size = host.sizeThatFits(in: CGSize(width: width, height: 2000))
            XCTAssertEqual(size.height, width, accuracy: 1, "width \(width)")
        }
        // Image and video folders are drawn by the same frame.
        let video = UIHostingController(rootView: VideoFolderCard(title: "Travel", color: 0xFF34C759, items: [], count: 0))
        XCTAssertEqual(video.sizeThatFits(in: CGSize(width: 200, height: 2000)).height, 200, accuracy: 1)
    }

    /// The folder grid sets the size of everything else on Saved (the strip of videos left part-way
    /// takes the tile's width), and keeps the iPad rule: wider tiles, not more phone-sized ones.
    func testSavedGridGeometrySetsTheTileForEverythingOnTheTab() {
        let phone = ArtworkGridGeometry.folders(width: 402, chosen: 0, regular: false, accessibility: false, removesPadding: false)
        XCTAssertEqual(phone.count, 2)
        XCTAssertEqual(phone.folderTile.width, phone.folderTile.height)
        XCTAssertEqual(phone.folderTile.width, phone.cellWidth)
        let pad = ArtworkGridGeometry.folders(width: 1032, chosen: 0, regular: true, accessibility: false, removesPadding: false)
        XCTAssertGreaterThanOrEqual(pad.cellWidth, 240, "iPad folders keep their 240 pt minimum")
        XCTAssertEqual(pad.count, 3)
        XCTAssertEqual(pad.folderTile.width, pad.folderTile.height)
        let large = ArtworkGridGeometry.folders(width: 402, chosen: 3, regular: false, accessibility: true, removesPadding: false)
        XCTAssertEqual(large.count, 1, "Accessibility sizes show one tile a row")
    }

    @MainActor func testAutomaticPersistsAndModesKeepIndependentChoices() throws {
        let suite = "grid-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let database = try AppDatabase.inMemory()
        let store = try BooruStore()
        let env = AppEnvironment(database: database, browserPreferences: defaults, booru: store)
        XCTAssertEqual(env.gridColumns, 0)
        env.mode = .manga; env.gridColumns = 2; env.folderColumns = 1
        env.mode = .booru; env.gridColumns = 3; env.folderColumns = 4
        env.mode = .manga; XCTAssertEqual(env.gridColumns, 2)
        env.gridColumns = 0
        let reopened = AppEnvironment(database: database, browserPreferences: defaults, booru: store)
        XCTAssertEqual(reopened.gridColumns, 0)
        XCTAssertEqual(reopened.folderColumns, 1)
        reopened.mode = .booru; XCTAssertEqual(reopened.gridColumns, 3)
        XCTAssertEqual(reopened.folderColumns, 4)
    }

    /// Two-page spreads keep the cover alone and pair 2–3, 4–5…; one, three or four a view and Continuous Scroll don't.
    func testCoverAloneSpreads() {
        let paged = ReaderMode.horizontal.rawValue
        XCTAssertTrue(ReaderLayout.coverAlone(true, count: 2, mode: paged))
        XCTAssertFalse(ReaderLayout.coverAlone(true, count: 1, mode: paged))
        XCTAssertFalse(ReaderLayout.coverAlone(true, count: 3, mode: paged))
        XCTAssertFalse(ReaderLayout.coverAlone(true, count: 2, mode: ReaderMode.continuous.rawValue))
        XCTAssertFalse(ReaderLayout.coverAlone(false, count: 2, mode: paged))
        XCTAssertEqual((0..<6).map { ReaderLayout.start($0, count: 2, coverAlone: true) }, [0, 1, 1, 3, 3, 5])
        XCTAssertEqual((0..<6).map { ReaderLayout.start($0, count: 2) }, [0, 0, 2, 2, 4, 4])
        // Seven pages: [1] [2 3] [4 5] [6 7].
        XCTAssertEqual(ReaderLayout.length(at: 0, count: 2, total: 7, coverAlone: true), 1)
        XCTAssertEqual(ReaderLayout.length(at: 5, count: 2, total: 7, coverAlone: true), 2)
        // Six pages: [1] [2 3] [4 5] [6].
        XCTAssertEqual(ReaderLayout.length(at: 5, count: 2, total: 6, coverAlone: true), 1)
        XCTAssertEqual(ReaderLayout.next(0, delta: 1, count: 2, total: 6, coverAlone: true), 1)
        XCTAssertEqual(ReaderLayout.next(2, delta: 1, count: 2, total: 6, coverAlone: true), 3)
        XCTAssertEqual(ReaderLayout.next(5, delta: 1, count: 2, total: 6, coverAlone: true), 5)
        XCTAssertEqual(ReaderLayout.next(1, delta: -1, count: 2, total: 6, coverAlone: true), 0)
        XCTAssertEqual(ReaderLayout.next(0, delta: -1, count: 2, total: 6, coverAlone: true), 0)
        XCTAssertEqual(ReaderLayout.step(from: 0, delta: -1, count: 2, coverAlone: true), -1, "No spread before the cover")
        XCTAssertEqual(ReaderLayout.step(from: 1, delta: 2, count: 2, coverAlone: true), 5)
        XCTAssertEqual(ReaderLayout.initialPage(3, saved: 0, total: 6, count: 2, coverAlone: true), 1, "Page 3 opens the spread of pages 2–3")
    }

    /// A page drawn across two facing pages, scanned as one wide picture, shows by itself; pairing goes on after it.
    func testWidePagesShowAloneInTwoPageSpreads() {
        let sizes = [(700, 1000), (700, 1000), (700, 1000), (1400, 1000), (700, 1000), (700, 1000), (1000, 1000), (700, 1000), (0, 0)]
        let pages = sizes.enumerated().map { GalleryPage(hash: "\($0.offset)", name: "\($0.offset).jpg", width: $0.element.0, height: $0.element.1, hasAVIF: false) }
        let wide = ReaderLayout.widePages(pages)
        XCTAssertEqual(wide, [3], "Only the wide page; a square page and a page without a size still pair")
        // Cover | 1–2 | 3 alone | 4–5 | 6–7 | 8
        XCTAssertEqual((0..<9).map { ReaderLayout.start($0, count: 2, coverAlone: true, wide: wide) }, [0, 1, 1, 3, 4, 4, 6, 6, 8])
        XCTAssertEqual([0, 1, 3, 4, 6, 8].map { ReaderLayout.length(at: $0, count: 2, total: 9, coverAlone: true, wide: wide) }, [1, 2, 1, 2, 2, 1])
        XCTAssertEqual(ReaderLayout.step(from: 1, delta: 1, count: 2, coverAlone: true, wide: wide), 3)
        XCTAssertEqual(ReaderLayout.step(from: 3, delta: 1, count: 2, coverAlone: true, wide: wide), 4)
        XCTAssertEqual(ReaderLayout.step(from: 4, delta: -1, count: 2, coverAlone: true, wide: wide), 3)
        XCTAssertEqual(ReaderLayout.step(from: 4, delta: -2, count: 2, coverAlone: true, wide: wide), 1)
        XCTAssertEqual(ReaderLayout.step(from: 0, delta: -1, count: 2, coverAlone: true, wide: wide), -1, "No spread before the cover")
        XCTAssertEqual(ReaderLayout.next(6, delta: 5, count: 2, total: 9, coverAlone: true, wide: wide), 8, "Kept inside the work")
        // Without the cover alone the page before the wide one shows alone too: 0–1 | 2 | 3 | 4–5 …
        XCTAssertEqual((0..<6).map { ReaderLayout.start($0, count: 2, wide: wide) }, [0, 0, 2, 3, 4, 4])
        XCTAssertEqual(ReaderLayout.initialPage(5, saved: 0, total: 9, count: 2, coverAlone: true, wide: wide), 4)
        // One page a view is unchanged.
        XCTAssertEqual(ReaderLayout.start(3, count: 1, coverAlone: false, wide: wide), 3)
    }

    /// Window widths of the devices the large-screen plan targets (docs/plans/large-screen.md).
    func testLayoutClassByWindowWidth() {
        XCTAssertEqual(LayoutClass.of(width: 440), .compact)   // iPhone Pro Max
        XCTAssertEqual(LayoutClass.of(width: 466), .compact)   // iPhone Duo open, upright
        XCTAssertEqual(LayoutClass.of(width: 678), .medium)    // iPhone Duo on its side
        XCTAssertEqual(LayoutClass.of(width: 744), .medium)    // iPad mini upright
        XCTAssertEqual(LayoutClass.of(width: 834), .medium)    // 11" iPad upright
        XCTAssertEqual(LayoutClass.of(width: 1032), .regular)  // 13" iPad upright
        XCTAssertEqual(LayoutClass.of(width: 1210), .regular)  // 11" iPad on its side
        XCTAssertEqual(LayoutClass.of(width: 1376), .wide)     // 13" iPad on its side
        XCTAssertFalse(LayoutClass.medium.splits)
        XCTAssertTrue(LayoutClass.regular.splits)
        // No width token narrows an iPhone layout.
        XCTAssertTrue(ReadableWidth.allCases.allSatisfy { $0.rawValue >= 440 })
    }
}

private struct LocalThumbnailProbe: UIViewRepresentable {
    let image: UIImage?
    let imageView: UIImageView
    func makeUIView(context: Context) -> UIImageView { imageView }
    func updateUIView(_ uiView: UIImageView, context: Context) { uiView.image = image }
}

private struct GridFrames: PreferenceKey {
    static var defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct GridProbe: View {
    let columns: Int
    let minimum: CGFloat
    let report: ([Int: CGRect]) -> Void
    var body: some View {
        ScrollView {
            LazyVGrid(columns: WorkGridLayout.columns(columns, minimum: minimum), spacing: 14) {
                ForEach(0..<14) { index in
                    Color.blue.frame(height: 80).background {
                        GeometryReader { geometry in
                            Color.clear.preference(key: GridFrames.self, value: [index: geometry.frame(in: .named("grid"))])
                        }
                    }
                }
            }.padding(16)
        }.coordinateSpace(name: "grid").onPreferenceChange(GridFrames.self, perform: report)
    }
}

private struct DensityGridProbe: View {
    let mode: AppMode
    let report: (Int, CGRect) -> Void
    var body: some View {
        ScrollView {
            ArtworkGrid(mode: mode) { _ in
                ForEach(0..<10) { index in
                    Color.blue.frame(height: 80)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("density")) } action: { report(index, $0) }
                }
            }
        }.coordinateSpace(name: "density")
    }
}

/// Rereads the mode inside each change notification, as a synchronous view update does.
@MainActor private final class ModeReader {
    private let env: AppEnvironment
    private(set) var seen: AppMode?
    init(_ env: AppEnvironment) {
        self.env = env
        read()
    }
    private func read() {
        withObservationTracking { seen = env.mode } onChange: { [self] in
            MainActor.assumeIsolated { read() }
        }
    }
}
