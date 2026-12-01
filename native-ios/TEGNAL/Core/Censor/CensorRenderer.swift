import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// Covers found parts, and makes the strong blur shown while an image waits or cannot be checked.
enum CensorRenderer {
    private static let context = CIContext(options: [.cacheIntermediates: false])
    /// The mask is drawn and widened at this long side at most, then scaled to the image.
    static let maskLongSide: CGFloat = 1024

    /// Where to cover, as a grayscale image the size of `imageSize` (white = cover), or nil when nothing is covered.
    /// `margin` widens every find by that share of the image's longer side. `keep` covers everything but the
    /// finds, and with no find the whole image.
    static func mask(_ detections: [CensorDetection], imageSize: CGSize, shape: CensorShape, margin: Double, keep: Bool = false) -> CIImage? {
        guard imageSize.width >= 1, imageSize.height >= 1 else { return nil }
        let full = CGRect(origin: .zero, size: imageSize)
        if detections.isEmpty { return keep ? CIImage(color: .white).cropped(to: full) : nil }
        if shape == .whole && !keep { return CIImage(color: .white).cropped(to: full) }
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
        for detection in detections {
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
    static func cover(_ image: CGImage, mask: CIImage, layer: CensorLayer) -> CGImage? {
        context.createCGImage(cover(CIImage(cgImage: image), mask: mask, layer: layer), from: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }

    /// Draws the layers from the bottom up, each over what the ones below left, and returns nil when
    /// none of them covered anything. `layers` is top first, as Settings lists them.
    static func compose(_ image: CGImage, layers: [(layer: CensorLayer, finds: [CensorDetection])]) -> CGImage? {
        let size = CGSize(width: image.width, height: image.height)
        var picture = CIImage(cgImage: image)
        var drew = false
        for (layer, finds) in layers.reversed() where layer.enabled {
            guard let mask = mask(finds, imageSize: size, shape: layer.effectiveShape, margin: layer.margin, keep: layer.mode == .keep) else { continue }
            picture = cover(picture, mask: mask, layer: layer)
            drew = true
        }
        return drew ? context.createCGImage(picture, from: CGRect(origin: .zero, size: size)) : nil
    }

    private static func cover(_ original: CIImage, mask: CIImage, layer: CensorLayer) -> CIImage {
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
        case .black:
            effect = CIImage(color: .black).cropped(to: extent)
        }
        return effect.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: original, kCIInputMaskImageKey: mask])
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
