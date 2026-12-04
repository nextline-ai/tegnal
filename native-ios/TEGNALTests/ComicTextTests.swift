import XCTest
import CoreML
import UIKit
@testable import TEGNAL

final class ComicTextTests: XCTestCase {
    private let vocabulary = ["[PAD]", "[UNK]", "[CLS]", "[SEP]", "[MASK]", "お", "前", "の", ".", "!", "…", "A", " "]

    func testTextDropsSpecialTokensAndSpacesAndWidensASCII() {
        // お 前 [UNK] の ! A space
        XCTAssertEqual(ComicTextDecoding.text([5, 6, 1, 7, 9, 11, 12], vocabulary: vocabulary), "お前の！Ａ")
    }

    func testRunsOfDotsBecomeOneEllipsis() {
        XCTAssertEqual(ComicTextDecoding.text([5, 8, 8, 8], vocabulary: vocabulary), "お…")
        XCTAssertEqual(ComicTextDecoding.text([5, 10, 10], vocabulary: vocabulary), "お…")
        XCTAssertEqual(ComicTextDecoding.text([5, 8], vocabulary: vocabulary), "お．")
    }

    func testGreedyStopsAtSeparatorAndBlocksARepeatedRunOfThree() throws {
        // The scorer always prefers 5, then 6; once "5 6 5" exists, "5 6 → 5" again is blocked.
        let ids = try ComicTextDecoding.greedy { ids in
            var logits = [Float](repeating: 0, count: 8)
            if ids.count >= 6 { logits[3] = 10; return logits }
            logits[ids.last == 5 ? 6 : 5] = 5
            logits[7] = 1
            return logits
        }
        XCTAssertEqual(ids, [5, 6, 5, 6, 7])
    }

    func testBlocksScoreRowsNormalizeToThePageAndDropOverlaps() {
        // A 512 × 1024 page drawn in the square. Row 0: strong. Row 1: nearly the same box,
        // weaker → dropped. Row 2: objectness × class too low. Row 3: elsewhere, kept.
        let rows: [Float] = [
            256, 300, 100, 200, 0.9, 0.1, 0.95,
            258, 302, 100, 196, 0.8, 0.9, 0.1,
            100, 100, 50, 50, 0.9, 0.2, 0.2,
            100, 800, 80, 40, 0.7, 0.8, 0.1,
        ]
        let blocks = ComicTextDecoding.blocks(rows, drawn: CGSize(width: 512, height: 1024))
        XCTAssertEqual(blocks.count, 2)
        XCTAssertEqual(blocks[0].score, 0.855, accuracy: 1e-4)
        let first = blocks[0].box
        XCTAssertEqual(first.minX, 206.0 / 512, accuracy: 1e-5)
        XCTAssertEqual(first.minY, 200.0 / 1024, accuracy: 1e-5)
        XCTAssertEqual(first.width, 100.0 / 512, accuracy: 1e-5)
        XCTAssertEqual(first.height, 200.0 / 1024, accuracy: 1e-5)
        XCTAssertEqual(blocks[1].box.minY, 780.0 / 1024, accuracy: 1e-5)
    }

    func testOnlyJapaneseWorksNeedTheModels() {
        XCTAssertTrue(ComicTextReader.needed(forLanguage: "ja"))
        XCTAssertFalse(ComicTextReader.needed(forLanguage: "en"))
        XCTAssertFalse(ComicTextReader.needed(forLanguage: nil))
        XCTAssertEqual(ReaderSourceLanguage.code(for: "japanese"), "ja")
        XCTAssertEqual(ReaderSourceLanguage.code(for: "english"), "en")
    }

    func testLayoutCountsColumnsOfTallBlocksAndLinesOfWideOnes() {
        // Two columns of eight 34-point characters.
        let tall = ComicTextDecoding.layout(width: 2 * 34 * 1.3, height: 8 * 34, characters: 16)
        XCTAssertTrue(tall.vertical)
        XCTAssertEqual(tall.lines, 2)
        let wide = ComicTextDecoding.layout(width: 200, height: 40, characters: 6)
        XCTAssertFalse(wide.vertical)
        XCTAssertEqual(wide.lines, 1)
    }

    func testOrderReadsRowsFromTheTopRightToLeft() {
        func region(_ text: String, x: CGFloat, y: CGFloat) -> ReaderTextRegion {
            ReaderTextRegion(text: text, bounds: CGRect(x: x, y: y, width: 0.1, height: 0.2))
        }
        // Vision coordinates: higher y is nearer the top.
        let ordered = ComicTextReader.ordered([region("c", x: 0.2, y: 0.1), region("b", x: 0.2, y: 0.7), region("a", x: 0.7, y: 0.72)])
        XCTAssertEqual(ordered.map(\.text), ["a", "b", "c"])
    }

    /// AI translation of a Japanese work does not fall back to Vision when the models are missing.
    @MainActor func testAITranslationOfAJapaneseWorkNeedsTheModels() async throws {
        guard #available(iOS 18, *) else { throw XCTSkip("Requires the AI translation session") }
        ComicTextModelFiles.remove()
        var asked = false
        let session = ReaderTranslationSession(model: { _, _, _ in asked = true; return nil })
        session.toggle()
        defer { session.stop() }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 250)).image { context in
            UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 200, height: 250))
        }
        session.follow([ReaderTranslationJob(index: 0, key: "page") { image }], language: "japanese")
        for _ in 0..<200 where session.message == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(session.message, ComicTextError.modelMissing.localizedDescription)
        XCTAssertFalse(asked)
    }

    /// A grey page with a tall balloon holding one short column, and two balloons drawn into one shape
    /// with a column in each part: every label stays inside the part its lettering is in.
    func testLabelsStayInsideTallAndFusedBalloons() throws {
        let w = 600, h = 800
        var rgba = [UInt8](repeating: 0xDB, count: w * h * 4)
        var mask = [Float](repeating: 0, count: w * h)
        struct Oval {
            let cx, cy, rx, ry: Double
            func inside(_ x: Double, _ y: Double, grow: Double = 0) -> Bool {
                pow((x - cx) / (rx + grow), 2) + pow((y - cy) / (ry + grow), 2) <= 1
            }
        }
        let tall = Oval(cx: 470, cy: 400, rx: 75, ry: 340)
        let lobes = [Oval(cx: 150, cy: 240, rx: 110, ry: 170), Oval(cx: 290, cy: 400, rx: 110, ry: 170)]
        let shapes = [tall] + lobes
        func set(_ x: Int, _ y: Int, _ value: UInt8) {
            rgba[(y * w + x) * 4] = value; rgba[(y * w + x) * 4 + 1] = value; rgba[(y * w + x) * 4 + 2] = value
        }
        for y in 0..<h { for x in 0..<w where shapes.contains(where: { $0.inside(Double(x) + 0.5, Double(y) + 0.5, grow: 6) }) { set(x, y, 0) } }
        for y in 0..<h { for x in 0..<w where shapes.contains(where: { $0.inside(Double(x) + 0.5, Double(y) + 0.5) }) { set(x, y, 0xFF) } }
        // Lettering: two thin columns per block, dark on the paper, marked in the mask.
        let blocks: [((Int, Int, Int, Int), Oval)] = [((448, 120, 496, 300), tall), ((126, 150, 174, 330), lobes[0]), ((266, 330, 314, 510), lobes[1])]
        for ((left, top, right, bottom), _) in blocks {
            for y in top..<bottom { for x in left..<right where (4...15).contains((x - left) % 24) && (3...21).contains((y - top) % 26) {
                set(x, y, 0x10); mask[y * w + x] = 1
            } }
        }
        let page = ComicTextTypesetting.Page(width: w, height: h, rgba: rgba)
        var labels: [CGRect] = []
        for ((left, top, right, bottom), oval) in blocks {
            let box = CGRect(x: Double(left) / Double(w), y: Double(top) / Double(h), width: Double(right - left) / Double(w), height: Double(bottom - top) / Double(h))
            let layout = try XCTUnwrap(ComicTextTypesetting.layout(box: box, page: page, mask: mask, vertical: true, columns: 2))
            XCTAssertTrue(layout.enclosed, "\(box)")
            let label = CGRect(x: layout.label.minX * CGFloat(w), y: layout.label.minY * CGFloat(h),
                               width: layout.label.width * CGFloat(w), height: layout.label.height * CGFloat(h))
            for corner in [CGPoint(x: label.minX, y: label.minY), CGPoint(x: label.maxX, y: label.minY),
                           CGPoint(x: label.minX, y: label.maxY), CGPoint(x: label.maxX, y: label.maxY)] {
                XCTAssertTrue(oval.inside(corner.x, corner.y), "\(label) corner \(corner)")
            }
            labels.append(label)
        }
        XCTAssertGreaterThan(labels[0].width, 48 * 1.6, "the tall balloon's label is wider than its column")
        let shared = labels[1].intersection(labels[2])
        XCTAssertTrue(shared.isNull || shared.width * shared.height < 0.3 * min(labels[1].width * labels[1].height, labels[2].width * labels[2].height))
    }

    func testDilateGrowsLetteringByTheRadius() {
        var input = [Bool](repeating: false, count: 7 * 5)
        input[2 * 7 + 3] = true
        let grown = ComicTextTypesetting.dilate(input, width: 7, height: 5, radius: 1)
        XCTAssertEqual(grown.filter { $0 }.count, 9)
        XCTAssertTrue(grown[1 * 7 + 2] && grown[3 * 7 + 4])
        XCTAssertFalse(grown[0 * 7 + 3])
    }

    /// A drawn page with a white, a black and a grey balloon and lettering on the art: each block's
    /// lettering is painted out, balloons give room to their whole middle, colors follow the page.
    /// Saves the page as the reader draws it to docs/ocr/model/build/typeset-ios.png.
    @MainActor func testModelsSetTranslationsWhereTheLetteringWas() async throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "docs/ocr/model")
        let models = root.appending(path: "publish/comic-text", directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: models.appending(path: "vocab.txt").path),
              let image = UIImage(contentsOfFile: root.appending(path: "samples/colors.png").path),
              let pixels = image.cgImage else { throw XCTSkip("comic text models are not built on this Mac") }
        let listing = ComicTextModelListing(id: "comic-text", version: 3, title: "t", credit: "c", source: "s", license: "l", files: [])
        try await ComicTextModelFiles.install(download: models, listing: listing)
        await ComicTextReader.shared.reset()
        defer { ComicTextModelFiles.remove() }
        let regions = try await ComicTextReader.shared.read(pixels)
        XCTAssertEqual(regions.count, 5)
        for region in regions {
            let placement = try XCTUnwrap(region.placement)
            XCTAssertEqual(placement.patches.count, 1, region.text)
            XCTAssertNotNil(UIImage(data: placement.patches[0].png))
            XCTAssertNotNil(placement.characterHeight)
        }
        func region(near x: CGFloat, _ y: CGFloat) throws -> ReaderTextRegion {
            try XCTUnwrap(regions.min { hypot($0.bounds.midX - x, 1 - $0.bounds.midY - y) < hypot($1.bounds.midX - x, 1 - $1.bounds.midY - y) })
        }
        // Balloons, by their centres on the 1100 × 1560 page (top-left origin).
        let white = try region(near: 300 / 1100, 330 / 1560), black = try region(near: 800 / 1100, 330 / 1560)
        let grey = try region(near: 825 / 1100, 1125 / 1560), art = try region(near: 520 / 1100, 900 / 1560)
        // A caption on the even background is set on that paper, without an outline; the effect drawn
        // over the gradient has no even paper around it.
        let caption = try region(near: 220 / 1100, 950 / 1560)
        XCTAssertFalse(try XCTUnwrap(caption.placement).outlined, caption.text)
        for balloon in [white, black, grey] {
            let placement = try XCTUnwrap(balloon.placement)
            XCTAssertFalse(placement.outlined, balloon.text)
            XCTAssertGreaterThan(placement.bounds.width, balloon.bounds.width * 1.5, "the label uses the balloon's width")
        }
        XCTAssertTrue(try XCTUnwrap(art.placement).outlined)
        XCTAssertLessThan(ReaderTranslationPlacement.luminance(try XCTUnwrap(black.placement?.background)), 0.2)
        XCTAssertGreaterThan(ReaderTranslationPlacement.luminance(try XCTUnwrap(black.placement?.ink)), 0.8)
        let red = try XCTUnwrap(grey.placement?.ink)
        XCTAssertGreaterThan(Int(red >> 16), 150)
        XCTAssertLessThan(Int((red >> 8) & 255), 80)

        let translated = regions.enumerated().map { index, region in
            region.replacingText(["다음 날 아침 역에서 만나자", "정말 괜찮은 거야?", "왜 여기 있는 거야?", "두근두근", "네 탓이야!!"][index % 5])
        }
        XCTAssertEqual(translated.map(\.placement), regions.map(\.placement), "translated text keeps its placement")
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        let view = TranslatedPageView(frame: CGRect(x: 0, y: 0, width: 550, height: 780))
        window.frame = view.frame
        window.addSubview(view)
        window.isHidden = false
        view.configure(image, regions: translated)
        view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        view.layoutIfNeeded()
        let picture = UIGraphicsImageRenderer(bounds: view.bounds).image { _ in view.drawHierarchy(in: view.bounds, afterScreenUpdates: true) }
        try picture.pngData()?.write(to: root.appending(path: "build/typeset-ios.png"))
        window.isHidden = true
    }

    func testListingNeedsEveryPackageAndTheVocabulary() {
        func file(_ name: String) -> CensorModelFile { .init(name: name, path: "x/" + name, size: 10, sha256: String(repeating: "a", count: 64)) }
        let all = ["detector.mlpackage/Manifest.json", "ocr-encoder.mlpackage/Manifest.json", "ocr-decoder.mlpackage/Manifest.json", "vocab.txt"]
        let listing = ComicTextModelListing(id: "comic-text", version: 3, title: "t", credit: "c", source: "s", license: "l", files: all.map(file))
        XCTAssertTrue(listing.valid)
        // Version 2 had no text mask, which this app now needs.
        let older = ComicTextModelListing(id: "comic-text", version: 2, title: "t", credit: "c", source: "s", license: "l", files: all.map(file))
        XCTAssertFalse(older.valid)
        let missing = ComicTextModelListing(id: "comic-text", version: 3, title: "t", credit: "c", source: "s", license: "l", files: all.dropLast().map(file))
        XCTAssertFalse(missing.valid)
        let stray = ComicTextModelListing(id: "comic-text", version: 3, title: "t", credit: "c", source: "s", license: "l", files: (all + ["other.bin"]).map(file))
        XCTAssertFalse(stray.valid)
    }

    /// The list publish_comic_text.py signs opens with the app's key and offers a complete set.
    func testPublishedListOpensWithTheMarketKey() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "docs/ocr/model/dist/v1/models/comic-text.json")
        guard let data = try? Data(contentsOf: file) else { throw XCTSkip("the list is not built on this Mac") }
        let catalog = try ComicTextCatalog.open(data, key: AddonMarket.live.publicKey)
        XCTAssertEqual(catalog.models.map(\.id), ["comic-text"])
        XCTAssertEqual(catalog.models.first?.version, 3)
        XCTAssertGreaterThan(catalog.models.first?.size ?? 0, 100_000_000)
        var tampered = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
        tampered["payload"] = Data(#"{"format":"tegnal-comic-text-models","schemaVersion":1,"models":[]}"#.utf8).base64EncodedString()
        XCTAssertThrowsError(try ComicTextCatalog.open(JSONSerialization.data(withJSONObject: tampered), key: AddonMarket.live.publicKey))
    }

    /// The real models on the drawn sample pages (docs/ocr/model). Skips when they are not built.
    func testModelsReadTheSamplePages() async throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "docs/ocr/model")
        let models = root.appending(path: "publish/comic-text", directoryHint: .isDirectory)
        let expectedFile = root.appending(path: "samples/expected.json")
        guard FileManager.default.fileExists(atPath: models.appending(path: "vocab.txt").path),
              let data = try? Data(contentsOf: expectedFile) else { throw XCTSkip("comic text models are not built on this Mac") }
        let listing = ComicTextModelListing(id: "comic-text", version: 3, title: "t", credit: "c", source: "s", license: "l", files: [])
        try await ComicTextModelFiles.install(download: models, listing: listing)
        await ComicTextReader.shared.reset()
        defer { ComicTextModelFiles.remove() }
        struct Item: Decodable { let text: String }
        let expected = try JSONDecoder().decode([String: [Item]].self, from: data)
        var hit = 0, total = 0
        for (name, items) in expected.sorted(by: { $0.key < $1.key }) {
            guard let image = UIImage(contentsOfFile: root.appending(path: "samples/" + name).path)?.cgImage else { continue }
            let read = try await ComicTextReader.shared.read(image).map(\.text)
            for item in items {
                total += 1
                if read.contains(item.text) || read.contains(item.text.replacingOccurrences(of: "．．．", with: "…")) { hit += 1 } else { print("missed", name, item.text, "read", read) }
            }
        }
        XCTAssertGreaterThanOrEqual(hit, total - 1, "read \(hit) of \(total)")
    }
    /// A typeset translation gets a balloon that hugs its wrapped lines: it covers every line with some room, stays
    /// narrower than the label's frame where a line is short, and is one shape.
    @MainActor func testTypesetLabelsGetABalloonAroundTheirLines() throws {
        let font = UIFont.systemFont(ofSize: 20, weight: .semibold)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let text = NSAttributedString(string: "괴롭히고 싶어지게 만들지만\n볼만한 구석이 있다", attributes: [.font: font, .paragraphStyle: paragraph])
        let frame = CGRect(x: 40, y: 100, width: 200, height: 300)
        let path = try XCTUnwrap(TranslationBubbleView.path(around: text, in: frame, font: font))
        let box = path.boundingBoxOfPath
        XCTAssertGreaterThan(box.height, font.lineHeight * 2)
        XCTAssertLessThan(box.height, frame.height, "it follows the text, not the frame")
        XCTAssertTrue(path.contains(CGPoint(x: frame.midX, y: frame.midY)))
        XCTAssertFalse(path.contains(CGPoint(x: frame.minX + 2, y: frame.minY + 2)))
        let short = NSAttributedString(string: "가나\n가나다라마바사아", attributes: [.font: font, .paragraphStyle: paragraph])
        let wide = CGRect(x: 0, y: 0, width: 400, height: 200)
        let shortPath = try XCTUnwrap(TranslationBubbleView.path(around: short, in: wide, font: font))
        let firstLine = shortPath.boundingBoxOfPath.minY + font.pointSize * 0.35 + font.lineHeight * 0.5
        XCTAssertTrue(shortPath.contains(CGPoint(x: wide.midX, y: firstLine)))
        XCTAssertFalse(shortPath.contains(CGPoint(x: wide.midX + 60, y: firstLine)),
                       "a line break does not stretch its line to the frame's edge")
        XCTAssertNil(TranslationBubbleView.path(around: NSAttributedString(), in: frame, font: font))
    }
}
