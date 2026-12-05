import SwiftUI
import Translation
import NaturalLanguage

/// Apple Translation supplies the requested target. The overlay zooms and pans with the image.
@available(iOS 18.0, *)
struct TargetedTranslationCanvas: View {
    let image: UIImage
    let target: String
    /// The work's language tag, when known: text is read in it instead of detected.
    var source: String? = nil
    let retry: Int
    var working: () -> Void = {}
    let ready: () -> Void
    let failed: (String) -> Void
    private struct Pending {
        let regions: [ReaderTextRegion]
        let batch: ReaderTranslationBatch
        let crop: CGRect?
    }
    @State private var pending: Pending?
    @State private var translated: [ReaderTextRegion] = []
    @State private var viewport = ReaderTranslationCrop.fullPage
    @State private var configuration: TranslationSession.Configuration?

    var body: some View {
        TranslatedPageCanvas(image: image, regions: translated, viewport: { viewport = $0 })
            .task(id: retry) { await read() }
            .translationTask(configuration) { session in
                guard let request = pending else { return }
                do {
                    let responses = try await session.translations(from: request.batch.requests)
                    try Task.checkCancellation()
                    guard pending?.batch.id == request.batch.id else { return }
                    let matched = request.batch.match(responses)
                    guard !matched.isEmpty else { throw ContentError.invalidResponse }
                    let regions = matched.sorted { $0.key < $1.key }.map { request.regions[$0.key].replacingText($0.value) }
                    show(regions, in: request.crop)
                    ready()
                } catch {
                    if !Task.isCancelled, pending?.batch.id == request.batch.id { failed(error.localizedDescription) }
                }
            }
    }

    private func read() async {
        pending = nil
        working()
        do {
            let crop = retry == 0 ? nil : ReaderTranslationCrop.partialArea(viewport)
            let input: UIImage
            if let crop {
                guard let pixels = image.cgImage, let cropped = ReaderTranslationCrop.render(pixels, area: crop) else {
                    throw ContentError.unsupportedFormat
                }
                input = UIImage(cgImage: cropped)
            } else {
                input = image
            }
            let found = try await regions(in: input)
            guard !found.isEmpty else { failed(L10n.text("No text was found in this image.")); return }
            let batch = ReaderTranslationBatch(sources: found.map(\.text))
            let recognizer = NLLanguageRecognizer()
            recognizer.processString(batch.sources.joined(separator: "\n"))
            let detected = ReaderSourceLanguage.code(for: source) ?? recognizer.dominantLanguage.map(\.rawValue)
            if let detected, Locale.Language(identifier: detected).languageCode == Locale.Language(identifier: target).languageCode {
                show(found, in: crop)
                ready()
                return
            }
            pending = Pending(regions: found, batch: batch, crop: crop)
            if configuration == nil {
                configuration = .init(source: detected.map { Locale.Language(identifier: $0) },
                                      target: Locale.Language(identifier: target))
            } else {
                configuration?.invalidate()
            }
        } catch { if !Task.isCancelled { failed(error.localizedDescription) } }
    }

    /// Pages are read by the comic text models when they are downloaded: a Japanese work's with Manga OCR, other
    /// languages' and images of no known language block by block (ComicTextReader.Recognizer), long strips in tiles.
    /// Without them, or where the detector finds no lettering, by Vision. Standard translation never asks for them.
    private func regions(in input: UIImage) async throws -> [ReaderTextRegion] {
        let known = ReaderSourceLanguage.code(for: source)
        if let pixels = input.cgImage,
           let recognizer = ComicTextReader.installedRecognizer(forLanguage: known, languages: ReaderSourceLanguage.recognitionLanguages(for: source),
                                                                target: target) {
            do {
                let detection = try await ComicTextReader.shared.detection(pixels, light: ReaderTranslationEffort.isLight)
                let blocks = try await ComicTextReader.shared.read(pixels, recognizer: recognizer, detection: detection)
                try Task.checkCancellation()
                let rightToLeft = recognizer == .japanese || ["ja", "zh"].contains(known ?? ReaderBalloonGrouping.language(of: blocks.map(\.text).joined(separator: " ")) ?? "")
                if !blocks.isEmpty || recognizer == .japanese { return ComicTextReader.ordered(blocks, rightToLeft: rightToLeft) }
            } catch is CancellationError {
                throw CancellationError()
            } catch where recognizer != .japanese {
                // A model that cannot run leaves other languages to Vision.
            }
        }
        let lines = try await ReaderTextRecognizer.shared.recognize(input, languages: ReaderSourceLanguage.recognitionLanguages(for: source))
        try Task.checkCancellation()
        return ReaderBalloonGrouping.balloons(lines, language: known)
    }

    private func show(_ regions: [ReaderTextRegion], in crop: CGRect?) {
        if let crop {
            translated = ReaderTranslationCrop.replacing(translated, with: ReaderTranslationCrop.place(regions, readIn: crop), in: crop)
        } else {
            translated = regions
        }
    }
}

private struct TranslatedPageCanvas: UIViewRepresentable {
    let image: UIImage
    let regions: [ReaderTextRegion]
    let viewport: (CGRect) -> Void
    func makeUIView(context: Context) -> TranslatedPageView { TranslatedPageView() }
    func updateUIView(_ view: TranslatedPageView, context: Context) {
        view.setViewport(viewport)
        view.configure(image, regions: regions)
    }
}

final class TranslatedPageView: UIView {
    private let scroll = PageScrollView()
    private var image: UIImage?
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        addSubview(scroll)
        scroll.imageView.accessibilityIdentifier = "reader.translation.image"
        scroll.imageView.isAccessibilityElement = false
        scroll.imageView.accessibilityCustomActions = []
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layoutSubviews() { super.layoutSubviews(); scroll.frame = bounds }
    func setViewport(_ callback: @escaping (CGRect) -> Void) {
        scroll.viewport = { rect, _ in if !rect.isEmpty { callback(rect) } }
    }
    func configure(_ image: UIImage, regions: [ReaderTextRegion]) {
        if self.image !== image {
            self.image = image
            scroll.update(image: image)
        }
        scroll.setTranslation(regions)
    }
}

/// The size translated text starts at over a balloon. Vertical balloons are sized by column width,
/// since horizontal translated text runs across them; labels then shrink to fit.
enum ReaderTranslationLabel {
    /// `largest` replaces the usual 25-point ceiling when the original lettering's size is known.
    static func fitted(_ text: String, in frame: CGRect, largest: CGFloat? = nil) -> (font: UIFont, text: String) {
        var lower: CGFloat = 3
        var upper = max(lower, min(largest ?? 25, frame.height * 0.77))
        let width = max(1, frame.width)
        let constraints = CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        let keepsWords = text.unicodeScalars.contains { (0xAC00...0xD7AF).contains($0.value) }
        let words = keepsWords ? text.split(whereSeparator: \.isWhitespace).map(String.init) : []

        func fit(at size: CGFloat) -> (UIFont, String)? {
            let font = UIFont.systemFont(ofSize: size, weight: .medium)
            let attributes: [NSAttributedString.Key: Any] = [.font: font]
            let laidOut: String
            if !words.isEmpty {
                var lines: [String] = []
                var current = ""
                for word in words {
                    let combined = current.isEmpty ? word : current + " " + word
                    if ceil((combined as NSString).size(withAttributes: attributes).width) <= width {
                        current = combined
                    } else {
                        guard !current.isEmpty, ceil((word as NSString).size(withAttributes: attributes).width) <= width else { return nil }
                        lines.append(current)
                        current = word
                    }
                }
                lines.append(current)
                laidOut = lines.joined(separator: "\n")
            } else {
                laidOut = text
            }
            let measured = (laidOut as NSString).boundingRect(with: constraints, options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                             attributes: attributes, context: nil)
            return ceil(measured.height) <= frame.height && ceil(measured.width) <= frame.width ? (font, laidOut) : nil
        }

        var best = fit(at: lower)
        for _ in 0..<8 {
            let size = (lower + upper) / 2
            if let fitted = fit(at: size) { lower = size; best = fitted }
            else { upper = size }
        }
        return best ?? (.systemFont(ofSize: 3, weight: .medium), text)
    }

    static func fontSize(for region: ReaderTextRegion, in frame: CGRect) -> CGFloat {
        let basis = (region.vertical ? frame.width * 0.6 : frame.height * 0.78) / CGFloat(max(1, region.lines))
        return max(8, min(22, basis))
    }
}
