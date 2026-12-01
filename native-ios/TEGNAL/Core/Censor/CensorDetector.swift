import Foundation
import CoreML
import CoreGraphics
import Vision

/// One found part, in the coordinates of the image that was checked (top-left origin, pixels).
struct CensorDetection: Equatable, Sendable {
    let className: String
    let score: Float
    let box: CGRect
    /// The part's outline: a `maskSize`×`maskSize` grid, row-major, 255 inside, that spans
    /// `maskRect` in image coordinates. Empty when the model gave none; the box is covered instead.
    var mask: [UInt8] = []
    var maskSize = 0
    var maskRect = CGRect.zero
}

/// Places an image in the model's square input without stretching it, as the model was trained.
struct CensorLetterbox: Equatable, Sendable {
    let inputSize: Int
    let scale: CGFloat
    let offset: CGPoint
    init(imageSize: CGSize, inputSize: Int) {
        self.inputSize = inputSize
        let side = CGFloat(inputSize)
        scale = min(side / max(imageSize.width, 1), side / max(imageSize.height, 1))
        let width = (imageSize.width * scale).rounded(), height = (imageSize.height * scale).rounded()
        offset = CGPoint(x: ((side - width) / 2).rounded(.down), y: ((side - height) / 2).rounded(.down))
    }
    /// Where the image sits in the input.
    func placement(_ imageSize: CGSize) -> CGRect {
        CGRect(x: offset.x, y: offset.y, width: (imageSize.width * scale).rounded(), height: (imageSize.height * scale).rounded())
    }
    /// An input-space rectangle in image coordinates.
    func toImage(_ rect: CGRect) -> CGRect {
        CGRect(x: (rect.minX - offset.x) / scale, y: (rect.minY - offset.y) / scale, width: rect.width / scale, height: rect.height / scale)
    }
}

/// Reads YOLO outputs. Two layouts exist: a per-anchor grid [4 + classes + coefficients, anchors]
/// with center boxes (YOLOv8 and YOLO11; no coefficients for detection-only models), and
/// end-to-end rows [x0, y0, x1, y1, score, class, coefficients…] (YOLO26), already one row per find.
/// Segmentation models add prototypes [coefficients, size, size] that the coefficients mix.
enum CensorDecoder {
    struct Candidate: Equatable {
        let classIndex: Int
        let score: Float
        /// Input-space box.
        let box: CGRect
        let coefficients: [Float]
    }

    /// The best allowed class per anchor above the threshold, then per-class overlap removal.
    static func candidates(grid predictions: [Float], anchors: Int, classes: Int, coefficients: Int, allowed: Set<Int>,
                           threshold: Float, overlap: Float, limit: Int = 100) -> [Candidate] {
        guard anchors > 0, predictions.count >= (4 + classes + coefficients) * anchors else { return [] }
        var found: [Candidate] = []
        for anchor in 0..<anchors {
            var best = -1, bestScore = threshold
            for index in allowed where index < classes {
                let score = predictions[(4 + index) * anchors + anchor]
                if score >= bestScore { best = index; bestScore = score }
            }
            guard best >= 0 else { continue }
            let cx = CGFloat(predictions[anchor]), cy = CGFloat(predictions[anchors + anchor])
            let w = CGFloat(predictions[2 * anchors + anchor]), h = CGFloat(predictions[3 * anchors + anchor])
            guard w > 0, h > 0 else { continue }
            let weights = (0..<coefficients).map { predictions[(4 + classes + $0) * anchors + anchor] }
            found.append(.init(classIndex: best, score: bestScore, box: CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h), coefficients: weights))
        }
        return suppress(found, overlap: overlap, limit: limit)
    }

    /// End-to-end rows: each is one find already; only the threshold and allowed classes apply.
    static func candidates(rows predictions: [Float], count: Int, width: Int, classes: Int, allowed: Set<Int>,
                           threshold: Float, overlap: Float, limit: Int = 100) -> [Candidate] {
        guard width >= 6, predictions.count >= count * width else { return [] }
        var found: [Candidate] = []
        for row in 0..<count {
            let base = row * width
            let score = predictions[base + 4], index = Int(predictions[base + 5].rounded())
            guard score >= threshold, index >= 0, index < classes, allowed.contains(index) else { continue }
            let x0 = CGFloat(predictions[base]), y0 = CGFloat(predictions[base + 1])
            let x1 = CGFloat(predictions[base + 2]), y1 = CGFloat(predictions[base + 3])
            guard x1 > x0, y1 > y0 else { continue }
            found.append(.init(classIndex: index, score: score, box: CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0),
                               coefficients: Array(predictions[(base + 6)..<(base + width)])))
        }
        return suppress(found, overlap: overlap, limit: limit)
    }

    private static func suppress(_ found: [Candidate], overlap: Float, limit: Int) -> [Candidate] {
        var kept: [Candidate] = []
        for candidate in found.sorted(by: { $0.score > $1.score }) where kept.count < limit {
            if !kept.contains(where: { $0.classIndex == candidate.classIndex && intersectionOverUnion($0.box, candidate.box) > CGFloat(overlap) }) {
                kept.append(candidate)
            }
        }
        return kept
    }

    static func intersectionOverUnion(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let overlap = a.intersection(b)
        guard !overlap.isNull, overlap.width > 0, overlap.height > 0 else { return 0 }
        let shared = overlap.width * overlap.height
        return shared / (a.width * a.height + b.width * b.height - shared)
    }

    /// The candidate's outline on the prototype grid, inside its box only.
    /// `prototypes` is [coefficients, size, size]; the grid spans the whole input.
    static func mask(for candidate: Candidate, prototypes: [Float], size: Int, inputSize: Int) -> [UInt8] {
        let coefficients = candidate.coefficients.count
        guard size > 0, coefficients > 0, prototypes.count >= coefficients * size * size else { return [] }
        let ratio = CGFloat(size) / CGFloat(inputSize)
        let x0 = max(0, Int((candidate.box.minX * ratio).rounded(.down))), y0 = max(0, Int((candidate.box.minY * ratio).rounded(.down)))
        let x1 = min(size, Int((candidate.box.maxX * ratio).rounded(.up))), y1 = min(size, Int((candidate.box.maxY * ratio).rounded(.up)))
        guard x1 > x0, y1 > y0 else { return [] }
        let weights = candidate.coefficients
        var mask = [UInt8](repeating: 0, count: size * size)
        var any = false
        let plane = size * size
        for y in y0..<y1 {
            for x in x0..<x1 {
                let cell = y * size + x
                var sum: Float = 0
                for k in 0..<coefficients { sum += weights[k] * prototypes[k * plane + cell] }
                // sigmoid(sum) > 0.5 exactly when sum > 0.
                if sum > 0 { mask[cell] = 255; any = true }
            }
        }
        return any ? mask : []
    }
}

/// Runs the installed Core ML model over one image.
final class CensorDetector: @unchecked Sendable {
    let listing: CensorModelListing
    private let model: MLModel
    private let inputName: String
    private let constraint: MLImageConstraint?

    init(listing: CensorModelListing, compiled: URL) throws {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .all
        model = try MLModel(contentsOf: compiled, configuration: configuration)
        self.listing = listing
        guard let input = model.modelDescription.inputDescriptionsByName.first(where: { $0.value.type == .image })?.key else { throw CensorError.modelFailed }
        inputName = input
        constraint = model.modelDescription.inputDescriptionsByName[input]?.imageConstraint
    }

    /// Finds parts in an upright image: every class but the excluded ones.
    func detect(_ image: CGImage, excluding excluded: Set<String> = []) throws -> [CensorDetection] {
        let imageSize = CGSize(width: image.width, height: image.height)
        let letterbox = CensorLetterbox(imageSize: imageSize, inputSize: listing.inputSize)
        let output = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: [inputName: try input(image)]))
        var arrays: [MLMultiArray] = []
        for name in output.featureNames { if let array = output.featureValue(for: name)?.multiArrayValue { arrays.append(array) } }
        // The predictions are three-dimensional, the prototypes (segmentation only) four.
        guard let predictionArray = arrays.first(where: { $0.shape.count == 3 }) else { throw CensorError.modelFailed }
        let prototypeArray = arrays.first(where: { $0.shape.count == 4 })
        let classes = listing.classes.count
        let coefficients = prototypeArray?.shape[1].intValue ?? 0
        let first = predictionArray.shape[1].intValue, second = predictionArray.shape[2].intValue
        let predictions = MLShapedArray<Float>(converting: predictionArray).scalars
        let allowed = Set(listing.classes.indices.filter { !excluded.contains(listing.classes[$0]) })
        let threshold = listing.threshold ?? CensorSettings.threshold
        let candidates: [CensorDecoder.Candidate]
        if first == 4 + classes + coefficients {
            candidates = CensorDecoder.candidates(grid: predictions, anchors: second, classes: classes, coefficients: coefficients,
                                                  allowed: allowed, threshold: threshold, overlap: CensorSettings.overlap)
        } else if second == 6 + coefficients {
            candidates = CensorDecoder.candidates(rows: predictions, count: first, width: second, classes: classes,
                                                  allowed: allowed, threshold: threshold, overlap: CensorSettings.overlap)
        } else { throw CensorError.modelFailed }
        guard !candidates.isEmpty else { return [] }
        let prototypes = prototypeArray.map { MLShapedArray<Float>(converting: $0).scalars } ?? []
        let size = prototypeArray?.shape[2].intValue ?? 0
        let bounds = CGRect(origin: .zero, size: imageSize)
        let square = letterbox.toImage(CGRect(x: 0, y: 0, width: listing.inputSize, height: listing.inputSize))
        return candidates.compactMap { candidate in
            let box = letterbox.toImage(candidate.box).intersection(bounds)
            guard !box.isNull, box.width > 0, box.height > 0 else { return nil }
            let mask = CensorDecoder.mask(for: candidate, prototypes: prototypes, size: size, inputSize: listing.inputSize)
            return CensorDetection(className: listing.classes[candidate.classIndex], score: candidate.score, box: box,
                                   mask: mask, maskSize: mask.isEmpty ? 0 : size, maskRect: square)
        }
    }

    /// Core ML fits the image into the square input, centered and unstretched, as the model was trained.
    /// Drawing the square ourselves scored measurably lower than the training pipeline on the same images.
    private func input(_ image: CGImage) throws -> MLFeatureValue {
        guard let constraint else { throw CensorError.modelFailed }
        return try MLFeatureValue(cgImage: image, constraint: constraint,
                                  options: [.cropAndScale: VNImageCropAndScaleOption.scaleFit.rawValue])
    }
}
