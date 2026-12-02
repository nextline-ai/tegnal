import CoreGraphics
import CoreML
import Foundation

/// Reads Japanese comic lettering with two downloaded models instead of Vision: a detector finds each
/// block of lettering (inside a balloon or not), and a recognizer made for comics reads each block
/// whole, vertical columns and furigana included. Vision reads printed lines well but splits or
/// misreads vertical balloon text; these models were trained on comic pages.
///
/// The models: comic-text-and-bubble-detector (RT-DETR-v2, Apache-2.0, by ogkalu) and manga-ocr-base
/// (ViT encoder + BERT decoder, Apache-2.0, by kha-white). How they were converted:
/// docs/ocr/model/export.py; `reference.py` there is the pipeline this file follows.
actor ComicTextReader {
    static let shared = ComicTextReader()

    struct Block: Equatable, Sendable {
        enum Kind: Int, Sendable { case bubble = 0, balloonText = 1, freeText = 2 }
        let kind: Kind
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

    /// Whether this page should be read with the models: they are installed, turned on, and the
    /// lettering is Japanese (the recognizer reads only Japanese).
    nonisolated static func usable(forLanguage code: String?) -> Bool {
        code == "ja" && ComicTextModelFiles.installed() != nil && ComicTextPreferences.enabled
    }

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
        for block in blocks where block.kind != .bubble {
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
        guard let rgb = ComicTextPixels.rgb(image, width: side, height: side) else { throw ComicTextError.unreadableImage }
        let input = try MLMultiArray(shape: [1, 3, NSNumber(value: side), NSNumber(value: side)], dataType: .float32)
        let plane = side * side
        input.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in
            for pixel in 0..<plane {
                buffer[pixel] = Float(rgb[pixel * 4]) / 255
                buffer[plane + pixel] = Float(rgb[pixel * 4 + 1]) / 255
                buffer[plane * 2 + pixel] = Float(rgb[pixel * 4 + 2]) / 255
            }
        }
        let output = try detector.prediction(from: MLDictionaryFeatureProvider(dictionary: ["pixels": input]))
        guard let logits = output.featureValue(for: "logits")?.multiArrayValue,
              let boxes = output.featureValue(for: "boxes")?.multiArrayValue else { throw ComicTextError.modelFailed }
        return ComicTextDecoding.blocks(logits: Self.floats(logits), boxes: Self.floats(boxes))
    }

    // MARK: Recognition

    private func recognize(_ box: CGRect, in image: CGImage, models: Models) throws -> String? {
        let pixels = CGRect(x: box.minX * CGFloat(image.width), y: box.minY * CGFloat(image.height),
                            width: box.width * CGFloat(image.width), height: box.height * CGFloat(image.height)).integral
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
    static let detectorSide = 640
    static let recognizerSide = 224
    static let start = 2, end = 3, firstText = 5, maximumLength = 300
    static let labels = 3
    /// Lettering found at or above this score is read; balloons need more to count.
    static let textThreshold: Float = 0.3

    /// RT-DETR: per query a sigmoid score for each class, and a box as normalized centre and size.
    /// Overlapping finds of the same kind keep the stronger one.
    static func blocks(logits: [Float], boxes: [Float]) -> [ComicTextReader.Block] {
        let queries = min(logits.count / labels, boxes.count / 4)
        var found: [ComicTextReader.Block] = []
        for query in 0..<queries {
            var best = 0, score = -Float.infinity
            for label in 0..<labels where logits[query * labels + label] > score {
                score = logits[query * labels + label]; best = label
            }
            let probability = 1 / (1 + exp(-score))
            guard let kind = ComicTextReader.Block.Kind(rawValue: best),
                  probability >= (kind == .bubble ? 0.4 : textThreshold) else { continue }
            let cx = CGFloat(boxes[query * 4]), cy = CGFloat(boxes[query * 4 + 1])
            let w = CGFloat(boxes[query * 4 + 2]), h = CGFloat(boxes[query * 4 + 3])
            let box = CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard !box.isNull, box.width > 0.002, box.height > 0.002 else { continue }
            found.append(.init(kind: kind, score: probability, box: box))
        }
        var kept: [ComicTextReader.Block] = []
        for block in found.sorted(by: { $0.score > $1.score }) {
            let textual = block.kind != .bubble
            let duplicate = kept.contains { other in
                (other.kind != .bubble) == textual && overlap(other.box, block.box) > 0.6
            }
            if !duplicate { kept.append(block) }
        }
        return kept
    }

    /// Intersection over the smaller box.
    static func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let shared = a.intersection(b)
        guard !shared.isNull, !shared.isEmpty else { return 0 }
        return shared.width * shared.height / max(1e-9, min(a.width * a.height, b.width * b.height))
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
    /// RGBA bytes of the whole image stretched to `width` × `height`.
    static func rgb(_ image: CGImage, width: Int, height: Int) -> [UInt8]? {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return nil }
        return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height * 4))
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

enum ComicTextPreferences {
    static let enabledKey = "reader.comicTextRecognition"
    /// On once the models are downloaded; a person can switch back to Vision without deleting them.
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }
}
