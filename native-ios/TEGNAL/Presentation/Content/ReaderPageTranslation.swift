import SwiftUI
import NaturalLanguage
import Translation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Hand-lettered balloons come back from text recognition one line at a time. Lines of one
/// language that follow each other closely and overlap along the line are one balloon: they are
/// translated as one sentence under one label. Balloons side by side do not overlap that way.
enum ReaderBalloonGrouping {
    /// Japanese and Chinese balloons often read in vertical columns.
    static func isColumn(_ region: ReaderTextRegion, language: String?) -> Bool {
        if region.recognizedVertical == true { return true }
        return ["ja", "zh"].contains(language ?? "") && region.bounds.height > region.bounds.width * 1.6
    }

    /// `language` is the work's own, when known. Otherwise each line's language is guessed from its text.
    static func balloons(_ lines: [ReaderTextRegion], language known: String? = nil, tight: Bool = false) -> [ReaderTextRegion] {
        guard lines.count > 1 else {
            return lines.map { region(from: [$0], language: known ?? language(of: $0.text), vertical: isColumn($0, language: known ?? language(of: $0.text))) }
        }
        let languages = lines.map { known ?? language(of: $0.text) }
        let columns = lines.indices.map { isColumn(lines[$0], language: languages[$0]) }
        func unit(_ index: Int) -> CGFloat { columns[index] ? lines[index].bounds.width : lines[index].bounds.height }
        var parent = Array(lines.indices)
        func root(_ index: Int) -> Int {
            var current = index
            while parent[current] != current { current = parent[current] }
            return current
        }
        for i in lines.indices {
            for j in lines.indices where j > i {
                guard languages[i] == languages[j], columns[i] == columns[j] else { continue }
                let a = lines[i].bounds, b = lines[j].bounds
                let size = max(unit(i), unit(j))
                // Lines of one balloon share a size.
                guard min(unit(i), unit(j)) * 2.2 >= size else { continue }
                let gapLimit = tight ? 0.45 : 0.6
                let joins: Bool
                if columns[i] {
                    let gap = max(a.minX, b.minX) - min(a.maxX, b.maxX)
                    let shared = min(a.maxY, b.maxY) - max(a.minY, b.minY)
                    joins = gap <= size * gapLimit && shared >= min(a.height, b.height) * 0.5
                } else {
                    let gap = max(a.minY, b.minY) - min(a.maxY, b.maxY)
                    let shared = min(a.maxX, b.maxX) - max(a.minX, b.minX)
                    joins = gap <= size * gapLimit && shared >= min(a.width, b.width) * 0.5
                }
                if joins { parent[root(j)] = root(i) }
            }
        }
        let groups = Dictionary(grouping: lines.indices, by: root)
        return groups.keys.sorted().compactMap { key in
            guard let members = groups[key] else { return nil }
            let vertical = columns[members[0]]
            // Vision's origin is at the bottom left: columns read right to left, lines top to bottom.
            let ordered = members.map { lines[$0] }.sorted { vertical ? $0.bounds.maxX > $1.bounds.maxX : $0.bounds.maxY > $1.bounds.maxY }
            return region(from: ordered, language: languages[members[0]], vertical: vertical)
        }
    }

    private static func region(from lines: [ReaderTextRegion], language: String?, vertical: Bool = false) -> ReaderTextRegion {
        let separator = ["ja", "zh"].contains(language ?? "") ? "" : " "
        let bounds = lines.dropFirst().reduce(lines[0].bounds) { $0.union($1.bounds) }
        return ReaderTextRegion(text: lines.map(\.text).joined(separator: separator), bounds: bounds, lines: lines.count, vertical: vertical)
    }

    static func language(of text: String) -> String? {
        let hasKana = text.unicodeScalars.contains { (0x3041...0x3096).contains($0.value) || (0x30A1...0x30FA).contains($0.value) }
        let hasHangul = text.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) }
        if hasKana != hasHangul { return hasKana ? "ja" : "ko" }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        return recognizer.dominantLanguage.map { Locale.Language(identifier: $0.rawValue).languageCode?.identifier ?? $0.rawValue }
    }
}

#if canImport(FoundationModels)
/// The on-device language model translates a whole page at once, so speakers keep their voice
/// and a sentence split across balloons reads as one. Nothing leaves the device.
@available(iOS 26.0, *)
enum ReaderModelTranslator {
    static func translatePage(_ lines: [String], target: String, instructions: String, glossary: String?) async throws -> ReaderImprovedTranslation {
        let model = SystemLanguageModel(guardrails: .permissiveContentTransformations)
        guard model.isAvailable else { throw ReaderModelTranslationError.unavailable }
        guard model.supportsLocale(Locale(identifier: target)) else { throw ReaderModelTranslationError.unsupportedLanguage }
        let session = LanguageModelSession(model: model, instructions: instructions)
        let numbered = lines.enumerated().map {
            "\($0.offset + 1). \($0.element.split(whereSeparator: \.isNewline).joined(separator: " "))"
        }.joined(separator: "\n")
        let prompt = [glossary, "OCR input:\n" + numbered].compactMap { $0 }.joined(separator: "\n\n")
        let response = try await session.respond(to: prompt, options: GenerationOptions(temperature: 0.2))
        return parse(response.content)
    }

    /// IDs keep partial replies on the right balloon. Duplicate IDs are rejected by validation.
    static func parse(_ reply: String) -> ReaderImprovedTranslation {
        var entries: [(id: Int, text: String)] = []
        var terms: [ReaderTranslationTerm] = []
        for line in reply.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("TERM:") {
                guard terms.count < 5, let arrow = trimmed.firstIndex(of: "→") else { continue }
                let source = trimmed.dropFirst("TERM:".count).prefix(upTo: arrow).trimmingCharacters(in: .whitespaces)
                let translation = trimmed[trimmed.index(after: arrow)...].trimmingCharacters(in: .whitespaces)
                if !source.isEmpty, !translation.isEmpty { terms.append(.init(source: source, translation: translation)) }
                continue
            }
            let entry = trimmed.hasPrefix("**") ? String(trimmed.dropFirst(2)) : trimmed
            guard let suffix = entry.firstIndex(where: { ".)．）：:".contains($0) }),
                  let id = Int(entry[..<suffix]), id > 0 else { continue }
            var text = entry[entry.index(after: suffix)...].trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("**") { text = String(text.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
            entries.append((id, text))
        }
        return ReaderImprovedTranslation(entries: entries, terms: terms)
    }
}
#endif

/// Each request binds an engine reply to both the current batch and the original balloon text.
@available(iOS 18.0, *)
struct ReaderTranslationBatch {
    let id = UUID()
    let sources: [String]

    var requests: [TranslationSession.Request] {
        sources.enumerated().map { .init(sourceText: $0.element, clientIdentifier: "\(id.uuidString):\($0.offset)") }
    }

    func match(_ responses: [TranslationSession.Response]) -> [Int: String] {
        let prefix = id.uuidString + ":"
        var matched: [Int: String] = [:]
        for response in responses {
            guard let key = response.clientIdentifier, key.hasPrefix(prefix),
                  let index = Int(key.dropFirst(prefix.count)), sources.indices.contains(index),
                  sources[index] == response.sourceText else { continue }
            matched[index] = response.targetText
        }
        return matched
    }
}

enum ReaderModelTranslationError: LocalizedError, Equatable {
    case unavailable, unsupportedLanguage, blocked, contextLimit, busy, timedOut, invalidResult

    init(_ error: Error) {
        if let failure = error as? Self { self = failure; return }
        #if canImport(FoundationModels)
        if #available(iOS 27.0, *), let failure = error as? LanguageModelError {
            switch failure {
            case .guardrailViolation, .refusal: self = .blocked
            case .unsupportedLanguageOrLocale: self = .unsupportedLanguage
            case .contextSizeExceeded: self = .contextLimit
            case .rateLimited: self = .busy
            case .timeout: self = .timedOut
            default: self = .invalidResult
            }
        } else if #available(iOS 26.0, *), let failure = error as? LanguageModelSession.GenerationError {
            switch failure {
            case .guardrailViolation, .refusal: self = .blocked
            case .unsupportedLanguageOrLocale: self = .unsupportedLanguage
            case .exceededContextWindowSize: self = .contextLimit
            case .rateLimited, .concurrentRequests: self = .busy
            default: self = .invalidResult
            }
        } else {
            self = .invalidResult
        }
        #else
        self = .invalidResult
        #endif
    }

    var errorDescription: String? {
        switch self {
        case .unavailable: L10n.text("Apple Intelligence isn’t available right now. Try again in a moment.")
        case .unsupportedLanguage: L10n.text("Apple Intelligence doesn’t support this translation language.")
        case .blocked: L10n.text("Apple Intelligence declined to translate this page.")
        case .contextLimit: L10n.text("This page has too much text for Apple Intelligence to translate at once.")
        case .busy: L10n.text("Apple Intelligence is busy. Tap Retry Translation in a moment.")
        case .timedOut: L10n.text("Apple Intelligence stopped waiting for a response. Tap Retry Translation to try again.")
        case .invalidResult: L10n.text("Apple Intelligence couldn’t translate this page. Tap Retry Translation to try again.")
        }
    }
}

/// How AI translation's balloons look, set in each mode's viewer settings: the background
/// behind the translated text and how see-through it is. The text takes whichever of black or
/// white reads on that background.
struct ReaderTranslationStyle: Equatable, Sendable {
    enum Background: String, CaseIterable, Identifiable, Sendable {
        case white, black, yellow
        var id: String { rawValue }
        var title: String {
            switch self {
            case .white: L10n.text("White")
            case .black: L10n.text("Black")
            case .yellow: L10n.text("Yellow")
            }
        }
        /// Red, green and blue from 0 to 255.
        var rgb: (Int, Int, Int) {
            switch self {
            case .white: (255, 255, 255)
            case .black: (28, 28, 30)
            case .yellow: (255, 236, 153)
            }
        }
    }
    static let backgroundKey = "reader.translationBackground"
    static let opacityKey = "reader.translationOpacity"
    static let opacityRange: ClosedRange<Double> = 0.3...1

    var background: Background = .white
    var opacity: Double = 1

    init(background: Background = .white, opacity: Double = 1) {
        self.background = background
        self.opacity = min(Self.opacityRange.upperBound, max(Self.opacityRange.lowerBound, opacity))
    }
    init(background: String, opacity: Double) {
        self.init(background: Background(rawValue: background) ?? .white, opacity: opacity)
    }
    static func stored(booru: Bool) -> Self {
        let defaults = booru ? ReaderPreferences.booruDefaults : ReaderPreferences.defaults
        return Self(background: defaults.string(forKey: backgroundKey) ?? Background.white.rawValue,
                    opacity: defaults.object(forKey: opacityKey) as? Double ?? 1)
    }

    var fill: UIColor {
        let (r, g, b) = background.rgb
        return UIColor(red: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: opacity)
    }
    var textColor: UIColor { background == .black ? .white : .black }
    /// The same colors for a web page.
    var cssFill: String { let (r, g, b) = background.rgb; return "rgba(\(r),\(g),\(b),\(opacity))" }
    var cssText: String { background == .black ? "#fff" : "#000" }
}

/// One image to translate: where it sits in the reading order, the key its balloons are kept
/// under, and how its pixels are read.
struct ReaderTranslationJob {
    let index: Int
    let key: String
    var crop: CGRect? = nil
    var loadDetail: (@MainActor () async throws -> UIImage)? = nil
    let load: @MainActor () async throws -> UIImage
}

@MainActor @Observable final class ReaderTranslationSession {
    private var activation = UUID()
    private var completed: Set<String> = []
    private var names: [Int: [ReaderTranslationTerm]] = [:]
    private var readsRightToLeft = false
    private var workID: Int64?
    private var visibleKeys: Set<String> = []
    private var partialCounts: [String: (translated: Int, total: Int)] = [:]
    private var failures: [String: String] = [:]
    private var requestedRetry: String?

    private let model: @MainActor ([String], String, [ReaderTranslationTerm]) async throws -> ReaderImprovedTranslation?

    init(model: (@MainActor ([String], String, [ReaderTranslationTerm]) async throws -> ReaderImprovedTranslation?)? = nil) {
        self.model = model ?? { sources, target, terms in
            #if canImport(FoundationModels)
            if #available(iOS 26.0, *) { return try await ReaderImprovedModelTranslator.translate(sources, target: target, terms: terms) }
            #endif
            return nil
        }
    }

    private(set) var isOn = false
    /// How balloons look; the viewer keeps it in step with its settings.
    var style = ReaderTranslationStyle()
    private(set) var pages: [String: [ReaderTextRegion]] = [:]
    private(set) var working: Set<String> = []
    /// The last failure worth telling the reader about.
    var message: String?
    private var target = "en"
    private var queue: [ReaderTranslationJob] = []
    /// The work's language tag: text is read in it rather than detected, and its balloons grouped by it.
    private var source: String?
    private var worker: Task<Void, Never>?
    private var continues = true

    /// AI translation uses the on-device language model.
    static var isSupported: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) { return true }
        #endif
        return false
    }

    func balloons(for hash: String) -> [ReaderTextRegion]? { isOn ? pages[hash] : nil }
    func isWorking(on hash: String) -> Bool { isOn && working.contains(hash) }

    /// `booru` reads into the image viewer's language rather than the comics reader's.
    func toggle(booru: Bool = false) {
        if isOn { stop() } else {
            isOn = true; message = nil
            let nextTarget = ReaderTranslationLanguage.resolved(ReaderTranslationLanguage.preference(booru: booru))
            if target != nextTarget { clearResults() }
            target = nextTarget
        }
    }

    func stop() {
        isOn = false
        cancelWorker()
        queue.removeAll()
        visibleKeys.removeAll()
        requestedRetry = nil
    }

    private func cancelWorker() {
        worker?.cancel(); worker = nil
        activation = UUID()
        working.removeAll()
    }

    private func clearResults() {
        pages.removeAll(); completed.removeAll(); names.removeAll()
        partialCounts.removeAll(); failures.removeAll()
    }

    /// Translates the visible spreads and optionally the next page in continuous reading.
    func follow(gallery: NativeGallery, index: Int, count: Int, images: PageImageStore, rightToLeft: Bool = false,
                retryCurrent: Bool = false, visibleSpreads: [Int] = [], prepareNext: Bool = false, retryArea: CGRect? = nil) {
        if let workID, workID != gallery.id {
            cancelWorker()
            clearResults()
            requestedRetry = nil
        }
        workID = gallery.id
        guard gallery.pages.indices.contains(index) else { return }
        let spreads = visibleSpreads.filter { gallery.pages.indices.contains($0) && $0 % count == 0 }
        let ordered = spreads.contains(where: { abs($0 - index) <= count }) ? spreads : [index]
        let primary = retryCurrent || ordered.contains(index) ? [index] : []
        let visible = primary + ordered.filter { !primary.contains($0) }
        func pageIndices(_ spread: Int) -> Range<Int> {
            spread..<min(gallery.pages.count, spread + count)
        }
        let visiblePages = visible.flatMap(pageIndices)
        let next = (visiblePages.max() ?? index) + 1
        let wanted = visiblePages + (prepareNext && gallery.pages.indices.contains(next) ? [next] : [])
        follow(wanted.map { position in
            let page = gallery.pages[position], id = gallery.id
            if retryCurrent, position == index, let area = ReaderTranslationCrop.partialArea(retryArea) {
                return ReaderTranslationJob(index: position, key: page.hash, crop: area) {
                    try await images.translationCrop(page, galleryID: id, rect: area)
                }
            }
            return ReaderTranslationJob(index: position, key: page.hash, loadDetail: {
                try await images.translationCrop(page, galleryID: id, rect: ReaderTranslationCrop.fullPage)
            }) { try await images.load(page, galleryID: id) }
        }, language: gallery.language, rightToLeft: rightToLeft, retryCurrent: retryCurrent,
           visibleCount: visiblePages.count, prepareNext: prepareNext)
    }

    /// Translates these images in order, the one on screen first. `language` is the work's
    /// language tag. `continues` lets a work reuse its verified name and address glossary.
    func follow(_ jobs: [ReaderTranslationJob], language: String?, continues: Bool = true, rightToLeft: Bool = false,
                retryCurrent: Bool = false, visibleCount: Int = 1, prepareNext: Bool = false) {
        guard isOn else { return }
        let wanted = jobs.prefix(visibleCount + (prepareNext ? 1 : 0))
        let visible = wanted.prefix(visibleCount).map(\.key)
        let entering = visible.filter { !visibleKeys.contains($0) }
        visibleKeys = Set(visible)
        let retry = retryCurrent ? jobs.first : nil
        let visibleWaiting = !working.isEmpty && working.isDisjoint(with: visibleKeys)
            && visible.contains { !completed.contains($0) }
        if retry != nil || visibleWaiting || !working.isSubset(of: Set(wanted.map(\.key))) { cancelWorker() }
        if let current = retry {
            requestedRetry = current.key
            completed.remove(current.key)
            if current.crop == nil { pages.removeValue(forKey: current.key) }
            partialCounts.removeValue(forKey: current.key)
            failures.removeValue(forKey: current.key)
            names.removeValue(forKey: current.index)
            message = nil
        }
        if message == nil { message = entering.lazy.compactMap { self.failures[$0] ?? self.partialMessage(for: $0) }.first }
        source = language
        self.continues = continues
        readsRightToLeft = rightToLeft || ReaderSourceLanguage.writesVertically(language)
        queue = wanted.filter { !completed.contains($0.key) }
        if worker == nil {
            let activation = self.activation
            worker = Task { await run(activation: activation) }
        }
    }

    private func run(activation: UUID) async {
        while isOn, self.activation == activation, !Task.isCancelled, !queue.isEmpty {
            let job = queue.removeFirst()
            guard !completed.contains(job.key) else { continue }
            let manual = requestedRetry == job.key
            if manual { requestedRetry = nil }
            working.insert(job.key)
            do {
                let (balloons, sourceCount) = try await translate(job)
                try Task.checkCancellation()
                if isOn, self.activation == activation {
                    completed.insert(job.key)
                    if let crop = job.crop {
                        pages[job.key] = ReaderTranslationCrop.replacing(pages[job.key] ?? [], with: balloons, in: crop)
                    } else {
                        pages[job.key] = balloons
                    }
                    partialCounts[job.key] = balloons.count < sourceCount ? (balloons.count, sourceCount) : nil
                    if visibleKeys.contains(job.key), message == nil {
                        message = partialMessage(for: job.key)
                        if manual, balloons.isEmpty {
                            message = L10n.text("No text to translate was found in this area.")
                        }
                    }
                }
            } catch is CancellationError {
            } catch {
                if isOn, self.activation == activation {
                    let failure = (error as? ReaderModelTranslationError)?.localizedDescription ?? ContentError.message(error)
                    completed.insert(job.key)
                    failures[job.key] = failure
                    if visibleKeys.contains(job.key), message == nil { message = failure }
                }
            }
            if self.activation == activation { working.remove(job.key) }
        }
        if self.activation == activation { worker = nil }
    }

    private func partialMessage(for key: String) -> String? {
        guard let count = partialCounts[key] else { return nil }
        return L10n.text("Apple Intelligence translated %@ of %@ text areas. Tap Retry Translation to try again.",
                         String(count.translated), String(count.total))
    }

    private func translate(_ job: ReaderTranslationJob) async throws -> (balloons: [ReaderTextRegion], sourceCount: Int) {
        let language = source, target = target, rightToLeft = readsRightToLeft
        let image = try await job.load()
        try Task.checkCancellation()
        guard let pixels = image.cgImage else { throw ContentError.unsupportedFormat }
        let foreign = try await Self.foreignBalloons(in: pixels, detail: job.loadDetail, language: language, target: target, rightToLeft: rightToLeft)
        guard !foreign.isEmpty else { return ([], 0) }
        let effects = await ImprovedReaderOCR.effectsToLeaveOriginal(foreign, in: pixels)
        guard effects.count < foreign.count else { return ([], 0) }
        let texts = try await translate(foreign.map(\.text), index: job.index, target: target)
        let visible = texts.indices.filter { !texts[$0].isEmpty && !effects.contains($0) }
        let balloons = visible.compactMap { index in
            let region = foreign[index], text = texts[index]
            return region.text == text ? nil : region.replacingText(text)
        }
        let sourceCount = visible.count
        guard !balloons.isEmpty || sourceCount == 0 else { throw ReaderModelTranslationError.invalidResult }
        return (job.crop.map { ReaderTranslationCrop.place(balloons, readIn: $0) } ?? balloons, sourceCount)
    }

    /// The balloons of an image that are not yet in the target language.
    private nonisolated static func foreignBalloons(in pixels: CGImage, detail: (@MainActor () async throws -> UIImage)?,
                                                   language: String?, target: String, rightToLeft: Bool) async throws -> [ReaderTextRegion] {
        guard #available(iOS 18.0, *) else { throw ContentError.unsupportedFormat }
        let languages = ReaderSourceLanguage.recognitionLanguages(for: language)
        let sourceCode = ReaderSourceLanguage.code(for: language)
        let targetCode = Locale.Language(identifier: target).languageCode?.identifier ?? target
        func read(languages: [String]?, sourceHint: String?) async throws -> [ReaderTextRegion] {
            let read = try await ImprovedReaderOCR.recognize(pixels, languages: languages, loadDetail: detail)
            try Task.checkCancellation()
            let detected = ReaderBalloonGrouping.language(of: read.refined.map(\.text).joined(separator: " "))
            let source = detected ?? sourceHint
            let ordered = ImprovedReaderOCR.balloons(read.refined, original: read.original, language: source, sourceHint: sourceHint,
                rightToLeft: rightToLeft || ["ja", "zh"].contains(source ?? ""), image: pixels)
            return ordered.filter { region in
                region.text.contains(where: \.isLetter)
                    && (ReaderBalloonGrouping.language(of: region.text) ?? sourceHint) != targetCode
            }
        }

        // A work's language is a hint. A translated edition can still contain original pages.
        if let languages, sourceCode != targetCode {
            let regions = try await read(languages: languages, sourceHint: sourceCode)
            if !regions.isEmpty { return regions }
        }
        return try await read(languages: nil, sourceHint: nil)
    }

    /// Awaits the on-device model. Cancelling the page task also cancels the model request.
    private func translate(_ sources: [String], index: Int, target: String) async throws -> [String] {
        do {
            try Task.checkCancellation()
            let result = try await translatePage(sources, target: target, index: index)
            try Task.checkCancellation()
            guard let result else { throw ReaderModelTranslationError.invalidResult }
            return result
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            throw ReaderModelTranslationError(error)
        }
    }

    private func translatePage(_ sources: [String], target: String, index: Int) async throws -> [String]? {
        var seen: Set<String> = []
        let terms = names.keys.filter { $0 < index }.sorted(by: >)
            .flatMap { names[$0] ?? [] }.filter { seen.insert($0.source).inserted }
        let glossary = Array(terms.lazy.filter { term in sources.contains { $0.contains(term.source) } }.prefix(6))
        let page = try await model(sources, target, glossary)
        try Task.checkCancellation()
        guard let page else { return nil }
        let accepted = page.accepted(for: sources, target: target)
        guard !accepted.isEmpty else { return nil }
        if continues { names[index] = page.verifiedTerms(sources: sources, translations: accepted) }
        return sources.indices.map { accepted[$0] ?? sources[$0] }
    }
}

/// What translation is doing in the reader: the on-device AI over every page as it turns, Apple's
/// standard translation of the page on screen, or nothing.
enum ReaderTranslationMode: String, CaseIterable, Identifiable {
    case ai, standard, off
    var id: String { rawValue }
    var title: String {
        switch self {
        case .ai: L10n.text("AI")
        case .standard: L10n.text("Standard")
        case .off: L10n.text("Off")
        }
    }
    /// Apple Intelligence requires iOS 26 or later.
    @MainActor static var available: [ReaderTranslationMode] { ReaderTranslationSession.isSupported ? allCases : [.standard, .off] }
}

/// Shown under the page while translating, so switching between AI and standard translation, or
/// turning it off, takes one tap. It sits on the same row as Live Text's own buttons, between them.
struct ReaderTranslationModeBar: View {
    static let bottomInset: CGFloat = 44
    let mode: ReaderTranslationMode
    let select: (ReaderTranslationMode) -> Void
    var body: some View {
        Picker(L10n.text("Translation"), selection: Binding(get: { mode }, set: { select($0) })) {
            ForEach(ReaderTranslationMode.available) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden()
        .controlSize(.small)
        .frame(maxWidth: ReaderTranslationSession.isSupported ? 258 : 196)
        .accessibilityIdentifier("reader.translation.mode")
        .padding(.horizontal, 8)
        .environment(\.colorScheme, .dark)
    }
}

struct ReaderTranslationRetry: View {
    let working: Bool
    let retry: () -> Void

    var body: some View {
        Button(action: retry) {
            Label {
                Text(L10n.text("Retry Translation"))
            } icon: {
                if working {
                    ProgressView().controlSize(.mini).tint(.white)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.black.opacity(0.75), in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(working)
        .accessibilityIdentifier("reader.translation.retry")
    }
}

/// Opens this work in the preferred language from the viewer: a clear glass bar along the
/// bottom that the X closes until the viewer is opened again.
struct ReaderVersionBanner: View {
    let version: GalleryVersion
    let open: () -> Void
    let close: () -> Void
    var body: some View {
        HStack(spacing: 0) {
            Button(action: open) {
                HStack(spacing: 8) {
                    Image(systemName: "globe").font(.system(size: 15, weight: .semibold))
                    Text(L10n.text("View in %@", version.displayName)).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Spacer(minLength: 4)
                }
                .padding(.leading, 18).frame(height: 48).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityIdentifier("reader.versionBanner")
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 13, weight: .bold))
                    .frame(width: 48, height: 48).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel(L10n.text("Close")).accessibilityIdentifier("reader.versionBanner.close")
        }
        .foregroundStyle(.white)
        .modifier(GlassCapsuleModifier())
        .environment(\.colorScheme, .dark)
    }
}
