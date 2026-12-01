import SwiftUI
import QuartzCore

/// Shared spacing for compact action groups in the navigation bar.
struct AppToolbarActions<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 8) { content }
            .font(.system(size: 17, weight: .medium))
            .padding(.horizontal, 8)
    }
}

struct AppModeSwitchTransition: Identifiable {
    static let seconds = 0.42
    /// How long the library takes to slide across once the mode has changed.
    static let librarySeconds = 0.24
    let id = UUID()
    let from: CGFloat
    let to: CGFloat
    let started: ContinuousClock.Instant
    var deadline: ContinuousClock.Instant { started.advanced(by: .milliseconds(Int(Self.seconds * 1000))) }

    /// A spring that never overshoots: quick off the mark, then a long soft landing.
    static func eased(_ progress: Double) -> Double {
        let k = 7.0
        func spring(_ p: Double) -> Double { 1 - (1 + k * p) * exp(-k * p) }
        return spring(min(1, max(0, progress))) / spring(1)
    }
    func position(at now: ContinuousClock.Instant) -> CGFloat {
        let elapsed = started.duration(to: now).components
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        return from + (to - from) * CGFloat(Self.eased(seconds / Self.seconds))
    }
}

/// The switch's moving parts. The lens stays in the middle and the row of icons slides under it,
/// so the chosen mode always sits at the centre with its neighbours on either side.
private struct AppModeStrip: UIViewRepresentable {
    let icons: [String]
    /// Each mode's own colour when it is the chosen one, in the same order as the icons.
    let colors: [UIColor]
    let position: CGFloat
    let transition: AppModeSwitchTransition?
    let expanded: Bool
    let animatesLens: Bool
    let sidesAway: Bool
    /// Where the row stands right now, read from the shared motion rather than from this update.
    let live: () -> (position: CGFloat, transition: AppModeSwitchTransition?, sidesAway: Bool)
    func makeUIView(context: Context) -> AppModeStripView { AppModeStripView() }
    func updateUIView(_ view: AppModeStripView, context: Context) {
        view.live = live
        view.display(icons: icons, colors: colors, position: position, transition: transition, expanded: expanded, animatesLens: animatesLens)
        view.moveSides(away: sidesAway, animated: animatesLens)
    }
}

private final class AppModeStripView: UIView {
    /// A lens of Liquid Glass over the plain capsule behind. Before iOS 26 it is a tinted pill.
    private let lens: UIView = {
        if #available(iOS 26, *) {
            let glass = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
            glass.cornerConfiguration = .capsule()
            return glass
        }
        let pill = UIView()
        pill.backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.16) : UIColor(white: 0, alpha: 0.08) }
        return pill
    }()
    /// Outlined icons everywhere but under the lens; filled, lit icons only under it. Both rows
    /// move as one, so an icon changes colour as it crosses the lens edge.
    private let plain = UIView(), lit = UIView()
    private let plainRow = UIView(), litRow = UIView()
    private let plainMask = CAShapeLayer(), litMask = CAShapeLayer()
    private var icons: [String] = []
    private var colors: [UIColor] = []
    private var transitionID: UUID?
    private var expanded = false
    var live: (() -> (position: CGFloat, transition: AppModeSwitchTransition?, sidesAway: Bool))?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        lens.isUserInteractionEnabled = false
        plainMask.fillRule = .evenOdd
        plain.layer.mask = plainMask
        lit.layer.mask = litMask
        plain.addSubview(plainRow); lit.addSubview(litRow)
        addSubview(lens); addSubview(plain); addSubview(lit)
        shape(expanded: false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static func lensSize(expanded: Bool) -> CGSize { expanded ? CGSize(width: 52, height: 42) : CGSize(width: 42, height: 38) }
    /// Both masks are drawn around their own origin, which layout keeps at the middle of the view.
    /// Nothing here depends on the view's size, so a switch that has just been mounted in a new
    /// bar is right from its first frame.
    private static func paths(expanded: Bool) -> (lens: CGPath, hole: CGPath) {
        let size = lensSize(expanded: expanded)
        let rect = CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
        let lens = CGPath(roundedRect: rect, cornerWidth: rect.height / 2, cornerHeight: rect.height / 2, transform: nil)
        let hole = CGMutablePath()
        hole.addRect(CGRect(x: -2000, y: -2000, width: 4000, height: 4000))
        hole.addPath(lens)
        return (lens, hole)
    }
    private func shape(expanded: Bool) {
        let size = Self.lensSize(expanded: expanded), paths = Self.paths(expanded: expanded)
        lens.bounds = CGRect(origin: .zero, size: size)
        if #unavailable(iOS 26) { lens.layer.cornerRadius = size.height / 2 }
        litMask.path = paths.lens
        plainMask.path = paths.hole
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let middle = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for view in [plain, lit, plainRow, litRow] { view.bounds = bounds; view.center = middle }
        lens.center = middle
        plainMask.position = middle; litMask.position = middle
        place()
        CATransaction.commit()
    }
    private func place() {
        for row in [plainRow, litRow] {
            for (index, icon) in row.subviews.enumerated() {
                icon.bounds = CGRect(x: 0, y: 0, width: 42, height: 38)
                icon.center = CGPoint(x: bounds.midX + CGFloat(index) * AppModeSwitchMotion.step, y: bounds.midY)
            }
        }
    }
    private func show(_ icons: [String], colors: [UIColor]) {
        guard icons != self.icons || !colors.elementsEqual(self.colors, by: ===) else { return }
        self.icons = icons
        self.colors = colors
        // The same size and weight as the icons of the bar's action group (AppToolbarActions). A
        // navigation bar draws its items' symbols at the large scale, so the same is asked for here.
        let font = UIImage.SymbolConfiguration(pointSize: 17, weight: .medium, scale: .large)
        for (row, suffix, lit) in [(plainRow, "", false), (litRow, ".fill", true)] {
            row.subviews.forEach { $0.removeFromSuperview() }
            for (index, icon) in icons.enumerated() {
                let view = UIImageView(image: UIImage(systemName: icon + suffix, withConfiguration: font))
                view.contentMode = .center
                view.tintColor = lit && index < colors.count ? colors[index] : .label
                row.addSubview(view)
            }
        }
        place()
    }

    func display(icons: [String], colors: [UIColor], position: CGFloat, transition: AppModeSwitchTransition?, expanded: Bool, animatesLens: Bool) {
        show(icons, colors: colors)
        // The lens itself never moves: only the row slides under it, and it grows while held.
        if expanded != self.expanded { resize(expanded, animated: animatesLens && window != nil) }
        slide(to: position, transition: transition)
    }
    /// Every library keeps its own bar, and the bars of the libraries that are not on screen stay
    /// alive off screen and keep receiving updates. An animation given to a layer that is not on
    /// screen is held and played late, when its bar comes back: the row would jump backwards at
    /// the end of a change, or replay a change made long before. So a switch that is off screen
    /// only takes its resting place, and joins the motion in progress the moment it is shown.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        transitionID = nil
        for row in [plainRow.layer, litRow.layer] { row.removeAnimation(forKey: "mode.row") }
        guard window != nil, let now = live?() else { return }
        slide(to: now.position, transition: now.transition)
        // A bar that comes on screen while the others' items are away starts with its own away
        // too, and brings them in once the library has changed. Its items may not be laid out
        // until the end of this pass, so they are placed again then.
        sidesAway = nil
        moveSides(away: now.sidesAway, animated: false)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window != nil, let now = self.live?(), now.sidesAway else { return }
            self.sidesAway = nil
            self.moveSides(away: true, animated: false)
        }
    }
    /// While the row is dragged the capsule is wide, so the bar's other items, the title on the
    /// left and the actions on the right, slide off their own edge of the screen, glass and all,
    /// and slide back when the library has changed. The bar draws each in a glass view of its
    /// own, apart from this switch's branch of the bar; they are found by their place, as views
    /// narrower than the bar inside the bar's container of such glass. In a bar built some other
    /// way, or outside a bar, nothing is found and nothing moves.
    private var sidesAway: Bool?
    /// Each side item is a view holding its contents, and its glass is a separate layer of the same
    /// frame drawn elsewhere in the same container. Both are returned, to be moved together.
    private func sideLayers() -> [(layer: CALayer, away: CGFloat)] {
        var branch: UIView = self, containers: [UIView] = []
        while let parent = branch.superview, !(parent is UINavigationBar) {
            containers += parent.subviews.filter { $0 !== branch && String(describing: type(of: $0)).contains("Platter") }
            branch = parent
        }
        guard let bar = branch.superview as? UINavigationBar, bar.bounds.width > 0 else { return [] }
        var found: [(CALayer, CGFloat)] = []
        func search(_ layer: CALayer) {
            // Where the layer rests, whatever this view has already done to it.
            let rest = CGRect(x: layer.position.x - layer.bounds.width * layer.anchorPoint.x, y: layer.position.y - layer.bounds.height * layer.anchorPoint.y,
                              width: layer.bounds.width, height: layer.bounds.height)
            let place = layer.superlayer?.convert(rest, to: bar.layer) ?? rest
            if place.width > 0, place.height > 0, place.width < bar.bounds.width * 0.6 {
                found.append((layer, place.midX < bar.bounds.midX ? -(place.maxX + 12) : bar.bounds.width - place.minX + 12))
            } else { layer.sublayers?.forEach(search) }
        }
        containers.forEach { search($0.layer) }
        return found
    }
    func moveSides(away: Bool, animated: Bool) {
        guard away != sidesAway else { return }
        sidesAway = away
        for side in sideLayers() {
            let target = away ? side.away : 0
            let from = side.layer.presentation()?.value(forKeyPath: "transform.translation.x") as? CGFloat ?? 0
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            side.layer.setValue(target, forKeyPath: "transform.translation.x")
            CATransaction.commit()
            side.layer.removeAnimation(forKey: "mode.side")
            guard animated, window != nil, abs(from - target) > 0.5 else { continue }
            let spring = CASpringAnimation(keyPath: "transform.translation.x")
            spring.fromValue = from
            spring.toValue = target
            spring.mass = 1; spring.stiffness = away ? 340 : 200; spring.damping = away ? 34 : 24
            spring.duration = spring.settlingDuration
            side.layer.add(spring, forKey: "mode.side")
        }
    }
    private func slide(to position: CGFloat, transition: AppModeSwitchTransition?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let rows = [plainRow.layer, litRow.layer]
        for row in rows { row.transform = CATransform3DMakeTranslation(-(transition?.to ?? position), 0, 0) }
        CATransaction.commit()
        guard let transition, window != nil else {
            for row in rows { row.removeAnimation(forKey: "mode.row") }
            transitionID = nil
            return
        }
        guard transitionID != transition.id else { return }
        transitionID = transition.id
        let elapsed = transition.started.duration(to: .now).components
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        guard seconds < AppModeSwitchTransition.seconds else { for row in rows { row.removeAnimation(forKey: "mode.row") }; return }
        // The compositor interpolates the shared curve. No SwiftUI view update
        // or layout work is needed for each animation frame.
        let frames = 60
        let slide = CAKeyframeAnimation(keyPath: "transform.translation.x")
        slide.values = (0...frames).map { frame in
            let progress = Double(frame) / Double(frames)
            return NSNumber(value: Double(-(transition.from + (transition.to - transition.from) * CGFloat(AppModeSwitchTransition.eased(progress)))))
        }
        slide.duration = AppModeSwitchTransition.seconds
        slide.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) - max(0, seconds)
        slide.calculationMode = .linear
        slide.fillMode = .backwards
        for row in rows { row.add(slide, forKey: "mode.row") }
    }
    /// The lens grows while the row is held, as a magnifier over the mode it will land on.
    private func resize(_ expanded: Bool, animated: Bool) {
        self.expanded = expanded
        let from = (lit: litMask.presentation()?.path ?? litMask.path, plain: plainMask.presentation()?.path ?? plainMask.path)
        guard animated else {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            shape(expanded: expanded)
            CATransaction.commit()
            for mask in [litMask, plainMask] { mask.removeAnimation(forKey: "mode.lens") }
            return
        }
        UIView.animate(springDuration: 0.34, bounce: 0.2, options: [.beginFromCurrentState]) { shape(expanded: expanded) }
        for (mask, start) in [(litMask, from.lit), (plainMask, from.plain)] {
            let spring = CASpringAnimation(keyPath: "path")
            spring.fromValue = start
            spring.toValue = mask.path
            spring.mass = 1; spring.stiffness = 340; spring.damping = 30
            spring.duration = spring.settlingDuration
            mask.add(spring, forKey: "mode.lens")
        }
    }
}

/// Every retained toolbar samples the same motion clock, including during a
/// crossfade. A newly visible toolbar continues the motion instead of replaying it.
@Observable final class AppModeSwitchMotion {
    private(set) var transition: AppModeSwitchTransition?
    private var restingPosition: CGFloat?
    /// Held and being dragged: the capsule widens to show every mode and its neighbours step aside.
    private(set) var expanded = false
    func expand(_ expanded: Bool) {
        if self.expanded != expanded { self.expanded = expanded }
        if expanded, !sidesAway { sidesAway = true }
    }
    /// The bar's other items are off the screen: from the start of a drag until the capsule has
    /// closed and, if the drag chose another mode, that library has slid in.
    private(set) var sidesAway = false
    func returnSides() { if sidesAway, !expanded, chosen == nil { sidesAway = false } }
    /// A mode that a tap has chosen and the library has not changed to yet. Changing the library
    /// swaps the whole bar and takes the main thread a moment, so the row moves first, in the bar
    /// that is already on screen, and the library follows once the row has all but arrived.
    private(set) var chosen: AppMode?
    @ObservationIgnored private var commit: Task<Void, Never>?
    static let commitDelay: Duration = .milliseconds(220)
    /// After a drag the wide capsule also has to close, and the bar's other items to come back,
    /// in the bar they opened in. A new bar would show them already closed, with no motion at all.
    static let closingDelay: Duration = .milliseconds(380)
    func choose(_ mode: AppMode, after delay: Duration = commitDelay, commit change: @escaping @MainActor (AppMode) -> Void) {
        commit?.cancel()
        chosen = mode
        commit = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.chosen == mode else { return }
            change(mode)
            self.chosen = nil
            guard self.sidesAway else { return }
            try? await Task.sleep(for: .milliseconds(Int(AppModeSwitchTransition.librarySeconds * 1000) + 60))
            self.returnSides()
        }
    }
    /// The library is changing now, or changed by some other way: any waiting choice is void.
    func cancelChoice() { commit?.cancel(); commit = nil; if chosen != nil { chosen = nil }; returnSides() }
    @ObservationIgnored private var lastInteraction: ContinuousClock.Instant?
    static let step: CGFloat = 44
    static func position(_ mode: AppMode, in modes: [AppMode] = AppMode.allCases) -> CGFloat {
        CGFloat(modes.firstIndex(of: mode) ?? 0) * step
    }
    /// The mode whose place is nearest a position of the row.
    static func mode(at position: CGFloat, in modes: [AppMode] = AppMode.allCases) -> AppMode {
        modes[min(modes.count - 1, max(0, Int((position / step).rounded())))]
    }
    /// Where a drag settles. The row stays at the place it was let go over; a short flick that
    /// never left its place moves one place on. Momentum alone never carries it past a place, so a
    /// drag to the middle of three ends in the middle.
    static func mode(from origin: CGFloat, released: CGFloat, predicted: CGFloat, in modes: [AppMode] = AppMode.allCases) -> AppMode {
        let start = mode(at: origin, in: modes), end = mode(at: released, in: modes)
        guard end == start, abs(predicted - origin) > step / 2, let index = modes.firstIndex(of: start) else { return end }
        return modes[min(modes.count - 1, max(0, index + (predicted > origin ? 1 : -1)))]
    }
    @ObservationIgnored var modes: [AppMode] = AppMode.allCases
    func position(for mode: AppMode, at now: ContinuousClock.Instant = .now) -> CGFloat {
        transition?.position(at: now) ?? restingPosition ?? Self.position(mode, in: modes)
    }
    func prepare(for mode: AppMode) {
        if restingPosition == nil { restingPosition = Self.position(mode, in: modes) }
    }
    func move(to mode: AppMode, reducedMotion: Bool, at now: ContinuousClock.Instant = .now) {
        let target = Self.position(mode, in: modes)
        if reducedMotion { transition = nil; restingPosition = target; return }
        guard transition?.to != target else { return }
        let from = position(for: mode, at: now)
        restingPosition = target
        if abs(from - target) < 0.001 { transition = nil }
        else { transition = AppModeSwitchTransition(from: from, to: target, started: now) }
    }
    func drag(to position: CGFloat) {
        transition = nil
        restingPosition = min(Self.step * CGFloat(modes.count - 1), max(0, position))
    }
    func finish(_ id: UUID) {
        guard transition?.id == id else { return }
        transition = nil
    }
    func acceptInteraction(at now: ContinuousClock.Instant = ContinuousClock().now) -> Bool {
        if let lastInteraction, lastInteraction.duration(to: now) < .milliseconds(220) { return false }
        lastInteraction = now
        return true
    }
}

private struct DisplayedAppModeKey: EnvironmentKey { static let defaultValue: AppMode? = nil }
private struct DisplayedAppModeActiveKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    var displayedAppMode: AppMode? {
        get { self[DisplayedAppModeKey.self] }
        set { self[DisplayedAppModeKey.self] = newValue }
    }
    /// Whether this library is the one on screen. Each library root reads the app mode once and
    /// hands it down, so grid cells never observe AppEnvironment themselves. An iPad on iOS 18.2
    /// ran out of memory after observations of one long-lived object piled up past three million.
    var isDisplayedAppModeActive: Bool {
        get { self[DisplayedAppModeActiveKey.self] }
        set { self[DisplayedAppModeActiveKey.self] = newValue }
    }
}

/// The same compact switch occupies the title area of every root navigation bar.
struct AppModeSwitch: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayedAppMode) private var displayedAppMode
    /// A tutorial can preview the switch without changing the active library.
    var previewMode: Binding<AppMode>? = nil
    /// The modes offered. A preview of two libraries (statistics, the tutorial's pair) leaves the others out.
    var modes: [AppMode] = AppMode.allCases
    @State private var previewMotion = AppModeSwitchMotion()
    @State private var dragOrigin: CGFloat?
    @GestureState private var dragging = false
    @State private var visible = false
    @State private var hintPhase = 0
    @State private var tick = UISelectionFeedbackGenerator()
    private let hintColors: [Color] = [.cyan, .purple, .pink, .orange, .green]
    private var isActiveControl: Bool { previewMode != nil || displayedAppMode == nil || displayedAppMode == env.mode }
    private var animatesHint: Bool { env.modeSwitchHintPending && visible && isActiveControl && scenePhase == .active && !reduceMotion }
    private var activeMode: AppMode { previewMode?.wrappedValue ?? env.mode }
    /// What the switch shows: a choice still on its way to the library counts from the moment it is made.
    private var current: AppMode { motion.chosen ?? activeMode }
    private var motion: AppModeSwitchMotion { previewMode == nil ? env.modeSwitchMotion : previewMotion }
    /// Three places wide at rest: the chosen mode with one neighbour on each side. Five while
    /// dragged, so every mode is in sight wherever the row stands.
    static let width: CGFloat = 136, expandedWidth: CGFloat = 224
    /// The shade over the capsule's two ends: strongest at the tips, gone a third of the way in.
    /// Black in dark mode; white in light mode, where the ends fade into the light bar.
    static func endShade(_ tone: Color) -> [Gradient.Stop] { [
        .init(color: tone.opacity(0.32), location: 0), .init(color: tone.opacity(0.1), location: 0.16), .init(color: .clear, location: 0.32),
        .init(color: .clear, location: 0.68), .init(color: tone.opacity(0.1), location: 0.84), .init(color: tone.opacity(0.32), location: 1),
    ] }
    /// How much of the blur shows: about half, so the works behind stay readable through the capsule.
    static let blurStrength = 0.5
    /// The capsule's own colour over its blur. In dark mode it is a little stronger, making up for
    /// the darkening the lighter blur no longer gives, so the capsule looks as it did.
    static let plateTint = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.12, alpha: 0.62) : UIColor(white: 0.88, alpha: 0.4) })
    /// Each mode's colour when chosen, from the same system colours as the folders.
    /// Made once, so the strip sees the same colours on every update and never redraws its icons for them.
    private static let chosenColors: [AppMode: UIColor] = [.manga: .systemBlue, .booru: .systemYellow, .video: .systemOrange]
    static func chosenColor(_ mode: AppMode) -> UIColor { chosenColors[mode] ?? .label }
    private var expanded: Bool { motion.expanded && isActiveControl }
    private var width: CGFloat { expanded ? Self.expandedWidth : Self.width }
    private var resize: Animation? { reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.8) }
    var body: some View {
        control
            // Voice Control knows the switch by its name and by each mode's.
            .accessibilityInputLabels([L10n.text("Switch Modes")] + modes.map(\.title))
            // The way back to the home scene is otherwise only the pull down from the top bar.
            .accessibilityActions {
                if previewMode == nil, HomeStage.shared.enabled, isActiveControl {
                    Button(L10n.text("Back to the Start")) { HomeStage.shared.goHome?() }
                }
            }
            // Too small to grow with the text size: a long press shows it large.
            .accessibilityShowsLargeContentViewer { Label(current.title, systemImage: current.icon) }
            .accessibilityIdentifier("app.mode")
    }

    private var shade: some View {
        LinearGradient(stops: Self.endShade(colorScheme == .dark ? .black : .white), startPoint: .leading, endPoint: .trailing).clipShape(Capsule())
            .frame(width: width, height: 44).animation(resize, value: expanded)
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    /// The capsule as drawn: the row under its mask, on the grey, under the end shade.
    private var plate: some View {
        AppModeStrip(icons: modes.map(\.icon), colors: modes.map(Self.chosenColor), position: motion.position(for: current), transition: motion.transition,
                     expanded: expanded, animatesLens: !reduceMotion,
                     // Every bar follows, shown or not: the bar being left must not bring its items
                     // back in its last frame, and the bar coming in must start with its own away.
                     sidesAway: motion.sidesAway,
                     live: { [motion, current] in (motion.position(for: current), motion.transition, motion.sidesAway) })
        .transaction { $0.animation = nil }
        .frame(width: Self.expandedWidth, height: 44)
        // Icons fade out towards the ends of the capsule rather than being cut off.
        .mask {
            HStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: 10)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 10)
            }
            .frame(width: width - 4).animation(resize, value: expanded)
        }
        .allowsHitTesting(false)
        .frame(width: Self.width, height: 44)
        // A lightly blurred, see-through grey behind: the library scrolling under the bar stays
        // readable, and in dark mode the capsule keeps the shade it had. The glass is the lens in front.
        .background {
            Capsule().fill(.ultraThinMaterial).opacity(Self.blurStrength).overlay(Capsule().fill(Self.plateTint))
                .frame(width: width, height: 44).animation(resize, value: expanded)
        }
        // Its two ends darken a little, icons and all, so the row seems to turn away under the lens.
        .overlay { shade }
    }

    private var control: some View {
        plate
        .contentShape(Capsule())
        // A tap brings the mode it lands on to the middle. The whole capsule answers, so the
        // padding and the rounded ends choose the nearest place rather than doing nothing.
        .onTapGesture(coordinateSpace: .local) { point in
            change(AppModeSwitchMotion.mode(at: position(current) + point.x - Self.width / 2, in: modes))
        }
        .overlay {
            if env.modeSwitchHintPending {
                Capsule().strokeBorder(hintColors[hintPhase], lineWidth: 2.5)
                    .background(Capsule().fill(hintColors[hintPhase].opacity(0.12)))
                    .opacity(hintPhase.isMultiple(of: 2) ? 1 : 0.45)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .task(id: animatesHint) {
            guard animatesHint else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(1400)) } catch { return }
                withAnimation(.easeInOut(duration: 0.7)) { hintPhase = (hintPhase + 1) % hintColors.count }
            }
        }
        .task(id: "\(motion.transition?.id.uuidString ?? ""):\(visible):\(scenePhase)") {
            guard visible, scenePhase == .active, let transition = motion.transition else { return }
            do {
                try await Task.sleep(until: transition.deadline, clock: .continuous)
                motion.finish(transition.id)
            } catch {}
        }
        .highPriorityGesture(DragGesture(minimumDistance: 12)
            .updating($dragging) { _, state, _ in state = true }
            .onChanged { value in
                guard isActiveControl else { return }
                motion.expand(true)
                var transaction = Transaction(); transaction.disablesAnimations = true
                withTransaction(transaction) {
                    if dragOrigin == nil { dragOrigin = motion.position(for: current) }
                    // The row follows the finger, so the modes run the other way from the drag.
                    let before = AppModeSwitchMotion.mode(at: motion.position(for: current), in: modes)
                    motion.drag(to: (dragOrigin ?? position(current)) - value.translation.width)
                    if AppModeSwitchMotion.mode(at: motion.position(for: current), in: modes) != before { tick.selectionChanged() }
                }
            }
            .onEnded { value in
                let origin = dragOrigin ?? position(current)
                dragOrigin = nil
                motion.expand(false)
                change(AppModeSwitchMotion.mode(from: origin, released: origin - value.translation.width,
                                                predicted: origin - value.predictedEndTranslation.width, in: modes), coalesces: false)
            })
        .onChange(of: dragging) { _, active in
            guard !active else { return }
            DispatchQueue.main.async {
                // Cancellation has no onEnded callback. Keep the row where
                // it stands until it can settle, rather than resetting a translation.
                if visible && isActiveControl && !dragging && dragOrigin != nil { dragOrigin = nil; motion.expand(false); settle(current); motion.returnSides() }
            }
        }
        .onChange(of: activeMode) { _, _ in
            dragOrigin = nil
            if let chosen = motion.chosen, chosen != activeMode { motion.cancelChoice() }
            if isActiveControl { settle(current) }
        }
        .onAppear {
            visible = true
            if previewMode != nil { previewMotion.modes = modes }
            motion.prepare(for: current)
            settle(current)
        }
        .onDisappear {
            visible = false
            if dragOrigin != nil { motion.expand(false); motion.returnSides() }
            dragOrigin = nil
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(L10n.text("Switch Modes"))
        .accessibilityHint(L10n.text("Tap or swipe to switch between comics, images and videos."))
        .accessibilityValue(current.title)
        // One element, as before: activating it moves on to the next mode, and a swipe up or down steps through them.
        .accessibilityAction { change(neighbor(1, wraps: true)) }
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: change(neighbor(1, wraps: false))
            case .decrement: change(neighbor(-1, wraps: false))
            @unknown default: break
            }
        }
    }
    private func position(_ mode: AppMode) -> CGFloat { AppModeSwitchMotion.position(mode, in: modes) }
    private func neighbor(_ step: Int, wraps: Bool) -> AppMode {
        let index = (modes.firstIndex(of: current) ?? 0) + step
        if wraps { return modes[(index + modes.count) % modes.count] }
        return modes[min(modes.count - 1, max(0, index))]
    }
    /// A drag has already shown where it will land, so letting go is never dropped as a repeat.
    private func change(_ mode: AppMode, coalesces: Bool = true) {
        guard isActiveControl else { return }
        guard mode != current, motion.acceptInteraction() || !coalesces else { settle(current); motion.returnSides(); return }
        env.acknowledgeModeSwitch()
        // The shared selection is authoritative immediately. A disappearing
        // toolbar must never commit an older selection from an animation callback.
        settle(mode)
        if let previewMode { previewMode.wrappedValue = mode; motion.returnSides() }
        // The switch finishes moving in the bar it is in before the library, and its bar, change:
        // a tap's slide, or after a drag the capsule closing.
        else if !reduceMotion {
            let env = env
            motion.choose(mode, after: coalesces ? AppModeSwitchMotion.commitDelay : AppModeSwitchMotion.closingDelay) { env.mode = $0 }
        }
        else { motion.cancelChoice(); env.mode = mode }
    }
    private func settle(_ mode: AppMode) {
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) {
            motion.move(to: mode, reducedMotion: reduceMotion)
        }
    }
}

extension View {
    @ViewBuilder func clearTopScrollEdge() -> some View {
        if #available(iOS 26.0, *) { self.scrollEdgeEffectHidden(true, for: .top) }
        else { self }
    }

    func appRootHeader(_ title: String) -> some View {
        self.safeAreaInset(edge: .top, spacing: 0) { ImportReminderBanner() }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { LiquidGlassTitleCapsule(L10n.text(title)) }
                ToolbarItem(placement: .principal) { AppModeSwitch().id(title) }
            }
    }
}

private struct ImportReminderBanner: View {
    @Environment(AppEnvironment.self) private var env
    @SwiftUI.AppStorage("onboarding.importReminderDismissed", store: ReaderPreferences.defaults) private var hidden = false
    @State private var showingImport = false
    var body: some View {
        Group {
            if env.isOnboardingCompleted && !hidden && env.mode != .video {
                HStack(spacing: 12) {
                    Button {
                        hidden = true
                        showingImport = true
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "square.and.arrow.down").font(.title3)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(L10n.text("Import Data")).font(.subheadline.weight(.semibold))
                                Text(L10n.text("Another App · Website Account")).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("importReminder.open")
                    Button { hidden = true } label: {
                        Image(systemName: "xmark").font(.caption.weight(.semibold)).frame(width: 32, height: 36)
                    }.buttonStyle(.plain).accessibilityLabel(L10n.text("Close")).accessibilityIdentifier("importReminder.close")
                }
                .padding(12).background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                .padding(.horizontal, 16).padding(.bottom, 8)
            }
        }
        .appSheet(isPresented: $showingImport) { OnboardingView(importsOnly: true).environment(env).environment(env.booru) }
    }
}
