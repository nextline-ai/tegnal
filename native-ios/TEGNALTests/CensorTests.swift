import XCTest
import CryptoKit
import CoreImage
import CoreML
import ImageIO
@testable import TEGNAL

final class CensorTests: XCTestCase {
    // MARK: - Settings

    func testSettingsStartOffWithTheThreeDefaultLayersAndEveryPartOn() {
        let suite = "censor-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = CensorSettings.load(defaults)
        XCTAssertFalse(settings.enabled)
        XCTAssertEqual(settings.layers.map(\.modelID), ["deepghs-eye-v1-n", "booru-yolo-aa22", "deepghs-censor-v1-n"])
        XCTAssertEqual(settings.layers.map(\.effect), [.black, .mosaic, .mosaic])
        XCTAssertEqual(settings.layers.map(\.shape), [.box, .box, .circle])
        XCTAssertTrue(settings.layers.allSatisfy { $0.enabled && $0.mode == .cover && $0.disabledParts.isEmpty })
    }

    func testLayersSaveAndClampWhatTheyRead() throws {
        let suite = "censor-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var settings = CensorSettings()
        var body = settings.layer("booru-yolo-aa22")
        body.mode = .keep; body.effect = .blur; body.disabledParts = ["head"]
        settings.update(body)
        settings.layers.reverse()
        settings.enabled = true
        settings.save(defaults)
        let read = CensorSettings.load(defaults)
        XCTAssertEqual(read, settings)
        XCTAssertEqual(read.layer("booru-yolo-aa22").excludedClassNames, ["head"])
        // Out-of-range values and missing keys from another build are brought back into range.
        defaults.set(Data(#"[{"modelID":"x","strength":9,"margin":-1}]"#.utf8), forKey: CensorSettings.layersKey)
        let odd = CensorSettings.load(defaults).layers[0]
        XCTAssertEqual(odd.strength, CensorSettings.strengthRange.upperBound)
        XCTAssertEqual(odd.margin, 0)
        XCTAssertTrue(odd.enabled)
    }

    func testModelsWithoutASavedLayerTakeTheirDefaultPlace() {
        var settings = CensorSettings()
        settings.layers = [CensorLayer(modelID: "deepghs-censor-v1-n"), CensorLayer(modelID: "deepghs-eye-v1-n")]
        // The user put exposed parts above eyes; the body layer slots in by its default rank, a new model goes last.
        XCTAssertEqual(settings.layers(for: ["deepghs-eye-v1-n", "booru-yolo-aa22", "deepghs-censor-v1-n", "someone-new"]).map(\.modelID),
                       ["booru-yolo-aa22", "deepghs-censor-v1-n", "deepghs-eye-v1-n", "someone-new"])
        XCTAssertEqual(settings.layers(for: ["deepghs-eye-v1-n"]).map(\.modelID), ["deepghs-eye-v1-n"])
    }

    func testCatalogNamesEveryClassOfTheOfferedModelsOnce() {
        let aa = ["head", "bust", "boob", "shld", "sideb", "belly", "nopan", "butt", "ass", "split", "sprd", "vsplt", "vsprd", "hip", "wing",
                  "feral", "hdrago", "hpony", "hfox", "hrabb", "hcat", "hbear", "jacko", "jackx", "hhorse", "hbird"]
        let pp = ["pns", "spr", "ptr", "fng", "cun", "pzu", "hjb", "orl", "trb"]
        let others = ["nipple_f", "penis", "pussy", "nipples", "anus", "cross-section", "x-ray", "testicles", "nipple", "vagina",
                      "female face", "male face", "pubic hair"]
        let named = CensorPart.catalog.flatMap(\.classNames)
        XCTAssertEqual(Set(named).count, named.count, "a class belongs to one part")
        XCTAssertTrue(Set(aa + pp + others).isSubset(of: Set(named)))
        XCTAssertEqual(Set(CensorPart.catalog.map(\.id)).count, CensorPart.catalog.count)
        XCTAssertEqual(CensorPart.parts(for: Set(pp)).map(\.category), Array(repeating: .act, count: 9))
        XCTAssertTrue(CensorPart.parts(for: Set(pp)).allSatisfy(\.estimated))
    }

    func testSignatureFollowsEveryChoiceThatChangesThePicture() {
        let base = CensorLayer(modelID: "m")
        for change in [{ (l: inout CensorLayer) in l.effect = .blur }, { $0.shape = .circle }, { $0.margin = 0.2 },
                       { $0.disabledParts = ["anus"] }, { $0.mode = .keep }, { $0.enabled = false }] {
            var other = base; change(&other)
            XCTAssertNotEqual(base.signature, other.signature)
        }
        // A black bar has no strength.
        var black = base; black.effect = .black
        var blackStronger = black; blackStronger.strength = 0.1
        XCTAssertEqual(black.signature, blackStronger.signature)
        // Order is part of the picture; turning Censor on is not.
        var settings = CensorSettings(), other = settings
        other.layers.reverse()
        XCTAssertNotEqual(settings.signature, other.signature)
        other = settings; other.enabled = true
        XCTAssertEqual(settings.signature, other.signature)
        settings.enabled = true
    }

    // MARK: - Letterbox and decoding

    func testLetterboxCentersAWideImageAndMapsBack() {
        let box = CensorLetterbox(imageSize: CGSize(width: 2000, height: 1000), inputSize: 1024)
        XCTAssertEqual(box.scale, 0.512, accuracy: 0.0001)
        XCTAssertEqual(box.placement(CGSize(width: 2000, height: 1000)), CGRect(x: 0, y: 256, width: 1024, height: 512))
        let mapped = box.toImage(CGRect(x: 512, y: 512, width: 102.4, height: 51.2))
        XCTAssertEqual(mapped.minX, 1000, accuracy: 0.01)
        XCTAssertEqual(mapped.minY, 500, accuracy: 0.01)
        XCTAssertEqual(mapped.width, 200, accuracy: 0.01)
        XCTAssertEqual(mapped.height, 100, accuracy: 0.01)
    }

    /// Rows: cx, cy, w, h, then class scores, then mask coefficients; columns are anchors.
    private func predictions(_ anchors: [(cx: Float, cy: Float, w: Float, h: Float, scores: [Float], coefficients: [Float])]) -> [Float] {
        let count = anchors.count, rows = 4 + anchors[0].scores.count + anchors[0].coefficients.count
        var data = [Float](repeating: 0, count: rows * count)
        for (column, anchor) in anchors.enumerated() {
            let values = [anchor.cx, anchor.cy, anchor.w, anchor.h] + anchor.scores + anchor.coefficients
            for (row, value) in values.enumerated() { data[row * count + column] = value }
        }
        return data
    }

    func testCandidatesKeepTheBestAllowedClassAndDropOverlapsOfTheSameClass() {
        let data = predictions([
            (100, 100, 40, 40, [0.9, 0.1], [0]),
            (102, 101, 40, 40, [0.8, 0.0], [0]),   // same class, overlapping: dropped
            (101, 100, 40, 40, [0.0, 0.7], [0]),   // other class, overlapping: kept
            (300, 300, 40, 40, [0.2, 0.0], [0]),   // under the threshold
            (500, 500, 40, 40, [0.95, 0.0], [0]),
        ])
        let found = CensorDecoder.candidates(grid: data, anchors: 5, classes: 2, coefficients: 1, allowed: [0, 1], threshold: 0.3, overlap: 0.7)
        XCTAssertEqual(found.map(\.box.minX), [480, 80, 81])
        XCTAssertEqual(found[0].box, CGRect(x: 480, y: 480, width: 40, height: 40))

        let onlySecond = CensorDecoder.candidates(grid: data, anchors: 5, classes: 2, coefficients: 1, allowed: [1], threshold: 0.3, overlap: 0.7)
        XCTAssertEqual(onlySecond.map(\.box.minX), [81])
        XCTAssertEqual(onlySecond.first?.classIndex, 1)
    }

    func testMaskIsInsideTheBoxAndFollowsThePrototypeSign() {
        // One coefficient over a 4×4 grid spanning a 16-pixel input: each cell is 4 pixels.
        let data = predictions([(6, 6, 8, 8, [0.9], [1])])
        let found = CensorDecoder.candidates(grid: data, anchors: 1, classes: 1, coefficients: 1, allowed: [0], threshold: 0.3, overlap: 0.7)
        XCTAssertEqual(found.count, 1)
        var prototypes = [Float](repeating: 1, count: 16)
        prototypes[1 * 4 + 1] = -1   // inside the box, negative: not part
        let mask = CensorDecoder.mask(for: found[0], prototypes: prototypes, size: 4, inputSize: 16)
        // The box covers input 2...10, cells 0...2 on both axes.
        let expected: [UInt8] = [255, 255, 255, 0,
                                 255, 0, 255, 0,
                                 255, 255, 255, 0,
                                 0, 0, 0, 0]
        XCTAssertEqual(mask, expected)
    }

    func testDetectionOnlyGridHasNoCoefficientsAndNoMask() {
        // A box-only model: rows are cx, cy, w, h and class scores alone.
        let data = predictions([(50, 50, 20, 20, [0.1, 0.6, 0.0], [])])
        let found = CensorDecoder.candidates(grid: data, anchors: 1, classes: 3, coefficients: 0, allowed: [0, 1, 2], threshold: 0.15, overlap: 0.7)
        XCTAssertEqual(found.map(\.classIndex), [1])
        XCTAssertEqual(found[0].coefficients, [])
        XCTAssertEqual(CensorDecoder.mask(for: found[0], prototypes: [], size: 0, inputSize: 640), [])
    }

    func testEndToEndRowsKeepAllowedFindsAboveTheThreshold() {
        // Rows: x0, y0, x1, y1, score, class, one coefficient.
        let rows: [Float] = [10, 10, 30, 40, 0.9, 1, 0.5,
                             0, 0, 5, 5, 0.1, 1, 0.5,       // under the threshold
                             50, 50, 60, 60, 0.8, 4, 0.5,   // a face: not allowed
                             70, 70, 90, 80, 0.4, 0, -0.2]
        let found = CensorDecoder.candidates(rows: rows, count: 4, width: 7, classes: 7, allowed: [0, 1, 2, 3, 6], threshold: 0.15, overlap: 0.7)
        XCTAssertEqual(found.map(\.classIndex), [1, 0])
        XCTAssertEqual(found[0].box, CGRect(x: 10, y: 10, width: 20, height: 30))
        XCTAssertEqual(found[1].coefficients, [-0.2])
    }

    // MARK: - Covering

    private func image(width: Int, height: Int, gray: CGFloat) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: gray, green: gray, blue: gray, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    /// Red channel at a top-left point.
    private func red(_ image: CGImage, x: Int, y: Int) -> UInt8 {
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        return bytes[y * image.width * 4 + x * 4]
    }

    func testBlackBarCoversTheFoundBoxAndNothingElse() throws {
        let original = image(width: 400, height: 200, gray: 1)
        let found = [CensorDetection(className: "penis", score: 0.9, box: CGRect(x: 40, y: 20, width: 100, height: 60))]
        let mask = try XCTUnwrap(CensorRenderer.mask(found, imageSize: CGSize(width: 400, height: 200), shape: .box, margin: 0))
        let layer = CensorLayer(modelID: "m", effect: .black)
        let covered = try XCTUnwrap(CensorRenderer.cover(original, mask: mask, layer: layer))
        XCTAssertEqual(covered.width, 400); XCTAssertEqual(covered.height, 200)
        XCTAssertEqual(red(covered, x: 90, y: 50), 0, "inside the box")
        XCTAssertEqual(red(covered, x: 300, y: 150), 255, "far outside")
        XCTAssertEqual(red(covered, x: 90, y: 150), 255, "below the box: top-left coordinates kept")
    }

    func testMarginWidensTheCover() throws {
        let original = image(width: 400, height: 400, gray: 1)
        let found = [CensorDetection(className: "anus", score: 0.9, box: CGRect(x: 100, y: 100, width: 100, height: 100))]
        let layer = CensorLayer(modelID: "m", effect: .black)
        let tight = try XCTUnwrap(CensorRenderer.cover(original, mask: try XCTUnwrap(CensorRenderer.mask(found, imageSize: CGSize(width: 400, height: 400), shape: .box, margin: 0)), layer: layer))
        let wide = try XCTUnwrap(CensorRenderer.cover(original, mask: try XCTUnwrap(CensorRenderer.mask(found, imageSize: CGSize(width: 400, height: 400), shape: .box, margin: 0.03)), layer: layer))
        XCTAssertEqual(red(tight, x: 205, y: 150), 255)
        XCTAssertEqual(red(wide, x: 205, y: 150), 0)
    }

    func testWholeImageCoversEverythingOnceAnythingIsFound() throws {
        let original = image(width: 300, height: 200, gray: 1)
        let found = [CensorDetection(className: "head", score: 0.5, box: CGRect(x: 10, y: 10, width: 20, height: 20))]
        let layer = CensorLayer(modelID: "m", effect: .black, shape: .whole)
        let mask = try XCTUnwrap(CensorRenderer.mask(found, imageSize: CGSize(width: 300, height: 200), shape: .whole, margin: 0))
        let covered = try XCTUnwrap(CensorRenderer.cover(original, mask: mask, layer: layer))
        XCTAssertEqual(red(covered, x: 290, y: 190), 0)
        XCTAssertEqual(red(covered, x: 150, y: 100), 0)
    }

    func testOutlineCoversOnlyTheMaskedCells() throws {
        let original = image(width: 400, height: 400, gray: 1)
        // A 4×4 outline over the whole image; only the top-left cell is part.
        var outline = [UInt8](repeating: 0, count: 16); outline[0] = 255
        let found = [CensorDetection(className: "anus", score: 0.9, box: CGRect(x: 0, y: 0, width: 400, height: 400),
                                     mask: outline, maskSize: 4, maskRect: CGRect(x: 0, y: 0, width: 400, height: 400))]
        let layer = CensorLayer(modelID: "m", effect: .black)
        let mask = try XCTUnwrap(CensorRenderer.mask(found, imageSize: CGSize(width: 400, height: 400), shape: .outline, margin: 0))
        let covered = try XCTUnwrap(CensorRenderer.cover(original, mask: mask, layer: layer))
        XCTAssertEqual(red(covered, x: 40, y: 40), 0, "the outlined cell")
        XCTAssertEqual(red(covered, x: 300, y: 300), 255, "inside the box but outside the outline")
        let boxed = try XCTUnwrap(CensorRenderer.mask(found, imageSize: CGSize(width: 400, height: 400), shape: .box, margin: 0))
        XCTAssertEqual(red(try XCTUnwrap(CensorRenderer.cover(original, mask: boxed, layer: layer)), x: 300, y: 300), 0, "Box ignores the outline")
    }

    func testCircleCoversTheBoxCentreButNotItsCorners() throws {
        let original = image(width: 400, height: 400, gray: 1)
        let found = [CensorDetection(className: "pussy", score: 0.9, box: CGRect(x: 100, y: 100, width: 200, height: 200))]
        let layer = CensorLayer(modelID: "m", effect: .black, shape: .circle, margin: 0)
        let mask = try XCTUnwrap(CensorRenderer.mask(found, imageSize: CGSize(width: 400, height: 400), shape: .circle, margin: 0))
        let covered = try XCTUnwrap(CensorRenderer.cover(original, mask: mask, layer: layer))
        XCTAssertEqual(red(covered, x: 200, y: 200), 0, "centre")
        XCTAssertEqual(red(covered, x: 110, y: 110), 255, "corner of the box, outside the oval")
    }

    func testKeepCoversEverythingButTheFindsAndAllOfItWithNone() throws {
        let original = image(width: 400, height: 400, gray: 1)
        let eyes = [CensorDetection(className: "eye", score: 0.9, box: CGRect(x: 100, y: 100, width: 50, height: 50))]
        var layer = CensorLayer(modelID: "m", effect: .black, margin: 0); layer.mode = .keep
        let kept = try XCTUnwrap(CensorRenderer.compose(original, layers: [(layer, eyes)]))
        XCTAssertEqual(red(kept, x: 125, y: 125), 255, "the kept eye")
        XCTAssertEqual(red(kept, x: 300, y: 300), 0, "everything else")
        let none = try XCTUnwrap(CensorRenderer.compose(original, layers: [(layer, [])]))
        XCTAssertEqual(red(none, x: 125, y: 125), 0, "nothing found: all covered")
        // Whole Image means nothing when keeping; the layer keeps boxes.
        layer.shape = .whole
        XCTAssertEqual(layer.effectiveShape, .box)
    }

    func testHigherLayersAreDrawnOverLowerOnesAndOffLayersAreSkipped() throws {
        let original = image(width: 400, height: 400, gray: 0.5)
        let spot = [CensorDetection(className: "x", score: 0.9, box: CGRect(x: 100, y: 100, width: 100, height: 100))]
        let top = CensorLayer(modelID: "top", effect: .black, margin: 0)
        var bottom = CensorLayer(modelID: "bottom", effect: .mosaic, margin: 0); bottom.mode = .keep
        // Bottom keeps the spot and mosaics the rest; top then blacks out the spot.
        let drawn = try XCTUnwrap(CensorRenderer.compose(original, layers: [(top, spot), (bottom, spot)]))
        XCTAssertEqual(red(drawn, x: 150, y: 150), 0)
        var off = top; off.enabled = false
        let onlyBottom = try XCTUnwrap(CensorRenderer.compose(original, layers: [(off, spot), (bottom, spot)]))
        XCTAssertNotEqual(red(onlyBottom, x: 150, y: 150), 0)
        XCTAssertNil(CensorRenderer.compose(original, layers: [(top, [])]), "nothing drawn")
    }

    func testNothingFoundGivesNoMask() {
        XCTAssertNil(CensorRenderer.mask([], imageSize: CGSize(width: 10, height: 10), shape: .whole, margin: 0.01))
    }

    func testVeilIsTinyAndKeepsTheShape() throws {
        let veil = try XCTUnwrap(CensorRenderer.veil(image(width: 1200, height: 600, gray: 0.5)))
        XCTAssertEqual(veil.width, 24); XCTAssertEqual(veil.height, 12)
    }

    // MARK: - The signed list

    private func catalog(_ models: [[String: Any]], key: P256.Signing.PrivateKey) throws -> Data {
        let payload = try JSONSerialization.data(withJSONObject: ["format": "tegnal-censor-models", "schemaVersion": 1, "models": models])
        let signature = try key.signature(for: payload).derRepresentation
        return try JSONSerialization.data(withJSONObject: ["payload": payload.base64EncodedString(), "signature": signature.base64EncodedString()])
    }

    private func listing(id: String, file: String = "Manifest.json") -> [String: Any] {
        ["id": id, "version": 1, "title": "Model", "credit": "Maker", "source": "https://example.com", "license": "",
         "inputSize": 1024, "classes": ["penis"],
         "files": [["name": file, "path": "models/censor/\(id)/\(file)", "size": 10, "sha256": String(repeating: "a", count: 64)]]]
    }

    func testCatalogNeedsTheSignatureAndDropsUnsafeEntries() throws {
        let key = P256.Signing.PrivateKey()
        let file = try catalog([listing(id: "good"), listing(id: "escape", file: "../outside"), listing(id: "good")], key: key)
        let read = try CensorCatalog.open(file, key: key.publicKey)
        XCTAssertEqual(read.models.map(\.id), ["good"])
        XCTAssertThrowsError(try CensorCatalog.open(file, key: P256.Signing.PrivateKey().publicKey)) {
            XCTAssertEqual($0 as? CensorError, .unsigned)
        }
    }

    /// The list publish_censor.py signs opens with the app's live key, and every model in it is valid.
    func testPublishedListOpensWithTheLiveKey() throws {
        let path = "/Users/juhyungpark/Programming/tegnal/docs/censor/model/dist/v1/models/censor.json"
        try XCTSkipUnless(FileManager.default.fileExists(atPath: path), "The built list is not on this machine.")
        let catalog = try CensorCatalog.open(Data(contentsOf: URL(filePath: path)), key: AddonMarket.live.publicKey)
        XCTAssertEqual(catalog.models.map(\.id), CensorSettings.defaultLayers.map(\.modelID))
        XCTAssertTrue(catalog.models.allSatisfy { $0.files.count == 3 && $0.valid })
        // Every class of the published models has a named part.
        let named = Set(CensorPart.catalog.flatMap(\.classNames))
        XCTAssertTrue(Set(catalog.models.flatMap(\.classes)).isSubset(of: named))
    }

    // MARK: - The real model (when this Mac has the converted package)

    /// Every staged model (docs/censor/model/publish) loads, decodes its own output layout, and finds
    /// nothing on a plain image: box-only grid, segmentation grid, and end-to-end rows.
    func testStagedModelsLoadAndFindNothingOnAPlainImage() throws {
        struct Draft: Decodable { let id: String; let version: Int; let inputSize: Int; let classes: [String] }
        let base = "/Users/juhyungpark/Programming/tegnal/docs/censor/model/publish/"
        let order = try? String(contentsOfFile: base + "order.txt", encoding: .utf8)
        try XCTSkipUnless(order != nil, "The staged models are not on this machine.")
        let ids = order!.split(separator: "\n").map(String.init)
        XCTAssertGreaterThanOrEqual(ids.count, 3)
        let plain = image(width: 800, height: 1200, gray: 0.8)
        for id in ids {
            let draft = try JSONDecoder().decode(Draft.self, from: Data(contentsOf: URL(filePath: base + id + "/listing.json")))
            let compiled = try MLModel.compileModel(at: URL(filePath: base + id + "/model.mlpackage"))
            defer { try? FileManager.default.removeItem(at: compiled) }
            let listing = CensorModelListing(id: draft.id, version: draft.version, title: "", credit: "", source: "", license: "",
                                             inputSize: draft.inputSize, classes: draft.classes, files: [])
            let detector = try CensorDetector(listing: listing, compiled: compiled)
            XCTAssertEqual(try detector.detect(plain), [], id)
        }
    }

    /// Adult sample images a developer places in the git-ignored `docs/censor/samples/`, with
    /// `expected.json` giving what the original PyTorch model finds in each, top find first:
    /// `[{"file": "a.jpg", "part": "anus", "box": [x0, y0, x1, y1]}]`.
    func testConvertedModelMatchesPyTorchOnLocalSamplesAndCoversThem() throws {
        struct Expected: Decodable { let file: String; let part: String; let box: [CGFloat] }
        let root = "/Users/juhyungpark/Programming/tegnal/docs/censor/"
        let package = URL(filePath: root + "model/build/ntd11.mlpackage")
        let list = URL(filePath: root + "samples/expected.json")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: package.path) && FileManager.default.fileExists(atPath: list.path),
                          "The converted model or samples are not on this machine.")
        let expected = try JSONDecoder().decode([Expected].self, from: Data(contentsOf: list))
        let compiled = try MLModel.compileModel(at: package)
        defer { try? FileManager.default.removeItem(at: compiled) }
        let listing = CensorModelListing(id: "ntd11-seg-v5", version: 1, title: "", credit: "", source: "", license: "", inputSize: 1024,
                                         classes: ["nipples", "pussy", "anus", "penis", "cross-section", "x-ray", "testicles"], files: [])
        let detector = try CensorDetector(listing: listing, compiled: compiled)
        for sample in expected where sample.box.count == 4 {
            let data = try Data(contentsOf: URL(filePath: root + "samples/" + sample.file))
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
            let picture = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            let found = try detector.detect(picture)
            let top = try XCTUnwrap(found.first, sample.file)
            let box = CGRect(x: sample.box[0], y: sample.box[1], width: sample.box[2] - sample.box[0], height: sample.box[3] - sample.box[1])
            XCTAssertEqual(top.className, sample.part, sample.file)
            XCTAssertGreaterThan(CensorDecoder.intersectionOverUnion(top.box, box), 0.6, "\(sample.file): \(top.box)")
            let result = try CensorEngine.cover(picture, originalData: data, originalMime: "image/jpeg", detectors: [detector], settings: CensorSettings())
            XCTAssertGreaterThan(result.image.found, 0, sample.file)
            XCTAssertNotEqual(result.image.data, data, sample.file)
        }
    }
}
