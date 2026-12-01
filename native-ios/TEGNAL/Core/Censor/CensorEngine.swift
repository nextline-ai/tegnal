import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// An image ready to show with Censor on: covered where parts were found, or the original
/// bytes when nothing was.
struct CensoredImage: Sendable {
    let data: Data
    let mime: String
    let found: Int
}

/// Thread-safe holder for finished results; NSCache locks itself.
private final class CensorResultCache: @unchecked Sendable {
    private final class Box { let value: Any; init(_ value: Any) { self.value = value } }
    private let results = NSCache<NSString, Box>()
    private let previews = NSCache<NSString, CGImage>()
    init() { results.countLimit = 8; previews.countLimit = 8 }
    func result(_ key: String) -> CensoredImage? { results.object(forKey: key as NSString)?.value as? CensoredImage }
    func store(_ result: CensoredImage, key: String) { results.setObject(Box(result), forKey: key as NSString) }
    func preview(_ key: String) -> CGImage? { previews.object(forKey: key as NSString) }
    func store(preview: CGImage, key: String) { previews.setObject(preview, forKey: key as NSString) }
    func clear() { results.removeAllObjects(); previews.removeAllObjects() }
}

/// Checks Image Mode's originals with the installed model and covers what it finds.
/// One image is checked at a time, which bounds memory on large originals.
actor CensorEngine {
    static let shared = CensorEngine()
    /// Originals are decoded no larger than this on the longer side before checking and covering.
    static let workingLongSide = 4096

    private let cache = CensorResultCache()
    private var detectors: [String: CensorDetector] = [:]
    private var flights: [String: Task<CensoredImage, Error>] = [:]

    func reset() {
        detectors = [:]
        flights.values.forEach { $0.cancel() }; flights = [:]
        cache.clear()
    }

    nonisolated func key(url: URL, server: BooruServer, settings: CensorSettings) -> String {
        let installed = CensorModelFiles.installed()
        let model = installed.isEmpty ? "none" : installed.map { "\($0.id)-\($0.version)" }.joined(separator: "+")
        return "\(model)|\(settings.signature)|\(server.canonicalAddress):\(server.id):\(url.absoluteString)"
    }

    /// A small covered copy of a finished image, for the viewer's held frame.
    nonisolated func preview(url: URL, server: BooruServer, settings: CensorSettings) -> CGImage? {
        cache.preview(key(url: url, server: server, settings: settings))
    }

    func censored(url: URL, server: BooruServer, settings: CensorSettings) async throws -> CensoredImage {
        let key = key(url: url, server: server, settings: settings)
        if let done = cache.result(key) { return done }
        if let flight = flights[key] { return try await flight.value }
        let flight = Task<CensoredImage, Error> {
            let data = try await BooruViewerImageCache.shared.data(url: url, server: server)
            return try check(data, key: key, settings: settings)
        }
        flights[key] = flight
        defer { if flights[key] == flight { flights[key] = nil } }
        return try await flight.value
    }

    /// Everything every installed model finds in one image, by model id, nothing left out: for the Settings preview,
    /// which applies each layer's parts itself as they change.
    func previewFinds(_ image: CGImage) throws -> [String: [CensorDetection]] {
        var finds: [String: [CensorDetection]] = [:]
        for detector in try loadedDetectors() { finds[detector.listing.id] = try detector.detect(image) }
        return finds
    }

    /// Prepares the next image while the current one is on screen.
    func prefetch(url: URL, server: BooruServer, settings: CensorSettings) async {
        _ = try? await censored(url: url, server: server, settings: settings)
    }

    /// Every installed model, loaded once each.
    private func loadedDetectors() throws -> [CensorDetector] {
        let installed = CensorModelFiles.installed()
        guard !installed.isEmpty else { throw CensorError.modelMissing }
        return try installed.map { listing in
            let key = "\(listing.id)-\(listing.version)"
            if let loaded = detectors[key] { return loaded }
            let made = try CensorDetector(listing: listing, compiled: CensorModelFiles.compiled(listing))
            detectors[key] = made
            return made
        }
    }

    private func check(_ data: Data, key: String, settings: CensorSettings) throws -> CensoredImage {
        try Task.checkCancellation()
        let detectors = try loadedDetectors()
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Self.workingLongSide, kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { throw CensorError.unreadableImage }
        let result = try Self.cover(image, originalData: data, originalMime: UTType(type as String)?.preferredMIMEType ?? "image/jpeg",
                                    detectors: detectors, settings: settings)
        cache.store(result.image, key: key)
        if let preview = result.preview { cache.store(preview: preview, key: key) }
        return result.image
    }

    /// Runs each enabled layer's model and draws the layers from the bottom up. Nothing drawn returns the original bytes.
    /// A model that fails stops the whole check: a partial check could show a part the failed model would have found.
    static func cover(_ image: CGImage, originalData: Data, originalMime: String, detectors: [CensorDetector],
                      settings: CensorSettings) throws -> (image: CensoredImage, preview: CGImage?) {
        let layers = try findLayers(image, detectors: detectors, settings: settings)
        guard let covered = CensorRenderer.compose(image, layers: layers) else {
            return (CensoredImage(data: originalData, mime: originalMime, found: 0), nil)
        }
        guard let encoded = CensorRenderer.encode(covered, opaque: CensorRenderer.isOpaque(image)) else { throw CensorError.modelFailed }
        return (CensoredImage(data: encoded.data, mime: encoded.mime, found: layers.reduce(0) { $0 + $1.finds.count }), shrink(covered, longSide: 1600))
    }

    /// Each enabled layer with an installed model, top first, with what its model finds. Parts the layer switched
    /// off are left out: not covered when covering, not kept when keeping.
    static func findLayers(_ image: CGImage, detectors: [CensorDetector], settings: CensorSettings) throws -> [(layer: CensorLayer, finds: [CensorDetection])] {
        let byModel = Dictionary(detectors.map { ($0.listing.id, $0) }, uniquingKeysWith: { first, _ in first })
        return try settings.layers(for: detectors.map(\.listing.id)).compactMap { layer in
            guard layer.enabled, let detector = byModel[layer.modelID] else { return nil }
            do { return (layer, try detector.detect(image, excluding: layer.excludedClassNames)) }
            catch { throw CensorError.modelFailed }
        }
    }

    private static func shrink(_ image: CGImage, longSide: Int) -> CGImage? {
        let long = max(image.width, image.height)
        guard long > longSide else { return image }
        let scale = CGFloat(longSide) / CGFloat(long)
        let width = max(1, Int(CGFloat(image.width) * scale)), height = max(1, Int(CGFloat(image.height) * scale))
        guard let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        canvas.interpolationQuality = .high
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return canvas.makeImage()
    }
}
