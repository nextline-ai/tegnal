import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import CoreText

/// One black bar of the band effect: over one find, or over finds that sit side by side (a pair of eyes), turned along them.
/// In image coordinates (top-left origin); `angle` in radians, clockwise on screen.
struct CensorBand: Equatable, Sendable {
    var center: CGPoint
    var angle: CGFloat
    var length: CGFloat
    var thickness: CGFloat

    /// Finds closer than about three of their widths, at much the same size and not steeply above one another, join one bar.
    /// `widen` grows each bar on every side.
    static func bands(_ boxes: [CGRect], widen: CGFloat) -> [CensorBand] {
        let boxes = boxes.filter { $0.width > 0 && $0.height > 0 }
        var parent = Array(boxes.indices)
        func root(_ i: Int) -> Int { var i = i; while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }; return i }
        for i in boxes.indices {
            for j in boxes.indices where j > i {
                let a = boxes[i], b = boxes[j]
                let dx = b.midX - a.midX, dy = b.midY - a.midY
                let distance = (dx * dx + dy * dy).squareRoot()
                let size = max(a.width, b.width)
                let ratio = max(a.width * a.height, b.width * b.height) / min(a.width * a.height, b.width * b.height)
                if distance <= size * 3.2, abs(dy) <= abs(dx) * 0.75 + max(a.height, b.height) * 0.3, ratio < 5 {
                    parent[root(i)] = root(j)
                }
            }
        }
        let groups = Dictionary(grouping: boxes.indices, by: root).values.map { $0.map { boxes[$0] } }
        return groups.map { group in
            let sorted = group.sorted { $0.midX < $1.midX }
            let first = sorted.first!, last = sorted.last!
            let width = group.map(\.width).reduce(0, +) / CGFloat(group.count)
            let height = group.map(\.height).max()!
            let dx = last.midX - first.midX, dy = last.midY - first.midY
            let span = (dx * dx + dy * dy).squareRoot()
            let angle = span > 0 ? atan2(dy, dx) : 0
            let center = CGPoint(x: group.map(\.midX).reduce(0, +) / CGFloat(group.count), y: group.map(\.midY).reduce(0, +) / CGFloat(group.count))
            // A little past the outer finds, as such bars are drawn.
            return CensorBand(center: span > 0 ? CGPoint(x: (first.midX + last.midX) / 2, y: (first.midY + last.midY) / 2) : center,
                              angle: angle, length: span + width * 1.3 + widen * 2, thickness: height + widen * 2)
        }.sorted { ($0.center.y, $0.center.x) < ($1.center.y, $1.center.x) }
    }
}

/// Covers found parts, and makes the strong blur shown while an image waits or cannot be checked.
enum CensorRenderer {
    private static let context = CIContext(options: [.cacheIntermediates: false])
    /// The mask is drawn and widened at this long side at most, then scaled to the image.
    static let maskLongSide: CGFloat = 1024

    /// Where to cover, as a grayscale image the size of `imageSize` (white = cover), or nil when nothing is covered.
    /// `margin` widens every find by that share of the image's longer side. `keep` covers everything but the
    /// finds, and with no find the whole image.
    static func mask(_ detections: [CensorDetection], imageSize: CGSize, shape: CensorShape, margin: Double, keep: Bool = false, band: Bool = false) -> CIImage? {
        guard imageSize.width >= 1, imageSize.height >= 1 else { return nil }
        let full = CGRect(origin: .zero, size: imageSize)
        if detections.isEmpty { return keep ? CIImage(color: .white).cropped(to: full) : nil }
        if shape == .whole && !keep && !band { return CIImage(color: .white).cropped(to: full) }
        let reduce = min(1, maskLongSide / max(imageSize.width, imageSize.height))
        let width = max(1, Int((imageSize.width * reduce).rounded())), height = max(1, Int((imageSize.height * reduce).rounded()))
        guard let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        canvas.setFillColor(gray: 0, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
        canvas.interpolationQuality = .high
        // Top-left image rectangles to the canvas's bottom-left space.
        let place = { (rect: CGRect) -> CGRect in
            CGRect(x: rect.minX * reduce, y: CGFloat(height) - rect.maxY * reduce, width: rect.width * reduce, height: rect.height * reduce)
        }
        let widen = margin * Double(max(width, height))
        canvas.setFillColor(gray: 1, alpha: 1)
        if band {
            for bar in CensorBand.bands(detections.map(\.box), widen: CGFloat(margin) * max(imageSize.width, imageSize.height)) {
                canvas.saveGState()
                // Image space (top-left) to the canvas's bottom-left space, scaled.
                canvas.translateBy(x: bar.center.x * reduce, y: CGFloat(height) - bar.center.y * reduce)
                canvas.rotate(by: -bar.angle)
                canvas.fill(CGRect(x: -bar.length * reduce / 2, y: -bar.thickness * reduce / 2, width: bar.length * reduce, height: bar.thickness * reduce))
                canvas.restoreGState()
            }
        }
        for detection in band ? [] : detections {
            if shape == .box || shape == .whole {
                // A box grows by the margin itself, which costs nothing however wide it is.
                canvas.fill(place(detection.box).insetBy(dx: -widen, dy: -widen))
                continue
            }
            if shape == .circle {
                canvas.fillEllipse(in: place(detection.box).insetBy(dx: -widen, dy: -widen))
                continue
            }
            canvas.saveGState()
            canvas.clip(to: place(detection.box))
            if let outline = outlineImage(detection.mask, size: detection.maskSize) {
                canvas.clip(to: place(detection.maskRect), mask: outline)
            }
            canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
            canvas.restoreGState()
        }
        guard let drawn = canvas.makeImage() else { return nil }
        var mask = CIImage(cgImage: drawn)
        if shape == .outline, widen >= 0.5 {
            mask = mask.applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: widen]).cropped(to: mask.extent)
        }
        let scale = CGAffineTransform(scaleX: imageSize.width / CGFloat(width), y: imageSize.height / CGFloat(height))
        if keep { mask = mask.applyingFilter("CIColorInvert") }
        // Scaling softens the edge; the threshold makes it hard again, so no original pixel is half shown.
        return mask.transformed(by: scale).applyingFilter("CIColorThreshold", parameters: ["inputThreshold": 0.5]).cropped(to: full)
    }

    private static func outlineImage(_ mask: [UInt8], size: Int) -> CGImage? {
        guard size > 0, mask.count == size * size, let provider = CGDataProvider(data: Data(mask) as CFData) else { return nil }
        return CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: size,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// The image with the masked area covered by the layer's effect.
    static func cover(_ image: CGImage, mask: CIImage, layer: CensorLayer, finds: [CensorDetection] = []) -> CGImage? {
        context.createCGImage(cover(CIImage(cgImage: image), mask: mask, layer: layer, finds: finds), from: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }

    /// Draws the layers from the bottom up, each over what the ones below left, and returns nil when
    /// none of them covered anything. `layers` is top first, as Settings lists them.
    static func compose(_ image: CGImage, layers: [(layer: CensorLayer, finds: [CensorDetection])]) -> CGImage? {
        let size = CGSize(width: image.width, height: image.height)
        var picture = CIImage(cgImage: image)
        var drew = false
        for (layer, finds) in layers.reversed() where layer.enabled {
            guard let mask = mask(finds, imageSize: size, shape: layer.effectiveShape, margin: layer.margin, keep: layer.mode == .keep,
                                  band: layer.effect == .band) else { continue }
            picture = cover(picture, mask: mask, layer: layer, finds: finds)
            drew = true
        }
        return drew ? context.createCGImage(picture, from: CGRect(origin: .zero, size: size)) : nil
    }

    private static func cover(_ original: CIImage, mask: CIImage, layer: CensorLayer, finds: [CensorDetection]) -> CIImage {
        let extent = original.extent
        let unit = Double(max(extent.width, extent.height)) * layer.strength
        let effect: CIImage
        switch layer.effect {
        case .mosaic:
            effect = original.clampedToExtent().applyingFilter("CIPixellate", parameters: [
                kCIInputCenterKey: CIVector(x: 0, y: 0), kCIInputScaleKey: max(4, unit),
            ]).cropped(to: extent)
        case .blur:
            // Blurring a smaller copy costs far less for the same look.
            let shrink = min(1, 512 / max(extent.width, extent.height))
            effect = original.clampedToExtent().transformed(by: .init(scaleX: shrink, y: shrink))
                .applyingGaussianBlur(sigma: max(4, unit) * shrink)
                .transformed(by: .init(scaleX: 1 / shrink, y: 1 / shrink)).cropped(to: extent)
        case .black, .band:
            effect = CIImage(color: .black).cropped(to: extent)
        }
        var covered = effect
        if let words = words(layer: layer, finds: finds, size: extent.size) { covered = words.composited(over: effect) }
        return covered.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: original, kCIInputMaskImageKey: mask])
    }

    /// The layer's words drawn in white with a dark edge, readable over any effect: along each bar with the band, in offset rows
    /// over the whole image otherwise (the mask keeps them to the covered area). Drawn at most 2048 pixels on the long side.
    static func words(layer: CensorLayer, finds: [CensorDetection], size: CGSize) -> CIImage? {
        let text = layer.overlayText
        guard !text.isEmpty, size.width >= 1, size.height >= 1 else { return nil }
        let long = max(size.width, size.height)
        let reduce = min(1, 2048 / long)
        let width = max(1, Int((size.width * reduce).rounded())), height = max(1, Int((size.height * reduce).rounded()))
        guard let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        canvas.setShouldAntialias(true)
        func line(_ points: CGFloat) -> (CTLine, width: CGFloat, ascent: CGFloat, descent: CGFloat) {
            let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, max(4, points), nil)
                ?? CTFontCreateWithName("Helvetica-Bold" as CFString, max(4, points), nil)
            let attributes: [CFString: Any] = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: CGColor(gray: 1, alpha: 1),
                                               kCTStrokeColorAttributeName: CGColor(gray: 0, alpha: 0.85), kCTStrokeWidthAttributeName: -3.0]
            let made = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary))
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            let width = CGFloat(CTLineGetTypographicBounds(made, &ascent, &descent, &leading))
            return (made, width, ascent, descent)
        }
        /// Repeats the words along x from `from` to `to`, baseline centred on y = 0, a gap of half their height between.
        func repeatAlong(_ drawn: (CTLine, width: CGFloat, ascent: CGFloat, descent: CGFloat), from: CGFloat, to: CGFloat) {
            let step = drawn.width + (drawn.ascent + drawn.descent) * 0.6
            guard step > 1 else { return }
            var x = from
            while x < to {
                canvas.textPosition = CGPoint(x: x, y: -(drawn.ascent - drawn.descent) / 2)
                CTLineDraw(drawn.0, canvas)
                x += step
            }
        }
        if layer.effect == .band {
            let widen = CGFloat(layer.margin) * long
            for bar in CensorBand.bands(finds.map(\.box), widen: widen) {
                let drawn = line(bar.thickness * reduce * 0.6)
                let half = bar.length * reduce / 2
                canvas.saveGState()
                canvas.translateBy(x: bar.center.x * reduce, y: CGFloat(height) - bar.center.y * reduce)
                canvas.rotate(by: -bar.angle)
                canvas.clip(to: CGRect(x: -half, y: -bar.thickness * reduce / 2, width: half * 2, height: bar.thickness * reduce))
                // Centred: the first copy starts so the run is balanced on the bar.
                let step = drawn.width + (drawn.ascent + drawn.descent) * 0.6
                let count = max(1, Int(((half * 2) / max(step, 1)).rounded(.up)))
                repeatAlong(drawn, from: -CGFloat(count) * step / 2 + (drawn.ascent + drawn.descent) * 0.3, to: half)
                canvas.restoreGState()
            }
        } else {
            let drawn = line(CGFloat(layer.textSize) * long * reduce)
            let rowHeight = (drawn.ascent + drawn.descent) * 1.9
            let step = drawn.width + (drawn.ascent + drawn.descent) * 0.6
            guard rowHeight > 1 else { return nil }
            var row = 0
            var y = CGFloat(height) - rowHeight / 2
            while y > -rowHeight {
                canvas.saveGState()
                canvas.translateBy(x: 0, y: y)
                repeatAlong(drawn, from: row % 2 == 0 ? 0 : -step / 2, to: CGFloat(width))
                canvas.restoreGState()
                y -= rowHeight; row += 1
            }
        }
        guard let image = canvas.makeImage() else { return nil }
        return CIImage(cgImage: image).transformed(by: CGAffineTransform(scaleX: size.width / CGFloat(width), y: size.height / CGFloat(height)))
            .cropped(to: CGRect(origin: .zero, size: size))
    }

    /// A tiny, blurred copy shown in place of an image: enlarged, it shows only colors.
    static func veil(_ image: CGImage) -> CGImage? {
        let long = CGFloat(max(image.width, image.height))
        guard long > 0 else { return nil }
        let scale = 24 / long
        let width = max(1, Int((CGFloat(image.width) * scale).rounded())), height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        guard let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        canvas.interpolationQuality = .medium
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let small = canvas.makeImage() else { return nil }
        let soft = CIImage(cgImage: small).clampedToExtent().applyingGaussianBlur(sigma: 1.5).cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
        return context.createCGImage(soft, from: soft.extent)
    }

    static func isOpaque(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: true
        default: false
        }
    }

    /// JPEG for opaque images, PNG when the original had transparency.
    static func encode(_ image: CGImage, opaque: Bool) -> (data: Data, mime: String)? {
        let type = opaque ? UTType.jpeg : UTType.png
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, opaque ? [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary : nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return (data as Data, type.preferredMIMEType ?? "image/jpeg")
    }
}
