import SwiftUI
import WebKit

struct ReaderPageImage {
    let hash: String
    let image: UIImage
    let fullResolution: Bool
    /// Censor's key when the page is covered (or, until it is, veiled); nil for the page as it is, with Censor off.
    var censor: String? = nil

    static func cached(hash: String, galleryID: Int64 = 0, images: PageImageStore, censor: CensorSettings? = nil) -> Self? {
        if let censor, censor.enabled {
            let key = PageImageStore.censorKey(hash: hash, galleryID: galleryID, settings: censor)
            if let covered = images.cachedCensored(hash: hash, galleryID: galleryID, settings: censor) {
                return .init(hash: hash, image: covered, fullResolution: true, censor: key)
            }
            // Until the covered page is ready only a strong blur of it shows, never the page itself.
            let original = images.cachedImage(hash: hash) ?? images.cachedImage(hash: hash, thumbnail: true)
            return original.flatMap(CensorVeil.shared.veilSized).map { .init(hash: hash, image: $0, fullResolution: false, censor: key) }
        }
        if let image = images.cachedImage(hash: hash) { return .init(hash: hash, image: image, fullResolution: true) }
        if let image = images.cachedImage(hash: hash, thumbnail: true) { return .init(hash: hash, image: image, fullResolution: false) }
        return nil
    }

    func satisfies(_ hash: String, censor: String? = nil) -> Bool { self.hash == hash && fullResolution && self.censor == censor }
}

/// A zoom the page asks of the strip it sits in, for Continuous Scroll, where the whole strip zooms.
enum ReaderSharedZoom {
    /// One step in or out about the middle, for VoiceOver.
    case step(closer: Bool)
    /// A double tap at this point in window coordinates.
    case toggle(at: CGPoint)
}

struct ReaderPageView: View {
    let page: GalleryPage
    let galleryID: Int64
    let images: PageImageStore
    let tap: (CGFloat) -> Void
    let gesture: (ViewerGesture) -> Void
    var viewport: (CGRect, CGFloat) -> Void = { _, _ in }
    var isActive: Bool
    /// What VoiceOver calls the page and how it turns pages from it.
    var paging: ReaderAccessiblePaging?
    /// The size of the image shown, preview or full page, whenever it changes.
    var measured: (CGSize) -> Void = { _ in }
    var sharedZoom: ((ReaderSharedZoom) -> Void)?
    var sharedScale: CGFloat = 1
    /// In the paged modes: a long page is shown at a readable size and scrolled through.
    var longPage: ReaderLongPageContext?
    @Environment(ReaderTranslationSession.self) private var translation: ReaderTranslationSession?
    @State private var loadedImage: ReaderPageImage?
    @State private var error: String?
    @State private var retry = 0

    init(page: GalleryPage, galleryID: Int64, images: PageImageStore, tap: @escaping (CGFloat) -> Void, gesture: @escaping (ViewerGesture) -> Void, viewport: @escaping (CGRect, CGFloat) -> Void = { _, _ in }, isActive: Bool = true, paging: ReaderAccessiblePaging? = nil, measured: @escaping (CGSize) -> Void = { _ in }, sharedZoom: ((ReaderSharedZoom) -> Void)? = nil, sharedScale: CGFloat = 1, longPage: ReaderLongPageContext? = nil) {
        self.paging = paging
        self.longPage = longPage
        self.measured = measured
        self.sharedZoom = sharedZoom
        self.sharedScale = sharedScale
        self.page = page
        self.galleryID = galleryID
        self.images = images
        self.tap = tap
        self.gesture = gesture
        self.viewport = viewport
        self.isActive = isActive
        _loadedImage = State(initialValue: ReaderPageImage.cached(hash: page.hash, galleryID: galleryID, images: images, censor: CensorState.shared.settings))
    }

    /// Censor's key for this page while Censor is on: the page shown must have been covered under it.
    private var censorKey: String? {
        let censor = CensorState.shared.settings
        return censor.enabled ? PageImageStore.censorKey(hash: page.hash, galleryID: galleryID, settings: censor) : nil
    }

    var body: some View {
        let censorKey = censorKey
        Group {
            if let shown = loadedImage, shown.hash == page.hash, censorKey == nil || shown.censor != nil {
                ZoomablePageView(image: shown.image, tap: tap, gesture: gesture, viewport: viewport, contentID: page.hash,
                                 translation: translation?.balloons(for: page.hash) ?? [], translationStyle: translation?.style ?? ReaderTranslationStyle(),
                                 translationProgress: translation?.progress(for: page.hash),
                                 paging: paging, sharedZoom: sharedZoom, sharedScale: sharedScale, longPage: sharedZoom == nil ? longPage : nil)
                    .overlay(alignment: .bottom) {
                        if let error {
                            Button { retry += 1 } label: {
                                Label(error, systemImage: "arrow.clockwise").font(.caption).padding(10)
                                    .background(.black.opacity(0.75), in: Capsule())
                            }.foregroundStyle(.white).padding(12)
                        }
                    }
            } else {
                GeometryReader { geometry in
                    Group {
                        if let error { ContentFailureView(message: error) { retry += 1 }.preferredColorScheme(.dark) }
                        else { ProgressView().tint(.white) }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture(coordinateSpace: .local) { point in tap(point.x / max(1, geometry.size.width)) }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(paging?.label ?? "")
                    .accessibilityAction(named: L10n.text("Quick Menu")) { tap(0.5) }
                    .accessibilityActions {
                        if let paging {
                            Button(L10n.text("Next Page")) { paging.turn(1) }
                            Button(L10n.text("Previous Page")) { paging.turn(-1) }
                        }
                    }
                }
            }
        }
        .background(.black)
        .task(id: "\(page.hash):\(retry):\(isActive):\(censorKey ?? "")", priority: .userInitiated) {
            guard isActive, loadedImage?.satisfies(page.hash, censor: censorKey) != true else { return }
            error = nil
            let censor = CensorState.shared.settings
            if loadedImage?.hash != page.hash || loadedImage?.censor != censorKey {
                loadedImage = ReaderPageImage.cached(hash: page.hash, galleryID: galleryID, images: images, censor: censor)
            }
            if loadedImage?.satisfies(page.hash, censor: censorKey) == true { return }
            do {
                let loaded = try await images.load(page, galleryID: galleryID)
                try Task.checkCancellation()
                guard let censorKey else { loadedImage = .init(hash: page.hash, image: loaded, fullResolution: true); return }
                // Censor on: a strong blur while the page is checked, then the covered page. A failed check stays blurred.
                if loadedImage?.hash != page.hash || loadedImage?.censor != censorKey, let veiled = CensorVeil.shared.veilSized(loaded) {
                    loadedImage = .init(hash: page.hash, image: veiled, fullResolution: false, censor: censorKey)
                }
                let covered = try await images.censored(page, galleryID: galleryID, settings: censor)
                try Task.checkCancellation()
                loadedImage = .init(hash: page.hash, image: covered, fullResolution: true, censor: censorKey)
            }
            catch {
                guard !Task.isCancelled else { return }
                self.error = (error as? CensorError)?.errorDescription ?? ContentError.message(error)
            }
        }
        .onChange(of: loadedImage?.hash == page.hash ? loadedImage?.image.size : nil, initial: true) { _, size in
            if let size { measured(size) }
        }
        .onDisappear { loadedImage = nil }
    }
}

struct ZoomablePageView: UIViewRepresentable {
    let image: UIImage
    let tap: (CGFloat) -> Void
    let gesture: (ViewerGesture) -> Void
    var viewport: (CGRect, CGFloat) -> Void = { _, _ in }
    var contentID: String?
    /// Translated balloons laid over the page, zooming and panning with it.
    var translation: [ReaderTextRegion] = []
    var translationStyle = ReaderTranslationStyle()
    /// The page's AI translation on its way (skeleton UI), nil when none is.
    var translationProgress: ReaderTranslationProgress?
    var paging: ReaderAccessiblePaging?
    var sharedZoom: ((ReaderSharedZoom) -> Void)?
    var sharedScale: CGFloat = 1
    var longPage: ReaderLongPageContext?
    /// Observed so a change in the viewer settings reaches pages already open.
    @SwiftUI.AppStorage(ReaderPreferences.doubleTapZoomKey, store: ReaderPreferences.defaults) private var doubleTapZoom = true
    @SwiftUI.AppStorage(ViewerGesture.hold.key, store: ReaderPreferences.defaults) private var holdAction = ""
    @SwiftUI.AppStorage(ViewerGesture.doubleTap.key, store: ReaderPreferences.defaults) private var doubleTapAction = ""
    @SwiftUI.AppStorage(ViewerGesture.twoFingerTap.key, store: ReaderPreferences.defaults) private var twoFingerAction = ""
    func makeUIView(context: Context) -> PageScrollView { PageScrollView() }
    func updateUIView(_ view: PageScrollView, context: Context) {
        view.tap = tap
        view.gesture = gesture
        view.viewport = viewport
        view.sharedZoom = sharedZoom
        view.sharedDisplayScale = sharedScale
        let maximum: CGFloat = sharedZoom == nil ? 5 : 1
        if view.maximumZoomScale != maximum {
            view.maximumZoomScale = maximum
            view.pinchGestureRecognizer?.isEnabled = sharedZoom == nil
            // The strip pans and pinches; the page only takes taps and holds.
            view.isScrollEnabled = sharedZoom == nil
        }
        _ = (doubleTapZoom, holdAction, doubleTapAction, twoFingerAction)
        view.setGestureActions(Dictionary(uniqueKeysWithValues: ViewerGesture.allCases.map { ($0, $0.action()) }))
        view.setLongPage(longPage)
        view.update(image: image, contentID: contentID)
        view.setTranslation(translation, style: translationStyle)
        view.setTranslationProgress(translationProgress, style: translationStyle)
        view.setPaging(paging)
    }
}

/// How a page of the viewer reads to VoiceOver and turns from it: "Page 3 of 20", Next Page and Previous Page in reading
/// order, and a three-finger swipe the way the pages run.
struct ReaderAccessiblePaging {
    let label: String
    /// +1 for the next page in reading order, -1 for the one before.
    let turn: (Int) -> Void
    var vertical = false
    var rtl = false

    static func label(page: Int, total: Int) -> String { L10n.text("Page %@ of %@", String(page), String(total)) }

    /// The step a three-finger swipe makes, or nil when it does not turn a page here.
    static func step(for direction: UIAccessibilityScrollDirection, vertical: Bool, rtl: Bool) -> Int? {
        switch direction {
        case .next: return 1
        case .previous: return -1
        case .up: return vertical ? 1 : nil
        case .down: return vertical ? -1 : nil
        case .left: return vertical ? nil : rtl ? -1 : 1
        case .right: return vertical ? nil : rtl ? 1 : -1
        @unknown default: return nil
        }
    }
}

/// The page picture. VoiceOver zooms it with a swipe up or down.
final class AccessibleZoomImageView: UIImageView {
    var zoom: (Bool) -> Void = { _ in }
    override func accessibilityIncrement() { zoom(true) }
    override func accessibilityDecrement() { zoom(false) }
}

final class PageScrollView: UIScrollView, UIScrollViewDelegate {
    let imageView = AccessibleZoomImageView()
    private var paging: ReaderAccessiblePaging?
    var tap: (CGFloat) -> Void = { _ in }
    var gesture: (ViewerGesture) -> Void = { _ in }
    var viewport: (CGRect, CGFloat) -> Void = { _, _ in }
    private var previousSize = CGSize.zero
    private var contentID: String?
    var geometryChanged: () -> Void = {}
    var sharedZoom: ((ReaderSharedZoom) -> Void)?
    var sharedDisplayScale: CGFloat = 1 {
        didSet {
            guard oldValue != sharedDisplayScale else { return }
            updateAccessibilityZoom()
            updateTextSharpness()
        }
    }
    /// Translated text keeps sharp edges when the strip around the page is zoomed.
    private func updateTextSharpness() {
        let scale = (window?.screen.scale ?? 3) * max(1, sharedDisplayScale)
        for label in translationLabels + translationOutlines.compactMap({ $0 }) where label.contentScaleFactor != scale {
            label.contentScaleFactor = scale
        }
    }
    var usesExternalGestures = false
    /// Set in the paged modes, where a long page scrolls (`ReaderLongPage`); nil shows every page fitted.
    private var longPage: ReaderLongPageContext?
    /// Which way the page shown scrolls at zoom 1, when it is a long page.
    private(set) var longAxis: ReaderLongPage.Axis?
    private var lockedScrollViews: [ObjectIdentifier] = []
    private struct ParentScrollLock {
        weak var view: UIScrollView?
        let wasEnabled: Bool
        var owners: Set<ObjectIdentifier>
    }
    private static var parentLocks: [ObjectIdentifier: ParentScrollLock] = [:]

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateAncestorScrolling(lock: window != nil && zoomScale > 1.01)
    }
    private func updateAncestorScrolling(lock: Bool) {
        let owner = ObjectIdentifier(self)
        if lock {
            guard lockedScrollViews.isEmpty else { return }
            Self.parentLocks = Self.parentLocks.filter { $0.value.view != nil }
            var ancestor = superview
            while let current = ancestor {
                if let scroll = current as? UIScrollView {
                    let key = ObjectIdentifier(scroll)
                    var entry = Self.parentLocks[key] ?? ParentScrollLock(view: scroll, wasEnabled: scroll.isScrollEnabled, owners: [])
                    entry.owners.insert(owner)
                    Self.parentLocks[key] = entry
                    lockedScrollViews.append(key)
                    scroll.isScrollEnabled = false
                }
                ancestor = current.superview
            }
        } else {
            for key in lockedScrollViews {
                guard var entry = Self.parentLocks[key] else { continue }
                entry.owners.remove(owner)
                if entry.owners.isEmpty {
                    entry.view?.isScrollEnabled = entry.wasEnabled
                    Self.parentLocks.removeValue(forKey: key)
                } else { Self.parentLocks[key] = entry }
            }
            lockedScrollViews.removeAll()
        }
    }

    init() {
        super.init(frame: .zero)
        backgroundColor = .black
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = 5
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        imageView.accessibilityIdentifier = "reader.image"
        imageView.accessibilityLabel = L10n.text("Page image")
        imageView.isAccessibilityElement = true
        imageView.accessibilityTraits = [.image, .adjustable]
        imageView.zoom = { [weak self] closer in self?.accessibleZoom(closer) }
        addSubview(imageView)
        longPress.minimumPressDuration = 0.55
        addGestureRecognizer(longPress)
        twoFingerTap.numberOfTouchesRequired = 2
        addGestureRecognizer(twoFingerTap)
        setGestureActions(Dictionary(uniqueKeysWithValues: ViewerGesture.allCases.map { ($0, $0.action()) }), force: true)
        panGestureRecognizer.isEnabled = false
    }
    private lazy var twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(twoFingerTapped))
    private var gestureActions: [ViewerGesture: ViewerAction] = [:]
    /// What the free gestures do. A double tap is only waited for when it does something.
    func setGestureActions(_ actions: [ViewerGesture: ViewerAction], force: Bool = false) {
        guard force || actions != gestureActions else { return }
        gestureActions = actions
        let detectsDouble = actions[.doubleTap, default: .zoom] != .none
        if force || detectsDouble != (doubleTap != nil) { installTaps(doubleTapZoom: detectsDouble) }
        longPress.isEnabled = actions[.hold, default: .none] != .none
        twoFingerTap.isEnabled = actions[.twoFingerTap, default: .none] != .none
        updateAccessibilityActions()
    }
    private func updateAccessibilityActions() {
        let actions = gestureActions
        var custom = [UIAccessibilityCustomAction(name: L10n.text("Quick Menu"), target: self, selector: #selector(accessibleMenu))]
        var seen = Set<ViewerAction>()
        for gesture in ViewerGesture.allCases {
            let action = actions[gesture, default: .none]
            guard action.isCustomAction, seen.insert(action).inserted else { continue }
            custom.append(UIAccessibilityCustomAction(name: action.title) { [weak self] _ in self?.gesture(gesture); return true })
        }
        if paging != nil {
            // Named for what they do, in reading order, whichever side of the screen turns the page.
            custom.append(UIAccessibilityCustomAction(name: L10n.text("Next Page")) { [weak self] _ in self?.paging?.turn(1); return true })
            custom.append(UIAccessibilityCustomAction(name: L10n.text("Previous Page")) { [weak self] _ in self?.paging?.turn(-1); return true })
        } else {
            custom.append(UIAccessibilityCustomAction(name: L10n.text("Tap Right"), target: self, selector: #selector(accessibleNext)))
            custom.append(UIAccessibilityCustomAction(name: L10n.text("Tap Left"), target: self, selector: #selector(accessiblePrevious)))
        }
        imageView.accessibilityCustomActions = custom
    }

    func setPaging(_ paging: ReaderAccessiblePaging?) {
        let changed = (self.paging == nil) != (paging == nil)
        self.paging = paging
        imageView.accessibilityLabel = paging?.label ?? L10n.text("Page image")
        if changed { updateAccessibilityActions() }
    }

    /// Zooms in or out by one step about the middle of what is shown.
    private func accessibleZoom(_ closer: Bool) {
        if let sharedZoom { sharedZoom(.step(closer: closer)); return }
        let scale = min(maximumZoomScale, max(minimumZoomScale, closer ? zoomScale * 1.5 : zoomScale / 1.5))
        guard abs(scale - zoomScale) > 0.001 else { return }
        setZoomScale(scale, animated: !UIAccessibility.isReduceMotionEnabled)
        UIAccessibility.post(notification: .announcement, argument: "\(Int((scale * 100).rounded()))%")
    }

    /// A three-finger swipe turns the page the way pages run, unless the page is zoomed and can move itself.
    /// A long page first moves a screen at a time along its length.
    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        if let paging, zoomScale <= 1.01, let axis = longAxis,
           let step = ReaderAccessiblePaging.step(for: direction, vertical: axis == .vertical, rtl: paging.rtl), stepWithin(step) {
            UIAccessibility.post(notification: .pageScrolled, argument: paging.label)
            return true
        }
        guard let paging, zoomScale <= 1.01,
              let step = ReaderAccessiblePaging.step(for: direction, vertical: paging.vertical, rtl: paging.rtl) else {
            return super.accessibilityScroll(direction)
        }
        paging.turn(step)
        return true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    private lazy var longPress = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
    private var translation: [ReaderTextRegion] = []
    private var translationStyle = ReaderTranslationStyle()
    private var translationLabels: [UILabel] = []
    private var translationBackgrounds: [TranslationBubbleView] = []
    /// The original lettering painted out (comic text models), under the labels.
    private var translationPatches: [[UIImageView]] = []
    /// Outlines behind labels set on the art.
    private var translationOutlines: [UILabel?] = []
    private var translationLayoutSize = CGSize.zero
    /// The translation on its way, drawn step by step until it comes (ReaderTranslationSkeleton.swift).
    private var skeleton: TranslationSkeletonView?
    func setTranslationProgress(_ progress: ReaderTranslationProgress?, style: ReaderTranslationStyle) {
        guard let progress else {
            skeleton?.finish(after: revealedTranslation ? 0.15 : 0)
            skeleton = nil
            return
        }
        if skeleton == nil {
            let view = TranslationSkeletonView(frame: imageView.bounds)
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            // Under the translation: its patches are the same as the translation's, so while it fades the new text
            // shows over the fading lines instead of behind them.
            imageView.insertSubview(view, at: 0)
            skeleton = view
        }
        skeleton?.update(progress, style: style)
    }
    /// The last translation set faded in over its skeleton.
    private var revealedTranslation = false
    /// Text and its padded background are children of the image so both zoom and pan with it.
    func setTranslation(_ regions: [ReaderTextRegion], style: ReaderTranslationStyle = ReaderTranslationStyle()) {
        guard regions != translation || style != translationStyle else { return }
        // A translation that comes while its skeleton shows fades in balloon by balloon; one already at hand
        // (a page translated before, a style change) shows at once.
        let reveals = skeleton?.isShowing == true && !regions.isEmpty && regions != translation
        revealedTranslation = reveals
        translation = regions; translationStyle = style
        translationLabels.forEach { $0.removeFromSuperview() }
        translationBackgrounds.forEach { $0.removeFromSuperview() }
        translationPatches.joined().forEach { $0.removeFromSuperview() }
        translationOutlines.forEach { $0?.removeFromSuperview() }
        translationPatches = regions.map { region in
            (region.placement?.patches ?? []).compactMap { patch in
                guard let image = UIImage(data: patch.png) else { return nil }
                let view = UIImageView(image: image)
                view.contentMode = .scaleToFill
                view.isUserInteractionEnabled = false
                view.alpha = style.opacity
                imageView.addSubview(view)
                return view
            }
        }
        translationBackgrounds = regions.map { _ in
            let background = TranslationBubbleView()
            background.isUserInteractionEnabled = false
            imageView.addSubview(background)
            return background
        }
        func makeLabel() -> UILabel {
            let label = UILabel()
            label.numberOfLines = 0
            label.textAlignment = .center
            label.minimumScaleFactor = 0.4
            label.isUserInteractionEnabled = false
            imageView.addSubview(label)
            return label
        }
        translationOutlines = regions.map { region in
            guard region.placement?.outlined == true, !(region.placement?.patches.isEmpty ?? true) else { return nil }
            let outline = makeLabel()
            outline.isAccessibilityElement = false
            return outline
        }
        translationLabels = regions.indices.map { index in
            let label = makeLabel()
            label.accessibilityIdentifier = "reader.translation.text.\(index)"
            label.accessibilityLabel = regions[index].text
            return label
        }
        translationLayoutSize = .zero
        placeTranslation()
        updateTextSharpness()
        if reveals { revealTranslation() }
    }
    /// Each balloon fades in and settles a few points, in reading order. Core Animation only: the views keep their
    /// final values, so a layout pass during the animation moves nothing.
    private func revealTranslation() {
        let now = CACurrentMediaTime()
        for index in translation.indices {
            let begin = now + min(0.6, Double(index) * 0.06)
            // Patches show at once: the skeleton painted the same lettering out already, and fading them would let
            // the original show through for a moment.
            let layers = ([translationBackgrounds[index], translationOutlines[index], translationLabels[index]] as [UIView?])
                .compactMap { $0 }.map(\.layer)
            for layer in layers {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0
                fade.toValue = layer.opacity
                let settle = CASpringAnimation(keyPath: "transform.translation.y")
                settle.fromValue = 5
                settle.toValue = 0
                settle.damping = 16
                let group = CAAnimationGroup()
                group.animations = TranslationSkeletonView.moves ? [fade, settle] : [fade]
                group.duration = 0.45
                group.beginTime = layer.convertTime(now, from: nil) + (begin - now)
                group.fillMode = .backwards
                group.timingFunction = CAMediaTimingFunction(name: .easeOut)
                layer.add(group, forKey: "reveal")
            }
        }
    }
    private func placeTranslation() {
        let size = imageView.bounds.size
        guard size.width > 0, size.height > 0, size != translationLayoutSize else { return }
        translationLayoutSize = size
        let imageBounds = CGRect(origin: .zero, size: size)
        for (index, region) in translation.enumerated() {
            let box = region.placement?.bounds ?? region.bounds
            let frame = CGRect(x: box.minX * size.width, y: (1 - box.maxY) * size.height,
                               width: box.width * size.width, height: box.height * size.height)
            let padded = region.placement == nil ? frame.insetBy(dx: -3, dy: -3) : frame
            let bounded = padded.intersection(imageBounds)
            let label = translationLabels[index], background = translationBackgrounds[index]
            let typeset = !translationPatches[index].isEmpty
            for (view, patch) in zip(translationPatches[index], region.placement?.patches ?? []) {
                view.frame = CGRect(x: patch.area.minX * size.width, y: (1 - patch.area.maxY) * size.height,
                                    width: patch.area.width * size.width, height: patch.area.height * size.height)
            }
            label.isHidden = bounded.isEmpty
            background.isHidden = bounded.isEmpty
            translationOutlines[index]?.isHidden = bounded.isEmpty
            guard !bounded.isEmpty else { continue }
            label.frame = bounded
            let font: UIFont
            let text: String
            if let placement = region.placement {
                // Set no larger than the original characters, when they were measured.
                let largest = placement.characterHeight.map { max(9, $0 * size.height * 1.1) }
                let fitted = ReaderTranslationLabel.fitted(region.text, in: bounded.insetBy(dx: 1, dy: 1), largest: largest)
                font = fitted.font
                text = fitted.text
            } else {
                font = .systemFont(ofSize: ReaderTranslationLabel.fontSize(for: region, in: bounded), weight: .medium)
                text = region.text
            }
            let colors = region.placement?.colors(style: translationStyle) ?? (translationStyle.fill, translationStyle.textColor)
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineBreakMode = .byWordWrapping
            label.adjustsFontSizeToFitWidth = region.placement == nil
            label.attributedText = NSAttributedString(string: text, attributes: [
                .font: font, .paragraphStyle: paragraph, .foregroundColor: colors.1,
            ])
            if let outline = translationOutlines[index] {
                // Drawn behind in the paper's color, a stroke wider than the glyphs' edges.
                outline.frame = bounded
                outline.attributedText = NSAttributedString(string: text, attributes: [
                    .font: font, .paragraphStyle: paragraph, .strokeColor: colors.0.withAlphaComponent(1), .strokeWidth: 16,
                ])
            }
            if typeset {
                // A balloon drawn around the wrapped lines in the paper's colour, so the translation stands apart
                // from what the label crosses (a balloon's outline, a second balloon, the art).
                background.frame = imageBounds
                background.layer.cornerRadius = 0
                background.backgroundColor = .clear
                background.shape.fillColor = colors.0.cgColor
                let drawn = label.textRect(forBounds: bounded, limitedToNumberOfLines: 0)
                background.shape.path = TranslationBubbleView.path(around: label.attributedText ?? NSAttributedString(), in: bounded, font: font,
                                                                   height: drawn.height)
                continue
            }
            background.shape.path = nil

            // The OCR box only constrains layout. The backing follows the wrapped text and its padding.
            let measured = label.sizeThatFits(CGSize(width: bounded.width, height: .greatestFiniteMagnitude))
            let textWidth = min(bounded.width, ceil(measured.width))
            let textHeight = min(bounded.height, ceil(measured.height))
            let textFrame = CGRect(x: bounded.midX - textWidth / 2, y: bounded.midY - textHeight / 2,
                                   width: textWidth, height: textHeight)
            let horizontalPadding = max(6, font.pointSize * 0.55)
            let verticalPadding = max(4, font.pointSize * 0.35)
            background.frame = textFrame.insetBy(dx: -horizontalPadding, dy: -verticalPadding).intersection(imageBounds)
            background.layer.cornerRadius = min(10, verticalPadding + 2)
            background.backgroundColor = colors.0
        }
    }
    private var singleTap: UITapGestureRecognizer?
    private var doubleTap: UITapGestureRecognizer?
    /// Without double tap zoom, quick taps on the sides only turn pages, and a tap no
    /// longer waits to see whether a second one follows.
    private func installTaps(doubleTapZoom: Bool) {
        [singleTap, doubleTap].compactMap { $0 }.forEach(removeGestureRecognizer)
        let single = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        single.require(toFail: longPress)
        if doubleTapZoom {
            let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
            double.numberOfTapsRequired = 2
            single.require(toFail: double)
            addGestureRecognizer(double)
            doubleTap = double
        } else { doubleTap = nil }
        addGestureRecognizer(single)
        singleTap = single
    }
    @objc private func accessibleMenu() -> Bool { reportViewport(); tap(0.5); return true }
    @objc private func accessibleNext() -> Bool { tap(0.9); return true }
    @objc private func accessiblePrevious() -> Bool { tap(0.1); return true }

    func setLongPage(_ context: ReaderLongPageContext?) {
        let changed = (longPage == nil) != (context == nil) || longPage?.index != context?.index || longPage?.rtl != context?.rtl
            || longPage?.steps !== context?.steps
        longPage = context
        if let context { context.steps.register(self, index: context.index) }
        if changed { previousSize = .zero; setNeedsLayout() }
    }

    /// The offsets along an axis that keep the page on screen.
    private func offsetRange(_ axis: ReaderLongPage.Axis) -> ClosedRange<CGFloat> {
        if axis == .vertical {
            return -contentInset.top...max(-contentInset.top, contentSize.height + contentInset.bottom - bounds.height)
        }
        return -contentInset.left...max(-contentInset.left, contentSize.width + contentInset.right - bounds.width)
    }

    /// Moves a screen through a long page in reading order; false at its end, or when the page is not long or is zoomed.
    func stepWithin(_ delta: Int) -> Bool {
        guard zoomScale <= 1.01, let axis = longAxis else { return false }
        let range = offsetRange(axis)
        let offset = axis == .vertical ? contentOffset.y : contentOffset.x
        guard let target = ReaderLongPage.step(delta, axis: axis, rtl: longPage?.rtl ?? false, offset: offset, range: range,
                                               length: axis == .vertical ? bounds.height : bounds.width) else { return false }
        let point = axis == .vertical ? CGPoint(x: contentOffset.x, y: target) : CGPoint(x: target, y: contentOffset.y)
        setContentOffset(point, animated: !UIAccessibility.isReduceMotionEnabled)
        if UIAccessibility.isReduceMotionEnabled { reportViewport() }
        return true
    }

    /// A drag along a long page moves it; one across it, or past the end it has reached, is left to the
    /// pager, which turns the page, and to the swipes that close the viewer or open the work's information.
    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        if recognizer === panGestureRecognizer, zoomScale <= 1.01, let axis = longAxis {
            var movement = panGestureRecognizer.translation(in: self)
            if movement == .zero { movement = panGestureRecognizer.velocity(in: self) }
            let offset = axis == .vertical ? contentOffset.y : contentOffset.x
            guard ReaderLongPage.pansWithin(axis: axis, movement: movement, offset: offset, range: offsetRange(axis)) else { return false }
        }
        return super.gestureRecognizerShouldBegin(recognizer)
    }

    /// A tall page with more above ([down], the finger moving down) or below: the vertical swipe scrolls it, instead of
    /// closing the viewer or opening the work's information.
    func holdsSwipe(down: Bool) -> Bool {
        guard zoomScale <= 1.01, longAxis == .vertical else { return false }
        let range = offsetRange(.vertical)
        return down ? contentOffset.y > range.lowerBound + 0.5 : contentOffset.y < range.upperBound - 0.5
    }

    private func updatePanning() {
        panGestureRecognizer.isEnabled = !usesExternalGestures && (zoomScale > 1.01 || longAxis != nil)
    }

    /// Back at zoom 1, a long page stays where it was along its length, within its ends; any other page shows whole.
    private func restingOffset() -> CGPoint {
        let origin = CGPoint(x: -contentInset.left, y: -contentInset.top)
        guard let axis = longAxis else { return origin }
        let range = offsetRange(axis)
        if axis == .vertical { return CGPoint(x: origin.x, y: min(range.upperBound, max(range.lowerBound, contentOffset.y))) }
        return CGPoint(x: min(range.upperBound, max(range.lowerBound, contentOffset.x)), y: origin.y)
    }

    func update(image: UIImage, contentID: String? = nil) {
        guard imageView.image !== image || self.contentID != contentID else { return }
        // A cached preview and its full-resolution page share image coordinates: pixels are replaced without moving a
        // viewport the reader has already zoomed. Only when they have the same shape, though: a preview of another
        // shape (a cropped or rounded list thumbnail) would leave the page letterboxed in a frame made for the preview,
        // and translated balloons, placed on the frame, off their lettering.
        let preservesViewport = contentID != nil && self.contentID == contentID
            && imageView.image.map { Self.sameShape($0.size, image.size) } == true
        self.contentID = contentID
        imageView.image = image
        if preservesViewport { return }
        previousSize = .zero
        setZoomScale(1, animated: false)
        setNeedsLayout()
    }

    /// Two image sizes of one shape, within rounding (0.4%).
    static func sameShape(_ a: CGSize, _ b: CGSize) -> Bool {
        guard a.width > 0, a.height > 0, b.width > 0, b.height > 0 else { return false }
        return abs((a.width / a.height) / (b.width / b.height) - 1) < 0.004
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != previousSize, bounds.width > 0, bounds.height > 0, let image = imageView.image {
            previousSize = bounds.size
            setZoomScale(1, animated: false)
            longAxis = longPage == nil ? nil : ReaderLongPage.axis(image: image.size, viewport: bounds.size)
            let size = ReaderLongPage.size(image: image.size, viewport: bounds.size, axis: longAxis)
            imageView.frame = CGRect(origin: .zero, size: size)
            contentSize = size
            centerImage()
            updatePanning()
            var offset = CGPoint(x: -contentInset.left, y: -contentInset.top)
            if let axis = longAxis, let longPage {
                let start = ReaderLongPage.start(axis: axis, rtl: longPage.rtl, atEnd: longPage.arrivesAtEnd(), range: offsetRange(axis))
                if axis == .vertical { offset.y = start } else { offset.x = start }
            }
            setContentOffset(offset, animated: false)
            DispatchQueue.main.async { [weak self] in self?.reportViewport() }
        }
        placeTranslation()
        geometryChanged()
    }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        updatePanning()
        centerImage()
        updateAncestorScrolling(lock: zoomScale > 1.01)
        geometryChanged()
    }
    func scrollViewDidScroll(_ scrollView: UIScrollView) { geometryChanged() }
    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) { viewport(.zero, 2) }
    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        if scale <= 1.01 { setContentOffset(restingOffset(), animated: false) }
        reportViewport()
    }
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { reportViewport() }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) { if !decelerate { reportViewport() } }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { reportViewport() }
    private func reportViewport() {
        let visible = convert(bounds, to: imageView).intersection(imageView.bounds)
        guard imageView.bounds.width > 0, imageView.bounds.height > 0, !visible.isNull else { return }
        viewport(CGRect(x: visible.minX / imageView.bounds.width, y: visible.minY / imageView.bounds.height,
                        width: visible.width / imageView.bounds.width, height: visible.height / imageView.bounds.height), zoomScale)
    }
    private func centerImage() {
        // Half a viewport of real scrollable space lets every image edge reach the screen center.
        // Symmetric insets also work for short landscape pages, where vertical movement used to vanish.
        let vertical = zoomScale > 1.01 ? bounds.height / 2 : max(0, (bounds.height - contentSize.height) / 2)
        let horizontal = zoomScale > 1.01 ? bounds.width / 2 : max(0, (bounds.width - contentSize.width) / 2)
        let insets = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
        if contentInset != insets { contentInset = insets }
        updateAccessibilityZoom()
    }
    private func updateAccessibilityZoom() {
        imageView.accessibilityValue = "\(Int((sharedDisplayScale * zoomScale * 100).rounded()))%"
    }
    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        reportViewport()
        // Where the tap lands on screen, zoomed or not: the middle opens the quick menu and the sides turn pages.
        tap((gesture.location(in: self).x - bounds.minX) / max(1, bounds.width))
    }
    @objc private func held(_ gesture: UILongPressGestureRecognizer) {
        if gesture.state == .began { self.gesture(.hold) }
    }
    @objc private func twoFingerTapped() { reportViewport(); gesture(.twoFingerTap) }
    @objc private func doubleTapped(_ gesture: UITapGestureRecognizer) {
        guard gestureActions[.doubleTap, default: .zoom] == .zoom else { reportViewport(); self.gesture(.doubleTap); return }
        if let sharedZoom { sharedZoom(.toggle(at: gesture.location(in: nil))); return }
        if zoomScale > 1.1 { setZoomScale(1, animated: true) }
        else {
            let point = gesture.location(in: imageView)
            let size = CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5)
            zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
        }
    }
}

struct ReaderSpreadView: View {
    let gallery: NativeGallery
    let images: PageImageStore
    let start: Int
    let count: Int
    let rtl: Bool
    let tap: (CGFloat) -> Void
    let gesture: (ViewerGesture) -> Void
    let viewport: (Int, CGRect, CGFloat) -> Void
    var isActive = true
    /// Turns pages for VoiceOver's Next Page and Previous Page; nil where scrolling moves through them.
    var turn: ((Int) -> Void)?
    var vertical = false
    /// A page's image size once it shows, by page index.
    var measured: (Int, CGSize) -> Void = { _, _ in }
    var sharedZoom: ((ReaderSharedZoom) -> Void)?
    var sharedScale: CGFloat = 1
    /// The paged modes' long pages (`ReaderLongPage`); nil keeps every page fitted.
    var steps: ReaderPageSteps?
    /// Whether a page is being reached going back, so a long one opens at its end.
    var arrivesAtEnd: (Int) -> Bool = { _ in false }
    var body: some View {
        let indices = Array(start..<min(gallery.pages.count, start + ReaderLayout.count(count)))
        HStack(spacing: 2) {
            ForEach(rtl ? indices.reversed().map { $0 } : indices, id: \.self) { index in
                let slot = rtl ? indices.count - 1 - (index - start) : index - start
                ReaderPageView(page: gallery.pages[index], galleryID: gallery.id, images: images,
                               tap: { x in
                                   tap((CGFloat(slot) + x) / CGFloat(indices.count))
                               }, gesture: gesture, viewport: { rect, scale in if sharedZoom == nil { viewport(index, rect, scale) } }, isActive: isActive,
                               paging: ReaderAccessiblePaging(label: ReaderAccessiblePaging.label(page: index + 1, total: gallery.pages.count),
                                                              turn: turn ?? { _ in }, vertical: vertical, rtl: rtl),
                               measured: { size in measured(index, size) }, sharedZoom: sharedZoom, sharedScale: sharedScale,
                               longPage: steps.map { steps in
                                   ReaderLongPageContext(index: index, rtl: rtl, arrivesAtEnd: { arrivesAtEnd(index) }, steps: steps)
                               })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

struct ReaderPager: UIViewControllerRepresentable {
    let gallery: NativeGallery
    let images: PageImageStore
    let vertical: Bool
    let rtl: Bool
    @Binding var current: Int
    let tap: (CGFloat) -> Void
    let gesture: (ViewerGesture) -> Void
    let count: Int
    let viewport: (Int, CGRect, CGFloat) -> Void
    var isActive = true
    var turn: ((Int) -> Void)?
    /// Long pages register here, so taps and auto-advance scroll through them before turning.
    var steps: ReaderPageSteps?
    /// Two-page spreads with the cover by itself (`ReaderLayout.coverAlone`).
    var coverAlone = false
    /// Wide pages, each a spread by itself (`ReaderLayout.widePages`).
    var wide: Set<Int> = []

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    /// Pages the spread starting at `start` shows.
    func length(at start: Int) -> Int { ReaderLayout.length(at: start, count: count, total: gallery.pages.count, coverAlone: coverAlone, wide: wide) }
    func makeUIViewController(context: Context) -> UIPageViewController {
        let controller = UIPageViewController(transitionStyle: .scroll, navigationOrientation: vertical ? .vertical : .horizontal)
        controller.view.backgroundColor = .black
        controller.dataSource = context.coordinator
        controller.delegate = context.coordinator
        controller.setViewControllers([context.coordinator.page(current)], direction: .forward, animated: false)
        return controller
    }
    func updateUIViewController(_ controller: UIPageViewController, context: Context) {
        context.coordinator.update(self, controller: controller)
    }
    static func dismantleUIViewController(_ controller: UIPageViewController, coordinator: Coordinator) {
        controller.dataSource = nil
        controller.delegate = nil
        coordinator.pages.removeAll()
    }
    final class PageController: UIHostingController<ReaderSpreadView> {
        let index: Int
        init(index: Int, content: ReaderSpreadView) { self.index = index; super.init(rootView: content); view.backgroundColor = .black; safeAreaRegions = [] }
        @MainActor required dynamic init?(coder aDecoder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    }
    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
        var parent: ReaderPager
        var pages: [Int: PageController] = [:]
        var transitioning = false
        private var transitionStart: Int?
        private var pendingPage: Int?
        /// The spread shown before the current one, to tell a step back from a step on.
        private var cameFrom: Int?
        init(_ parent: ReaderPager) { self.parent = parent }
        func update(_ parent: ReaderPager, controller: UIPageViewController) {
            let activityChanged = self.parent.isActive != parent.isActive
            if self.parent.current != parent.current { cameFrom = self.parent.current }
            self.parent = parent
            // Menu, progress and viewport changes only replace the callbacks held here.
            // Existing hosting roots and their image/zoom state stay intact.
            if activityChanged {
                for (index, page) in pages { page.rootView = content(index) }
            }
            if transitioning {
                if pendingPage != nil || parent.current != transitionStart { pendingPage = parent.current }
                return
            }
            show(parent.current, in: controller)
        }
        private func show(_ index: Int, in controller: UIPageViewController) {
            let shown = controller.viewControllers?.first as? PageController
            if shown?.index != index {
                let forward = index > (shown?.index ?? 0)
                let reversed = parent.rtl && !parent.vertical
                controller.setViewControllers([page(index)], direction: forward != reversed ? .forward : .reverse, animated: false)
            }
            trim(around: index)
        }
        func content(_ index: Int) -> ReaderSpreadView {
            ReaderSpreadView(gallery: parent.gallery, images: parent.images, start: index, count: parent.length(at: index),
                             rtl: parent.rtl, tap: { [weak self] in self?.parent.tap($0) },
                             gesture: { [weak self] in self?.parent.gesture($0) },
                             viewport: { [weak self] in self?.parent.viewport($0, $1, $2) }, isActive: parent.isActive,
                             turn: { [weak self] in self?.parent.turn?($0) }, vertical: parent.vertical,
                             steps: parent.steps, arrivesAtEnd: { [weak self] in self?.arrivesAtEnd($0) ?? false })
        }
        /// A page laid out before the current one is being swiped back to; the current one was reached going
        /// back when the spread after it was shown just before.
        func arrivesAtEnd(_ index: Int) -> Bool {
            let current = parent.current, spread = ReaderLayout.start(index, count: parent.count, coverAlone: parent.coverAlone, wide: parent.wide)
            if spread != current { return spread < current }
            return cameFrom.map { $0 - current == parent.length(at: current) } ?? false
        }
        func page(_ index: Int) -> PageController {
            if let existing = pages[index] { return existing }
            let page = PageController(index: index, content: content(index))
            pages[index] = page
            return page
        }
        func trim(around index: Int) { pages = pages.filter { abs($0.key - index) <= parent.count } }
        func adjacent(_ controller: UIViewController, offset: Int) -> UIViewController? {
            guard let current = controller as? PageController else { return nil }
            let next = ReaderLayout.step(from: current.index, delta: offset * (parent.rtl && !parent.vertical ? -1 : 1),
                                         count: parent.count, coverAlone: parent.coverAlone, wide: parent.wide)
            guard parent.gallery.pages.indices.contains(next) else { return nil }
            return page(next)
        }
        func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? { adjacent(viewController, offset: -1) }
        func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? { adjacent(viewController, offset: 1) }
        func pageViewController(_ pageViewController: UIPageViewController, willTransitionTo pendingViewControllers: [UIViewController]) {
            transitioning = true
            transitionStart = (pageViewController.viewControllers?.first as? PageController)?.index ?? parent.current
            pendingPage = nil
        }
        func pageViewController(_ controller: UIPageViewController, didFinishAnimating finished: Bool, previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
            transitioning = false
            let requested = pendingPage ?? (parent.current != transitionStart ? parent.current : nil)
            transitionStart = nil; pendingPage = nil
            if let requested { show(requested, in: controller) }
            else if let page = controller.viewControllers?.first as? PageController {
                if completed { parent.current = page.index }
                trim(around: page.index)
            }
        }
    }
}

/// How tall each page is for its width in Continuous Scroll. A page's own image wins once it has
/// shown; before that the site's size; and a page the site gave no size (some sites list sizes only
/// for the first preview page) takes the shape of the nearest page that has one, not a square.
enum ReaderPageShape {
    /// A4 portrait, for a work where no page has a known shape yet.
    static let fallback: CGFloat = 1.414

    static func ratio(_ size: CGSize) -> CGFloat? {
        size.width > 0 && size.height > 0 ? size.height / size.width : nil
    }

    static func ratios(pages: [GalleryPage], measured: [Int: CGFloat]) -> [CGFloat] {
        let known: [CGFloat?] = pages.indices.map { index in
            measured[index] ?? ratio(CGSize(width: pages[index].width, height: pages[index].height))
        }
        var result = [CGFloat](repeating: fallback, count: pages.count)
        var previous: CGFloat?
        for index in pages.indices {
            if let value = known[index] { previous = value }
            if let previous { result[index] = previous }
        }
        // Pages before the first known one take its shape.
        if let first = known.firstIndex(where: { $0 != nil }), let value = known[first] {
            for index in 0..<first { result[index] = value }
        }
        return result
    }
}

/// A page far taller or far wider than the place it is shown in, in the paged modes: a long webtoon
/// strip, a panorama. Fitted whole it would be a thin sliver, so it is shown at a readable size, the
/// screen cropping it to a pleasant shape, and the reader scrolls through it before the page turns.
/// Ordinary pages and two-page spreads stay fitted (they never reach `elongation`). Continuous Scroll
/// does not use this: its strip already fits pages to the width and zooms as one.
enum ReaderLongPage {
    enum Axis: Equatable { case vertical, horizontal }
    /// How much more elongated than its place a page must be.
    static let excess: CGFloat = 1.4
    /// How elongated a page must be in itself: twice as tall as wide, or twice as wide as tall. An
    /// ordinary page (about 1.4 tall for 1 wide) and a two-page spread (about 1.4 wide for 1 tall) never are.
    static let elongation: CGFloat = 2
    /// The widest the part shown of a tall page gets, for its height: no wider than square, so a strip
    /// on a landscape iPad or Mac window is not blown up to the full width.
    static let widestTallCrop: CGFloat = 1
    /// The tallest the part shown of a wide page gets, for its width: about a page's shape, so a panorama
    /// on an upright phone is not blown up to the full height.
    static let tallestWideCrop: CGFloat = 1.5
    /// How far a tap, a key or auto-advance moves through a long page, in screens: a little stays in view.
    static let stepFraction: CGFloat = 0.85

    /// Which way a page of `image`'s shape scrolls in a place of `viewport`'s, or nil when it is shown fitted.
    static func axis(image: CGSize, viewport: CGSize) -> Axis? {
        guard image.width > 0, image.height > 0, viewport.width > 0, viewport.height > 0 else { return nil }
        let page = image.height / image.width, place = viewport.height / viewport.width
        if page >= elongation, page >= place * excess { return .vertical }
        if 1 / page >= elongation, place >= page * excess { return .horizontal }
        return nil
    }

    /// The page's size at zoom 1: fitted, or for a long page filling the place across (within the crop limits).
    static func size(image: CGSize, viewport: CGSize, axis: Axis?) -> CGSize {
        guard image.width > 0, image.height > 0, viewport.width > 0, viewport.height > 0 else { return .zero }
        let scale: CGFloat
        switch axis {
        case .vertical: scale = min(viewport.width, viewport.height * widestTallCrop) / image.width
        case .horizontal: scale = min(viewport.height, viewport.width * tallestWideCrop) / image.height
        case nil: scale = min(viewport.width / image.width, viewport.height / image.height)
        }
        return CGSize(width: image.width * scale, height: image.height * scale)
    }

    /// Whether a drag moves within the page. A drag across it, or one past the end it has reached, is
    /// left to the pager (the page turns, as at the end of a zoomed page) or to the swipes that close the viewer.
    /// `movement` is the finger's; `offset` runs over `range` along the axis.
    static func pansWithin(axis: Axis, movement: CGPoint, offset: CGFloat, range: ClosedRange<CGFloat>) -> Bool {
        let along = axis == .vertical ? movement.y : movement.x
        let across = axis == .vertical ? movement.x : movement.y
        guard along != 0 || across != 0 else { return true }
        guard abs(along) > abs(across) else { return false }
        // A finger moving down (or right) shows what is above (or left of) the screen: the offset falls.
        return along > 0 ? offset > range.lowerBound + 0.5 : offset < range.upperBound - 0.5
    }

    /// The offset one step on (`delta` 1) or back (-1) in reading order, or nil when the page has no more
    /// that way and the page turns instead. A wide page read right to left runs from its right end.
    static func step(_ delta: Int, axis: Axis, rtl: Bool, offset: CGFloat, range: ClosedRange<CGFloat>, length: CGFloat) -> CGFloat? {
        let forward: CGFloat = axis == .horizontal && rtl ? -1 : 1
        let target = min(range.upperBound, max(range.lowerBound, offset + forward * CGFloat(delta.signum()) * length * stepFraction))
        return abs(target - offset) < 1 ? nil : target
    }

    /// Where a long page opens: at its start in reading order, or at its end when reached going back.
    static func start(axis: Axis, rtl: Bool, atEnd: Bool, range: ClosedRange<CGFloat>) -> CGFloat {
        (axis == .horizontal && rtl) != atEnd ? range.upperBound : range.lowerBound
    }
}

/// What a page of the paged modes needs to be shown as a long page.
struct ReaderLongPageContext {
    let index: Int
    let rtl: Bool
    /// Whether the page is being reached going back, so it opens at its end. Asked when it is laid out.
    let arrivesAtEnd: () -> Bool
    let steps: ReaderPageSteps
}

/// The long pages laid out in the pager, so a tap on the side, an arrow key or auto-advance first moves
/// through the one on screen and only turns the page at its end.
@MainActor final class ReaderPageSteps {
    private struct Entry { weak var view: PageScrollView? }
    private var views: [Int: Entry] = [:]

    func register(_ view: PageScrollView, index: Int) {
        views = views.filter { $0.value.view != nil && $0.value.view !== view }
        views[index] = Entry(view: view)
    }

    /// Moves a screen through a long page of the spread starting at `start`, in reading order (`delta` 1
    /// forward, -1 back). False when none of its pages can move that way: the page turns.
    func step(_ delta: Int, spread start: Int, count: Int) -> Bool {
        let pages = Array(start..<(start + ReaderLayout.count(count)))
        for index in delta > 0 ? pages : pages.reversed() {
            if let view = views[index]?.view, view.window != nil, view.stepWithin(delta) { return true }
        }
        return false
    }
}

/// Continuous Scroll. The whole strip is one UIKit scroll view that both scrolls and zooms, the
/// way Photos and Files zoom: a pinch grows the pages about the fingers, a double tap zooms in on
/// the tapped point and back out to it, and the pages around stay where they are while zooming.
/// Spreads are hosted only near the screen, so a long work stays light.
struct ReaderContinuousView: View {
    let gallery: NativeGallery
    let images: PageImageStore
    @Binding var current: Int
    let tap: (CGFloat) -> Void
    let gesture: (ViewerGesture) -> Void
    let count: Int
    let rtl: Bool
    let viewport: (Int, CGRect, CGFloat) -> Void
    var isActive = true
    /// The spreads at least a tenth on screen, once scrolling or zooming comes to rest.
    var translationVisibility: ([Int]) -> Void = { _ in }
    /// The page at the middle of the screen once the strip rests, which Retry Translation reads.
    var centerPage: (Int) -> Void = { _ in }
    @Environment(ReaderTranslationSession.self) private var translation: ReaderTranslationSession?

    var body: some View {
        ReaderContinuousStrip(gallery: gallery, images: images, current: $current, tap: tap, gesture: gesture,
                              count: max(1, count), rtl: rtl, viewport: viewport, isActive: isActive,
                              translationVisibility: translationVisibility, centerPage: centerPage, translation: translation)
    }
}

struct ReaderContinuousStrip: UIViewControllerRepresentable {
    let gallery: NativeGallery
    let images: PageImageStore
    let current: Binding<Int>
    let tap: (CGFloat) -> Void
    let gesture: (ViewerGesture) -> Void
    let count: Int
    let rtl: Bool
    let viewport: (Int, CGRect, CGFloat) -> Void
    let isActive: Bool
    let translationVisibility: ([Int]) -> Void
    let centerPage: (Int) -> Void
    let translation: ReaderTranslationSession?

    func makeUIViewController(context: Context) -> ReaderContinuousController { ReaderContinuousController(self) }
    func updateUIViewController(_ controller: ReaderContinuousController, context: Context) { controller.update(self) }
}

/// The scroll view of Continuous Scroll, named so the reader's own swipes leave it alone while zoomed.
final class ReaderStripScrollView: UIScrollView {
    var isZoomedIn: Bool { zoomScale > 1.01 || isZooming || isZoomBouncing }
}

final class ReaderContinuousController: UIViewController, UIScrollViewDelegate {
    static let spacing: CGFloat = 4
    static let maximumZoom: CGFloat = 5
    static let doubleTapZoom: CGFloat = 2.5

    private var config: ReaderContinuousStrip
    let scrollView = ReaderStripScrollView()
    /// Holds every spread at the strip's unzoomed width; the scroll view zooms it as one.
    private let strip = UIView()
    private var hosts: [Int: UIHostingController<AnyView>] = [:]
    /// Height over width of the pages shown so far, from their images.
    private var measured: [Int: CGFloat] = [:]
    private var ratios: [CGFloat] = []
    /// Each spread's frame in the strip at zoom 1.
    private var frames: [CGRect] = []
    private var layoutWidth: CGFloat = 0
    /// Space above the first page for the status bar and Dynamic Island, so nothing covers its top.
    /// Pages chosen from outside the strip also stop just below it.
    private var topInset: CGFloat = 0
    private var needsStripLayout = true
    private var positioned = false
    private var reported: Int
    private var reportedVisible: [Int]?
    private var reportedViewports: Set<Int> = []
    private var reportedCenter: Int?
    /// The zoom the hosted pages were last told, for VoiceOver and sharp translated text.
    private var hostedScale: CGFloat = 1
    /// An animated double tap or VoiceOver zoom is running.
    private var zoomAnimating = false

    init(_ config: ReaderContinuousStrip) {
        self.config = config
        reported = config.current.wrappedValue
        super.init(nibName: nil, bundle: nil)
    }
    @MainActor required dynamic init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var gallery: NativeGallery { config.gallery }
    private var count: Int { config.count }
    private var spreadCount: Int { (gallery.pages.count + count - 1) / count }
    private var zoom: CGFloat { scrollView.zoomScale }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        scrollView.frame = view.bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.delegate = self
        scrollView.backgroundColor = .black
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = Self.maximumZoom
        scrollView.bouncesZoom = true
        scrollView.alwaysBounceVertical = true
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.accessibilityIdentifier = "reader.continuous"
        strip.backgroundColor = .black
        scrollView.addSubview(strip)
        view.addSubview(scrollView)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = view.bounds.width
        guard width > 0, view.bounds.height > 0, !gallery.pages.isEmpty else { return }
        // Known only once the strip is in a window; until then nothing is placed.
        guard let window = view.window else { return }
        let insetChanged = window.safeAreaInsets.top != topInset
        if insetChanged { topInset = window.safeAreaInsets.top; needsStripLayout = true }
        if width != layoutWidth {
            // A new width, such as after rotating, starts unzoomed at the same place in the work.
            let anchor = positioned ? topAnchor() : nil
            if zoom != 1 { scrollView.setZoomScale(1, animated: false) }
            layoutWidth = width
            layoutStrip(keeping: anchor)
        } else if needsStripLayout {
            layoutStrip(keeping: topAnchor())
        }
        if !positioned {
            positioned = true
            show(page: config.current.wrappedValue)
        } else if insetChanged, !scrollView.isTracking, !scrollView.isDecelerating {
            show(page: reported)
        }
    }

    func update(_ new: ReaderContinuousStrip) {
        let old = config
        config = new
        if old.isActive != new.isActive || old.rtl != new.rtl || old.translation !== new.translation
            || old.gallery.pages.count != new.gallery.pages.count {
            if old.gallery.pages.count != new.gallery.pages.count { needsStripLayout = true; view.setNeedsLayout() }
            for (spread, host) in hosts { host.rootView = content(for: spread) }
        }
        // A page chosen outside the strip: continuing, a preview, Go to Page.
        if positioned, new.current.wrappedValue != reported, !scrollView.isTracking, !scrollView.isDecelerating {
            show(page: new.current.wrappedValue)
        }
    }

    // MARK: Layout

    private func layoutStrip(keeping anchor: (spread: Int, fraction: CGFloat)?) {
        needsStripLayout = false
        ratios = ReaderPageShape.ratios(pages: gallery.pages, measured: measured)
        var y = topInset
        frames = (0..<spreadCount).map { spread in
            let start = spread * count
            let indices = start..<min(gallery.pages.count, start + count)
            let ratio = indices.map { ratios[$0] }.max() ?? ReaderPageShape.fallback
            let frame = CGRect(x: 0, y: y, width: layoutWidth, height: (layoutWidth / CGFloat(indices.count) * ratio).rounded())
            y = frame.maxY + Self.spacing
            return frame
        }
        let height = max(1, (frames.last?.maxY ?? 0))
        strip.bounds = CGRect(x: 0, y: 0, width: layoutWidth, height: height)
        strip.center = CGPoint(x: layoutWidth * zoom / 2, y: height * zoom / 2)
        scrollView.contentSize = CGSize(width: layoutWidth * zoom, height: height * zoom)
        for (spread, host) in hosts where frames.indices.contains(spread) && host.view.frame != frames[spread] {
            host.view.frame = frames[spread]
        }
        if let anchor, frames.indices.contains(anchor.spread) {
            let frame = frames[anchor.spread]
            setOffset(x: scrollView.contentOffset.x, y: (frame.minY + anchor.fraction * frame.height) * zoom - topInset)
        }
        updateHosts()
    }

    private func setOffset(x: CGFloat, y: CGFloat) {
        let size = scrollView.contentSize, bounds = scrollView.bounds.size
        let offset = CGPoint(x: min(max(0, x), max(0, size.width - bounds.width)),
                             y: min(max(0, y), max(0, size.height - bounds.height)))
        if scrollView.contentOffset != offset { scrollView.contentOffset = offset }
    }

    /// The part of the strip on screen, in unzoomed strip coordinates.
    private var visibleRect: CGRect {
        CGRect(x: scrollView.contentOffset.x / zoom, y: scrollView.contentOffset.y / zoom,
               width: scrollView.bounds.width / zoom, height: scrollView.bounds.height / zoom)
    }

    /// The spread at this height of the strip.
    private func spread(at y: CGFloat) -> Int? {
        guard !frames.isEmpty else { return nil }
        var lower = 0, upper = frames.count - 1
        while lower < upper {
            let middle = (lower + upper + 1) / 2
            if frames[middle].minY <= y { lower = middle } else { upper = middle - 1 }
        }
        return lower
    }

    private func spreads(from top: CGFloat, to bottom: CGFloat) -> ClosedRange<Int>? {
        guard let first = spread(at: top), let last = spread(at: bottom) else { return nil }
        return first...max(first, last)
    }

    /// The place in the strip at the safe area's top edge; above the first page while it shows whole.
    private func topAnchor() -> (spread: Int, fraction: CGFloat)? {
        let y = visibleRect.minY + topInset / zoom
        guard let spread = spread(at: y) else { return nil }
        let frame = frames[spread]
        return (spread, min(1, (y - frame.minY) / max(1, frame.height)))
    }

    private func show(page: Int) {
        guard !frames.isEmpty else { return }
        let spread = min(frames.count - 1, max(0, page / count))
        reported = spread * count
        setOffset(x: scrollView.contentOffset.x, y: (frames[spread].minY - topInset) * zoom)
        updateHosts()
        settle()
    }

    // MARK: Hosted spreads

    /// `ready` also makes the spreads in that part of the strip, such as where a zoom out is heading.
    private func updateHosts(ready target: CGRect? = nil) {
        guard !frames.isEmpty, scrollView.bounds.height > 0 else { return }
        let visible = target.map { visibleRect.union($0) } ?? visibleRect
        // Spreads within most of a screen are made ready; ones a screen and a half away are let go.
        let margin = visible.height * 0.8
        let keep = visible.height * 1.6
        if let wanted = spreads(from: visible.minY - margin, to: visible.maxY + margin) {
            for spread in wanted where hosts[spread] == nil { host(spread) }
        }
        // A zoom in flight keeps every spread it may still show.
        guard !scrollView.isZooming, !scrollView.isZoomBouncing, !zoomAnimating else { return }
        for (spread, host) in hosts {
            let frame = frames.indices.contains(spread) ? frames[spread] : .null
            guard frame.isNull || frame.maxY < visible.minY - keep || frame.minY > visible.maxY + keep else { continue }
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
            hosts.removeValue(forKey: spread)
        }
    }

    private func host(_ spread: Int) {
        let host = UIHostingController(rootView: content(for: spread))
        host.safeAreaRegions = []
        host.view.backgroundColor = .black
        addChild(host)
        // Made outside any running animation and drawn at once: a spread made during an animated
        // zoom would otherwise grow from an empty frame, showing black and sliding into place.
        UIView.performWithoutAnimation {
            host.view.frame = frames[spread]
            strip.addSubview(host.view)
            host.view.layoutIfNeeded()
        }
        host.didMove(toParent: self)
        hosts[spread] = host
    }

    private func content(for spread: Int) -> AnyView {
        let spreadView = ReaderSpreadView(
            gallery: gallery, images: config.images, start: spread * count, count: count, rtl: config.rtl,
            tap: { [weak self] in self?.config.tap($0) },
            gesture: { [weak self] in self?.config.gesture($0) },
            viewport: { _, _, _ in }, isActive: config.isActive,
            measured: { [weak self] page, size in self?.pageMeasured(page, size: size) },
            sharedZoom: { [weak self] in self?.applyZoom($0) }, sharedScale: hostedScale)
        if let translation = config.translation { return AnyView(spreadView.environment(translation)) }
        return AnyView(spreadView)
    }

    private func pageMeasured(_ page: Int, size: CGSize) {
        guard let ratio = ReaderPageShape.ratio(size), abs((measured[page] ?? 0) - ratio) > 0.005 else { return }
        measured[page] = ratio
        needsStripLayout = true
        view.setNeedsLayout()
    }

    // MARK: Reporting

    private func reportCurrent() {
        // The page at the top is the one reaching the safe area's top edge.
        guard positioned, let spread = spread(at: visibleRect.minY + topInset / zoom + 1) else { return }
        let page = spread * count
        guard page != reported else { return }
        reported = page
        config.current.wrappedValue = page
    }

    /// Once the strip rests: which spreads translation should read, and the part of each page on
    /// screen for the standard translation and the reader's zoom state.
    private func settle() {
        guard positioned, !frames.isEmpty else { return }
        let visible = visibleRect
        var spreads: [Int] = []
        if let range = self.spreads(from: visible.minY, to: visible.maxY) {
            for spread in range {
                let shared = frames[spread].intersection(visible)
                if !shared.isNull, shared.height >= frames[spread].height * 0.1 { spreads.append(spread) }
            }
        }
        // The page under the middle of the screen: in a spread, the one whose side holds it.
        let middle = CGPoint(x: visible.midX, y: visible.midY)
        if let spread = spread(at: middle.y) {
            let start = spread * count
            let indices = Array(start..<min(gallery.pages.count, start + count))
            let slot = min(indices.count - 1, max(0, Int(middle.x / max(1, layoutWidth) * CGFloat(indices.count))))
            let page = indices[config.rtl ? indices.count - 1 - slot : slot]
            if page != reportedCenter {
                reportedCenter = page
                config.centerPage(page)
            }
        }
        let starts = spreads.map { $0 * count }
        if starts != reportedVisible {
            reportedVisible = starts
            config.translationVisibility(starts)
        }
        var shown = Set<Int>()
        for spread in spreads {
            let start = spread * count
            let indices = Array(start..<min(gallery.pages.count, start + count))
            let width = (layoutWidth - 2 * CGFloat(indices.count - 1)) / CGFloat(indices.count)
            for page in indices {
                let slot = config.rtl ? indices.count - 1 - (page - start) : page - start
                let frame = CGRect(x: CGFloat(slot) * (width + 2), y: frames[spread].minY, width: width, height: frames[spread].height)
                let area = ReaderTranslationCrop.visibleArea(frame: strip.convert(frame, to: view),
                                                             imageRatio: ratios.indices.contains(page) ? ratios[page] : ReaderPageShape.fallback,
                                                             viewport: view.bounds)
                guard !area.isEmpty else { continue }
                shown.insert(page)
                config.viewport(page, area, zoom)
            }
        }
        for page in reportedViewports.subtracting(shown) { config.viewport(page, .zero, 1) }
        reportedViewports = shown
    }

    // MARK: Zoom

    private func applyZoom(_ request: ReaderSharedZoom) {
        let animated = !UIAccessibility.isReduceMotionEnabled
        let screen = scrollView.bounds.size
        switch request {
        case .step(let closer):
            let scale = min(Self.maximumZoom, max(1, closer ? zoom * 1.5 : zoom / 1.5))
            guard abs(scale - zoom) > 0.001 else { return }
            let center = CGPoint(x: visibleRect.midX, y: visibleRect.midY)
            let size = CGSize(width: screen.width / scale, height: screen.height / scale)
            zoomStrip(to: CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                                 width: size.width, height: size.height), animated: animated)
            UIAccessibility.post(notification: .announcement, argument: "\(Int((scale * 100).rounded()))%")
        case .toggle(let point):
            // The tapped point stays under the finger, zooming in and back out.
            let onScreen = scrollView.convert(point, from: nil)
            let finger = CGPoint(x: onScreen.x - scrollView.contentOffset.x, y: onScreen.y - scrollView.contentOffset.y)
            let target = strip.convert(point, from: nil)
            let scale = zoom > 1.01 ? 1 : Self.doubleTapZoom
            let size = CGSize(width: screen.width / scale, height: screen.height / scale)
            zoomStrip(to: CGRect(x: target.x - finger.x / scale, y: target.y - finger.y / scale,
                                 width: size.width, height: size.height), animated: animated)
        }
    }

    /// Zooms to a part of the strip, with the spreads it will show already made and drawn.
    private func zoomStrip(to rect: CGRect, animated: Bool) {
        updateHosts(ready: rect)
        zoomAnimating = animated
        scrollView.zoom(to: rect, animated: animated)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { strip }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateHosts()
        reportCurrent()
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        // While a pinch bounces below the full width, the strip stays centered.
        let inset = max(0, (scrollView.bounds.width - scrollView.contentSize.width) / 2)
        if scrollView.contentInset.left != inset { scrollView.contentInset = UIEdgeInsets(top: 0, left: inset, bottom: 0, right: inset) }
        updateHosts()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { zoomAnimating = false }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        zoomAnimating = false
        updateHosts()
        let rounded = (scale * 100).rounded() / 100
        if rounded != hostedScale {
            hostedScale = rounded
            for (spread, host) in hosts { host.rootView = content(for: spread) }
        }
        settle()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) { if !decelerate { settle() } }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { settle() }
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        zoomAnimating = false
        updateHosts()
        settle()
    }
    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) { settle() }
}

/// Observes a deliberate downward drag without stealing page scrolling or pinch gestures.
struct ReaderExitGesture: UIViewRepresentable {
    var enabled: Bool
    var requiresTopSafeZone = false
    var movesContainer = false
    let progress: (CGFloat) -> Void
    let exit: () -> Void
    func makeUIView(context: Context) -> ExitGestureView { ExitGestureView() }
    func updateUIView(_ view: ExitGestureView, context: Context) { view.exit = exit; view.progress = progress; view.pan.isEnabled = enabled; view.requiresTopSafeZone = requiresTopSafeZone; view.movesContainer = movesContainer }
    static func dismantleUIView(_ view: ExitGestureView, coordinator: ()) { view.restore(); view.pan.view?.removeGestureRecognizer(view.pan) }
}
final class ExitGestureView: UIView, UIGestureRecognizerDelegate {
    var exit: () -> Void = {}
    var progress: (CGFloat) -> Void = { _ in }
    var requiresTopSafeZone = false
    var movesContainer = false
    private var intent = ReaderExitIntent()
    private let motion = ReaderExitMotion()
    private var crossedThreshold = false
    lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(dragged(_:)))
    override func didMoveToWindow() {
        super.didMoveToWindow()
        pan.view?.removeGestureRecognizer(pan)
        pan.delegate = self
        pan.cancelsTouchesInView = true
        pan.maximumNumberOfTouches = 1
        window?.addGestureRecognizer(pan)
    }
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        let velocity = pan.velocity(in: window)
        return velocity.y > 0 && velocity.y > abs(velocity.x) * 1.25
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        !(other is UIPanGestureRecognizer) && !(other is UIScreenEdgePanGestureRecognizer)
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other is UIPanGestureRecognizer && !(other is UIScreenEdgePanGestureRecognizer)
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let window, window.bounds.contains(touch.location(in: window)) else { return false }
        if requiresTopSafeZone {
            guard window.bounds.inset(by: window.safeAreaInsets).contains(touch.location(in: window)),
                  ReaderDismissal.isInExitZone(touch.location(in: window), bounds: window.bounds, safeTop: window.safeAreaInsets.top) else { return false }
        }
        var view = touch.view
        while let current = view {
            if current is UIControl { return false }
            if let page = current as? PageScrollView, page.zoomScale > 1.01 || page.isZooming || page.holdsSwipe(down: true) { return false }
            // A long image in image mode's web view, scrolled down into it: the pull down scrolls back up.
            if let web = current as? WKWebView, web.scrollView.contentOffset.y > 0.5 { return false }
            if let strip = current as? ReaderStripScrollView, strip.isZoomedIn { return false }
            view = current.superview
        }
        return true
    }
    private func hostView() -> UIView? {
        var responder: UIResponder? = self
        while let current = responder {
            if let controller = current as? UIViewController { return ReaderExitSurface.view(for: controller, movesContainer: movesContainer) }
            responder = current.next
        }
        return nil
    }
    func restore() { motion.restore() }
    @objc private func dragged(_ gesture: UIPanGestureRecognizer) {
        guard let window else { return }
        let delta = gesture.translation(in: window)
        switch gesture.state {
        case .began:
            if let surface = hostView() { motion.begin(surface, snapshot: movesContainer) }
            crossedThreshold = false; intent = ReaderExitIntent()
            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
            fallthrough
        case .changed:
            let distance = max(0, delta.y)
            intent.update(distance: distance)
            motion.update(distance: distance)
            if distance >= 96 && !crossedThreshold { crossedThreshold = true; UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
            progress(distance)
        case .ended:
            intent.update(distance: max(0, delta.y))
            if intent.shouldFinish(delta: delta, velocity: gesture.velocity(in: window)) {
                motion.finish(distance: window.bounds.height) { [weak self] in
                    ReaderInteractiveExit.complete { self?.exit() }
                }
            } else {
                motion.cancel(); progress(0)
            }
        case .cancelled, .failed:
            motion.cancel(); progress(0)
        default: break
        }
    }
}

@MainActor enum ReaderInteractiveExit {
    static func complete(_ exit: () -> Void) {
        // The reader has already followed the finger offscreen. Do not run a
        // second system dismissal or restore its navigation content in between.
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction, exit)
    }
}

/// The image viewer's hosting/navigation layout stays stationary during dragging.
/// Move a compositor snapshot above it so safe-area and WebKit resizing cannot
/// feed the drag translation back into another layout pass.
@MainActor final class ReaderExitMotion {
    private(set) var surface: UIView?
    private weak var original: UIView?
    private var replica: UIView?
    private var wasHidden = false
    private var wasClipped = false
    private var cornerRadius: CGFloat = 0
    private var generation = 0
    func begin(_ view: UIView, snapshot: Bool) {
        restore()
        original = view; wasHidden = view.isHidden; wasClipped = view.clipsToBounds; cornerRadius = view.layer.cornerRadius
        if snapshot, let parent = view.superview, let copy = view.snapshotView(afterScreenUpdates: false) {
            copy.frame = view.frame; copy.isUserInteractionEnabled = false; copy.accessibilityElementsHidden = true
            parent.insertSubview(copy, aboveSubview: view)
            replica = copy; surface = copy; view.isHidden = true
        } else { surface = view }
        surface?.clipsToBounds = true
    }
    func update(distance: CGFloat) {
        surface?.transform = CGAffineTransform(translationX: 0, y: max(0, distance))
        surface?.layer.cornerRadius = min(24, max(0, distance) / 4)
    }
    func cancel() {
        let token = generation
        UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: {
            self.surface?.transform = .identity; self.surface?.layer.cornerRadius = self.cornerRadius
        }) { _ in if self.generation == token { self.restore() } }
    }
    func finish(distance: CGFloat, completion: @escaping () -> Void) {
        let token = generation
        UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: {
            self.surface?.transform = CGAffineTransform(translationX: 0, y: distance)
        }) { finished in
            guard self.generation == token else { return }
            if finished { completion() } else { self.restore() }
        }
    }
    func restore() {
        generation += 1
        surface?.layer.removeAllAnimations()
        if replica == nil {
            original?.transform = .identity; original?.clipsToBounds = wasClipped; original?.layer.cornerRadius = cornerRadius
        }
        original?.isHidden = wasHidden
        replica?.removeFromSuperview(); replica = nil; surface = nil; original = nil
    }
}

/// A bottom-origin upward swipe owns its pan before the pager/continuous
/// scroller, so opening work information does not also advance the current page.
struct ReaderInformationGesture: UIViewRepresentable {
    let enabled: Bool
    let reveal: () -> Void
    func makeUIView(context: Context) -> InformationGestureView { InformationGestureView() }
    func updateUIView(_ view: InformationGestureView, context: Context) {
        view.reveal = reveal
        view.pan.isEnabled = enabled
    }
    static func dismantleUIView(_ view: InformationGestureView, coordinator: ()) {
        view.pan.view?.removeGestureRecognizer(view.pan)
    }
}

final class InformationGestureView: UIView, UIGestureRecognizerDelegate {
    var reveal: () -> Void = {}
    lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(dragged(_:)))
    override func didMoveToWindow() {
        super.didMoveToWindow()
        pan.view?.removeGestureRecognizer(pan)
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        window?.addGestureRecognizer(pan)
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let window,
              window.bounds.inset(by: window.safeAreaInsets).contains(touch.location(in: window)),
              ReaderInformationReveal.isInZone(touch.location(in: window), bounds: window.bounds) else { return false }
        var view = touch.view
        while let current = view {
            if current is UIControl { return false }
            if let page = current as? PageScrollView, page.zoomScale > 1.01 || page.isZooming || page.holdsSwipe(down: false) { return false }
            if let strip = current as? ReaderStripScrollView, strip.isZoomedIn { return false }
            view = current.superview
        }
        return true
    }
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        let velocity = pan.velocity(in: window)
        return -velocity.y > abs(velocity.x) * 1.25
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other is UIPanGestureRecognizer && !(other is UIScreenEdgePanGestureRecognizer)
    }
    @objc private func dragged(_ gesture: UIPanGestureRecognizer) {
        guard gesture.state == .ended, let window,
              ReaderInformationReveal.shouldReveal(delta: gesture.translation(in: window), velocity: gesture.velocity(in: window)) else { return }
        reveal()
    }
}

enum ReaderInformationReveal {
    static func isEnabled(mode: String, continuousOptIn: Bool) -> Bool {
        mode != ReaderMode.continuous.rawValue || continuousOptIn
    }
    static func isInZone(_ point: CGPoint, bounds: CGRect) -> Bool {
        bounds.contains(point) && point.y >= bounds.minY + bounds.height * 0.75
    }
    static func shouldReveal(delta: CGPoint, velocity: CGPoint) -> Bool {
        ReaderDismissal.shouldExit(delta: CGPoint(x: delta.x, y: -delta.y), velocity: CGPoint(x: velocity.x, y: -velocity.y))
    }
}

struct ReaderExitIntent {
    private(set) var peak: CGFloat = 0
    private(set) var reversed = false
    mutating func update(distance: CGFloat) {
        peak = max(peak, distance)
        if peak - distance >= 8 { reversed = true }
    }
    func shouldFinish(delta: CGPoint, velocity: CGPoint) -> Bool {
        !reversed && velocity.y >= 0 && ReaderDismissal.shouldExit(delta: delta, velocity: velocity)
    }
}

@MainActor enum ReaderExitSurface {
    static func view(for controller: UIViewController, movesContainer: Bool) -> UIView {
        var owner = controller
        if movesContainer { while let parent = owner.parent { owner = parent } }
        return owner.view
    }
}

enum ReaderDismissal {
    static func isInExitZone(_ point: CGPoint, bounds: CGRect, safeTop: CGFloat) -> Bool {
        bounds.contains(point) && point.y >= bounds.minY + safeTop && point.y <= bounds.minY + safeTop + 64
    }
    static func shouldExit(delta: CGPoint, velocity: CGPoint) -> Bool {
        delta.y > abs(delta.x) * 1.25 && (delta.y >= 96 || (delta.y >= 24 && velocity.y >= 550))
    }
}

struct ReaderWorkSwipeGesture: UIViewRepresentable {
    let enabled: Bool
    var excludesLeadingEdge = false
    let change: (Int) -> Void
    func makeUIView(context: Context) -> WorkSwipeView { WorkSwipeView() }
    func updateUIView(_ view: WorkSwipeView, context: Context) { view.pan.isEnabled = enabled; view.change = change; view.excludesLeadingEdge = excludesLeadingEdge }
    static func dismantleUIView(_ view: WorkSwipeView, coordinator: ()) { view.pan.view?.removeGestureRecognizer(view.pan) }
}
final class WorkSwipeView: UIView, UIGestureRecognizerDelegate {
    var backOnly = false
    var excludesLeadingEdge = false
    var change: (Int) -> Void = { _ in }
    lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(dragged))
    override func didMoveToWindow() {
        super.didMoveToWindow(); pan.view?.removeGestureRecognizer(pan)
        pan.delegate = self; pan.maximumNumberOfTouches = 1; window?.addGestureRecognizer(pan)
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let window else { return false }
        let point = touch.location(in: window), safe = window.bounds.inset(by: window.safeAreaInsets)
        guard safe.contains(point) else { return false }
        let leading = ReaderHorizontalSwipe.isLeadingStart(point, bounds: window.bounds, safeArea: window.safeAreaInsets)
        if backOnly && !leading || excludesLeadingEdge && leading { return false }
        var current = touch.view
        while let view = current {
            if view is UIControl { return false }
            if let page = view as? PageScrollView, page.zoomScale > 1.01 { return false }
            if let strip = view as? ReaderStripScrollView, strip.isZoomedIn { return false }
            current = view.superview
        }
        return true
    }
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        let velocity = pan.velocity(in: window); return (!backOnly || velocity.x > 0) && abs(velocity.x) > abs(velocity.y) * 1.5
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other is UIPanGestureRecognizer && !(other is UIScreenEdgePanGestureRecognizer)
    }
    @objc private func dragged() {
        guard pan.state == .ended else { return }
        let delta = pan.translation(in: window)
        guard let direction = ReaderHorizontalSwipe.direction(delta: delta, backOnly: backOnly) else { return }
        change(direction)
    }
}

struct ReaderBackSwipeGesture: UIViewRepresentable {
    let enabled: Bool
    let back: () -> Void
    func makeUIView(context: Context) -> WorkSwipeView { WorkSwipeView() }
    func updateUIView(_ view: WorkSwipeView, context: Context) {
        view.backOnly = true; view.pan.isEnabled = enabled
        view.change = { _ in UIImpactFeedbackGenerator(style: .soft).impactOccurred(); back() }
    }
    static func dismantleUIView(_ view: WorkSwipeView, coordinator: ()) { view.pan.view?.removeGestureRecognizer(view.pan) }
}

enum ReaderHorizontalSwipe {
    static func isLeadingStart(_ point: CGPoint, bounds: CGRect, safeArea: UIEdgeInsets) -> Bool {
        let safe = bounds.inset(by: safeArea)
        return safe.contains(point) && point.x <= safe.minX + 44
    }
    static func direction(delta: CGPoint, backOnly: Bool) -> Int? {
        guard (!backOnly || delta.x > 0), abs(delta.x) > 80, abs(delta.x) > abs(delta.y) * 1.5 else { return nil }
        return delta.x < 0 ? 1 : -1
    }
}

/// The backing behind one translation: a rounded box, or for a typeset label a balloon that hugs its lines.
final class TranslationBubbleView: UIView {
    override class var layerClass: AnyClass { CAShapeLayer.self }
    var shape: CAShapeLayer { layer as! CAShapeLayer }

    /// Rounded boxes around each line of `text` as a centred label lays it out in `frame`, joined into one shape.
    /// `height` is the height the label gives the text, when known: its lines run a little taller than TextKit's.
    static func path(around text: NSAttributedString, in frame: CGRect, font: UIFont, height: CGFloat? = nil) -> CGPath? {
        guard text.length > 0, frame.width > 0 else { return nil }
        let storage = NSTextStorage(attributedString: text)
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: frame.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        let characters = text.string as NSString
        var lines: [CGRect] = []
        manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs)) { _, used, _, range, _ in
            // Without the line's closing space or line break, whose glyph runs on to the end of the line.
            var characterRange = manager.characterRange(forGlyphRange: range, actualGlyphRange: nil)
            while characterRange.length > 0,
                  let last = UnicodeScalar(characters.character(at: characterRange.location + characterRange.length - 1)),
                  CharacterSet.whitespacesAndNewlines.contains(last) {
                characterRange.length -= 1
            }
            guard characterRange.length > 0 else { return }
            let glyphs = manager.boundingRect(forGlyphRange: manager.glyphRange(forCharacterRange: characterRange, actualCharacterRange: nil),
                                              in: container)
            guard glyphs.width > 0 else { return }
            lines.append(CGRect(x: glyphs.minX, y: used.minY, width: glyphs.width, height: used.height))
        }
        guard !lines.isEmpty else { return nil }
        let measured = manager.usedRect(for: container).height
        let total = max(measured, height ?? 0)
        let stretch = measured > 0 ? total / measured : 1
        // The label centres its text and clips what runs past its frame.
        let top = frame.minY + max(0, (frame.height - total) / 2)
        let pad = (x: font.pointSize * 0.45, y: font.pointSize * 0.35)
        let shapes = lines.compactMap { line -> CGPath? in
            let box = CGRect(x: frame.minX + line.minX, y: top + line.minY * stretch, width: line.width, height: line.height * stretch)
                .insetBy(dx: -pad.x, dy: -pad.y)
            guard box.minY < frame.maxY + pad.y else { return nil }
            let radius = min(box.height / 2, font.pointSize * 0.7)
            return CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil)
        }
        return shapes.dropFirst().reduce(shapes.first) { joined, next in joined?.union(next) }
    }
}
