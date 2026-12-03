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
            100, 100, 50, 50, 0.9, 0.3, 0.2,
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

    func testListingNeedsEveryPackageAndTheVocabulary() {
        func file(_ name: String) -> CensorModelFile { .init(name: name, path: "x/" + name, size: 10, sha256: String(repeating: "a", count: 64)) }
        let all = ["detector.mlpackage/Manifest.json", "ocr-encoder.mlpackage/Manifest.json", "ocr-decoder.mlpackage/Manifest.json", "vocab.txt"]
        let listing = ComicTextModelListing(id: "comic-text", version: 2, title: "t", credit: "c", source: "s", license: "l", files: all.map(file))
        XCTAssertTrue(listing.valid)
        // Version 1 had the older detector, which this app no longer reads.
        let older = ComicTextModelListing(id: "comic-text", version: 1, title: "t", credit: "c", source: "s", license: "l", files: all.map(file))
        XCTAssertFalse(older.valid)
        let missing = ComicTextModelListing(id: "comic-text", version: 2, title: "t", credit: "c", source: "s", license: "l", files: all.dropLast().map(file))
        XCTAssertFalse(missing.valid)
        let stray = ComicTextModelListing(id: "comic-text", version: 2, title: "t", credit: "c", source: "s", license: "l", files: (all + ["other.bin"]).map(file))
        XCTAssertFalse(stray.valid)
    }

    /// The list publish_comic_text.py signs opens with the app's key and offers a complete set.
    func testPublishedListOpensWithTheMarketKey() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "docs/ocr/model/dist/v1/models/comic-text.json")
        guard let data = try? Data(contentsOf: file) else { throw XCTSkip("the list is not built on this Mac") }
        let catalog = try ComicTextCatalog.open(data, key: AddonMarket.live.publicKey)
        XCTAssertEqual(catalog.models.map(\.id), ["comic-text"])
        XCTAssertEqual(catalog.models.first?.version, 2)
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
        let listing = ComicTextModelListing(id: "comic-text", version: 2, title: "t", credit: "c", source: "s", license: "l", files: [])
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
}
