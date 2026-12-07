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

/// The standard translation has no language pack for the work's language on this device.
struct ReaderStandardTranslationError: LocalizedError {
    let source: String?
    var errorDescription: String? {
        let name = source.flatMap { Locale.current.localizedString(forLanguageCode: $0) }
        return name.map { L10n.text("To translate this work, download %@ in Settings > Apps > Translate.", $0) }
            ?? L10n.text("To translate this work, download its language in Settings > Apps > Translate.")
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
    static let effectsKey = "reader.translationKeepsEffects"
    static func keepsEffects(booru: Bool) -> Bool {
        (booru ? ReaderPreferences.booruDefaults : ReaderPreferences.defaults).object(forKey: effectsKey) as? Bool ?? true
    }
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

/// Translated pages outlive one reader: reopening a work, or turning AI translation off and on,
/// shows them again without running text recognition and the language model a second time.
@MainActor final class ReaderTranslationCache {
    static let shared = ReaderTranslationCache()
    private let limit: Int
    private var entries: [String: [ReaderTextRegion]] = [:]
    private var order: [String] = []

    init(limit: Int = 240) { self.limit = limit }

    func value(_ key: String) -> [ReaderTextRegion]? { entries[key] }

    func store(_ value: [ReaderTextRegion], for key: String) {
        if entries.updateValue(value, forKey: key) != nil { order.removeAll { $0 == key } }
        order.append(key)
        while order.count > limit { entries.removeValue(forKey: order.removeFirst()) }
    }

    func remove(_ key: String) {
        entries.removeValue(forKey: key)
        order.removeAll { $0 == key }
    }
}

/// How hard translation may work right now. A hot or low-power phone translates only the pages
/// on screen and reads each page once, without the closer second readings.
enum ReaderTranslationEffort {
    @MainActor static var isLight: Bool {
        let info = ProcessInfo.processInfo
        return info.isLowPowerModeEnabled || info.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
    }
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
    private var failures: [String: String] = [:]
    private var requestedRetry: String?
    /// The page the worker is on, so a small scroll or zoom does not throw its work away.
    private var inFlight: ReaderTranslationJob?

    private let model: @MainActor ([String], String, [ReaderTranslationTerm]) async throws -> ReaderImprovedTranslation?
    private let cache: ReaderTranslationCache
    /// AI translation goes through the chat server's Claude translation (cloud-translation.md); the on-device model only
    /// stands in when that cannot translate the page. A test model replaces both.
    private let cloudService: CloudTranslator?
    /// The service while it translates: with Claude AI Translation switched off (Settings → Language & Translation) and no
    /// own key, there is none and the device translates, read each page so the switch counts at once.
    private var cloud: CloudTranslator? { cloudService.flatMap { $0.isAvailable ? $0 : nil } }
    /// Claude AI Translation is switched off in the app (not a test without a server): the device's chain stands in.
    private var switchedOff: Bool { cloudService != nil && cloud == nil }
    /// The work's tags: the server keeps some works away from the model.
    private var tags: [String] = []
    /// Each translated page's lines and translations, so the next page keeps names and tone.
    private var history: [Int: [(source: String, translation: String)]] = [:]
    /// Pages read ahead of the screen with Claude translation (the on-device model reads one spread ahead).
    static let cloudPagesAhead = 3
    /// The server keeps this work from Claude (a blocked tag): later pages skip it and Apple Intelligence, which declines
    /// such pages, and go straight to the standard translation.
    private var blockedWork = false
    /// Fallback steps the reader was already told about in this work (a toast each, once).
    private var toldSteps: Set<String> = []
    /// Each page's shared translation id (by index while translating, then by image key): the reader reports a page by it.
    private var idsByIndex: [Int: String] = [:]
    private(set) var reportIDs: [String: String] = [:]
    /// Whether a page's shared translation can be reported: it has one, and pages still go to the server.
    func canReport(_ hash: String) -> Bool { reportIDs[hash] != nil && cloud?.usesServer == true }
    /// Pages this reader already reported, by image key.
    private(set) var reported: Set<String> = []

    /// Where translated pages are counted on the Usage page.
    private let usageArea: UsageArea

    init(model: (@MainActor ([String], String, [ReaderTranslationTerm]) async throws -> ReaderImprovedTranslation?)? = nil,
         cloud: CloudTranslator? = nil, area: UsageArea = .comics) {
        usageArea = area
        // A test model's results stay out of the shared cache.
        cache = model == nil ? .shared : ReaderTranslationCache()
        self.cloudService = model == nil ? (cloud ?? (CloudTranslator.isTesting ? nil : .shared)) : cloud
        #if DEBUG
        // A showcase scene answers with the lines prepared for its work (Showcase.swift).
        if model == nil, let showcase = Showcase.translator {
            self.model = showcase
            return
        }
        // `--translation-skeleton-test`: a translator that takes its time, to watch a page arrive step by step.
        if model == nil, ProcessInfo.processInfo.arguments.contains("--translation-skeleton-test") {
            self.model = { sources, _, _ in
                try await Task.sleep(for: .seconds(2.5))
                return ReaderImprovedTranslation(entries: sources.enumerated().map { (id: $0.offset + 1, text: ["안녕, 오늘 날씨 정말 좋다!", "같이 공원에 가자.", "응, 좋아!", "내일도 즐거운 하루가 되길."][$0.offset % 4]) }, terms: [])
            }
            return
        }
        #endif
        self.model = model ?? Self.deviceModel
    }

    private static let deviceModel: @MainActor ([String], String, [ReaderTranslationTerm]) async throws -> ReaderImprovedTranslation? = { sources, target, terms in
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) { return try await ReaderImprovedModelTranslator.translate(sources, target: target, terms: terms) }
        #endif
        return nil
    }

    private(set) var isOn = false
    /// How balloons look; the viewer keeps it in step with its settings.
    var style = ReaderTranslationStyle()
    private(set) var pages: [String: [ReaderTextRegion]] = [:]
    private(set) var working: Set<String> = []
    /// The last failure worth telling the reader about.
    var message: String?
    private var target = "en"
    /// Sound effects stay as drawn instead of being translated (the viewer setting, on by default).
    private var keepsEffects = true
    private var queue: [ReaderTranslationJob] = []
    /// The work's language tag: text is read in it rather than detected, and its balloons grouped by it.
    private var source: String?
    private var worker: Task<Void, Never>?
    private var continues = true

    /// AI translation runs on the chat server (with the on-device model standing in on iOS 26), and reads pages with
    /// iOS 18's text recognition.
    static var isSupported: Bool {
        if #available(iOS 18.0, *) { return true }
        return false
    }

    func balloons(for hash: String) -> [ReaderTextRegion]? { isOn ? pages[hash] : nil }
    /// A page's translation on its way, step by step (ReaderTranslationSkeleton.swift); nil once it came or failed.
    func progress(for hash: String) -> ReaderTranslationProgress? { isOn ? progress[hash] : nil }

    /// Each page's steps so far, on screen or not; `progress` holds only the pages on screen, so pages read ahead
    /// cost no redrawing while the reader looks at another page, and show where they are the moment they turn up.
    private var allProgress: [String: ReaderTranslationProgress] = [:]
    private(set) var progress: [String: ReaderTranslationProgress] = [:]

    private func setProgress(_ value: ReaderTranslationProgress?, for key: String) {
        guard allProgress[key] != value else { return }
        allProgress[key] = value
        publishProgress()
    }

    private func publishProgress() {
        let shown = allProgress.filter { visibleKeys.contains($0.key) }
        if shown != progress { progress = shown }
    }

    /// One step of a page's reading (sent from the reading as it goes): shown unless the page is done or given up.
    private func advance(_ key: String, _ step: ReaderTranslationStep, crop: CGRect?, activation: UUID) {
        guard isOn, self.activation == activation, working.contains(key) else { return }
        var value = allProgress[key] ?? ReaderTranslationProgress(rightToLeft: readsRightToLeft)
        guard !value.translating else { return }
        switch step {
        case .blocks(let rects):
            let regions = rects.map { ReaderTextRegion(text: "", bounds: $0) }
            let placed = crop.map { ReaderTranslationCrop.place(regions, readIn: $0) } ?? regions
            value.blocks = ComicTextReader.ordered(placed, rightToLeft: readsRightToLeft).map(\.bounds)
        case .read(let regions):
            value.read += crop.map { ReaderTranslationCrop.place(regions, readIn: $0) } ?? regions
        }
        setProgress(value, for: key)
    }

    /// The step reporter for a page: hops to the main actor, where `advance` drops anything late.
    private func reporter(for job: ReaderTranslationJob) -> @Sendable (ReaderTranslationStep) -> Void {
        let key = job.key, crop = job.crop, activation = self.activation
        return { [weak self] step in
            Task { @MainActor in self?.advance(key, step, crop: crop, activation: activation) }
        }
    }
    func isWorking(on hash: String) -> Bool { isOn && working.contains(hash) }

    /// Whether a page already has a translation on it: it is not translated again, only reported.
    func hasTranslation(_ hash: String) -> Bool { isOn && !(pages[hash]?.isEmpty ?? true) }

    /// `booru` reads into the image viewer's language rather than the comics reader's.
    func toggle(booru: Bool = false) {
        if isOn { stop() } else {
            isOn = true; message = nil
            let nextTarget = ReaderTranslationLanguage.resolved(ReaderTranslationLanguage.preference(booru: booru))
            let nextEffects = ReaderTranslationStyle.keepsEffects(booru: booru)
            if target != nextTarget || keepsEffects != nextEffects { clearResults() }
            target = nextTarget
            keepsEffects = nextEffects
            // The server says how many pages read ahead may share a call; until it has, pages go alone.
            if let cloud, cloud.status == nil { Task { await cloud.refresh() } }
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
        inFlight = nil
        allProgress.removeAll()
        if !progress.isEmpty { progress = [:] }
    }

    /// What became of a report.
    enum ReportOutcome: Equatable {
        /// Taken; the page stays as it is (the reader can't report it again in this reader).
        case sent
        /// The server translated the page again: it is read once more and shows the new translation, and can be reported
        /// again.
        case translatedAgain
        /// Taken, but this week's pages are used up, so it wasn't translated again.
        case pagesUsedUp
        case failed
    }

    /// Reports the page's shared translation. When the server translates it again, the page is read once more (the new
    /// shared translation answers it) while its old balloons stay until then.
    func report(_ hash: String, kind: CloudTranslationReport) async -> ReportOutcome {
        guard let id = reportIDs[hash], let cloud, !reported.contains(hash) else { return .failed }
        do {
            let answer = try await cloud.report(id: id, kind: kind)
            guard answer.translations != nil else {
                reported.insert(hash)
                return answer.pagesUsedUp ? .pagesUsedUp : .sent
            }
            completed.remove(hash)
            cache.remove(cacheKey(hash))
            return .translatedAgain
        } catch { return .failed }
    }

    private func clearResults() {
        idsByIndex.removeAll(); reportIDs.removeAll(); reported.removeAll(); blockedWork = false; toldSteps.removeAll()
        pages.removeAll(); completed.removeAll(); names.removeAll(); history.removeAll()
        failures.removeAll()
    }

    private func cacheKey(_ key: String) -> String { "\(target)|\(source ?? "")|\(keepsEffects ? "e" : "a")|\(key)" }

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
        var seen: Set<Int> = []
        // A retried page, such as the one at the middle of a scrolled screen, is read first.
        let visiblePages = ((retryCurrent ? [index] : []) + visible.flatMap(pageIndices)).filter { seen.insert($0).inserted }
        // The spread after the last one shown, in reading order, is translated ahead. With Claude translation the device
        // only reads the pages, so it reads three pages ahead (at least a spread) and turning pages waits less.
        let next = (visiblePages.max() ?? index) + 1
        let aheadPages = cloud != nil ? max(Self.cloudPagesAhead, count) : count
        var ahead = prepareNext ? Array(next..<min(gallery.pages.count, next + aheadPages)) : []
        // With batches, pages ahead are asked for in chunks: while two or more pages ahead are translated (or on their
        // way) nothing new is added; then the next batch's worth is, so each call carries several pages instead of the
        // one a page turn uncovers.
        if prepareNext, batchPages > 1 {
            let size = batchPages
            let ready = (next..<min(gallery.pages.count, next + aheadPages + size)).prefix { position in
                let key = gallery.pages[position].hash
                return completed.contains(key) || working.contains(key) || queue.contains { $0.key == key }
            }.count
            let end = ready >= 2 ? next + ready : next + ready + size
            ahead = Array(next..<min(gallery.pages.count, max(end, next + count)))
        }
        let wanted = visiblePages + ahead.filter { !visiblePages.contains($0) }
        follow(wanted.map { position in
            let page = gallery.pages[position], id = gallery.id
            if retryCurrent, position == index, let area = ReaderTranslationCrop.partialArea(retryArea) {
                return ReaderTranslationJob(index: position, key: page.hash, crop: area) {
                    try await images.translationCrop(page, galleryID: id, rect: area)
                }
            }
            return ReaderTranslationJob(index: position, key: page.hash, loadDetail: {
                try await images.translationCrop(page, galleryID: id, rect: ReaderTranslationCrop.fullPage)
            }) { try await images.displayed(page, galleryID: id) }
        }, language: gallery.language, tags: gallery.tags, work: gallery.id, rightToLeft: rightToLeft, retryCurrent: retryCurrent,
           visibleCount: visiblePages.count, prepareNext: prepareNext, aheadCount: max(1, wanted.count - visiblePages.count))
    }

    /// Translates these images in order, the one on screen first. `language` is the work's
    /// language tag. `continues` lets a work reuse its verified name and address glossary.
    func follow(_ jobs: [ReaderTranslationJob], language: String?, tags: [String] = [], work: Int64? = nil, continues: Bool = true,
                rightToLeft: Bool = false, retryCurrent: Bool = false, visibleCount: Int = 1, prepareNext: Bool = false, aheadCount: Int = 1) {
        guard isOn else { return }
        self.tags = tags
        if let work { workID = work }
        // A hot or low-power phone translates only what is on screen.
        let ahead = prepareNext && !ReaderTranslationEffort.isLight
        let wanted = Array(jobs.prefix(visibleCount + (ahead ? aheadCount : 0)))
        let visible = wanted.prefix(visibleCount).map(\.key)
        let entering = visible.filter { !visibleKeys.contains($0) }
        visibleKeys = Set(visible)
        publishProgress()
        let retry = retryCurrent ? jobs.first : nil
        if source != language { source = language }
        self.continues = continues
        readsRightToLeft = rightToLeft || ReaderSourceLanguage.writesVertically(language)
        if let current = retry {
            if working.contains(current.key) || inFlight != nil { cancelWorker() }
            requestedRetry = current.key
            completed.remove(current.key)
            if current.crop == nil { pages.removeValue(forKey: current.key); cache.remove(cacheKey(current.key)) }
            failures.removeValue(forKey: current.key)
            names.removeValue(forKey: current.index)
            message = nil
        } else if let running = inFlight, !wanted.contains(where: { $0.key == running.key }) {
            // Finishing a page next to the one on screen costs less than reading it again when
            // the reader scrolls back. Only work far away is given up.
            let nearest = wanted.map { abs($0.index - running.index) }.min() ?? .max
            if nearest > 2 { cancelWorker() }
        }
        // Pages already translated in this or an earlier reader show at once.
        for job in wanted where job.crop == nil && !completed.contains(job.key) && job.key != retry?.key {
            guard let cached = cache.value(cacheKey(job.key)) else { continue }
            pages[job.key] = cached
            completed.insert(job.key)
        }
        if message == nil { message = entering.lazy.compactMap { self.failures[$0] }.first }
        queue = wanted.filter { !completed.contains($0.key) && $0.key != inFlight?.key }
        if worker == nil, !queue.isEmpty {
            let activation = self.activation
            worker = Task { await run(activation: activation) }
        }
    }

    private func run(activation: UUID) async {
        while isOn, self.activation == activation, !Task.isCancelled, !queue.isEmpty {
            let job = queue.removeFirst()
            guard !completed.contains(job.key) else { continue }
            // Pages read ahead go to the server together (cloud-translation.md, batches): the next pages in reading order,
            // up to the server's batch size, are read at once and their lines sent in one call.
            var group = [job]
            if canBatch(job) {
                while group.count < batchPages, let next = queue.first, canBatch(next), next.index == group[group.count - 1].index + 1 {
                    group.append(queue.removeFirst())
                }
            }
            inFlight = job
            if group.count > 1, let cloud {
                let gate = ReaderCloudBatch(indices: group.map(\.index), cloud: cloud)
                batch = gate
                await withTaskGroup(of: Void.self) { tasks in
                    for member in group { tasks.addTask { await self.process(member, activation: activation, batch: gate) } }
                }
                if batch === gate { batch = nil }
            } else {
                await process(job, activation: activation, batch: nil)
            }
            if self.activation == activation { inFlight = nil }
        }
        if self.activation == activation { worker = nil }
    }

    /// Pages the server translates together at most; 1 when batches are off (an own key, an older server, a test model).
    private var batchPages: Int { min(5, cloud?.batchPages ?? 1) }
    /// The batch the pages being read now belong to, if any.
    private var batch: ReaderCloudBatch?

    /// A page read ahead of the screen that may share a call: a whole page (no crop), not on screen, not a retry.
    private func canBatch(_ job: ReaderTranslationJob) -> Bool {
        batchPages > 1 && !blockedWork && job.crop == nil && !visibleKeys.contains(job.key) && requestedRetry != job.key
            && !completed.contains(job.key)
    }

    private func process(_ job: ReaderTranslationJob, activation: UUID, batch: ReaderCloudBatch?) async {
        let manual = requestedRetry == job.key
        if manual { requestedRetry = nil }
        working.insert(job.key)
        // A page that leaves before asking (no text, an error) must not keep the others of its batch waiting.
        defer { batch?.leave(job.index) }
        do {
            let balloons = try await translate(job, light: !manual && ReaderTranslationEffort.isLight)
            try Task.checkCancellation()
            if isOn, self.activation == activation {
                completed.insert(job.key)
                if let id = idsByIndex[job.index] { reportIDs[job.key] = id }
                if let crop = job.crop {
                    pages[job.key] = ReaderTranslationCrop.replacing(pages[job.key] ?? [], with: balloons, in: crop)
                } else {
                    pages[job.key] = balloons
                    cache.store(balloons, for: cacheKey(job.key))
                    UsageRecorder.shared.add(.aiPages, usageArea)
                }
                if manual, balloons.isEmpty, visibleKeys.contains(job.key) {
                    message = L10n.text("No text to translate was found in this area.")
                }
            }
        } catch is CancellationError {
        } catch {
            if isOn, self.activation == activation {
                let failure = (error as? ReaderModelTranslationError)?.localizedDescription
                    ?? (error as? CloudTranslationError)?.localizedDescription
                    ?? (error as? ReaderStandardTranslationError)?.localizedDescription
                    ?? (error as? ComicTextError)?.localizedDescription ?? ContentError.message(error)
                completed.insert(job.key)
                failures[job.key] = failure
                if visibleKeys.contains(job.key), message == nil { message = failure }
            }
        }
        if self.activation == activation {
            working.remove(job.key)
            setProgress(nil, for: job.key)
        }
    }

    /// `light` reads the page once, without closer second readings, for a hot or low-power phone.
    private func translate(_ job: ReaderTranslationJob, light: Bool) async throws -> [ReaderTextRegion] {
        let language = source, target = target, rightToLeft = readsRightToLeft
        let image = try await job.load()
        try Task.checkCancellation()
        guard let pixels = image.cgImage else { throw ContentError.unsupportedFormat }
        let found = try await Self.foreignBalloons(in: pixels, detail: job.loadDetail, language: language, target: target,
                                                  rightToLeft: rightToLeft, thorough: !light, report: reporter(for: job))
        guard !found.isEmpty else { return [] }
        let foreign = ImprovedReaderOCR.mergingNearby(found)
        // Sound effects are left as drawn and kept from the model, which mistakes their misread
        // letters for words.
        let effects = keepsEffects ? await ImprovedReaderOCR.effectsToLeaveOriginal(foreign, in: pixels) : []
        let lines = foreign.indices.filter { !effects.contains($0) }.map { foreign[$0] }
        guard !lines.isEmpty else { return [] }
        // The balloons that go to the translator wait for it in place of everything read so far.
        var waiting = allProgress[job.key] ?? ReaderTranslationProgress(rightToLeft: rightToLeft)
        waiting.read = job.crop.map { ReaderTranslationCrop.place(lines, readIn: $0) } ?? lines
        waiting.translating = true
        if working.contains(job.key) { setProgress(waiting, for: job.key) }
        let texts = try await translate(lines.map(\.text), index: job.index, target: target)
        let visible = texts.indices.filter { !texts[$0].isEmpty }
        let balloons = visible.compactMap { index in
            let region = lines[index], text = texts[index]
            return region.text == text ? nil : region.replacingText(text)
        }
        // Every line came back as it was: blamed on AI translation when it is on, not on Apple Intelligence.
        guard !balloons.isEmpty || visible.isEmpty else {
            throw cloud == nil ? ReaderModelTranslationError.invalidResult as Error : CloudTranslationError.server
        }
        return job.crop.map { ReaderTranslationCrop.place(balloons, readIn: $0) } ?? balloons
    }

    /// The balloons of an image that are not yet in the target language.
    private nonisolated static func foreignBalloons(in pixels: CGImage, detail: (@MainActor () async throws -> UIImage)?,
                                                   language: String?, target: String, rightToLeft: Bool,
                                                   thorough: Bool,
                                                   report: @escaping @Sendable (ReaderTranslationStep) -> Void = { _ in }) async throws -> [ReaderTextRegion] {
        guard #available(iOS 18.0, *) else { throw ContentError.unsupportedFormat }
        let languages = ReaderSourceLanguage.recognitionLanguages(for: language)
        let sourceCode = ReaderSourceLanguage.code(for: language)
        let targetCode = Locale.Language(identifier: target).languageCode?.identifier ?? target
        func foreign(_ ordered: [ReaderTextRegion], sourceHint: String?) -> [ReaderTextRegion] {
            ordered.filter { region in
                region.text.contains(where: \.isLetter)
                    && (ReaderBalloonGrouping.language(of: region.text) ?? sourceHint) != targetCode
            }
        }
        // AI translation reads every page with the comic text models, in any language and in image mode; the reader
        // offers the download before it starts (ComicTextReader.needed(ai:)).
        if ComicTextReader.missing(ai: true) { throw ComicTextError.modelMissing }
        /// The page's blocks, detected once (tile by tile on a long strip, fewer tiles when reading light) and shared
        /// by every reading of the page.
        var detection: ComicTextReader.Detection?
        func detected() async throws -> ComicTextReader.Detection {
            if let detection { return detection }
            let found = try await ComicTextReader.shared.detection(pixels, light: !thorough)
            detection = found
            report(.blocks(found.blocks.map { ComicTextReader.vision($0.box) }))
            return found
        }
        /// A Japanese work's pages go to Manga OCR.
        func readComic() async throws -> [ReaderTextRegion] {
            guard ComicTextModelFiles.installed() != nil else { throw ComicTextError.modelMissing }
            let blocks = try await ComicTextReader.shared.read(pixels, detection: detected()) { report(.read($0)) }
            try Task.checkCancellation()
            let ordered = ImprovedReaderOCR.balloons(blocks, language: "ja", sourceHint: "ja", rightToLeft: true, image: pixels, grouped: true)
            return foreign(ordered, sourceHint: "ja")
        }
        /// Other languages, and pages of no known language (image mode), go to the comic text models too: the detector
        /// finds each block and its lettering, and each block is read on its own (Vision, or Manga OCR for Japanese
        /// lettering). Nil leaves the page to Vision: a work already in the target language, a model that failed, or a
        /// page the detector finds no lettering on (Vision may still read something there).
        func readBlocks(languages: [String]?, sourceHint: String?) async throws -> [ReaderTextRegion]? {
            guard let recognizer = ComicTextReader.installedRecognizer(forLanguage: sourceHint, languages: languages, target: target),
                  recognizer != .japanese else { return nil }
            do {
                let found = try await detected()
                guard !found.blocks.isEmpty else { return nil }
                let blocks = try await ComicTextReader.shared.read(pixels, recognizer: recognizer, detection: found) { report(.read($0)) }
                try Task.checkCancellation()
                let source = sourceHint ?? ReaderBalloonGrouping.language(of: blocks.map(\.text).joined(separator: " "))
                let ordered = ImprovedReaderOCR.balloons(blocks, language: source, sourceHint: sourceHint,
                                                         rightToLeft: rightToLeft || ["ja", "zh"].contains(source ?? ""), image: pixels, grouped: true)
                return foreign(ordered, sourceHint: sourceHint)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // A model that cannot run leaves the page to Vision, as before the models were downloaded.
                return nil
            }
        }
        func read(languages: [String]?, sourceHint: String?, thorough: Bool) async throws -> [ReaderTextRegion] {
            if ComicTextReader.usable(forLanguage: sourceHint), targetCode != "ja" { return try await readComic() }
            if let regions = try await readBlocks(languages: languages, sourceHint: sourceHint) { return regions }
            let read = try await ImprovedReaderOCR.recognize(pixels, languages: languages, loadDetail: detail, thorough: thorough)
            try Task.checkCancellation()
            let detected = ReaderBalloonGrouping.language(of: read.refined.map(\.text).joined(separator: " "))
            let source = detected ?? sourceHint
            let ordered = ImprovedReaderOCR.balloons(read.refined, original: read.original, language: source, sourceHint: sourceHint,
                rightToLeft: rightToLeft || ["ja", "zh"].contains(source ?? ""), image: pixels)
            return foreign(ordered, sourceHint: sourceHint)
        }

        // A work's language is a hint. A translated edition can still contain original pages.
        if let languages, sourceCode != targetCode {
            let regions = try await read(languages: languages, sourceHint: sourceCode, thorough: thorough)
            if !regions.isEmpty { return regions }
            // Most pages that find nothing are pictures or already in the target language: one
            // quick page-wide reading with language detection is enough to tell.
            return try await read(languages: nil, sourceHint: nil, thorough: false)
        }
        return try await read(languages: nil, sourceHint: nil, thorough: thorough)
    }

    /// Awaits the on-device model. Cancelling the page task also cancels the model request.
    private func translate(_ sources: [String], index: Int, target: String) async throws -> [String] {
        do {
            try Task.checkCancellation()
            let (result, onDevice) = try await translatePage(sources, target: target, index: index)
            try Task.checkCancellation()
            // An answer with no usable line is blamed on whoever wrote it: Claude's answer can fail the
            // checks too, without the device model ever running.
            guard let result else { throw onDevice ? ReaderModelTranslationError.invalidResult : CloudTranslationError.server }
            return result
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as CloudTranslationError {
            try Task.checkCancellation()
            throw error
        } catch let error as ReaderStandardTranslationError {
            try Task.checkCancellation()
            throw error
        } catch {
            try Task.checkCancellation()
            throw ReaderModelTranslationError(error)
        }
    }

    /// The page's translations, and whether the on-device model wrote them (no cloud, or standing in for it).
    private func translatePage(_ sources: [String], target: String, index: Int) async throws -> (lines: [String]?, onDevice: Bool) {
        var seen: Set<String> = []
        let terms = names.keys.filter { $0 < index }.sorted(by: >)
            .flatMap { names[$0] ?? [] }.filter { seen.insert($0.source).inserted }
        let glossary = Array(terms.lazy.filter { term in sources.contains { $0.contains(term.source) } }.prefix(6))
        let page: ReaderImprovedTranslation?
        let onDevice: Bool
        if let cloud {
            (page, onDevice) = try await cloudPage(sources, target: target, index: index, cloud: cloud, glossary: glossary)
        } else if switchedOff {
            (page, onDevice) = try await devicePage(sources, target: target, glossary: glossary)
        } else {
            page = try await model(sources, target, glossary)
            onDevice = true
        }
        try Task.checkCancellation()
        guard let page else { return (nil, onDevice) }
        let accepted = page.accepted(for: sources, target: target)
        guard !accepted.isEmpty else { return (nil, onDevice) }
        if continues { names[index] = page.verifiedTerms(sources: sources, translations: accepted) }
        let result = sources.indices.map { accepted[$0] ?? sources[$0] }
        if continues { history[index] = Array(zip(sources, result).map { (source: $0, translation: $1) }.prefix(40)) }
        return (result, onDevice)
    }

    #if DEBUG
    var usesCloudForTests: Bool { cloud != nil }
    var switchedOffForTests: Bool { switchedOff }
    func translatePageForTests(_ sources: [String], target: String, index: Int) async throws -> [String]? {
        try await translatePage(sources, target: target, index: index).lines
    }
    func translateForTests(_ sources: [String], target: String, index: Int) async throws -> [String] {
        try await translate(sources, index: index, target: target)
    }
    #endif

    /// The server's answer for a page: through its batch when it is read with others ahead of the screen, alone otherwise
    /// (and alone too when the batch call itself fails, so an older server or a lost connection costs nothing extra).
    private func cloudAnswer(_ request: CloudTranslationRequest, index: Int, cloud: CloudTranslator) async throws -> (lines: [String], id: String?) {
        if let batch, batch.includes(index) {
            switch await batch.answer(index, request) {
            case .translated(let list, _, let id): return (list, id)
            case .failed(let error): throw error
            case nil: break
            }
        }
        return try await cloud.translated(request)
    }

    /// One page through the chat server. When the server cannot translate it (pages used up, the month's limit, a work
    /// it keeps away from the model, a refusal, no connection) the on-device model translates it where there is one.
    private func cloudPage(_ sources: [String], target: String, index: Int, cloud: CloudTranslator,
                           glossary: [ReaderTranslationTerm]) async throws -> (ReaderImprovedTranslation?, onDevice: Bool) {
        // A work the server keeps from Claude is not sent again.
        if blockedWork { return (try await standardPage(sources, target: target), false) }
        let context = continues ? [index - 2, index - 1].flatMap { history[$0] ?? [] } : []
        let request = CloudTranslationRequest(lines: sources, target: target, source: source, work: continues ? workID : nil,
                                              page: continues ? index : nil, tags: tags, context: context, effects: !keepsEffects)
        do {
            let (list, id) = try await cloudAnswer(request, index: index, cloud: cloud)
            if let id { idsByIndex[index] = id } else { idsByIndex.removeValue(forKey: index) }
            guard list.count == sources.count else { throw CloudTranslationError.server }
            let page = ReaderImprovedTranslation(entries: list.enumerated().map { (id: $0.offset + 1, text: $0.element) }, terms: [])
            // An answer whose every written line fails the checks (left untranslated, wrong language) is
            // treated like a refusal, so the device translates the page instead of it showing an error.
            if usable(page, for: sources, target: target) == nil, list.contains(where: { !$0.isEmpty }) { throw CloudTranslationError.refused }
            return (page, false)
        } catch let error as CloudTranslationError where error.allowsDeviceFallback {
            if error == .blocked {
                // Kept from Claude for its tags, for certain: Apple Intelligence declines such pages, so the standard
                // translation takes the work.
                blockedWork = true
                tell("blocked", L10n.text("This work isn’t sent to AI translation, so the standard translation is used."))
                return (try await standardPage(sources, target: target), false)
            }
            // The device stands in: Apple Intelligence, then the standard translation when it leaves every line empty or
            // declines (explicit pages). Each step that fails says so once.
            tell("cloud.\(error)", error.localizedDescription)
            if let page = usable(try? await model(sources, target, glossary), for: sources, target: target) { return (page, true) }
            tell("device", L10n.text("Apple Intelligence couldn’t translate this page, so the standard translation is used."))
            return (try await standardPage(sources, target: target), false)
        }
    }

    /// Claude AI Translation switched off: Apple Intelligence, then the standard translation, as when the server can't.
    private func devicePage(_ sources: [String], target: String,
                            glossary: [ReaderTranslationTerm]) async throws -> (ReaderImprovedTranslation?, onDevice: Bool) {
        if let page = usable(try? await model(sources, target, glossary), for: sources, target: target) { return (page, true) }
        tell("device", L10n.text("Apple Intelligence couldn’t translate this page, so the standard translation is used."))
        return (try await standardPage(sources, target: target), false)
    }

    /// A toast once per work for each step that could not translate.
    private func tell(_ step: String, _ text: String) {
        guard toldSteps.insert(step).inserted else { return }
        message = text
    }

    private func usable(_ page: ReaderImprovedTranslation?, for sources: [String], target: String) -> ReaderImprovedTranslation? {
        guard let page, page.accepted(for: sources, target: target).values.contains(where: { !$0.isEmpty }) else { return nil }
        return page
    }

    /// The page through the standard translation, or an error saying which language to download for it.
    private func standardPage(_ sources: [String], target: String) async throws -> ReaderImprovedTranslation {
        if let page = usable(await Self.standardTranslation(sources, from: source, to: target), for: sources, target: target) { return page }
        throw ReaderStandardTranslationError(source: ReaderSourceLanguage.code(for: source))
    }

    #if DEBUG
    /// Stands in for Apple's standard translation in tests (the simulator has no language packs).
    nonisolated(unsafe) static var standardTranslationForTests: (([String]) -> [String]?)?
    #endif

    /// The lines through Apple's standard translation on this device, where the language pack is installed.
    private static func standardTranslation(_ sources: [String], from source: String?, to target: String) async -> ReaderImprovedTranslation? {
        func page(_ texts: [String]) -> ReaderImprovedTranslation {
            ReaderImprovedTranslation(entries: texts.enumerated().map { (id: $0.offset + 1, text: $0.element) }, terms: [])
        }
        #if DEBUG
        if let stand = standardTranslationForTests { return stand(sources).map(page) }
        #endif
        guard #available(iOS 26.0, *), let code = ReaderSourceLanguage.code(for: source) else { return nil }
        let from = Locale.Language(identifier: code), to = Locale.Language(identifier: target)
        guard await LanguageAvailability().status(from: from, to: to) == .installed else { return nil }
        let session = TranslationSession(installedSource: from, target: to)
        let requests = sources.enumerated().map { TranslationSession.Request(sourceText: $0.element, clientIdentifier: String($0.offset)) }
        guard let responses = try? await session.translations(from: requests) else { return nil }
        var texts = sources.map { _ in "" }
        for response in responses {
            guard let index = response.clientIdentifier.flatMap(Int.init), texts.indices.contains(index) else { continue }
            texts[index] = response.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return page(texts)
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

/// On a translated page instead of Retry Translation (a page is translated once): reports the page's shared translation.
struct ReaderTranslationReportButton: View {
    let reported: Bool
    let report: (CloudTranslationReport) -> Void

    var body: some View {
        Menu {
            ForEach(CloudTranslationReport.allCases) { kind in
                Button(kind.title) { report(kind) }
            }
        } label: {
            Label(L10n.text(reported ? "Reported" : "Report"), systemImage: reported ? "checkmark" : "exclamationmark.bubble")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(.black.opacity(0.6), in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .disabled(reported)
        .accessibilityIdentifier("reader.translation.report")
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


/// Pages read ahead that share one server call (cloud-translation.md, batches). Each page is read on its own and hands its
/// request in; when every page has handed one in or left (no text, an error, cancelled), the requests go in one call and
/// each page gets its own item back. One request alone, or a failed call, answers nil: the page asks for itself.
@MainActor final class ReaderCloudBatch {
    private let indices: [Int]
    private let cloud: CloudTranslator
    private var requests: [Int: CloudTranslationRequest] = [:]
    private var left: Set<Int> = []
    private var waiting: [Int: CheckedContinuation<CloudTranslationClient.BatchItem?, Never>] = [:]
    private var sent = false

    init(indices: [Int], cloud: CloudTranslator) {
        self.indices = indices
        self.cloud = cloud
    }

    func includes(_ index: Int) -> Bool { indices.contains(index) && !sent && requests[index] == nil && !left.contains(index) }

    func answer(_ index: Int, _ request: CloudTranslationRequest) async -> CloudTranslationClient.BatchItem? {
        await withCheckedContinuation { continuation in
            requests[index] = request
            waiting[index] = continuation
            sendIfReady()
        }
    }

    func leave(_ index: Int) {
        guard indices.contains(index), requests[index] == nil, !left.contains(index) else { return }
        left.insert(index)
        sendIfReady()
    }

    private func sendIfReady() {
        guard !sent, requests.count + left.count == indices.count else { return }
        sent = true
        let order = indices.filter { requests[$0] != nil }
        guard order.count > 1 else { return finish(order, with: nil) }
        // The first page's context reaches back before the batch; the later pages' context is the batch itself.
        let pages = order.map { requests[$0]! }
        Task { @MainActor in
            let items = try? await cloud.translatedBatch(pages)
            finish(order, with: items)
        }
    }

    private func finish(_ order: [Int], with items: [CloudTranslationClient.BatchItem]?) {
        for (n, index) in order.enumerated() {
            waiting.removeValue(forKey: index)?.resume(returning: items.flatMap { n < $0.count ? $0[n] : nil })
        }
    }
}
