import CoreGraphics
import CoreML
import Foundation
import ImageIO

/// Reads comic lettering with downloaded models instead of reading the whole page with Vision: a detector
/// finds each block of lettering (inside a balloon or not) and its text mask, and each block is read on
/// its own. Japanese blocks go to a recognizer made for comics that reads a block whole, vertical columns
/// and furigana included; Vision reads printed lines well but splits or misreads vertical balloon text.
/// Blocks in other scripts (English, Korean, Chinese…) are read by Vision one block at a time, which keeps
/// joined balloons apart and reads small lettering closer than a page-wide reading does. Either way the
/// text mask sets each translation where its lettering was.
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

    /// How each block of a page is read.
    enum Recognizer: Equatable, Sendable {
        /// Manga OCR: a Japanese work.
        case japanese
        /// Vision on each block, in the work's recognition languages (an English, Korean or Chinese work…).
        case vision([String])
        /// No language is known (image mode, a work without one): each block's script picks its reader,
        /// Manga OCR for Japanese lettering and Vision for the rest.
        case script
    }

    /// The detector's findings on one page: its blocks, and the page and text mask that place each
    /// translation. A page read a second time (in another language) reuses them instead of detecting again.
    struct Detection: Sendable {
        let blocks: [Block]
        let page: ComicTextTypesetting.Page?
        let mask: [Float]?
    }

    private var models: Models?
    private var loadedVersion: Int?

    /// A page taller than this many times its width (a webtoon strip) shrinks so much in the detector's
    /// square that its lettering is lost; other languages read such pages with Vision as before.
    nonisolated static let longestShape: CGFloat = 2

    /// Whether a Japanese work's pages are read with the models: the models are installed.
    nonisolated static func usable(forLanguage code: String?) -> Bool {
        needed(forLanguage: code) && ComicTextModelFiles.installed() != nil
    }

    /// How a page of a work in `code` (nil when unknown) is read with the models, or nil when it is not:
    /// a Japanese work with Manga OCR; a work Vision has recognition `languages` for with Vision on each
    /// block; anything else by each block's script. A work already in the `target` language is not read,
    /// and a long strip only when it is Japanese (the models are required for Japanese AI translation).
    nonisolated static func recognizer(forLanguage code: String?, languages: [String]?, target: String,
                                       width: Int, height: Int) -> Recognizer? {
        let target = Locale.Language(identifier: target).languageCode?.identifier ?? target
        if code == "ja" { return target == "ja" ? nil : .japanese }
        guard code != target, width > 0, height > 0,
              CGFloat(max(width, height)) <= CGFloat(min(width, height)) * longestShape else { return nil }
        if code != nil, let languages, !languages.isEmpty { return .vision(languages) }
        return .script
    }

    /// `recognizer(...)` when the models are installed and this system's Vision has the request the
    /// per-block reading uses (iOS 18).
    nonisolated static func installedRecognizer(forLanguage code: String?, languages: [String]?, target: String,
                                                width: Int, height: Int) -> Recognizer? {
        #if DEBUG
        if visionForTests { return nil }
        #endif
        guard #available(iOS 18.0, *), ComicTextModelFiles.installed() != nil else { return nil }
        return recognizer(forLanguage: code, languages: languages, target: target, width: width, height: height)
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

    /// Blocks in reading order where no panel layout is at hand: rows from the top, each row right to
    /// left (Japanese) or left to right.
    nonisolated static func ordered(_ regions: [ReaderTextRegion], rightToLeft: Bool = true) -> [ReaderTextRegion] {
        var waiting = regions.sorted { $0.bounds.maxY > $1.bounds.maxY }
        var ordered: [ReaderTextRegion] = []
        while let first = waiting.first {
            let row = waiting.prefix { $0.bounds.maxY >= first.bounds.midY }
            ordered += row.sorted { rightToLeft ? $0.bounds.midX > $1.bounds.midX : $0.bounds.midX < $1.bounds.midX }
            waiting.removeFirst(row.count)
        }
        return ordered
    }

    func reset() {
        models = nil
        loadedVersion = nil
    }

    /// The detector's blocks and text mask for a page. Each page is detected once: its readings in one
    /// language or another share this.
    func detection(_ image: CGImage) throws -> Detection {
        let models = try load()
        let found = try detect(image, with: models.detector)
        // The text mask sets each translation where its lettering was (ComicTextTypesetting).
        let page = found.mask == nil ? nil : ComicTextTypesetting.Page(image)
        let mask = page.flatMap { page in
            found.mask.map { ComicTextTypesetting.mask($0, side: ComicTextDecoding.detectorSide, drawn: found.drawn, width: page.width, height: page.height) }
        }
        return Detection(blocks: found.blocks, page: page, mask: mask)
    }

    /// The image's lettering as reader regions (Vision's bottom-left coordinates), one per block (or per
    /// balloon of a block that runs over two), each placed where its lettering was (or left to the reader's
    /// balloon layout without a mask). `detection` is the page's, when it was detected already.
    func read(_ image: CGImage, recognizer: Recognizer = .japanese, detection: Detection? = nil) async throws -> [ReaderTextRegion] {
        let models = try load()
        let found = try detection ?? self.detection(image)
        var regions: [ReaderTextRegion] = []
        for block in found.blocks {
            try Task.checkCancellation()
            switch recognizer {
            case .japanese:
                if let region = try japanese(block, in: image, models: models, found: found) { regions.append(region) }
            case .vision(let languages):
                guard #available(iOS 18.0, *) else { throw ComicTextError.modelFailed }
                regions += try await vision(block, in: image, languages: languages, models: models, found: found)
            case .script:
                guard #available(iOS 18.0, *) else { throw ComicTextError.modelFailed }
                regions += try await vision(block, in: image, languages: nil, models: models, found: found)
            }
        }
        return regions
    }

    /// A block read whole by Manga OCR.
    private func japanese(_ block: Block, in image: CGImage, models: Models, found: Detection) throws -> ReaderTextRegion? {
        guard let text = try recognize(block.box, in: image, models: models), text.contains(where: \.isLetter) else { return nil }
        let box = block.box
        let pixelWidth = box.width * CGFloat(image.width), pixelHeight = box.height * CGFloat(image.height)
        let layout = ComicTextDecoding.layout(width: pixelWidth, height: pixelHeight, characters: text.count)
        return region(text, box: box, lines: layout.lines, vertical: layout.vertical, score: block.score, found: found)
    }

    /// A block read by Vision, in `languages` or (nil) among the languages it detects. A block whose reading
    /// has kana when no language is known, or a tall one Vision reads nothing of where it may be Japanese or
    /// Chinese (vertical columns this system cannot read), goes to Manga OCR instead. Lines of two balloons the
    /// detector took as one block become two regions, each placed over its own lettering.
    @available(iOS 18.0, *)
    private func vision(_ block: Block, in image: CGImage, languages: [String]?, models: Models, found: Detection) async throws -> [ReaderTextRegion] {
        let area = ComicTextDecoding.readingArea(block.box)
        guard let crop = ComicTextPixels.crop(image, area: area) else { return [] }
        let read = try await ReaderTextRecognizer.recognize(crop, languages: languages, includesConfidence: true)
        try Task.checkCancellation()
        let lines = ComicTextDecoding.latinLookalikes(read.map { ComicTextDecoding.placed($0, readIn: area) }, languages: languages)
        let tall = block.box.height * CGFloat(image.height) > block.box.width * CGFloat(image.width) * 1.15
        switch ComicTextDecoding.reader(for: lines.map(\.text).joined(), tall: tall, languages: languages) {
        case .none:
            return []
        case .mangaOCR:
            guard let region = try japanese(block, in: image, models: models, found: found), ComicTextDecoding.hasCJK(region.text) else { return [] }
            return [region]
        case .vision:
            let code = languages?.first.flatMap { Locale.Language(identifier: $0).languageCode?.identifier }
            let groups = ReaderBalloonGrouping.balloons(lines, language: code, tight: true).filter { $0.text.contains(where: \.isLetter) }
            return groups.map { group in
                // One balloon: the detector's block, which the mask typesetting was made for. Two or more: each
                // group's own lines, a little grown, inside the block.
                let box = groups.count == 1 ? block.box : ComicTextDecoding.groupBox(Self.topLeft(group.bounds), in: block.box)
                return region(group.text, box: box, lines: group.lines, vertical: group.vertical, score: block.score, found: found)
            }
        }
    }

    /// A region for lettering in `box` (normalized, top-left origin), set from the text mask when there is one.
    private func region(_ text: String, box: CGRect, lines: Int, vertical: Bool, score: Float, found: Detection) -> ReaderTextRegion {
        var region = ReaderTextRegion(text: text, bounds: Self.vision(box), lines: lines, vertical: vertical, confidence: score)
        if let page = found.page, let mask = found.mask,
           let set = ComicTextTypesetting.layout(box: box, page: page, mask: mask, vertical: vertical, columns: lines) {
            region.placement = ReaderTranslationPlacement(
                bounds: Self.vision(set.label), background: set.paper, erase: Self.vision(set.erase), ink: set.ink,
                patches: set.patch.map { [ReaderTranslationPatch(area: Self.vision(set.erase), png: $0)] } ?? [],
                outlined: !set.enclosed, characterHeight: set.characterHeight)
        }
        return region
    }

    /// A Vision (bottom-left) normalized rectangle with a top-left origin.
    nonisolated static func topLeft(_ box: CGRect) -> CGRect {
        CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
    }

    /// A top-left normalized rectangle in Vision's bottom-left coordinates.
    nonisolated static func vision(_ box: CGRect) -> CGRect {
        CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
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
        // The decoder runs once per letter with a longer input each time. The Neural Engine and the GPU
        // handle a changing shape badly: measured on Apple silicon, a page's decoding took about 2.8 s
        // with every unit against 0.3 s on the CPU alone, and kept the GPU busy (an iPhone ran hot while
        // reading pages ahead). The detector and encoder have fixed shapes and stay on the Neural Engine.
        let decoding = MLModelConfiguration()
        decoding.computeUnits = .cpuOnly
        do {
            let loaded = Models(
                detector: try MLModel(contentsOf: ComicTextModelFiles.compiled("detector", of: installed), configuration: configuration),
                encoder: try MLModel(contentsOf: ComicTextModelFiles.compiled("ocr-encoder", of: installed), configuration: configuration),
                decoder: try MLModel(contentsOf: ComicTextModelFiles.compiled("ocr-decoder", of: installed), configuration: decoding),
                vocabulary: try ComicTextModelFiles.vocabulary(of: installed))
            models = loaded
            loadedVersion = installed.version
            return loaded
        } catch {
            throw ComicTextError.modelFailed
        }
    }

    // MARK: Detection

    private func detect(_ image: CGImage, with detector: MLModel) throws -> (blocks: [Block], mask: [Float]?, drawn: CGSize) {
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
        // The text mask [1, 1, side, side] marks each lettering pixel.
        let mask = output.featureValue(for: "seg")?.multiArrayValue.map(Self.floats)
        return (ComicTextDecoding.blocks(Self.floats(rows), drawn: drawn), mask, drawn)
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
    /// A block is read when objectness × its better class score reaches this. Jagged or hand-drawn balloons
    /// can score about 0.3 (0.29 on a page that lost one at 0.4); noise stays under 0.1.
    static let threshold: Float = 0.25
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

    /// Which reader a block goes to after Vision read it as `text`.
    enum BlockReader: Equatable { case vision, mangaOCR, none }

    /// Kana mean Japanese lettering, which Manga OCR reads best, when no language is known (`languages` nil).
    /// A tall block Vision read nothing of is vertical lettering this system's Vision cannot read: Manga OCR
    /// tries it when it may be Japanese or Chinese (no language known, or a Chinese work). Anything else Vision
    /// read stays Vision's; a block with nothing read is left alone.
    static func reader(for text: String, tall: Bool, languages: [String]?) -> BlockReader {
        if languages == nil, hasKana(text) { return .mangaOCR }
        if text.contains(where: \.isLetter) { return .vision }
        let mayBeVerticalCJK = languages?.contains { ["zh", "yue"].contains(Locale.Language(identifier: $0).languageCode?.identifier ?? "") } ?? true
        return tall && mayBeVerticalCJK ? .mangaOCR : .none
    }

    static func hasKana(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x3041...0x3096).contains($0.value) || (0x30A1...0x30FA).contains($0.value) }
    }

    /// Kana or Han: what Manga OCR's reading must hold to be kept for a block it read in place of Vision.
    static func hasCJK(_ text: String) -> Bool {
        hasKana(text) || text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) }
    }

    /// Capital Cyrillic letters drawn like Latin ones, and those Latin letters.
    private static let lookalikes: [Character: Character] = [
        "А": "A", "В": "B", "Е": "E", "К": "K", "М": "M", "Н": "H", "О": "O", "Р": "P", "С": "C", "Т": "T", "У": "Y", "Х": "X",
        "І": "I", "Ј": "J", "Ѕ": "S",
    ]

    /// Vision sometimes reads a short line of Latin capitals as Cyrillic ("OKAY?" as "ОКАУ?"), which then
    /// counts as another language and is translated as nonsense. In a block whose other lines are Latin, a line
    /// made only of Cyrillic capitals drawn like Latin ones is turned back, unless the work is in a Cyrillic language.
    static func latinLookalikes(_ lines: [ReaderTextRegion], languages: [String]?) -> [ReaderTextRegion] {
        if languages?.contains(where: { ["ru", "uk", "bg", "sr", "be", "mk", "kk"].contains(Locale.Language(identifier: $0).languageCode?.identifier ?? "") }) == true {
            return lines
        }
        func cyrillic(_ c: Character) -> Bool { c.unicodeScalars.allSatisfy { (0x0400...0x04FF).contains($0.value) } }
        let latin = lines.contains { line in line.text.contains { $0.isLetter && $0.isASCII } }
        guard latin else { return lines }
        return lines.map { line in
            let letters = line.text.filter(\.isLetter)
            guard letters.contains(where: cyrillic), letters.allSatisfy({ $0.isASCII || lookalikes[$0] != nil }) else { return line }
            var copy = ReaderTextRegion(text: String(line.text.map { lookalikes[$0] ?? $0 }), bounds: line.bounds, lines: line.lines,
                                        vertical: line.vertical, confidence: line.confidence, recognizedVertical: line.recognizedVertical)
            copy.placement = line.placement
            return copy
        }
    }

    /// Each side of the area Vision reads a block in grows by this share of the block: Vision misses
    /// letters that touch its image's edge.
    static let readingMargin: CGFloat = 0.12

    /// The area (normalized, top-left origin) Vision reads a block in.
    static func readingArea(_ box: CGRect) -> CGRect {
        box.insetBy(dx: -box.width * readingMargin, dy: -box.height * readingMargin).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    /// A line Vision read in `area` (normalized to the page, top-left origin), in the page's Vision coordinates.
    static func placed(_ line: ReaderTextRegion, readIn area: CGRect) -> ReaderTextRegion {
        let b = line.bounds
        // Vision's origin is at the bottom left, of the crop and of the page alike.
        return ReaderTextRegion(text: line.text,
                                bounds: CGRect(x: area.minX + b.minX * area.width, y: 1 - area.maxY + b.minY * area.height,
                                               width: b.width * area.width, height: b.height * area.height),
                                lines: line.lines, vertical: line.vertical, confidence: line.confidence,
                                recognizedVertical: line.recognizedVertical)
    }

    /// The box of one balloon's lines inside a block that runs over two: grown by a quarter of its short
    /// side (Vision's lines hug the letters; the mask's strokes reach a little past them), kept in the block.
    static func groupBox(_ lines: CGRect, in block: CGRect) -> CGRect {
        let grow = min(lines.width, lines.height) * 0.25
        let grown = lines.insetBy(dx: -grow, dy: -grow).intersection(block.insetBy(dx: -block.width * cropMargin, dy: -block.height * cropMargin))
        return grown.isNull || grown.isEmpty ? lines : grown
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
    /// The pixels of `area` (normalized, top-left origin) on white, scaled up so the short side has at
    /// least `shortSide` pixels: Vision reads small lettering better a little larger.
    static func crop(_ image: CGImage, area: CGRect, shortSide: CGFloat = 96) -> CGImage? {
        let pixels = CGRect(x: area.minX * CGFloat(image.width), y: area.minY * CGFloat(image.height),
                            width: area.width * CGFloat(image.width), height: area.height * CGFloat(image.height)).integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard pixels.width >= 4, pixels.height >= 4, let piece = image.cropping(to: pixels) else { return nil }
        let scale = max(1, shortSide / min(pixels.width, pixels.height))
        let width = Int((pixels.width * scale).rounded()), height = Int((pixels.height * scale).rounded())
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.draw(piece, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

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

/// Sets a translation where a block's lettering was, from the detector's text mask: the lettering
/// is painted out from the page, the balloon around it is found, and the paper and ink colors and
/// the original character size are measured. `docs/ocr/model/typeset.py` is the reference.
enum ComicTextTypesetting {
    /// Mask values at or above this are lettering; above `inkThreshold` they are sure enough to
    /// sample the ink color from.
    static let maskThreshold: Float = 0.3, inkThreshold: Float = 0.7
    /// Pages are measured at most this many pixels a side.
    static let analysisSide = 1600
    /// Two colors this close in every channel are the same paper.
    static let sameColor = 40

    /// RGBA bytes of a page, opaque.
    struct Page {
        let width: Int, height: Int
        let rgba: [UInt8]

        init?(_ image: CGImage, side: Int = analysisSide) {
            let scale = min(1, Double(side) / Double(max(image.width, image.height, 1)))
            width = max(1, Int((Double(image.width) * scale).rounded()))
            height = max(1, Int((Double(image.height) * scale).rounded()))
            guard let pixels = ComicTextPixels.letterboxed(image, side: max(width, height), size: CGSize(width: width, height: height)) else { return nil }
            // `letterboxed` draws into a square from its top-left; keep the drawn rows and columns.
            let square = max(width, height)
            var rows = [UInt8](repeating: 0, count: width * height * 4)
            for y in 0..<height {
                let from = y * square * 4
                rows.replaceSubrange(y * width * 4..<(y + 1) * width * 4, with: pixels[from..<from + width * 4])
            }
            rgba = rows
        }

        init(width: Int, height: Int, rgba: [UInt8]) {
            self.width = width; self.height = height; self.rgba = rgba
        }

        func color(_ index: Int) -> (Int, Int, Int) {
            (Int(rgba[index * 4]), Int(rgba[index * 4 + 1]), Int(rgba[index * 4 + 2]))
        }
    }

    /// Where one block's translation goes. Rectangles are normalized with a top-left origin.
    struct Layout: Equatable, Sendable {
        let label: CGRect
        let erase: CGRect
        /// The page with the lettering painted out, over `erase`, as a PNG.
        let patch: Data?
        let paper: UInt32
        let ink: UInt32?
        /// Paper closes around the lettering: a balloon or caption box.
        let enclosed: Bool
        /// The original character height as a share of the page's height.
        let characterHeight: CGFloat
    }

    /// The detector's mask [side × side] for the page drawn at `drawn`, at the page's size.
    static func mask(_ values: [Float], side: Int, drawn: CGSize, width: Int, height: Int) -> [Float] {
        guard values.count >= side * side, width > 0, height > 0 else { return [Float](repeating: 0, count: max(0, width * height)) }
        var result = [Float](repeating: 0, count: width * height)
        let sx = Double(drawn.width) / Double(width), sy = Double(drawn.height) / Double(height)
        for y in 0..<height {
            let fy = max(0, (Double(y) + 0.5) * sy - 0.5)
            let y0 = min(side - 1, Int(fy)), y1 = min(side - 1, y0 + 1), wy = Float(fy - Double(y0))
            for x in 0..<width {
                let fx = max(0, (Double(x) + 0.5) * sx - 0.5)
                let x0 = min(side - 1, Int(fx)), x1 = min(side - 1, x0 + 1), wx = Float(fx - Double(x0))
                let top = values[y0 * side + x0] * (1 - wx) + values[y0 * side + x1] * wx
                let bottom = values[y1 * side + x0] * (1 - wx) + values[y1 * side + x1] * wx
                result[y * width + x] = top * (1 - wy) + bottom * wy
            }
        }
        return result
    }

    /// One block's layout. `box` is normalized (top-left origin); `columns` is how many columns
    /// (vertical) or lines the lettering runs over.
    static func layout(box: CGRect, page: Page, mask: [Float], vertical: Bool, columns: Int) -> Layout? {
        let W = page.width, H = page.height
        let x0 = Double(box.minX) * Double(W), y0 = Double(box.minY) * Double(H)
        let x1 = Double(box.maxX) * Double(W), y1 = Double(box.maxY) * Double(H)
        let bw = x1 - x0, bh = y1 - y0
        guard bw >= 2, bh >= 2 else { return nil }
        // The window the balloon is looked for in.
        let grow = max(bw, bh) * 1.6
        let L = max(0, Int(x0 - grow)), T = max(0, Int(y0 - grow))
        let R = min(W, Int((x1 + grow).rounded(.up))), B = min(H, Int((y1 + grow).rounded(.up)))
        let w = R - L, h = B - T
        guard w > 2, h > 2 else { return nil }
        func at(_ x: Int, _ y: Int) -> Int { (T + y) * W + L + x }
        // This block's lettering: the mask inside its box, grown a little.
        let ix0 = max(0, Int(x0 - bw * 0.08) - L), iy0 = max(0, Int(y0 - bh * 0.08) - T)
        let ix1 = min(w, Int(x1 + bw * 0.08) - L), iy1 = min(h, Int(y1 + bh * 0.08) - T)
        guard ix1 > ix0, iy1 > iy0 else { return nil }
        func inside(_ x: Int, _ y: Int) -> Bool { x >= ix0 && x < ix1 && y >= iy0 && y < iy1 }
        var text = [Bool](repeating: false, count: w * h)
        var inkSamples: [(Int, Int, Int)] = []
        for y in iy0..<iy1 {
            for x in ix0..<ix1 {
                let value = mask[at(x, y)]
                guard value > maskThreshold else { continue }
                text[y * w + x] = true
                if value > inkThreshold { inkSamples.append(page.color(at(x, y))) }
            }
        }
        let stroke = max(2, Int((min(bw, bh) * 0.03).rounded()))
        let erase = dilate(text, width: w, height: h, radius: stroke)
        // Paper: what surrounds the lettering inside the box.
        var paperSamples: [(Int, Int, Int)] = []
        for y in iy0..<iy1 {
            for x in ix0..<ix1 where !erase[y * w + x] { paperSamples.append(page.color(at(x, y))) }
        }
        guard let paper = median(paperSamples) else { return nil }
        let flatCount = paperSamples.filter { difference($0, paper) < sameColor }.count
        let flat = Double(flatCount) > Double(paperSamples.count) * 0.8
        let ink = inkColor(inkSamples, paper: paper)
        // The balloon around this lettering: paper-coloured pixels and the lettering itself. Only the
        // pixels around the lettering's own centre count (`labelAround`), so a balloon much larger
        // than its text, or two balloons drawn into one, still gets a label where the lettering was,
        // inside its own part of the outline. (A flood of all the connected paper went wrong there:
        // the mask can reach the outline, and the paper then ran out into a light background.)
        var open = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            for x in 0..<w { open[y * w + x] = erase[y * w + x] || difference(page.color(at(x, y)), paper) < sameColor }
        }
        var label = CGRect.zero
        var enclosed = false
        if flat {
            let margin = max(bw, bh) * 0.5
            let frame = (left: max(0, Int(x0 - margin) - L), top: max(0, Int(y0 - margin) - T),
                         right: min(w, Int((x1 + margin).rounded(.up)) - L), bottom: min(h, Int((y1 + margin).rounded(.up)) - T))
            if let best = labelAround(open, width: w, x: Int((x0 + x1) / 2) - L, y: Int((y0 + y1) / 2) - T, frame: frame),
               Double(best.width) > bw * 0.5, Double(best.height) > min(bw, bh) * 0.5 {
                let pad = CGFloat(stroke)
                label = CGRect(x: best.minX + pad + CGFloat(L), y: best.minY + pad + CGFloat(T),
                               width: max(1, best.width - pad * 2), height: max(1, best.height - pad * 2))
                enclosed = true
            }
            // On dark or busy paper the search can settle on a sliver of one of two balloons the block
            // reads as one; the lettering's own area is free once it is painted out, so the label never
            // gets smaller than that.
            if enclosed, Double(label.width * label.height) < bw * bh * 0.6 {
                label = CGRect(x: x0, y: y0, width: bw, height: bh)
            }
        }
        if !enclosed {
            // Lettering on the art: the label keeps the block's area and centre but runs wider,
            // since translations run across.
            let side = (bw * bh).squareRoot()
            let lw = max(bw, side * 1.25), lh = max(bh * 0.7, side * 0.8)
            let mx = (x0 + x1) / 2, my = (y0 + y1) / 2
            label = CGRect(x: max(0, mx - lw / 2), y: max(0, my - lh / 2), width: min(Double(W), mx + lw / 2) - max(0, mx - lw / 2),
                           height: min(Double(H), my + lh / 2) - max(0, my - lh / 2))
        }
        // Paint out the lettering and keep that part of the page as the patch.
        var erased = CGRect.null
        for y in 0..<h { for x in 0..<w where erase[y * w + x] { erased = erased.union(CGRect(x: x, y: y, width: 1, height: 1)) } }
        let patch = erased.isNull ? nil : paint(page: page, erase: erase, window: (L, T, w, h), area: erased)
        let character = vertical ? bw / Double(max(1, columns)) : bh / Double(max(1, columns))
        func normalized(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX / CGFloat(W), y: rect.minY / CGFloat(H), width: rect.width / CGFloat(W), height: rect.height / CGFloat(H))
        }
        let eraseArea = erased.isNull ? CGRect(x: x0, y: y0, width: bw, height: bh) : erased.offsetBy(dx: CGFloat(L), dy: CGFloat(T))
        return Layout(label: normalized(label), erase: normalized(eraseArea), patch: patch, paper: pack(paper), ink: ink.map(pack),
                      enclosed: enclosed, characterHeight: CGFloat(min(character, bh) / Double(H)))
    }

    /// The widest rectangle of `open` pixels around (`x`, `y`) inside `frame`: each row's run of open
    /// pixels through `x`, over the band of rows that have one without a break, trimmed where the
    /// balloon narrows.
    static func labelAround(_ open: [Bool], width: Int, x cx: Int, y cy: Int,
                            frame: (left: Int, top: Int, right: Int, bottom: Int)) -> CGRect? {
        guard (frame.left..<frame.right).contains(cx), (frame.top..<frame.bottom).contains(cy) else { return nil }
        func run(_ y: Int) -> (Int, Int)? {
            let row = y * width
            guard open[row + cx] else { return nil }
            var left = cx, right = cx + 1
            while left > frame.left, open[row + left - 1] { left -= 1 }
            while right < frame.right, open[row + right] { right += 1 }
            return (left, right)
        }
        guard run(cy) != nil else { return nil }
        var top = cy, bottom = cy + 1
        while top > frame.top, run(top - 1) != nil { top -= 1 }
        while bottom < frame.bottom, run(bottom) != nil { bottom += 1 }
        let runs = (top..<bottom).map { run($0)! }
        var best: CGRect?
        var bestScore = -1.0
        for inset in [0.0, 0.06, 0.12, 0.2, 0.28, 0.36] {
            let span = bottom - top
            let low = Int(Double(span) * inset), high = span - Int(Double(span) * inset)
            guard high - low >= 2 else { continue }
            var left = 0, right = Int.max
            for index in low..<high { left = max(left, runs[index].0); right = min(right, runs[index].1) }
            guard right - left > 4 else { continue }
            let score = Double(right - left) * Double(high - low).squareRoot()
            if score > bestScore { bestScore = score; best = CGRect(x: left, y: top + low, width: right - left, height: high - low) }
        }
        return best
    }

    /// The patch: erased pixels filled from the edge inwards with the mean of their known
    /// neighbours, transparent elsewhere.
    private static func paint(page: Page, erase: [Bool], window: (Int, Int, Int, Int), area: CGRect) -> Data? {
        let (L, T, w, h) = window
        var red = [Float](repeating: 0, count: w * h), green = red, blue = red
        var known = erase.map { !$0 }
        for y in 0..<h {
            for x in 0..<w {
                let (r, g, b) = page.color((T + y) * page.width + L + x)
                red[y * w + x] = Float(r); green[y * w + x] = Float(g); blue[y * w + x] = Float(b)
            }
        }
        var frontier = erase.indices.filter { erase[$0] && hasKnownNeighbour($0, known, w, h) }
        var waiting = erase.filter { $0 }.count
        while !frontier.isEmpty, waiting > 0 {
            var filled: [(Int, Float, Float, Float)] = []
            for index in frontier where !known[index] {
                var r: Float = 0, g: Float = 0, b: Float = 0, n: Float = 0
                for neighbour in neighbours(index, w, h) where known[neighbour] {
                    r += red[neighbour]; g += green[neighbour]; b += blue[neighbour]; n += 1
                }
                if n > 0 { filled.append((index, r / n, g / n, b / n)) }
            }
            guard !filled.isEmpty else { break }
            var next = Set<Int>()
            for (index, r, g, b) in filled {
                red[index] = r; green[index] = g; blue[index] = b
                known[index] = true
                waiting -= 1
            }
            for (index, _, _, _) in filled {
                for neighbour in neighbours(index, w, h) where !known[neighbour] { next.insert(neighbour) }
            }
            frontier = Array(next)
        }
        let ax = Int(area.minX), ay = Int(area.minY), aw = Int(area.width), ah = Int(area.height)
        var bytes = [UInt8](repeating: 0, count: aw * ah * 4)
        for y in 0..<ah {
            for x in 0..<aw {
                let index = (ay + y) * w + ax + x
                guard erase[index] else { continue }
                let out = (y * aw + x) * 4
                bytes[out] = UInt8(max(0, min(255, red[index].rounded())))
                bytes[out + 1] = UInt8(max(0, min(255, green[index].rounded())))
                bytes[out + 2] = UInt8(max(0, min(255, blue[index].rounded())))
                bytes[out + 3] = 255
            }
        }
        return png(bytes, width: aw, height: ah)
    }

    private static func neighbours(_ index: Int, _ w: Int, _ h: Int) -> [Int] {
        let x = index % w, y = index / w
        var result: [Int] = []
        if x > 0 { result.append(index - 1) }
        if x + 1 < w { result.append(index + 1) }
        if y > 0 { result.append(index - w) }
        if y + 1 < h { result.append(index + w) }
        return result
    }

    private static func hasKnownNeighbour(_ index: Int, _ known: [Bool], _ w: Int, _ h: Int) -> Bool {
        neighbours(index, w, h).contains { known[$0] }
    }

    static func png(_ rgba: [UInt8], width: Int, height: Int) -> Data? {
        guard width > 0, height > 0 else { return nil }
        var bytes = rgba
        let data = NSMutableData()
        guard let image = bytes.withUnsafeMutableBytes({ buffer -> CGImage? in
                  CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
              }),
              let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// A square max filter: every pixel within `radius` of lettering is lettering.
    static func dilate(_ input: [Bool], width: Int, height: Int, radius: Int) -> [Bool] {
        var across = [Bool](repeating: false, count: input.count)
        for y in 0..<height {
            var last = -Int.max / 2
            for x in 0..<width { if input[y * width + x] { last = x }; if x - last <= radius { across[y * width + x] = true } }
            last = Int.max / 2
            for x in stride(from: width - 1, through: 0, by: -1) { if input[y * width + x] { last = x }; if last - x <= radius { across[y * width + x] = true } }
        }
        var result = [Bool](repeating: false, count: input.count)
        for x in 0..<width {
            var last = -Int.max / 2
            for y in 0..<height { if across[y * width + x] { last = y }; if y - last <= radius { result[y * width + x] = true } }
            last = Int.max / 2
            for y in stride(from: height - 1, through: 0, by: -1) { if across[y * width + x] { last = y }; if last - y <= radius { result[y * width + x] = true } }
        }
        return result
    }

    static func median(_ samples: [(Int, Int, Int)]) -> (Int, Int, Int)? {
        guard !samples.isEmpty else { return nil }
        func channel(_ pick: ((Int, Int, Int)) -> Int) -> Int { samples.map(pick).sorted()[samples.count / 2] }
        return (channel { $0.0 }, channel { $0.1 }, channel { $0.2 })
    }

    /// The lettering's own color. A plain median takes in the strokes' soft edges and, on a page read
    /// shrunk, thin strokes blended with the paper, so black comes out grey and red comes out pink.
    /// The quarter of `samples` furthest from the paper gives the strokes' core, and that is carried
    /// on away from the paper to the edge of the color range (at most four times as far): the
    /// paper's share taken back out of the blend.
    static func inkColor(_ samples: [(Int, Int, Int)], paper: (Int, Int, Int)) -> (Int, Int, Int)? {
        guard !samples.isEmpty else { return nil }
        let furthest = samples.sorted { difference($0, paper) > difference($1, paper) }
        guard let core = median(Array(furthest.prefix(max(1, furthest.count / 4)))) else { return nil }
        let step = (core.0 - paper.0, core.1 - paper.1, core.2 - paper.2)
        guard max(abs(step.0), abs(step.1), abs(step.2)) >= sameColor else { return core }
        func room(_ from: Int, _ step: Int) -> Double {
            step > 0 ? Double(255 - from) / Double(step) : step < 0 ? Double(from) / Double(-step) : .infinity
        }
        let scale = min(4, room(paper.0, step.0), room(paper.1, step.1), room(paper.2, step.2))
        func channel(_ from: Int, _ step: Int) -> Int { min(255, max(0, Int((Double(from) + Double(step) * scale).rounded()))) }
        return (channel(paper.0, step.0), channel(paper.1, step.1), channel(paper.2, step.2))
    }

    static func difference(_ a: (Int, Int, Int), _ b: (Int, Int, Int)) -> Int {
        max(abs(a.0 - b.0), abs(a.1 - b.1), abs(a.2 - b.2))
    }

    private static func pack(_ color: (Int, Int, Int)) -> UInt32 {
        UInt32(color.0) << 16 | UInt32(color.1) << 8 | UInt32(color.2)
    }
}
