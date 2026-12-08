import SwiftUI

// A separate defaults suite keeps UI tests from changing the reader preferences on the device.
enum ReaderPreferences {
    static var booruDefaults: UserDefaults {
        #if DEBUG
        if ContentPreferences.isIsolated { BooruImageQuality.migrate(testingBooruDefaults); return testingBooruDefaults }
        #endif
        // Two lookups when there is nothing to move; also catches an older backup restored later.
        BooruImageQuality.migrate(persistentBooruDefaults)
        return persistentBooruDefaults
    }
    /// The image mode's own preferences domain, which backups copy whole.
    static let booruDomain = "work.nextline.tegnal.booru.preferences"
    #if DEBUG
    private static let testingBooruDefaults = UserDefaults(suiteName: "work.nextline.tegnal.booru-ui-tests")!
    #endif
    private static let persistentBooruDefaults: UserDefaults = {
        let store = UserDefaults(suiteName: booruDomain)!
        if !store.bool(forKey: "booru.preferencesSeparated") {
            // Preserve Booru-only options from the earlier shared store, without importing manga reader options.
            for key in ["booru.original", "booru.showNotes", "booru.rememberHistory", "booru.autoLoad", "booru.fitThumbnails"] {
                if let value = UserDefaults.standard.object(forKey: key), store.object(forKey: key) == nil { store.set(value, forKey: key) }
            }
            store.set(true, forKey: "booru.preferencesSeparated")
        }
        return store
    }()

    static var defaults: UserDefaults {
        #if DEBUG
        if ContentUITestSupport.enabled { return ContentUITestSupport.defaults }
        #endif
        return ContentPreferences.defaults
    }

    /// Swipe Up for Work Information in Continuous Scroll is off by default. Earlier builds could
    /// leave it on, so it is switched off once; turning it back on afterwards sticks.
    static func applyDefaultChanges() {
        let store = ContentPreferences.defaults
        guard !store.bool(forKey: "reader.informationSwipeDefaultOff") else { return }
        store.removeObject(forKey: "reader.continuousPreviewSwipe")
        store.set(true, forKey: "reader.informationSwipeDefaultOff")
    }

    static let doubleTapZoomKey = "reader.doubleTapZoom"
    static let continuousTranslationKey = "reader.continuousTranslation"
    /// On by default: a work with a version in the preferred language shows a banner in the viewer.
    static let versionBannerKey = "reader.versionBanner"
    /// On by default: translation stays on while pages turn and the on-device model reads each page
    /// with the ones before it. Off, Translate shows Apple's standard translation of one page.
    static var continuousTranslation: Bool {
        get { defaults.object(forKey: continuousTranslationKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: continuousTranslationKey) }
    }
    /// Comics pages zoom on a double tap unless a person turned it off.
    static var doubleTapZooms: Bool { defaults.object(forKey: doubleTapZoomKey) as? Bool ?? true }
}

enum ReaderMode: String, CaseIterable, Identifiable {
    case horizontal, vertical, continuous
    var id: String { rawValue }
    var title: String {
        switch self {
        case .horizontal: return L10n.text("Horizontal Paging")
        case .vertical: return L10n.text("Vertical Paging")
        case .continuous: return L10n.text("Continuous Scroll")
        }
    }
}

enum MangaThumbnailOpening: Equatable {
    case viewer, information
    static let preferenceKey = "manga.showInformationBeforeReading"
    static func stored(in defaults: UserDefaults = ReaderPreferences.defaults) -> Self {
        defaults.bool(forKey: preferenceKey) ? .information : .viewer
    }
    func route(for id: Int64, context: DiscoveryContext) -> ContentRoute {
        self == .information ? .discoveredGallery(id, context) : .discoveredReader(id, 1, context)
    }
    func url(for id: Int64) -> String {
        self == .information ? MangaUrls.galleryUrl(for: id) : MangaUrls.readerUrl(for: id)
    }
}

enum ReaderResumeBehavior: String, CaseIterable, Identifiable {
    case ask, continueReading, fromBeginning
    var id: String { rawValue }
    var title: String {
        switch self {
        case .ask: L10n.text("Ask Before Continuing")
        case .continueReading: L10n.text("Continue Reading")
        case .fromBeginning: L10n.text("Start from Beginning")
        }
    }

    static func stored(in defaults: UserDefaults) -> Self {
        Self(rawValue: defaults.string(forKey: "reader.resumeBehavior") ?? "") ?? .ask
    }

    /// Only the first page read is nothing to continue from, so it opens without asking.
    func opening(initial: Int, saved: Int, resumesProgress: Bool) -> ReaderOpening {
        guard resumesProgress, initial <= 1, saved > 1 else { return .page(max(1, initial)) }
        switch self {
        case .ask: return .confirmation(saved)
        case .continueReading: return .page(saved)
        case .fromBeginning: return .page(1)
        }
    }
}

enum ReaderOpening: Equatable {
    case page(Int), confirmation(Int)
    var page: Int {
        switch self { case .page(let page), .confirmation(let page): page }
    }
    var needsConfirmation: Bool {
        if case .confirmation = self { return true }
        return false
    }
    var initialPage: Int { needsConfirmation ? 1 : page }
    func resolved(continuing: Bool) -> Self { .page(continuing ? page : 1) }
}

/// The viewer's settings as a sheet over the reader, or from anywhere that presents one.
struct ReaderSettingsView: View {
    var booru = false
    var onShowGuide: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ReaderSettingsForm(booru: booru, onShowGuide: onShowGuide)
                .scrollContentBackground(.hidden)
                .background(Color(uiColor: .systemGroupedBackground))
                .toolbarBackground(Color(uiColor: .systemGroupedBackground), for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
                .navigationTitle(L10n.text("Viewer Detail Settings")).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() }.accessibilityIdentifier("reader.settings.done") } }
        }
        .presentationBackground(Color(uiColor: .systemGroupedBackground))
    }
}

/// The viewer's options, shown in the reader's sheet and as the Viewer page of Settings.
struct ReaderSettingsForm: View {
    var booru = false
    private var onShowGuide: (() -> Void)?
    @State private var guideQueued = false
    @SwiftUI.AppStorage("reader.resumeBehavior", store: ReaderPreferences.defaults) private var resumeBehavior = ReaderResumeBehavior.ask.rawValue
    @SwiftUI.AppStorage(BooruImageQuality.viewerKey, store: ReaderPreferences.booruDefaults) private var imageQuality = BooruImageQuality.automatic
    @SwiftUI.AppStorage("booru.showNotes", store: ReaderPreferences.booruDefaults) private var showNotes = true
    @SwiftUI.AppStorage(ReaderLayout.pagesKey, store: ReaderPreferences.defaults) private var pagesPerSpread = ReaderLayout.automatic
    @SwiftUI.AppStorage(ReaderLayout.coverKey, store: ReaderPreferences.defaults) private var coverAlone = true
    @SwiftUI.AppStorage("reader.autoAdvance", store: ReaderPreferences.defaults) private var autoAdvance = false
    @SwiftUI.AppStorage("reader.autoSeconds", store: ReaderPreferences.defaults) private var autoSeconds = 10.0
    @SwiftUI.AppStorage("reader.mode", store: ReaderPreferences.defaults) private var mode = ReaderMode.horizontal.rawValue
    @SwiftUI.AppStorage("reader.rtl", store: ReaderPreferences.defaults) private var rtl = false
    @SwiftUI.AppStorage("reader.bottomMenu", store: ReaderPreferences.defaults) private var bottomMenu = false
    @SwiftUI.AppStorage("reader.pageNumber", store: ReaderPreferences.defaults) private var pageNumber = false
    @SwiftUI.AppStorage("reader.keepAwake", store: ReaderPreferences.defaults) private var keepAwake = true
    @SwiftUI.AppStorage("reader.prefetch", store: ReaderPreferences.defaults) private var prefetch = 3
    @SwiftUI.AppStorage("reader.dimming", store: ReaderPreferences.defaults) private var dimming = 0.0
    @SwiftUI.AppStorage("reader.tapNavigation", store: ReaderPreferences.defaults) private var tapNavigation = true
    @SwiftUI.AppStorage(ReaderPreferences.doubleTapZoomKey, store: ReaderPreferences.defaults) private var doubleTapZoom = true
    @SwiftUI.AppStorage(ReaderPreferences.versionBannerKey, store: ReaderPreferences.defaults) private var versionBanner = true
    @SwiftUI.AppStorage("reader.continuousBackSwipe", store: ReaderPreferences.defaults) private var continuousBackSwipe = false
    @SwiftUI.AppStorage("reader.continuousWorkSwipe", store: ReaderPreferences.defaults) private var continuousWorkSwipe = false
    @SwiftUI.AppStorage("reader.continuousPreviewSwipe", store: ReaderPreferences.defaults) private var continuousInformationSwipe = false

    init(booru: Bool = false, onShowGuide: (() -> Void)? = nil) {
        self.booru = booru
        self.onShowGuide = onShowGuide
        let preferences = booru ? ReaderPreferences.booruDefaults : ReaderPreferences.defaults
        _pagesPerSpread = SwiftUI.AppStorage(wrappedValue: ReaderLayout.automatic, ReaderLayout.pagesKey, store: preferences)
        _autoAdvance = SwiftUI.AppStorage(wrappedValue: false, "reader.autoAdvance", store: preferences)
        _autoSeconds = SwiftUI.AppStorage(wrappedValue: 10.0, "reader.autoSeconds", store: preferences)
        _mode = SwiftUI.AppStorage(wrappedValue: ReaderMode.horizontal.rawValue, "reader.mode", store: preferences)
        _rtl = SwiftUI.AppStorage(wrappedValue: false, "reader.rtl", store: preferences)
        _bottomMenu = SwiftUI.AppStorage(wrappedValue: false, "reader.bottomMenu", store: preferences)
        _pageNumber = SwiftUI.AppStorage(wrappedValue: false, "reader.pageNumber", store: preferences)
        _keepAwake = SwiftUI.AppStorage(wrappedValue: true, "reader.keepAwake", store: preferences)
        _prefetch = SwiftUI.AppStorage(wrappedValue: 3, "reader.prefetch", store: preferences)
        _dimming = SwiftUI.AppStorage(wrappedValue: 0.0, "reader.dimming", store: preferences)
        _tapNavigation = SwiftUI.AppStorage(wrappedValue: true, "reader.tapNavigation", store: preferences)
        _doubleTapZoom = SwiftUI.AppStorage(wrappedValue: true, ReaderPreferences.doubleTapZoomKey, store: preferences)
    }

    var body: some View {
            Form {
                if !booru {
                    Section(L10n.text("Reading Progress")) {
                        Picker(L10n.text("When Reopening a Work"), selection: $resumeBehavior) {
                            ForEach(ReaderResumeBehavior.allCases) { Text($0.title).tag($0.rawValue) }
                        }.accessibilityIdentifier("reader.settings.resumeBehavior")
                    }
                }
                Section(L10n.text("Page Navigation")) {
                    if !booru {
                        Picker(L10n.text("Reading Mode"), selection: $mode) {
                            ForEach(ReaderMode.allCases) { Text($0.title).tag($0.rawValue) }
                        }.accessibilityIdentifier("reader.settings.mode")
                        if mode == ReaderMode.continuous.rawValue {
                            Toggle(isOn: $continuousBackSwipe) {
                                SettingsHelpLabel("Swipe Right to Go Back", help: "In Continuous Scroll, swipe right from the left edge of the safe area to return to the list. Off by default. Swiping elsewhere can still change works if that option is on.")
                            }.accessibilityIdentifier("reader.settings.backSwipe")
                            Toggle(isOn: $continuousWorkSwipe) {
                                SettingsHelpLabel("Swipe Left or Right to Change Works", help: "Switches between works already loaded in the current list. Turn off to keep horizontal swipes from changing works.")
                            }.accessibilityIdentifier("reader.settings.workSwipe")
                            Toggle(isOn: $continuousInformationSwipe) {
                                SettingsHelpLabel("Swipe Up for Work Information", help: "Swipe up from the bottom of a page to open its work information. Off by default in Continuous Scroll so you can scroll without opening a sheet.")
                            }.accessibilityIdentifier("reader.settings.continuousInformationSwipe")
                        }
                        HStack {
                            SettingsHelpLabel("Pages per View", help: "Automatic shows two pages side by side when the screen is wider than it is tall, such as an iPad or iPhone Duo on its side, and one page otherwise. Continuous Scroll shows one page per row.")
                            Spacer()
                            Picker(L10n.text("Pages per View"), selection: $pagesPerSpread) {
                                Text(L10n.text("Automatic")).tag(ReaderLayout.automatic)
                                ForEach(1...4, id: \.self) { Text(L10n.text("Pages: %@", String(describing: $0))).tag($0) }
                            }.labelsHidden().pickerStyle(.menu).accessibilityIdentifier("reader.settings.spread")
                        }
                        if mode != ReaderMode.continuous.rawValue && (pagesPerSpread == ReaderLayout.automatic || pagesPerSpread == 2) {
                            Toggle(isOn: $coverAlone) {
                                SettingsHelpLabel("Show the Cover Alone", help: "When two pages show side by side, the first page shows by itself and the pages after it pair up as in a printed book, so a picture drawn across two facing pages meets in the middle.")
                            }.accessibilityIdentifier("reader.settings.coverAlone")
                        }
                    }
                    Toggle(L10n.text("Read Right to Left"), isOn: $rtl).accessibilityIdentifier("reader.settings.rtl")
                    Toggle(L10n.text("Tap the Sides to Turn Pages"), isOn: $tapNavigation)
                    NavigationLink { ViewerGestureSettings(booru: booru) } label: {
                        Text(L10n.text("Gestures in the Viewer"))
                    }.accessibilityIdentifier("reader.settings.gestures")
                }
                if booru {
                    Section(L10n.text("Media")) {
                        Toggle(L10n.text("Show Notes on Images"), isOn: $showNotes)
                        HStack {
                            SettingsHelpLabel("Image Quality", help: "How large each picture loads in the viewer. Automatic shows the website’s viewing-size sample. Low uses smaller copies to save data. High loads a full-size copy where the website keeps one lighter than the original, and Highest always loads full size. Original loads the uploaded file. Larger pictures use more data and take longer to load. Saving and downloading always keep the original.")
                            Spacer()
                            Picker(L10n.text("Image Quality"), selection: $imageQuality) {
                                ForEach(BooruImageQuality.allCases) { Text($0.title).tag($0) }
                            }.labelsHidden().pickerStyle(.menu).accessibilityIdentifier("reader.settings.imageQuality")
                        }
                    }
                }
                // The translation options live in Settings → Language & Translation (each mode its own); this opens that page.
                Section(L10n.text("Translation")) {
                    NavigationLink { SettingsCategoryPage(category: .language, booru: booru) } label: {
                        Label(L10n.text("Language & Translation Settings"), systemImage: "character.bubble")
                    }.accessibilityIdentifier("reader.settings.translationSettings")
                }
                Section(L10n.text("Display")) {
                    Toggle(isOn: $bottomMenu) {
                        SettingsHelpLabel("Show Quick Menu at Bottom", help: "Keeps the viewer’s quick actions visible along the bottom of the screen.")
                    }.accessibilityIdentifier("reader.settings.bottomMenu")
                    Toggle(L10n.text("Show Page Number"), isOn: $pageNumber)
                    if !booru {
                        Toggle(isOn: $versionBanner) {
                            SettingsHelpLabel("Preferred Language Version Banner", help: "When a work also comes in your preferred language, a banner at the bottom of the viewer opens that version. Close it with X; it returns the next time you open the viewer. The preferred language is set in Language settings.")
                        }.accessibilityIdentifier("reader.settings.versionBanner")
                    }
                    Toggle(L10n.text("Keep Screen Awake While Reading"), isOn: $keepAwake)
                    VStack(alignment: .leading) {
                        Text(L10n.text("Dim Screen"))
                        Slider(value: $dimming, in: 0...0.65).accessibilityLabel(L10n.text("Dim Screen"))
                    }
                }
                Section(L10n.text("Auto Advance")) {
                    Toggle(isOn: $autoAdvance) {
                        SettingsHelpLabel("Auto Advance", help: "Turns pages at your chosen interval. Pauses while a menu, settings, translation or zoom is open, and stops at the last page.")
                    }.accessibilityIdentifier("reader.settings.auto")
                    Stepper(L10n.text("Advance every %@ seconds", String(describing: Int(autoSeconds))), value: $autoSeconds, in: 2...120, step: 1)
                        .accessibilityIdentifier("reader.settings.seconds").disabled(!autoAdvance)
                }
                if !booru {
                    Section(L10n.text("Loading Options")) {
                        HStack {
                            SettingsHelpLabel("Prefetch Pages", help: "Loads upcoming pages in advance so they open faster. Uses extra data and keeps the images in memory only.")
                            Spacer()
                            Picker(L10n.text("Prefetch Pages"), selection: $prefetch) {
                            Text(L10n.text("Off")).tag(0)
                            Text(L10n.text("2 Pages")).tag(2)
                            Text(L10n.text("3 Pages")).tag(3)
                            Text(L10n.text("5 Pages")).tag(5)
                            }.labelsHidden()
                        }
                    }
                }
                Section(L10n.text("Gesture Guide")) {
                    SettingsHelpLabel("Viewer Gestures", help: booru
                        ? "Tap the center for the quick menu, hold to save, and tap the sides or swipe to change images. Double tap or pinch to zoom. Swipe up from the bottom for details, or swipe down at original zoom to close. For videos, tap with two fingers to open the quick menu."
                        : "Tap the center for the quick menu, hold to save, and double tap or pinch to zoom. Open Work Information from the quick menu or swipe up from the bottom. In Continuous Scroll, enable that gesture above; drag down from the top handle to close.")
                    Button(L10n.text("Reader Guide")) {
                        if let onShowGuide { onShowGuide() }
                        else {
                            (booru ? ReaderPreferences.booruDefaults : ReaderPreferences.defaults).set(false, forKey: "reader.helpHidden")
                            guideQueued = true
                        }
                    }.accessibilityIdentifier("reader.settings.help")
                }
                Section { SettingsResetButton(booru: booru, viewerOnly: true) }
            }
            .accessibilityIdentifier("reader.settingsForm")
        .alert(L10n.text("Reader Guide"), isPresented: $guideQueued) {
            Button(L10n.text("OK"), role: .cancel) {}
        } message: { Text(L10n.text("The guide will appear over the next work you open.")) }
    }
}

enum ReaderGuideStep: Int, CaseIterable, Identifiable {
    case navigation, tools, exit
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .navigation: L10n.text("Tap the Center")
        case .tools: L10n.text("Your Quick Menu")
        case .exit: L10n.text("Pull Down to Close")
        }
    }
}

struct ReaderGuideSession {
    private(set) var step: ReaderGuideStep?
    private(set) var hasStarted = false
    mutating func start() { hasStarted = true; step = .navigation }
    mutating func openedMenu() { if step == .navigation { step = .tools } }
    mutating func advance() {
        guard let step else { return }
        self.step = ReaderGuideStep(rawValue: step.rawValue + 1)
    }
    mutating func finish() { step = nil }
}

struct ReaderGuideConfiguration: Equatable {
    let booru: Bool
    let continuous: Bool
    let vertical: Bool
    let rtl: Bool
    let tapNavigation: Bool
    let informationSwipe: Bool
    init(booru: Bool, defaults: UserDefaults) {
        self.booru = booru
        let mode = ReaderMode(rawValue: defaults.string(forKey: "reader.mode") ?? "") ?? .horizontal
        continuous = !booru && mode == .continuous
        vertical = !booru && mode != .horizontal
        rtl = defaults.bool(forKey: "reader.rtl")
        tapNavigation = defaults.object(forKey: "reader.tapNavigation") as? Bool ?? true
        informationSwipe = booru || ReaderInformationReveal.isEnabled(mode: mode.rawValue, continuousOptIn: defaults.bool(forKey: "reader.continuousPreviewSwipe"))
    }
    func instruction(for step: ReaderGuideStep) -> String {
        switch step {
        case .navigation:
            L10n.text(continuous ? "Scroll to read. Tap the center to open your menu." : tapNavigation
                ? "Tap the sides to turn pages. Tap the center to open your menu."
                : "Swipe to turn pages. Tap the center to open your menu.")
        case .tools:
            L10n.text("Open work information, save or translate here. Change how you read in Viewer Detail Settings.")
        case .exit:
            L10n.text(continuous ? "Pull down from the top reading area to return to the list. Move back up to cancel."
                : "Pull the work down to return to the list. Move back up to cancel. Zoom out first.")
        }
    }
}

struct ReaderGuideMenuBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = nextValue() ?? value }
}

/// A coach mark over the real reader. Only the tip card intercepts touches.
struct ReaderGuideOverlay: View {
    let step: ReaderGuideStep
    let configuration: ReaderGuideConfiguration
    var menuBounds: Anchor<CGRect>?
    let next: () -> Void
    let finish: () -> Void

    var body: some View {
        GeometryReader { safeArea in
          GeometryReader { geometry in
            let rect = highlight(in: geometry, safeTop: safeArea.safeAreaInsets.top)
            ZStack {
                ReaderGuideSpotlight(rect: rect).fill(.black.opacity(0.65), style: FillStyle(eoFill: true))
                    .allowsHitTesting(false)
                RoundedRectangle(cornerRadius: 20).strokeBorder(.white.opacity(0.95), lineWidth: 2)
                    .frame(width: rect.width, height: rect.height).position(x: rect.midX, y: rect.midY)
                    .allowsHitTesting(false)
                if step == .navigation {
                    Image(systemName: "hand.tap.fill").font(.system(size: 36)).foregroundStyle(.white)
                        .position(x: rect.midX, y: rect.midY).allowsHitTesting(false).accessibilityHidden(true)
                } else if step == .exit {
                    Image(systemName: "arrow.down").font(.title.bold()).foregroundStyle(.white)
                        .position(x: rect.midX, y: rect.midY).allowsHitTesting(false).accessibilityHidden(true)
                }
                VStack {
                    if step != .tools { Spacer(minLength: 16) }
                    ReaderGuideTip(step: step, message: configuration.instruction(for: step), next: next, finish: finish)
                        .frame(maxWidth: 420)
                    if step == .tools { Spacer(minLength: 16) }
                }
                .padding(.leading, safeArea.safeAreaInsets.leading + 20)
                .padding(.trailing, safeArea.safeAreaInsets.trailing + 20)
                .padding(.top, safeArea.safeAreaInsets.top + 24)
                .padding(.bottom, safeArea.safeAreaInsets.bottom + 24)
            }
          }.ignoresSafeArea()
        }.accessibilityIdentifier("reader.help.overlay")
    }
    private func highlight(in geometry: GeometryProxy, safeTop: CGFloat) -> CGRect {
        let width = geometry.size.width, height = geometry.size.height
        if step == .tools, let menuBounds { return geometry[menuBounds].insetBy(dx: -4, dy: -4) }
        if step == .exit { return CGRect(x: 12, y: safeTop, width: width - 24, height: 64) }
        return CGRect(x: width * 0.3, y: height * 0.29, width: width * 0.4, height: height * 0.27)
    }
}

private struct ReaderGuideSpotlight: Shape {
    let rect: CGRect
    func path(in bounds: CGRect) -> Path {
        var path = Path(bounds)
        path.addRoundedRect(in: rect, cornerSize: CGSize(width: 20, height: 20))
        return path
    }
}

private struct ReaderGuideTip: View {
    let step: ReaderGuideStep
    let message: String
    let next: () -> Void
    let finish: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.text("Step %@ of %@", String(step.rawValue + 1), "3"))
                    .font(.subheadline).foregroundStyle(.white.opacity(0.7))
                Spacer()
                Button(action: finish) { Image(systemName: "xmark").frame(width: 32, height: 32).contentShape(Rectangle()) }
                    .accessibilityLabel(L10n.text("Skip Guide")).accessibilityIdentifier("reader.help.close")
            }
            Text(step.title).font(.title2.bold())
            Text(message).font(.body).fixedSize(horizontal: false, vertical: true)
            Button(L10n.text(step == .exit ? "Start Reading" : "Next Tip"), action: next)
                .buttonStyle(.borderedProminent).tint(.accentColor).controlSize(.large).frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityIdentifier("reader.help.next")
        }
        .padding(20).foregroundStyle(.white).tint(.white)
        .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 24))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain).accessibilityIdentifier("reader.help.tip")
    }
}

enum ReaderLayout {
    static let pagesKey = "reader.pagesPerSpread"
    /// Pages per View's Automatic choice, the default.
    static let automatic = 0
    /// How many pages a spread shows. Automatic shows two side by side when the viewer is wider
    /// than tall, as on an iPad or an iPhone Duo turned on its side: a portrait page is as tall as
    /// the screen either way, so the second page fills space that would otherwise be black.
    /// Continuous Scroll fits pages to the width, so it keeps one per row for long strips.
    static func resolved(_ preference: Int, size: CGSize, mode: String) -> Int {
        guard preference == automatic else { return count(preference) }
        return mode != ReaderMode.continuous.rawValue && size.width > size.height ? 2 : 1
    }
    /// The foreground window's size, for the first layout before the viewer measures itself.
    @MainActor static var windowSize: CGSize {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.windows.first(where: \.isKeyWindow)?.bounds.size ?? scene?.screen.bounds.size ?? .zero
    }
    static func count(_ value: Int) -> Int { min(4, max(1, value)) }
    static let coverKey = "reader.coverAlone"
    /// Two-page spreads keep the cover by itself, then pair 2–3, 4–5…, as a printed book opens, so facing
    /// pages drawn as one picture meet in the middle. Only for two pages a view in the paged modes.
    static func coverAlone(_ preference: Bool, count: Int, mode: String) -> Bool {
        preference && Self.count(count) == 2 && mode != ReaderMode.continuous.rawValue
    }
    /// Pages wider than tall, by the sizes the website gave: a picture drawn across two facing pages, scanned
    /// as one. A spread shows one by itself, as a printed book shows it across both pages. Only the website's
    /// sizes count, never a loaded image's, so spreads stay put while pages load (a page without a size is upright).
    static func widePages(_ pages: [GalleryPage]) -> Set<Int> {
        var wide = Set<Int>()
        for (index, page) in pages.enumerated() where page.height > 0 && Double(page.width) > Double(page.height) * wideRatio {
            wide.insert(index)
        }
        return wide
    }
    /// How much wider than tall a page must be to show alone: a little, so a square page still pairs.
    static let wideRatio = 1.15
    /// How many pages the spread starting at `start` would show with no end to the work.
    private static func span(at start: Int, count: Int, coverAlone: Bool, wide: Set<Int>) -> Int {
        if coverAlone && start == 0 { return 1 }
        if wide.contains(start) { return 1 }
        var length = 1
        while length < Self.count(count), !wide.contains(start + length) { length += 1 }
        return length
    }
    /// Whether spreads follow the fixed pattern, with no wide page to break it.
    private static func regular(count: Int, wide: Set<Int>) -> Bool { wide.isEmpty || Self.count(count) == 1 }
    /// Every spread's start up to and including the one holding `page`.
    private static func starts(through page: Int, count: Int, coverAlone: Bool, wide: Set<Int>) -> [Int] {
        var result: [Int] = []
        var spread = 0
        while spread <= page {
            result.append(spread)
            spread += span(at: spread, count: count, coverAlone: coverAlone, wide: wide)
        }
        return result
    }
    /// Where the spread holding `page` starts.
    static func start(_ page: Int, count: Int, coverAlone: Bool = false, wide: Set<Int> = []) -> Int {
        let page = max(0, page)
        guard regular(count: count, wide: wide) else { return starts(through: page, count: count, coverAlone: coverAlone, wide: wide).last ?? 0 }
        if coverAlone { return page == 0 ? 0 : (page - 1) / 2 * 2 + 1 }
        return page / Self.count(count) * Self.count(count)
    }
    /// How many pages the spread starting at `start` shows: the cover or a wide page alone, the last spread what is left.
    static func length(at start: Int, count: Int, total: Int, coverAlone: Bool = false, wide: Set<Int> = []) -> Int {
        let full = regular(count: count, wide: wide) ? (coverAlone && start == 0 ? 1 : Self.count(count))
            : span(at: max(0, start), count: count, coverAlone: coverAlone, wide: wide)
        return max(1, min(full, total - start))
    }
    /// The start of the spread `delta` spreads from the one starting at `start`, not kept inside the work.
    static func step(from start: Int, delta: Int, count: Int, coverAlone: Bool = false, wide: Set<Int> = []) -> Int {
        if !regular(count: count, wide: wide) {
            if delta >= 0 {
                var spread = start
                for _ in 0..<delta { spread += span(at: spread, count: count, coverAlone: coverAlone, wide: wide) }
                return spread
            }
            let all = starts(through: max(0, start), count: count, coverAlone: coverAlone, wide: wide)
            let at = (all.lastIndex { $0 <= start } ?? 0) + delta
            return at >= 0 ? all[at] : at
        }
        guard coverAlone else { return start + delta * Self.count(count) }
        var spread = start
        for _ in 0..<abs(delta) {
            if delta > 0 { spread = spread == 0 ? 1 : spread + 2 } else { spread = spread <= 1 ? spread - 1 : spread - 2 }
        }
        return spread
    }
    static func next(_ page: Int, delta: Int, count: Int, total: Int, coverAlone: Bool = false, wide: Set<Int> = []) -> Int {
        let moved = step(from: start(page, count: count, coverAlone: coverAlone, wide: wide), delta: delta, count: count, coverAlone: coverAlone, wide: wide)
        return min(max(0, moved), start(max(0, total - 1), count: count, coverAlone: coverAlone, wide: wide))
    }
    static func initialPage(_ initial: Int, saved: Int, total: Int, count: Int, coverAlone: Bool = false, wide: Set<Int> = []) -> Int {
        let preferred = initial > 1 ? initial : max(initial, saved)
        let page = min(max(1, preferred) - 1, max(0, total - 1))
        return start(page, count: count, coverAlone: coverAlone, wide: wide)
    }
}

/// Lets a removal made by accident come back to where it was, for as long as the app runs.
struct RemovedBookmark {
    let folders: [Int64]
    let note: String?
}

@MainActor
enum ContentBookmarkAction {
    /// `site` is the website the work is shown from, kept as where it was saved from: the work
    /// has the same number everywhere, but not every website carries it.
    /// `known` is what a list already shows of a work whose pages were never loaded, saved until the website fills the rest.
    static func toggle(id: Int64, gallery: NativeGallery?, env: AppEnvironment, images: PageImageStore? = nil, context: DiscoveryContext = .unknown, site: String = ComicSites.active, known: ReadingQueueItem? = nil) throws -> WorkSaveResult {
        if let work = try env.database.getWork(galleryId: id), try !env.database.isOnlyInDownloads(galleryId: id) {
            let folders = try env.database.folderIDs(galleryId: id)
            try env.database.deleteWork(galleryId: id)
            env.removedBookmarks[id] = RemovedBookmark(folders: folders, note: work.note)
            return .removed(.comics)
        }
        return try save(id: id, gallery: gallery, env: env, images: images, context: context, site: site, known: known)
    }

    static func save(id: Int64, gallery: NativeGallery?, env: AppEnvironment, images: PageImageStore? = nil, context: DiscoveryContext = .unknown, site: String = ComicSites.active, known: ReadingQueueItem? = nil) throws -> WorkSaveResult {
        if try env.database.getWork(galleryId: id) != nil {
            // Kept only for its download: bookmarking puts it in the save folder, out of Downloads.
            guard try env.database.isOnlyInDownloads(galleryId: id) else { return .unchanged(.comics) }
            let folder = try env.database.defaultSaveFolder()
            if let folderID = folder.id { try env.database.addWork(galleryId: id, folderID: folderID); env.savedFolders[id] = folderID }
            UsageRecorder.shared.add(.saves, .comics)
            return .added(.comics)
        }
        let removed = env.removedBookmarks.removeValue(forKey: id)
        let existing = Set(try env.database.listFolders().compactMap(\.id))
        let restored = (removed?.folders ?? []).filter(existing.contains)
        let folder = try restored.first ?? env.database.defaultSaveFolder().id
        env.savedFolders[id] = folder
        _ = try env.database.upsertWork(galleryId: id, folderId: folder,
            title: gallery?.title ?? known.flatMap { $0.title.isEmpty ? nil : $0.title }, artists: gallery?.artists.joined(separator: ", ") ?? known.flatMap { $0.artists.isEmpty ? nil : $0.artists },
            language: gallery?.language, type: gallery?.type, tags: gallery?.tags.joined(separator: ", "), metadataSource: "remote", site: site,
            pageCount: gallery?.displayedPageCount ?? known?.pages, discoveryContext: context)
        for folder in restored.dropFirst() { try env.database.addWork(galleryId: id, folderID: folder) }
        if let note = removed?.note { try env.database.setNote(galleryId: id, note: note) }
        if let gallery, let page = gallery.pages.first, let images {
            Task {
                do {
                    let image = try await images.load(page, galleryID: id, thumbnail: true)
                    guard try env.database.getWork(galleryId: id) != nil, let data = image.jpegData(compressionQuality: 0.9) else { return }
                    let url = AppStorage.thumbsDirURL.appendingPathComponent("native_\(id).jpg")
                    try data.write(to: url, options: .atomic)
                    try env.database.setThumb(galleryId: id, status: "ready", path: url.path, page: 1)
                } catch { env.startCoverQueue() }
            }
        }
        #if DEBUG
        if !ContentUITestSupport.enabled && !ContentUITestSupport.unitTestsEnabled { env.startCoverQueue() }
        #else
        env.startCoverQueue()
        #endif
        UsageRecorder.shared.add(.saves, .comics)
        return .added(.comics)
    }
}


/// Shared result and presentation for saves from feeds, recommendations and readers.
enum WorkSaveResult: Equatable {
    case added(TasteMode), removed(TasteMode), unchanged(TasteMode), failed
    static func accessibilityValue(saved: Bool, mode: TasteMode) -> String {
        L10n.text(mode == .comics ? (saved ? "Bookmarked" : "Not bookmarked") : (saved ? "Saved" : "Not favorited"))
    }
    static func actionTitle(saved: Bool, mode: TasteMode) -> String {
        L10n.text(mode == .comics ? (saved ? "Remove Bookmark" : "Bookmark") : (saved ? "Remove Favorite" : "Add Favorite"))
    }
    var message: String {
        switch self {
        case .added(.comics): L10n.text("Saved to bookmarks")
        case .removed(.comics): L10n.text("Bookmark removed")
        case .unchanged: L10n.text("Already bookmarked")
        case .added(.booru): L10n.text("Saved to Favorites")
        case .removed(.booru): L10n.text("Favorite removed")
        case .failed: L10n.text("Unable to save. Please try again.")
        }
    }
    var icon: String {
        switch self {
        case .added(.comics), .unchanged(.comics): "bookmark.fill"
        case .removed(.comics): "bookmark.slash"
        case .added(.booru), .unchanged(.booru): "heart.fill"
        case .removed(.booru): "heart.slash"
        case .failed: "exclamationmark.circle"
        }
    }
    var color: Color {
        switch self {
        case .added(.comics), .unchanged(.comics): .yellow
        case .added(.booru), .unchanged(.booru): .pink
        case .removed: .secondary
        case .failed: .orange
        }
    }
}
struct WorkSaveFeedback: Identifiable {
    let id = UUID()
    let result: WorkSaveResult
    /// The saved comic, while its folder can still be changed from this notice.
    var galleryID: Int64?
    /// The saved image, while its folder can still be changed from this notice.
    var post: BooruPost?
    /// Names the folder a person just chose for the work.
    var folder: String?
    /// Whether the notice offers to change the saved work's folder.
    var changesFolder: Bool { galleryID != nil || post != nil }
    var message: String { folder.map { L10n.text("Saved to folder '%@'", $0) } ?? result.message }
    @MainActor init(_ result: WorkSaveResult, galleryID: Int64? = nil, folder: String? = nil, post: BooruPost? = nil) {
        self.result = result
        self.folder = folder
        if result == .added(.comics) { self.galleryID = galleryID }
        if result == .added(.booru) { self.post = post }
        Self.haptic(result)
        if UIAccessibility.isVoiceOverRunning { UIAccessibility.post(notification: .announcement, argument: message) }
    }
    @MainActor static func haptic(_ result: WorkSaveResult) {
        switch result {
        case .added: UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .removed, .unchanged: UISelectionFeedbackGenerator().selectionChanged()
        case .failed: UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }
    @MainActor static func perform(galleryID: Int64? = nil, post: BooruPost? = nil, _ action: () throws -> WorkSaveResult) -> Self {
        do { return Self(try action(), galleryID: galleryID, post: post) } catch { return Self(.failed) }
    }
}
@MainActor enum BooruFavoriteAction {
    static func toggle(_ post: BooruPost, store: BooruStore, context: DiscoveryContext) throws -> WorkSaveResult {
        try store.toggleFavorite(post, context: context)
        return store.isFavorite(post) ? .added(.booru) : .removed(.booru)
    }
}
private struct WorkSaveFeedbackModifier: ViewModifier {
    @Binding var feedback: WorkSaveFeedback?
    let identifier: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var filing: WorkFolderTarget?
    @State private var filed: (id: Int64, folder: String)?
    @State private var filingPost: BooruPost?
    @State private var filedPost: (post: BooruPost, folder: String)?
    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let feedback {
                HStack(spacing: 12) {
                    Label { Text(feedback.message).font(.subheadline.weight(.semibold)).lineLimit(1) } icon: {
                        Image(systemName: feedback.result.icon).foregroundStyle(feedback.result.color)
                    }
                    .accessibilityElement(children: .ignore).accessibilityLabel(feedback.message)
                    .accessibilityIdentifier(identifier)
                    if feedback.changesFolder {
                        Button(L10n.text("Change Folder")) {
                            if let id = feedback.galleryID { filing = WorkFolderTarget(id: id) } else { filingPost = feedback.post }
                            self.feedback = nil
                        }
                        .font(.subheadline.weight(.semibold)).fixedSize().accessibilityIdentifier(identifier + ".folder")
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 12)
                .background(.regularMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                .padding(16).allowsHitTesting(feedback.changesFolder)
                .accessibilityElement(children: .contain)
                .transition(.opacity.combined(with: reduceMotion ? .identity : .scale(scale: 0.96)))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: feedback?.id)
        .task(id: feedback?.id) {
            guard let current = feedback else { return }
            do { try await Task.sleep(for: .seconds(current.changesFolder ? 5 : 3)); feedback = nil } catch { }
        }
        .announcesNotice(feedback.map { $0.changesFolder ? $0.message + ". " + L10n.text("Change Folder") : $0.message }, id: feedback?.id)
        .appSheet(item: $filing, onDismiss: {
            guard let filed else { return }
            feedback = WorkSaveFeedback(.added(.comics), galleryID: filed.id, folder: filed.folder)
            self.filed = nil
        }) { target in
            WorkFolderSheet(galleryID: target.id) { filed = (target.id, $0) }
        }
        .appSheet(item: $filingPost, onDismiss: {
            guard let filedPost else { return }
            feedback = WorkSaveFeedback(.added(.booru), folder: filedPost.folder, post: filedPost.post)
            self.filedPost = nil
        }) { post in
            BooruFolderPicker(post: post) { filedPost = (post, $0) }
        }
    }
}
extension View {
    func workSaveFeedback(_ feedback: Binding<WorkSaveFeedback?>, identifier: String) -> some View {
        modifier(WorkSaveFeedbackModifier(feedback: feedback, identifier: identifier))
    }

    /// A notice that comes and goes on its own is also spoken by VoiceOver, once, when it appears.
    func announcesNotice(_ message: String?, id: AnyHashable? = nil) -> some View {
        onChange(of: NoticeKey(message: message, id: id)) { _, key in
            guard let message = key.message, !message.isEmpty else { return }
            AccessibilityNotification.Announcement(message).post()
        }
    }
}

private struct NoticeKey: Equatable {
    let message: String?
    let id: AnyHashable?
}


/// Matches the compact gray grabber used by work-details sheets.
struct ReaderDismissHandle: View {
    let identifier: String
    let dismiss: () -> Void
    var body: some View {
        Capsule().fill(Color(uiColor: .systemGray2))
            .frame(width: 60, height: 4)
            .padding(.top, 6)
            .frame(maxWidth: .infinity)
            .environment(\.colorScheme, .dark)
            .allowsHitTesting(false)
            .accessibilityIdentifier(identifier)
            .accessibilityLabel(L10n.text("Swipe down to exit the work"))
            .accessibilityAddTraits(.isButton).accessibilityAction { dismiss() }
    }
}

/// What a thumbnail does for each gesture, chosen in Settings for each mode. A comic opens on a
/// tap, joins Up Next on a double tap and is bookmarked on a hold; an image opens on a tap, does
/// nothing on a double tap and is added to favorites on a hold, unless changed.
enum ThumbnailAction: String, CaseIterable, Identifiable {
    case open, details, bookmark, upNext, favorite, folder, none
    var id: String { rawValue }
    var title: String {
        switch self {
        case .open: L10n.text("Open")
        case .details: L10n.text("Work Details")
        case .bookmark: L10n.text("Bookmark")
        case .upNext: L10n.text("Add to Up Next")
        case .favorite: L10n.text("Favorite")
        case .folder: L10n.text("Save to Folder")
        case .none: L10n.text("No Action")
        }
    }
}

enum ThumbnailGesture: String, CaseIterable, Identifiable {
    case tap, doubleTap, hold
    var id: String { rawValue }
    var title: String {
        switch self {
        case .tap: L10n.text("Tap")
        case .doubleTap: L10n.text("Double Tap")
        case .hold: L10n.text("Touch and Hold")
        }
    }
    /// Comics keep theirs with the reader's options; image mode keeps its own.
    func key(booru: Bool = false) -> String { (booru ? "booru.gesture." : "manga.gesture.") + rawValue }
    static func store(booru: Bool = false) -> UserDefaults { booru ? ReaderPreferences.booruDefaults : ReaderPreferences.defaults }
    func standard(booru: Bool = false) -> ThumbnailAction {
        switch self {
        case .tap: .open
        case .doubleTap: booru ? .none : .upNext
        case .hold: booru ? .favorite : .bookmark
        }
    }
    /// A tap must always do something, or a work could not be opened at all.
    func choices(booru: Bool = false) -> [ThumbnailAction] {
        let all: [ThumbnailAction] = booru ? [.open, .favorite, .folder, .none] : [.open, .details, .bookmark, .upNext, .none]
        return self == .tap ? all.filter { $0 != .none } : all
    }
    func action(booru: Bool = false, in defaults: UserDefaults? = nil) -> ThumbnailAction {
        let stored = (defaults ?? Self.store(booru: booru)).string(forKey: key(booru: booru)).flatMap(ThumbnailAction.init(rawValue:))
        return stored.flatMap { choices(booru: booru).contains($0) ? $0 : nil } ?? standard(booru: booru)
    }
}

/// What a gesture inside the viewer does, chosen in the viewer settings for each mode. The
/// viewer keeps taps, swipes, pinches and the pull to close for itself; these three are free.
enum ViewerAction: String, CaseIterable, Identifiable {
    case zoom, bookmark, favorite, folder, download, share, details, previews, menu, translate, none
    var id: String { rawValue }
    var title: String {
        switch self {
        case .zoom: L10n.text("Zoom In or Out")
        case .bookmark: L10n.text("Bookmark")
        case .favorite: L10n.text("Favorite")
        case .folder: L10n.text("Save to Folder")
        case .download: L10n.text("Download Work")
        case .share: L10n.text("Share")
        case .details: L10n.text("Work Details")
        case .previews: L10n.text("Preview")
        case .menu: L10n.text("Quick Menu")
        case .translate: L10n.text("Translate")
        case .none: L10n.text("No Action")
        }
    }
    /// Offered to VoiceOver as a custom action of the page: zoom and the quick menu already are.
    var isCustomAction: Bool { ![.zoom, .menu, .none].contains(self) }
}

enum ViewerGesture: String, CaseIterable, Identifiable {
    case hold, doubleTap, twoFingerTap
    var id: String { rawValue }
    var title: String {
        switch self {
        case .hold: L10n.text("Touch and Hold")
        case .doubleTap: L10n.text("Double Tap")
        case .twoFingerTap: L10n.text("Two-Finger Tap")
        }
    }
    /// The same key in each mode's store, beside the viewer's other options.
    var key: String { "reader.gesture." + rawValue }
    static func store(booru: Bool = false) -> UserDefaults { booru ? ReaderPreferences.booruDefaults : ReaderPreferences.defaults }
    /// Today's behaviour: a hold saves the work or image, a double tap zooms, two fingers do nothing.
    func standard(booru: Bool = false) -> ViewerAction {
        switch self {
        case .hold: booru ? .favorite : .bookmark
        case .doubleTap: .zoom
        case .twoFingerTap: .none
        }
    }
    func choices(booru: Bool = false) -> [ViewerAction] {
        let shared: [ViewerAction] = booru
            ? [.favorite, .folder, .download, .share, .details, .menu, .translate, .none]
            : [.bookmark, .download, .share, .details, .previews, .menu, .translate, .none]
        return self == .doubleTap ? [.zoom] + shared : shared
    }
    /// A double tap follows the older Double Tap to Zoom switch: off, it does nothing, and taps
    /// stop waiting for a second one.
    func action(booru: Bool = false, in defaults: UserDefaults? = nil) -> ViewerAction {
        let store = defaults ?? Self.store(booru: booru)
        if self == .doubleTap, store.object(forKey: ReaderPreferences.doubleTapZoomKey) as? Bool == false { return .none }
        let stored = store.string(forKey: key).flatMap(ViewerAction.init(rawValue:))
        return stored.flatMap { choices(booru: booru).contains($0) ? $0 : nil } ?? standard(booru: booru)
    }
    func choose(_ action: ViewerAction, booru: Bool = false, in defaults: UserDefaults? = nil) {
        let store = defaults ?? Self.store(booru: booru)
        store.set(action.rawValue, forKey: key)
        // Older versions and the viewer's tap timing read the switch.
        if self == .doubleTap { store.set(action != .none, forKey: ReaderPreferences.doubleTapZoomKey) }
    }
    static func reset(booru: Bool = false, in defaults: UserDefaults? = nil) {
        let store = defaults ?? Self.store(booru: booru)
        for gesture in allCases { store.removeObject(forKey: gesture.key) }
    }
    /// The page's VoiceOver actions for what the gestures do, once each.
    static func customActions(booru: Bool = false, in defaults: UserDefaults? = nil) -> [(gesture: ViewerGesture, action: ViewerAction)] {
        var seen = Set<ViewerAction>()
        return allCases.compactMap { gesture in
            let action = gesture.action(booru: booru, in: defaults)
            guard action.isCustomAction, seen.insert(action).inserted else { return nil }
            return (gesture, action)
        }
    }
}

/// The viewer's gesture actions as VoiceOver custom actions, for viewers drawn outside UIKit pages.
struct ViewerGestureAccessibilityActions: ViewModifier {
    let actions: [(gesture: ViewerGesture, action: ViewerAction)]
    let perform: (ViewerGesture) -> Void
    func body(content: Content) -> some View {
        content.accessibilityActions {
            ForEach(actions, id: \.gesture) { item in
                Button(item.action.title) { perform(item.gesture) }
            }
        }
    }
}

/// The light tap felt when a viewer gesture opens or shows something; saves give their own.
@MainActor enum ViewerGestureFeedback {
    static func triggered(_ action: ViewerAction) {
        guard ![.bookmark, .favorite, .none].contains(action) else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
    /// The system share sheet over whatever the viewer shows.
    static func share(_ item: Any) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard var top = (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.windows.first(where: \.isKeyWindow)?.rootViewController else { return }
        while let presented = top.presentedViewController { top = presented }
        let controller = UIActivityViewController(activityItems: [item], applicationActivities: nil)
        controller.popoverPresentationController?.sourceView = top.view
        controller.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
        top.present(controller, animated: true)
    }
}
