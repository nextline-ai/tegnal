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
    /// With a layer that keeps parts (a window): whether any of them was found, so something shows; nil without one.
    var kept: Bool? = nil
}

/// Thread-safe holder for finished results; NSCache locks itself.
private final class CensorResultCache: @unchecked Sendable {
    private final class Box { let value: Any; init(_ value: Any) { self.value = value } }
    private let results = NSCache<NSString, Box>()
    private let previews = NSCache<NSString, CGImage>()
    /// Whether a window showed something, kept far longer than the pictures: the viewer's skip asks it for every neighbour.
    private let kept = NSCache<NSString, NSNumber>()
    init() { results.countLimit = 8; previews.countLimit = 8; kept.countLimit = 2000 }
    func kept(_ key: String) -> Bool? { kept.object(forKey: key as NSString)?.boolValue }
    func store(kept value: Bool, key: String) { kept.setObject(NSNumber(value: value), forKey: key as NSString) }
    func result(_ key: String) -> CensoredImage? { results.object(forKey: key as NSString)?.value as? CensoredImage }
    func store(_ result: CensoredImage, key: String) { results.setObject(Box(result), forKey: key as NSString) }
    func preview(_ key: String) -> CGImage? { previews.object(forKey: key as NSString) }
    func store(preview: CGImage, key: String) { previews.setObject(preview, forKey: key as NSString) }
    func clear() { results.removeAllObjects(); previews.removeAllObjects(); kept.removeAllObjects() }
}

/// Checks pictures from every mode with the installed models and covers what the recipe asks for.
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
        key("\(server.canonicalAddress):\(server.id):\(url.absoluteString)", settings: settings)
    }

    /// A cache key for one picture from any mode: the installed models, the recipe, and the picture's own name.
    nonisolated func key(_ name: String, settings: CensorSettings) -> String {
        let installed = CensorModelFiles.installed()
        let model = installed.isEmpty ? "none" : installed.map { "\($0.id)-\($0.version)" }.joined(separator: "+")
        return "\(model)|\(settings.signature)|\(name)"
    }

    /// A small covered copy of a finished image, for the viewer's held frame.
    nonisolated func preview(url: URL, server: BooruServer, settings: CensorSettings) -> CGImage? {
        cache.preview(key(url: url, server: server, settings: settings))
    }
    nonisolated func preview(key: String) -> CGImage? { cache.preview(key) }
    /// Whether the window showed something of a picture already checked, without waiting; nil when not checked yet.
    nonisolated func kept(url: URL, server: BooruServer, settings: CensorSettings) -> Bool? {
        cache.kept(key(url: url, server: server, settings: settings))
    }
    /// A finished result, without waiting.
    nonisolated func cached(key: String) -> CensoredImage? { cache.result(key) }

    func censored(url: URL, server: BooruServer, settings: CensorSettings) async throws -> CensoredImage {
        try await censored(key: key(url: url, server: server, settings: settings), settings: settings) {
            try await BooruViewerImageCache.shared.data(url: url, server: server)
        }
    }

    /// Any mode's picture, read by `data` once and covered; one flight per key.
    func censored(key: String, settings: CensorSettings, data: @escaping @Sendable () async throws -> Data) async throws -> CensoredImage {
        if let done = cache.result(key) { return done }
        if let flight = flights[key] { return try await flight.value }
        let flight = Task<CensoredImage, Error> {
            let bytes = try await data()
            return try check(bytes, key: key, settings: settings)
        }
        flights[key] = flight
        defer { if flights[key] == flight { flights[key] = nil } }
        return try await flight.value
    }

    /// Everything every installed model finds in one image, nothing left out: for the Settings preview,
    /// which applies each layer's blocks itself as they change.
    func previewFinds(_ image: CGImage) throws -> [CensorDetection] {
        var finds: [CensorDetection] = []
        for detector in try loadedDetectors() { finds += try detector.detect(image) }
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
        if let kept = result.image.kept { cache.store(kept: kept, key: key) }
        if let preview = result.preview { cache.store(preview: preview, key: key) }
        return result.image
    }

    /// Runs each enabled layer's model and draws the layers from the bottom up. Nothing drawn returns the original bytes.
    /// A model that fails stops the whole check: a partial check could show a part the failed model would have found.
    static func cover(_ image: CGImage, originalData: Data, originalMime: String, detectors: [CensorDetector],
                      settings: CensorSettings) throws -> (image: CensoredImage, preview: CGImage?) {
        let layers = try findLayers(image, detectors: detectors, settings: settings)
        let kept = keptFound(layers)
        guard let covered = CensorRenderer.compose(image, layers: layers) else {
            return (CensoredImage(data: originalData, mime: originalMime, found: 0, kept: kept), nil)
        }
        guard let encoded = CensorRenderer.encode(covered, opaque: CensorRenderer.isOpaque(image)) else { throw CensorError.modelFailed }
        return (CensoredImage(data: encoded.data, mime: encoded.mime, found: layers.reduce(0) { $0 + $1.finds.count }, kept: kept), shrink(covered, longSide: 1600))
    }

    /// With layers that keep parts: whether any of them found its part (else the whole picture is covered); nil without one.
    static func keptFound(_ layers: [(layer: CensorLayer, finds: [CensorDetection])]) -> Bool? {
        let keeping = layers.filter { $0.layer.mode == .keep }
        return keeping.isEmpty ? nil : keeping.contains { !$0.finds.isEmpty }
    }

    /// Each enabled layer, top first, with what the installed models find of its blocks. Each model runs once, looking only
    /// for the classes some layer uses; a model none of the blocks needs does not run.
    static func findLayers(_ image: CGImage, detectors: [CensorDetector], settings: CensorSettings) throws -> [(layer: CensorLayer, finds: [CensorDetection])] {
        let layers = settings.layers.filter { $0.enabled && !$0.blocks.isEmpty }
        let needed = layers.reduce(into: Set<String>()) { $0.formUnion($1.classNames) }
        var finds: [CensorDetection] = []
        for detector in detectors {
            let classes = Set(detector.listing.classes)
            guard !classes.isDisjoint(with: needed) else { continue }
            do { finds += try detector.detect(image, excluding: classes.subtracting(needed)) }
            catch { throw CensorError.modelFailed }
        }
        return assign(finds, to: layers)
    }

    /// Each layer with the finds of its own blocks.
    static func assign(_ finds: [CensorDetection], to layers: [CensorLayer]) -> [(layer: CensorLayer, finds: [CensorDetection])] {
        layers.filter { $0.enabled && !$0.blocks.isEmpty }.map { layer in
            let classes = layer.classNames
            return (layer, finds.filter { classes.contains($0.className) })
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
