import UIKit

/// A page on its way to AI translation, shown as it goes instead of all at once at the end
/// (docs/features/translation-skeleton.md). The steps are separate, so each shows as soon as it is done:
/// 1. the detector found the text blocks: each block lights up with a turning glow, in reading order;
/// 2. a block is read: its lettering is painted out and shimmering lines wait where the translation goes;
/// 3. the translation came: the lines and glow fade away as the text fades in, balloon by balloon.
struct ReaderTranslationProgress: Equatable, Sendable {
    /// The text blocks the detector found, in reading order (Vision's bottom-left normalized coordinates).
    var blocks: [CGRect] = []
    /// Blocks read so far, each set where its lettering was.
    var read: [ReaderTextRegion] = []
    /// The lines went to the translator: `read` is now exactly the balloons that will be translated, and blocks
    /// outside them (sound effects kept as drawn, text already in the reader's language) let go of their glow.
    var translating = false
    var rightToLeft = false
}

/// One step of a page's reading, sent from wherever the reading runs.
enum ReaderTranslationStep: Sendable {
    case blocks([CGRect])
    case read([ReaderTextRegion])
}

/// Draws `ReaderTranslationProgress` over a page, as a child of the page's image so it zooms and pans with it.
/// Everything that moves is a Core Animation animation (the render server runs it; the main thread does nothing per
/// frame), state changes only per step, and with Reduce Motion, Low Power Mode or a hot phone nothing loops.
final class TranslationSkeletonView: UIView {
    private struct Glow { let layer: CALayer; let rect: CGRect }
    private struct Piece { let views: [UIView]; let bars: CALayer; let region: ReaderTextRegion }

    private var progress = ReaderTranslationProgress()
    private var style = ReaderTranslationStyle()
    private var glows: [String: Glow] = [:]
    private var pieces: [String: Piece] = [:]
    private var laidOut = CGSize.zero
    private var appeared = CACurrentMediaTime()
    /// Whether anything is shown: a translation arriving now fades in rather than appearing at once.
    var isShowing: Bool { !glows.isEmpty || !pieces.isEmpty }

    /// Loops (turning glow, shimmer) only where they cost nothing the reader would rather keep.
    @MainActor static var moves: Bool { !UIAccessibility.isReduceMotionEnabled && !ReaderTranslationEffort.isLight }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(_ next: ReaderTranslationProgress, style: ReaderTranslationStyle) {
        guard next != progress || style != self.style else { return }
        if !isShowing { appeared = CACurrentMediaTime() }
        progress = next; self.style = style
        reconcile()
    }

    /// Fades everything out, then removes the view.
    func finish(after delay: TimeInterval = 0) {
        UIView.animate(withDuration: 0.3, delay: delay, options: [.beginFromCurrentState, .curveEaseOut]) {
            self.alpha = 0
        } completion: { _ in self.removeFromSuperview() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != laidOut, bounds.width > 0 else { return }
        laidOut = bounds.size
        // Rebuilt at the new size: a rotation or a new window size, not something that happens while reading.
        glows.values.forEach { $0.layer.removeFromSuperlayer() }
        pieces.values.forEach { $0.views.forEach { $0.removeFromSuperview() }; $0.bars.removeFromSuperlayer() }
        glows.removeAll(); pieces.removeAll()
        reconcile(animated: false)
    }

    // MARK: Building

    private static func key(_ rect: CGRect) -> String {
        String(format: "%.4f,%.4f,%.4f,%.4f", rect.minX, rect.minY, rect.width, rect.height)
    }

    private func frame(of rect: CGRect) -> CGRect {
        CGRect(x: rect.minX * bounds.width, y: (1 - rect.maxY) * bounds.height,
               width: rect.width * bounds.width, height: rect.height * bounds.height)
    }

    /// Where a balloon sits in the wave that runs over the page: top first, then across in reading order.
    private func phase(_ rect: CGRect) -> CFTimeInterval {
        let across = progress.rightToLeft ? 1 - rect.midX : rect.midX
        return CFTimeInterval((1 - rect.maxY) * 0.9 + across * 0.35)
    }

    private func reconcile(animated: Bool = true) {
        guard bounds.width > 0 else { return }
        let moves = Self.moves
        // Blocks keep their glow until the translation comes; once the lines went out, only the balloons being
        // translated keep it.
        let kept = progress.translating
            ? progress.blocks.filter { block in progress.read.contains { $0.bounds.intersects(block) } }
            : progress.blocks
        let glowKeys = Dictionary(kept.map { (Self.key($0), $0) }, uniquingKeysWith: { first, _ in first })
        for (key, glow) in glows where glowKeys[key] == nil {
            fadeOut(glow.layer)
            glows.removeValue(forKey: key)
        }
        for (order, rect) in kept.enumerated() where glows[Self.key(rect)] == nil {
            let glow = makeGlow(rect, moves: moves)
            layer.insertSublayer(glow, at: 0)
            glows[Self.key(rect)] = Glow(layer: glow, rect: rect)
            // Blocks light up one after another in reading order, all within half a second.
            if animated { appear(glow, delay: min(0.5, Double(order) * 0.045), grow: true) }
        }

        let regionKeys = Dictionary(progress.read.map { (Self.key($0.placement?.bounds ?? $0.bounds), $0) },
                                    uniquingKeysWith: { first, _ in first })
        for (key, piece) in pieces where regionKeys[key] == nil {
            piece.views.forEach { view in
                UIView.animate(withDuration: 0.25, animations: { view.alpha = 0 }, completion: { _ in view.removeFromSuperview() })
            }
            fadeOut(piece.bars)
            pieces.removeValue(forKey: key)
        }
        for region in progress.read {
            let key = Self.key(region.placement?.bounds ?? region.bounds)
            guard pieces[key] == nil else { continue }
            let piece = makePiece(region, moves: moves)
            pieces[key] = piece
            guard animated else { continue }
            for view in piece.views {
                view.alpha = 0
                let shown = view is UIImageView ? style.opacity : 1
                UIView.animate(withDuration: 0.28, delay: 0, options: [.curveEaseOut]) { view.alpha = shown }
            }
            appear(piece.bars, delay: 0.08, grow: false)
        }
    }

    /// A rounded outline around a text block in a turning gradient, over a faint tint.
    private func makeGlow(_ rect: CGRect, moves: Bool) -> CALayer {
        let box = frame(of: rect).insetBy(dx: -4, dy: -4)
        let radius = min(14, min(box.width, box.height) * 0.28)
        let container = CALayer()
        container.frame = box

        let tint = CALayer()
        tint.frame = container.bounds
        tint.cornerRadius = radius
        tint.cornerCurve = .continuous
        tint.backgroundColor = UIColor(red: 0.62, green: 0.45, blue: 1, alpha: 0.10).cgColor
        container.addSublayer(tint)

        // The stroke shows a gradient turning beneath it: a square wider than the box's diagonal turns, and only
        // the outline lets it through.
        let ring = CALayer()
        ring.frame = container.bounds
        let outline = CAShapeLayer()
        outline.frame = ring.bounds
        let lineWidth = max(1.5, min(2.5, min(box.width, box.height) * 0.04))
        outline.path = UIBezierPath(roundedRect: ring.bounds.insetBy(dx: lineWidth / 2, dy: lineWidth / 2),
                                    cornerRadius: radius).cgPath
        outline.lineWidth = lineWidth
        outline.fillColor = nil
        outline.strokeColor = UIColor.black.cgColor
        ring.mask = outline
        let side = hypot(box.width, box.height)
        let gradient = CAGradientLayer()
        gradient.type = .conic
        gradient.frame = CGRect(x: (box.width - side) / 2, y: (box.height - side) / 2, width: side, height: side)
        gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
        gradient.endPoint = CGPoint(x: 0.5, y: 0)
        gradient.colors = Self.glowColors.map(\.cgColor)
        ring.addSublayer(gradient)
        container.addSublayer(ring)

        if moves {
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.fromValue = 0
            turn.toValue = Double.pi * 2
            turn.duration = 2.6
            turn.repeatCount = .infinity
            // Each block starts the turn at its own angle, so the page does not pulse as one.
            turn.timeOffset = phase(rect) * 2
            gradient.add(turn, forKey: "turn")
            let breathe = CABasicAnimation(keyPath: "opacity")
            breathe.fromValue = 0.55
            breathe.toValue = 1
            breathe.duration = 1.1
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            breathe.timeOffset = phase(rect)
            tint.add(breathe, forKey: "breathe")
        }
        return container
    }

    static let glowColors: [UIColor] = [
        UIColor(red: 1.00, green: 0.42, blue: 0.60, alpha: 1),
        UIColor(red: 0.66, green: 0.44, blue: 1.00, alpha: 1),
        UIColor(red: 0.30, green: 0.61, blue: 1.00, alpha: 1),
        UIColor(red: 0.25, green: 0.82, blue: 0.79, alpha: 1),
        UIColor(red: 1.00, green: 0.71, blue: 0.28, alpha: 1),
        UIColor(red: 1.00, green: 0.42, blue: 0.60, alpha: 1),
    ]

    /// The block's lettering painted out (or a backing box where there is no typesetting), and shimmering lines
    /// roughly where the translation will be set.
    private func makePiece(_ region: ReaderTextRegion, moves: Bool) -> Piece {
        let colors: (fill: UIColor, text: UIColor) = region.placement?.colors(style: style) ?? (style.fill, style.textColor)
        var views: [UIView] = []
        for patch in region.placement?.patches ?? [] {
            guard let image = UIImage(data: patch.png) else { continue }
            let view = UIImageView(image: image)
            view.contentMode = .scaleToFill
            view.frame = frame(of: patch.area)
            view.alpha = style.opacity
            addSubview(view)
            views.append(view)
        }
        let label = frame(of: region.placement?.bounds ?? region.bounds)
        let lines = Self.lines(in: label, characterHeight: region.placement?.characterHeight.map { $0 * bounds.height })
        if region.placement?.patches.isEmpty ?? true {
            // Nothing painted out: a backing like the translation's own covers the original while it waits.
            let backing = UIView(frame: lines.reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -6, dy: -5))
            backing.backgroundColor = colors.fill
            backing.layer.cornerRadius = min(10, backing.bounds.height / 2)
            backing.layer.cornerCurve = .continuous
            addSubview(backing)
            views.append(backing)
        }

        let path = UIBezierPath()
        for line in lines { path.append(UIBezierPath(roundedRect: line, cornerRadius: line.height / 2)) }
        let bars = CALayer()
        bars.frame = bounds
        let base = CAShapeLayer()
        base.frame = bounds
        base.path = path.cgPath
        base.fillColor = colors.text.withAlphaComponent(0.16).cgColor
        bars.addSublayer(base)
        if moves, let area = lines.first.map({ lines.reduce($0) { $0.union($1) } }) {
            // A brighter band sweeps along the lines, starting in reading order across the page.
            let shine = CAGradientLayer()
            shine.frame = area
            shine.startPoint = CGPoint(x: 0, y: 0.5)
            shine.endPoint = CGPoint(x: 1, y: 0.5)
            let glint = colors.text.withAlphaComponent(0.34).cgColor, clear = colors.text.withAlphaComponent(0).cgColor
            shine.colors = [clear, glint, clear]
            shine.locations = [0, 0.5, 1]
            let mask = CAShapeLayer()
            mask.frame = CGRect(origin: .zero, size: area.size)
            var move = CGAffineTransform(translationX: -area.minX, y: -area.minY)
            mask.path = path.cgPath.copy(using: &move)
            shine.mask = mask
            let sweep = CABasicAnimation(keyPath: "locations")
            sweep.fromValue = [-1, -0.6, -0.2]
            sweep.toValue = [1.2, 1.6, 2]
            sweep.duration = 1.5
            sweep.repeatCount = .infinity
            sweep.timeOffset = phase(region.placement?.bounds ?? region.bounds)
            if progress.rightToLeft { shine.startPoint = CGPoint(x: 1, y: 0.5); shine.endPoint = CGPoint(x: 0, y: 0.5) }
            shine.add(sweep, forKey: "sweep")
            bars.addSublayer(shine)
        }
        layer.addSublayer(bars)
        return Piece(views: views, bars: bars, region: region)
    }

    /// Bars standing in for the translation's lines in `label`: as tall as a line of the original lettering where
    /// that was measured, as many as fit (at most five), widths varied like set text, centred.
    static func lines(in label: CGRect, characterHeight: CGFloat?) -> [CGRect] {
        guard label.width > 2, label.height > 2 else { return [] }
        let barHeight = max(4, min(label.height * 0.5, (characterHeight ?? label.height * 0.2) * 0.55, 14))
        let gap = barHeight * 0.85
        let count = max(1, min(5, Int((label.height * 0.8 + gap) / (barHeight + gap))))
        let widths: [CGFloat] = [0.92, 0.74, 0.86, 0.66, 0.8]
        let total = CGFloat(count) * barHeight + CGFloat(count - 1) * gap
        let top = label.midY - total / 2
        let usable = label.width * 0.86
        return (0..<count).map { index in
            let width = max(barHeight * 2, usable * (count == 1 ? 0.8 : (index == count - 1 ? 0.55 : widths[index % widths.count])))
            return CGRect(x: label.midX - width / 2, y: top + CGFloat(index) * (barHeight + gap), width: width, height: barHeight)
        }
    }

    // MARK: Motion

    private func appear(_ layer: CALayer, delay: CFTimeInterval, grow: Bool) {
        let begin = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        let group = CAAnimationGroup()
        if grow {
            let scale = CASpringAnimation(keyPath: "transform.scale")
            scale.fromValue = 1.12
            scale.toValue = 1
            scale.damping = 14
            scale.initialVelocity = 0
            scale.duration = 0.5
            group.animations = [fade, scale]
            group.duration = 0.5
        } else {
            group.animations = [fade]
            group.duration = 0.3
        }
        group.beginTime = begin
        group.fillMode = .backwards
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(group, forKey: "appear")
    }

    private func fadeOut(_ layer: CALayer) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.25)
        CATransaction.setCompletionBlock { layer.removeFromSuperlayer() }
        layer.opacity = 0
        CATransaction.commit()
    }
}
