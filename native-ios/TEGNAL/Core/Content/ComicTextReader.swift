import CoreGraphics
import CoreML
import Foundation

/// Reads Japanese comic lettering with two downloaded models instead of Vision: a detector finds each
/// block of lettering (inside a balloon or not), and a recognizer made for comics reads each block
/// whole, vertical columns and furigana included. Vision reads printed lines well but splits or
/// misreads vertical balloon text; these models were trained on comic pages.
///
/// The models: comic-text-detector's text-block output (YOLO-style, GPL-3.0, by dmMaze; converted from
/// its author's published weights only) and manga-ocr-base (ViT encoder + BERT decoder, Apache-2.0,
/// by kha-white). How they were converted: docs/ocr/model/ctd_export.py and export.py; `ctd.py` and
/// `ctd_verify.py` there are the pipeline this file follows.
actor ComicTextReader {
    static let shared = ComicTextReader()

    struct Block: Equatable, Sendable {
        let score: Float
        /// Normalized to the image, top-left origin.
        let box: CGRect
    }

    private struct Models {
        let detector: MLModel
        let encoder: MLModel
        let decoder: MLModel
        let vocabulary: [String]
    }

    private var models: Models?
    private var loadedVersion: Int?

    /// Whether a work's pages are read with the models: the work is Japanese (the recognizer reads
    /// only Japanese; other languages keep Vision) and the models are installed.
    nonisolated static func usable(forLanguage code: String?) -> Bool {
        needed(forLanguage: code) && ComicTextModelFiles.installed() != nil
    }

    /// AI translation of a Japanese work needs the models: it does not start without them.
    nonisolated static func needed(forLanguage code: String?) -> Bool {
        #if DEBUG
        if visionForTests { return false }
        #endif
        return code == "ja"
    }

    #if DEBUG
    /// Tests of the translation session's queueing and retries read Japanese pages with Vision, without the models.
    nonisolated(unsafe) static var visionForTests = false
    #endif

    /// Blocks in Japanese reading order where no panel layout is at hand: rows from the top, each
    /// row right to left.
    nonisolated static func ordered(_ regions: [ReaderTextRegion]) -> [ReaderTextRegion] {
        var waiting = regions.sorted { $0.bounds.maxY > $1.bounds.maxY }
        var ordered: [ReaderTextRegion] = []
        while let first = waiting.first {
            let row = waiting.prefix { $0.bounds.maxY >= first.bounds.midY }
            ordered += row.sorted { $0.bounds.midX > $1.bounds.midX }
            waiting.removeFirst(row.count)
        }
        return ordered
    }

    func reset() {
        models = nil
        loadedVersion = nil
    }

    /// The image's lettering as reader regions (Vision's bottom-left coordinates), one per block,
    /// without placement: the reader's balloon layout places them.
    func read(_ image: CGImage) async throws -> [ReaderTextRegion] {
        let models = try load()
        let blocks = try detect(image, with: models.detector)
        var regions: [ReaderTextRegion] = []
        for block in blocks {
            try Task.checkCancellation()
            guard let text = try recognize(block.box, in: image, models: models), text.contains(where: \.isLetter) else { continue }
            let box = block.box
            let pixelWidth = box.width * CGFloat(image.width), pixelHeight = box.height * CGFloat(image.height)
            let layout = ComicTextDecoding.layout(width: pixelWidth, height: pixelHeight, characters: text.count)
            regions.append(ReaderTextRegion(text: text, bounds: CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height),
                                            lines: layout.lines, vertical: layout.vertical, confidence: block.score))
        }
        return regions
    }

    private func load() throws -> Models {
        guard let installed = ComicTextModelFiles.installed() else { throw ComicTextError.modelMissing }
        if let models, loadedVersion == installed.version { return models }
        let configuration = MLModelConfiguration()
        #if targetEnvironment(simulator)
        // The simulator's GPU path returns zeros for these transformer models.
        configuration.computeUnits = .cpuOnly
        #else
        configuration.computeUnits = .all
        #endif
        do {
            let loaded = Models(
                detector: try MLModel(contentsOf: ComicTextModelFiles.compiled("detector", of: installed), configuration: configuration),
                encoder: try MLModel(contentsOf: ComicTextModelFiles.compiled("ocr-encoder", of: installed), configuration: configuration),
                decoder: try MLModel(contentsOf: ComicTextModelFiles.compiled("ocr-decoder", of: installed), configuration: configuration),
                vocabulary: try ComicTextModelFiles.vocabulary(of: installed))
            models = loaded
            loadedVersion = installed.version
            return loaded
        } catch {
            throw ComicTextError.modelFailed
        }
    }

    // MARK: Detection

    private func detect(_ image: CGImage, with detector: MLModel) throws -> [Block] {
        let side = ComicTextDecoding.detectorSide
        // The page keeps its shape: its long side fills the square from the top-left, the rest black.
        let scale = CGFloat(side) / CGFloat(max(image.width, image.height, 1))
        let drawn = CGSize(width: max(1, (CGFloat(image.width) * scale).rounded()), height: max(1, (CGFloat(image.height) * scale).rounded()))
        guard let rgb = ComicTextPixels.letterboxed(image, side: side, size: drawn) else { throw ComicTextError.unreadableImage }
        let input = try MLMultiArray(shape: [1, 3, NSNumber(value: side), NSNumber(value: side)], dataType: .float32)
        let plane = side * side
        input.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in
            for pixel in 0..<plane {
                buffer[pixel] = Float(rgb[pixel * 4]) / 255
                buffer[plane + pixel] = Float(rgb[pixel * 4 + 1]) / 255
                buffer[plane * 2 + pixel] = Float(rgb[pixel * 4 + 2]) / 255
            }
        }
        let output = try detector.prediction(from: MLDictionaryFeatureProvider(dictionary: ["images": input]))
        guard let rows = output.featureValue(for: "blk")?.multiArrayValue else { throw ComicTextError.modelFailed }
        // Boxes come back in the square's pixels; the drawn part of the square is the whole page.
        return ComicTextDecoding.blocks(Self.floats(rows), drawn: drawn)
    }

    // MARK: Recognition

    private func recognize(_ box: CGRect, in image: CGImage, models: Models) throws -> String? {
        // Blocks fit their lettering closely: a little margin keeps strokes at the edge whole.
        let pad = ComicTextDecoding.cropMargin
        let pixels = CGRect(x: box.minX * CGFloat(image.width), y: box.minY * CGFloat(image.height),
                            width: box.width * CGFloat(image.width), height: box.height * CGFloat(image.height))
            .insetBy(dx: -box.width * CGFloat(image.width) * pad, dy: -box.height * CGFloat(image.height) * pad).integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard pixels.width >= 4, pixels.height >= 4, let crop = image.cropping(to: pixels) else { return nil }
        let side = ComicTextDecoding.recognizerSide
        guard let gray = ComicTextPixels.gray(crop, side: side) else { return nil }
        let input = try MLMultiArray(shape: [1, 3, NSNumber(value: side), NSNumber(value: side)], dataType: .float32)
        let plane = side * side
        input.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in
            for pixel in 0..<plane {
                let value = (Float(gray[pixel]) / 255 - 0.5) / 0.5
                buffer[pixel] = value; buffer[plane + pixel] = value; buffer[plane * 2 + pixel] = value
            }
        }
        let encoded = try models.encoder.prediction(from: MLDictionaryFeatureProvider(dictionary: ["pixels": input]))
        guard let hidden = encoded.featureValue(for: "hidden") else { throw ComicTextError.modelFailed }
        let ids = try ComicTextDecoding.greedy { ids in
            let array = try MLMultiArray(shape: [1, NSNumber(value: ids.count)], dataType: .int32)
            array.withUnsafeMutableBufferPointer(ofType: Int32.self) { buffer, _ in
                for (index, id) in ids.enumerated() { buffer[index] = Int32(id) }
            }
            let step = try models.decoder.prediction(from: MLDictionaryFeatureProvider(dictionary: [
                "ids": MLFeatureValue(multiArray: array), "hidden": hidden,
            ]))
            guard let logits = step.featureValue(for: "logits")?.multiArrayValue else { throw ComicTextError.modelFailed }
            return Self.floats(logits)
        }
        let text = ComicTextDecoding.text(ids, vocabulary: models.vocabulary)
        return text.isEmpty ? nil : text
    }

    /// The values in row order. Core ML's outputs can be padded between rows (strides wider than the
    /// shape), so the storage is never read as one flat run.
    private static func floats(_ array: MLMultiArray) -> [Float] {
        MLShapedArray<Float>(converting: array).scalars
    }
}

/// The models' arithmetic, kept apart from Core ML so tests check it against the Python reference.
enum ComicTextDecoding {
    static let detectorSide = 1024
    static let recognizerSide = 224
    static let start = 2, end = 3, firstText = 5, maximumLength = 300
    /// Per row: centre x, centre y, width, height (square pixels), objectness, two class scores.
    static let rowLength = 7
    /// A block is read when objectness × its better class score reaches this.
    static let threshold: Float = 0.4
    /// Of two blocks overlapping more than this (intersection over union), the weaker is dropped.
    static let duplicateOverlap: CGFloat = 0.35
    /// Each side of a block's crop grows by this share of its size.
    static let cropMargin: CGFloat = 0.05

    /// The detector's rows as blocks normalized to the page, strongest first, overlaps removed.
    /// `drawn` is the size the page was drawn at in the square.
    static func blocks(_ rows: [Float], drawn: CGSize) -> [ComicTextReader.Block] {
        guard drawn.width > 0, drawn.height > 0 else { return [] }
        var found: [ComicTextReader.Block] = []
        for row in 0..<(rows.count / rowLength) {
            let base = row * rowLength
            let score = rows[base + 4] * max(rows[base + 5], rows[base + 6])
            guard score >= threshold else { continue }
            let cx = CGFloat(rows[base]), cy = CGFloat(rows[base + 1]), w = CGFloat(rows[base + 2]), h = CGFloat(rows[base + 3])
            let box = CGRect(x: (cx - w / 2) / drawn.width, y: (cy - h / 2) / drawn.height, width: w / drawn.width, height: h / drawn.height)
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard !box.isNull, box.width * drawn.width >= 2, box.height * drawn.height >= 2 else { continue }
            found.append(.init(score: score, box: box))
        }
        var kept: [ComicTextReader.Block] = []
        for block in found.sorted(by: { $0.score > $1.score })
        where !kept.contains(where: { union(overlapOf: $0.box, and: block.box, in: drawn) > duplicateOverlap }) {
            kept.append(block)
        }
        return kept
    }

    /// Intersection over union, measured in the square's pixels.
    static func union(overlapOf a: CGRect, and b: CGRect, in size: CGSize) -> CGFloat {
        let shared = a.intersection(b)
        guard !shared.isNull, !shared.isEmpty else { return 0 }
        let area = { (r: CGRect) in r.width * size.width * r.height * size.height }
        let both = area(a) + area(b) - area(shared)
        return both > 0 ? area(shared) / both : 0
    }

    /// Greedy decoding from [CLS] to [SEP]. A token that would repeat any run of three tokens already
    /// written is skipped, as the model's own `no_repeat_ngram_size = 3` does.
    static func greedy(_ step: ([Int]) throws -> [Float]) throws -> [Int] {
        var ids = [start]
        while ids.count < maximumLength {
            try Task.checkCancellation()
            var logits = try step(ids)
            if ids.count >= 2 {
                let last = (ids[ids.count - 2], ids[ids.count - 1])
                for index in 0..<(ids.count - 2) where (ids[index], ids[index + 1]) == last && ids[index + 2] < logits.count {
                    logits[ids[index + 2]] = -.infinity
                }
            }
            guard let token = logits.indices.max(by: { logits[$0] < logits[$1] }), token != end else { break }
            ids.append(token)
        }
        return Array(ids.dropFirst())
    }

    /// manga-ocr's cleanup: no spaces, ASCII as full-width. Runs of dots become one ellipsis, which
    /// translation reads better than manga-ocr's own full-width dots.
    static func text(_ ids: [Int], vocabulary: [String]) -> String {
        let raw = ids.filter { $0 >= firstText && $0 < vocabulary.count }.map { vocabulary[$0] }.joined()
        var text = raw.filter { !$0.isWhitespace }
        text = text.replacingOccurrences(of: "[・.．…]{2,}|…", with: "…", options: .regularExpression)
        return String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            (0x21...0x7E).contains(scalar.value) ? Unicode.Scalar(scalar.value + 0xFEE0) ?? scalar : scalar
        }))
    }

    /// How a block of `characters` set in a `width` × `height` box runs: tall blocks are vertical
    /// columns; the count of columns (or lines) comes from the character size that fills the box.
    static func layout(width: CGFloat, height: CGFloat, characters: Int) -> (vertical: Bool, lines: Int) {
        let vertical = height > width * 1.15
        guard characters > 0, width > 0, height > 0 else { return (vertical, 1) }
        let size = sqrt(width * height / (CGFloat(characters) * 1.3))
        let across = vertical ? width : height
        return (vertical, max(1, min(characters, Int((across / (size * 1.3)).rounded()))))
    }
}

/// Small bitmaps for the models' inputs.
enum ComicTextPixels {
    /// RGBA bytes of a black `side` square with the image drawn at `size` from its top-left corner.
    static func letterboxed(_ image: CGImage, side: Int, size: CGSize) -> [UInt8]? {
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.interpolationQuality = .high
        // Core Graphics counts from the bottom: the top-left corner is at y = side − height.
        context.draw(image, in: CGRect(x: 0, y: CGFloat(side) - size.height, width: size.width, height: size.height))
        guard let data = context.data else { return nil }
        return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: side * side * 4))
    }

    /// Grey bytes of the image stretched to a `side` square, on white where it is transparent.
    static func gray(_ image: CGImage, side: Int) -> [UInt8]? {
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = context.data else { return nil }
        return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: side * side))
    }
}
