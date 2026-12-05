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

    /// Japanese works keep Manga OCR; works in a language Vision reads go block by block with Vision in that
    /// language; images of no known language (image mode) choose by script; long strips of other languages and
    /// works already in the target language keep the page-wide reading.
    func testRecognizerFollowsTheWorkLanguage() {
        func route(_ tag: String?, target: String = "ko", width: Int = 1100, height: Int = 1560) -> ComicTextReader.Recognizer? {
            ComicTextReader.recognizer(forLanguage: ReaderSourceLanguage.code(for: tag), languages: ReaderSourceLanguage.recognitionLanguages(for: tag),
                                       target: target, width: width, height: height)
        }
        XCTAssertEqual(route("japanese"), .japanese)
        XCTAssertNil(route("japanese", target: "ja"))
        XCTAssertEqual(route("japanese", width: 800, height: 9000), .japanese, "Japanese strips still need the models")
        XCTAssertEqual(route("english"), .vision(["en-US"]))
        XCTAssertEqual(route("korean", target: "en"), .vision(["ko-KR"]))
        XCTAssertEqual(route("chinese"), .vision(["zh-Hans", "zh-Hant"]))
        XCTAssertNil(route("english", target: "en-GB"), "already in the target language")
        XCTAssertNil(route("korean", target: "en", width: 800, height: 9000), "a webtoon strip shrinks too far in the detector's square")
        XCTAssertEqual(route(nil), .script)
        XCTAssertEqual(route(nil, target: "ja"), .script, "an image of no known language may hold other languages")
        XCTAssertEqual(route("klingon"), .script, "a language Vision has no recognition for")
    }

    /// Image mode and works of no known language: kana go to Manga OCR, hangul, Latin letters and Han without
    /// kana stay Vision's; a tall block Vision reads nothing of (vertical columns an older Vision cannot read)
    /// goes to Manga OCR where it may be Japanese or Chinese.
    func testBlocksChooseTheirReaderByScript() {
        XCTAssertEqual(ComicTextDecoding.reader(for: "どうしてここにいるの？", tall: true, languages: nil), .mangaOCR)
        XCTAssertEqual(ComicTextDecoding.reader(for: "ドキドキ", tall: false, languages: nil), .mangaOCR)
        XCTAssertEqual(ComicTextDecoding.reader(for: "ARE YOU REALLY OKAY?", tall: false, languages: nil), .vision)
        XCTAssertEqual(ComicTextDecoding.reader(for: "내일 아침 역에서 만나자", tall: false, languages: nil), .vision)
        XCTAssertEqual(ComicTextDecoding.reader(for: "這樣太狡猾了", tall: true, languages: nil), .vision)
        XCTAssertEqual(ComicTextDecoding.reader(for: "", tall: true, languages: nil), .mangaOCR)
        XCTAssertEqual(ComicTextDecoding.reader(for: "…", tall: false, languages: nil), ComicTextDecoding.BlockReader.none)
        // A work's own language: Vision reads its blocks; only a Chinese work's unread tall block tries Manga OCR.
        XCTAssertEqual(ComicTextDecoding.reader(for: "WAIT", tall: false, languages: ["en-US"]), .vision)
        XCTAssertEqual(ComicTextDecoding.reader(for: "", tall: true, languages: ["en-US"]), ComicTextDecoding.BlockReader.none)
        XCTAssertEqual(ComicTextDecoding.reader(for: "", tall: true, languages: ["zh-Hans", "zh-Hant"]), .mangaOCR)
        XCTAssertTrue(ComicTextDecoding.hasCJK("你好"))
        XCTAssertTrue(ComicTextDecoding.hasCJK("どう"))
        XCTAssertFalse(ComicTextDecoding.hasCJK("ＡＢＣ"))
    }

    /// Vision read the mixed sample's "OKAY?" as Cyrillic "ОКАУ?" under "ARE YOU REALLY": it is turned back to Latin
    /// letters so the balloon stays one English line; a Russian work's Cyrillic and a lone Cyrillic line stay.
    func testCyrillicLookalikesInALatinBlockTurnBack() {
        func line(_ text: String, _ y: CGFloat) -> ReaderTextRegion { ReaderTextRegion(text: text, bounds: CGRect(x: 0.2, y: y, width: 0.2, height: 0.03)) }
        let read = [line("ARE YOU REALLY", 0.6), line("ОКАУ?", 0.56)]
        XCTAssertEqual(ComicTextDecoding.latinLookalikes(read, languages: nil).map(\.text), ["ARE YOU REALLY", "OKAY?"])
        XCTAssertEqual(ComicTextDecoding.latinLookalikes(read, languages: ["en-US"]).map(\.text), ["ARE YOU REALLY", "OKAY?"])
        XCTAssertEqual(ComicTextDecoding.latinLookalikes(read, languages: ["ru-RU"]).map(\.text), ["ARE YOU REALLY", "ОКАУ?"])
        XCTAssertEqual(ComicTextDecoding.latinLookalikes([line("ОКАУ?", 0.5)], languages: nil).map(\.text), ["ОКАУ?"])
        XCTAssertEqual(ComicTextDecoding.latinLookalikes([line("HELLO", 0.6), line("ПРИВЕТ", 0.5)], languages: nil).map(\.text), ["HELLO", "ПРИВЕТ"],
                       "Cyrillic letters with no Latin double are Cyrillic")
    }

    /// A known sound effect the models set on the art (outlined, no balloon) stays as drawn when effects are kept,
    /// as it did when the page-wide reading found it; the same word inside a balloon is dialogue.
    func testKnownEffectsOnTheArtStayAsDrawnWhenTypeset() async throws {
        let image = try XCTUnwrap(CGContext(data: nil, width: 200, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage())
        func region(outlined: Bool) -> ReaderTextRegion {
            var region = ReaderTextRegion(text: "WHAM!", bounds: CGRect(x: 0.3, y: 0.3, width: 0.4, height: 0.1))
            region.placement = ReaderTranslationPlacement(bounds: region.bounds, background: 0xFFFFFF, erase: region.bounds, outlined: outlined)
            return region
        }
        let kept = await ImprovedReaderOCR.effectsToLeaveOriginal([region(outlined: true), region(outlined: false)], in: image)
        XCTAssertEqual(kept, [0])
    }

    /// A line read in a block's crop comes back in the page's Vision coordinates; one balloon's lines inside a
    /// block that runs over two get a box of their own inside the block.
    func testLinesReadInABlockReturnToThePage() {
        let area = CGRect(x: 0.5, y: 0.25, width: 0.2, height: 0.1)
        // In the crop: the lower-left quarter (Vision's origin at the bottom left).
        let line = ComicTextDecoding.placed(ReaderTextRegion(text: "HI", bounds: CGRect(x: 0, y: 0, width: 0.5, height: 0.5)), readIn: area)
        XCTAssertEqual(line.bounds.minX, 0.5, accuracy: 1e-9)
        XCTAssertEqual(line.bounds.minY, 1 - 0.35, accuracy: 1e-9)
        XCTAssertEqual(line.bounds.width, 0.1, accuracy: 1e-9)
        XCTAssertEqual(line.bounds.height, 0.05, accuracy: 1e-9)
        XCTAssertEqual(ComicTextReader.topLeft(line.bounds).minY, 0.30, accuracy: 1e-9)
        XCTAssertEqual(ComicTextDecoding.readingArea(CGRect(x: 0.5, y: 0.5, width: 0.1, height: 0.1)).minX, 0.488, accuracy: 1e-9)
        let block = CGRect(x: 0.2, y: 0.4, width: 0.6, height: 0.2)
        let left = ComicTextDecoding.groupBox(CGRect(x: 0.22, y: 0.42, width: 0.2, height: 0.08), in: block)
        XCTAssertEqual(left.minX, 0.20, accuracy: 1e-9, "grown by a quarter of the lines' short side")
        XCTAssertEqual(left.minY, 0.40, accuracy: 1e-9)
        XCTAssertEqual(left.maxX, 0.44, accuracy: 1e-9)
        let edge = ComicTextDecoding.groupBox(CGRect(x: 0.18, y: 0.40, width: 0.1, height: 0.1), in: block)
        XCTAssertEqual(edge.minX, 0.2 - 0.6 * ComicTextDecoding.cropMargin, accuracy: 1e-9, "kept inside the block's crop")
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
    /// The drawn pages in English, Korean, Chinese (across and in columns) and a mixed page of no known language
    /// (docs/ocr/model/make_lang_samples.py): the detector with Vision on each block (Manga OCR for the Japanese
    /// balloon of the mixed page) reads every balloon and caption whole and alone, joined balloons included, at
    /// least as well as today's page-wide Vision reading. Skips when the models or samples are not on this Mac.
    @MainActor func testModelsReadOtherLanguagesBlockByBlock() async throws {
        guard #available(iOS 18, *) else { throw XCTSkip("Requires iOS 18 text recognition") }
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "docs/ocr/model")
        let models = root.appending(path: "publish/comic-text", directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: models.appending(path: "vocab.txt").path),
              let data = try? Data(contentsOf: root.appending(path: "samples/expected-lang.json")) else {
            throw XCTSkip("comic text models or the language samples are not on this Mac")
        }
        let listing = ComicTextModelListing(id: "comic-text", version: 3, title: "t", credit: "c", source: "s", license: "l", files: [])
        try await ComicTextModelFiles.install(download: models, listing: listing)
        await ComicTextReader.shared.reset()
        defer { ComicTextModelFiles.remove() }
        struct Item: Decodable { let text: String; let box: [CGFloat]; let kind: String; let lang: String }
        let expected = try JSONDecoder().decode([String: [Item]].self, from: data)
        let tags: [String: String?] = ["lang-en.png": "english", "lang-ko.png": "korean", "lang-zh.png": "chinese", "lang-zhv.png": "chinese", "lang-mixed.png": nil]
        func letters(_ text: String) -> [Character] { Array(text.uppercased().filter { $0.isLetter || $0.isNumber }) }
        /// The share of the expected letters read, in order.
        func accuracy(_ read: String, _ wanted: String) -> Double {
            let a = letters(read), b = letters(wanted)
            guard !b.isEmpty else { return 0 }
            var row = Array(0...b.count)
            for i in a.indices {
                var previous = row[0]
                row[0] = i + 1
                for j in 1...b.count {
                    let saved = row[j]
                    row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (a[i] == b[j - 1] ? 0 : 1))
                    previous = saved
                }
            }
            return max(0, 1 - Double(row[b.count]) / Double(b.count))
        }
        /// Per balloon, the best single region: a balloon read whole and alone scores 1, two balloons read as one about half.
        func scores(_ regions: [ReaderTextRegion], _ items: [Item], width: CGFloat, height: CGFloat) -> [Double] {
            items.map { item in
                let area = CGRect(x: item.box[0] / width, y: item.box[1] / height, width: (item.box[2] - item.box[0]) / width, height: (item.box[3] - item.box[1]) / height)
                return regions.filter { area.contains(CGPoint(x: $0.bounds.midX, y: 1 - $0.bounds.midY)) }.map { accuracy($0.text, item.text) }.max() ?? 0
            }
        }
        var report: [String] = []
        for name in tags.keys.sorted() {
            let tag = tags[name] ?? nil
            guard let items = expected[name]?.filter({ $0.kind != "effect" }),
                  let pixels = UIImage(contentsOfFile: root.appending(path: "samples/" + name).path)?.cgImage else { continue }
            let code = ReaderSourceLanguage.code(for: tag), languages = ReaderSourceLanguage.recognitionLanguages(for: tag)
            let recognizer = try XCTUnwrap(ComicTextReader.installedRecognizer(forLanguage: code, languages: languages, target: code == "ko" ? "en" : "ko",
                                                                               width: pixels.width, height: pixels.height))
            var started = Date()
            let blocks = try await ComicTextReader.shared.read(pixels, recognizer: recognizer)
            let source = code ?? ReaderBalloonGrouping.language(of: blocks.map(\.text).joined(separator: " "))
            let new = ImprovedReaderOCR.mergingNearby(ImprovedReaderOCR.balloons(blocks, language: source, sourceHint: code,
                                                                                 rightToLeft: ["ja", "zh"].contains(source ?? ""), image: pixels, grouped: true))
            let newTime = Date().timeIntervalSince(started)
            started = Date()
            let read = try await ImprovedReaderOCR.recognize(pixels, languages: languages, thorough: true)
            let detected = ReaderBalloonGrouping.language(of: read.refined.map(\.text).joined(separator: " ")) ?? code
            let old = ImprovedReaderOCR.mergingNearby(ImprovedReaderOCR.balloons(read.refined, original: read.original, language: detected, sourceHint: code,
                                                                                 rightToLeft: ["ja", "zh"].contains(detected ?? ""), image: pixels))
            let oldTime = Date().timeIntervalSince(started)
            let width = CGFloat(pixels.width), height = CGFloat(pixels.height)
            let newScores = scores(new, items, width: width, height: height), oldScores = scores(old, items, width: width, height: height)
            let newMean = newScores.reduce(0, +) / Double(items.count), oldMean = oldScores.reduce(0, +) / Double(items.count)
            report.append(String(format: "%@ blocks %.2f (%.1f s) page %.2f (%.1f s)", name, newMean, newTime, oldMean, oldTime))
            report.append("   blocks: " + new.map(\.text).joined(separator: " | "))
            report.append("   page:   " + old.map(\.text).joined(separator: " | "))
            XCTAssertGreaterThanOrEqual(newMean, 0.9, "\(name): \(new.map(\.text))")
            XCTAssertGreaterThanOrEqual(newMean, oldMean - 0.001, name)
            for (item, score) in zip(items, newScores) where item.kind == "joined" {
                XCTAssertGreaterThanOrEqual(score, 0.9, "\(name): each joined balloon is read alone: \(item.text) in \(new.map(\.text))")
            }
            if name == "lang-mixed.png" {
                XCTAssertTrue(new.contains { $0.text == "どうしてここにいるの？" }, "the Japanese balloon is read by Manga OCR: \(new.map(\.text))")
                XCTAssertTrue(new.contains { $0.text == "ARE YOU REALLY OKAY?" }, "the English balloon stays one Latin line: \(new.map(\.text))")
            }
            XCTAssertTrue(new.allSatisfy { !($0.placement?.patches.isEmpty ?? true) }, "\(name): every block is typeset from the mask")
        }
        print(report.joined(separator: "\n"))
        try report.joined(separator: "\n").write(to: root.appending(path: "build/lang-ios.txt"), atomically: true, encoding: .utf8)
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
