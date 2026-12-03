import SwiftUI
import Translation
import NaturalLanguage

/// Titles in the comics and video lists, translated on this device with Apple Translation. It is
/// built to be light rather than exact: only cards on screen ask, their titles go in one batch a
/// moment later, finished translations are kept, and a language not yet downloaded is skipped
/// instead of asking for a download in the middle of a list.
enum FeedTitleTranslation {
    static let comicsKey = "feed.translatesTitles"
    static let videoKey = "video.translatesTitles"

    static var isSupported: Bool {
        if #available(iOS 18.0, *) { return true }
        return false
    }

    static func key(video: Bool) -> String { video ? videoKey : comicsKey }

    /// Each library keeps its own switch and language: comics with the comics reader's settings,
    /// video with video mode's own (`video.*` in the content preferences), apart from image mode.
    static func store(video: Bool) -> UserDefaults { video ? ContentPreferences.defaults : ReaderPreferences.defaults }
    static func languageKey(video: Bool) -> String { video ? videoLanguageKey : "reader.translationLanguage" }
    static let videoLanguageKey = "video.translationLanguage"

    /// Video titles are translated unless turned off; comics titles only once turned on.
    static func isOnByDefault(video: Bool) -> Bool { video }

    /// The languages Settings gets ready when the switch is turned on: the ones most titles are in.
    static let commonSources = ["ja", "en", "zh-Hans", "ko"]

    /// A translation already made, read without waiting, so a card scrolled back into view shows it at once.
    @MainActor static func cached(_ title: String, to target: String?) -> String? {
        guard let target, #available(iOS 18.0, *) else { return nil }
        return FeedTitleTranslator.shared.cached(title, to: target)
    }

    /// The title in `target`, or nil when it stays as it is (already in that language, a language
    /// not downloaded, or a failure).
    @MainActor static func translate(_ title: String, to target: String) async -> String? {
        guard #available(iOS 18.0, *) else { return nil }
        return await FeedTitleTranslator.shared.translate(title, to: target)
    }

    /// The language a title is written in, when it can be told; nil when it is the target's.
    nonisolated static func source(of text: String, target: String) -> String? {
        guard let detected = NLLanguageRecognizer.dominantLanguage(for: text), detected != .undetermined else { return nil }
        let source = Locale.Language(identifier: detected.rawValue)
        guard source.languageCode != Locale.Language(identifier: target).languageCode else { return nil }
        return detected.rawValue
    }
}

private struct FeedTitleTargetKey: EnvironmentKey { static let defaultValue: String? = nil }
extension EnvironmentValues {
    /// The language titles in this library's lists are translated into, or nil when they are not.
    /// Each library root reads its setting once and hands it down, so cards observe nothing.
    var feedTitleTarget: String? {
        get { self[FeedTitleTargetKey.self] }
        set { self[FeedTitleTargetKey.self] = newValue }
    }
}

/// Reads a library's switch and translation language and hands them to its lists.
struct FeedTitleTranslationScope: ViewModifier {
    @SwiftUI.AppStorage private var enabled: Bool
    @SwiftUI.AppStorage private var language: String
    @Environment(AppEnvironment.self) private var env
    let video: Bool

    init(video: Bool) {
        self.video = video
        _enabled = SwiftUI.AppStorage(wrappedValue: FeedTitleTranslation.isOnByDefault(video: video), FeedTitleTranslation.key(video: video), store: FeedTitleTranslation.store(video: video))
        _language = SwiftUI.AppStorage(wrappedValue: "system", FeedTitleTranslation.languageKey(video: video), store: FeedTitleTranslation.store(video: video))
    }

    func body(content: Content) -> some View {
        let on = enabled && FeedTitleTranslation.isSupported
        content
            .environment(\.feedTitleTarget, on ? ReaderTranslationLanguage.resolved(language) : nil)
            .background {
                // One host, on the library on screen: two would translate each batch twice.
                if on, env.mode == (video ? .video : .manga), #available(iOS 18.0, *) { FeedTitleTranslationHost() }
            }
    }
}

extension View {
    func feedTitleTranslation(video: Bool) -> some View { modifier(FeedTitleTranslationScope(video: video)) }
}

/// The title a card shows: the translation once there is one, the original until then.
struct FeedTitleState: Equatable {
    private var original = ""
    private var target = ""
    private var text: String?

    @MainActor func shown(_ title: String, target: String?) -> String {
        guard let target else { return title }
        if original == title, self.target == target, let text { return text }
        return FeedTitleTranslation.cached(title, to: target) ?? title
    }

    /// What a card's `.task(id:)` is keyed on.
    static func id(_ title: String, target: String?) -> String { (target ?? "") + "\u{1}" + title }

    /// The state a card keeps after asking; nil when there is nothing new to keep.
    @MainActor static func load(_ title: String, target: String?) async -> FeedTitleState? {
        guard let target, !title.isEmpty else { return nil }
        guard FeedTitleTranslation.cached(title, to: target) == nil else { return nil }
        let text = await FeedTitleTranslation.translate(title, to: target)
        guard !Task.isCancelled, text != nil else { return nil }
        return FeedTitleState(original: title, target: target, text: text)
    }
}

// MARK: - Translator

@available(iOS 18.0, *)
@MainActor @Observable final class FeedTitleTranslator {
    static let shared = FeedTitleTranslator()

    /// What the host's `.translationTask` runs on before iOS 26; the only thing views observe.
    private(set) var configuration: TranslationSession.Configuration?

    private struct Pair: Hashable { let source: String; let target: String }
    private final class Pending {
        let text: String
        let pair: Pair
        var waiters: [UUID: CheckedContinuation<String?, Never>] = [:]
        init(text: String, pair: Pair) { self.text = text; self.pair = pair }
    }
    private struct Batch { let id = UUID(); let pair: Pair; let items: [Pending] }

    @ObservationIgnored private var cache: [String: String] = [:]
    @ObservationIgnored private var cacheOrder: [String] = []
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var waiting: [String: Pending] = [:]
    @ObservationIgnored private var queue: [String] = []
    @ObservationIgnored private var running: Batch?
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    /// Whether each language pair is downloaded, asked once a launch (Settings clears it after a download).
    @ObservationIgnored private var installed: [Pair: Bool] = [:]
    @ObservationIgnored private var sessions: [Pair: AnyObject] = [:]

    static let batchSize = 40
    static let delay: Duration = .milliseconds(120)
    static let cacheLimit = 4000

    private static func key(_ text: String, _ target: String) -> String { target + "\u{1}" + text }

    func cached(_ text: String, to target: String) -> String? {
        loadCache()
        return cache[Self.key(text, target)]
    }

    /// Forgets which languages were missing, after Settings downloaded some.
    func languagesChanged() { installed = [:] }

    func translate(_ text: String, to target: String) async -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let hit = cached(trimmed, to: target) { return hit }
        guard let source = FeedTitleTranslation.source(of: trimmed, target: target) else { return nil }
        let key = Self.key(trimmed, target)
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if let pending = waiting[key] {
                    pending.waiters[id] = continuation
                } else if let running, let pending = running.items.first(where: { $0.text == trimmed && $0.pair.target == target }) {
                    pending.waiters[id] = continuation
                } else {
                    let pending = Pending(text: trimmed, pair: Pair(source: source, target: target))
                    pending.waiters[id] = continuation
                    waiting[key] = pending
                    queue.append(key)
                }
                schedule()
            }
        } onCancel: {
            Task { @MainActor in FeedTitleTranslator.shared.cancel(key, id) }
        }
    }

    /// A card that scrolled away before its batch started is dropped from it.
    private func cancel(_ key: String, _ id: UUID) {
        guard let pending = waiting[key], let continuation = pending.waiters.removeValue(forKey: id) else { return }
        continuation.resume(returning: nil)
        if pending.waiters.isEmpty {
            waiting[key] = nil
            queue.removeAll { $0 == key }
        }
    }

    private func schedule() {
        guard flushTask == nil, running == nil, !queue.isEmpty else { return }
        flushTask = Task { @MainActor in
            try? await Task.sleep(for: Self.delay)
            flushTask = nil
            await next()
        }
    }

    private func next() async {
        guard running == nil else { return }
        queue.removeAll { waiting[$0] == nil }
        guard let first = queue.first, let pair = waiting[first]?.pair else { return }
        var keys: [String] = []
        for key in queue where waiting[key]?.pair == pair {
            keys.append(key)
            if keys.count == Self.batchSize { break }
        }
        let items = keys.compactMap { waiting.removeValue(forKey: $0) }
        queue.removeAll { keys.contains($0) }
        let batch = Batch(pair: pair, items: items)
        running = batch

        guard await isInstalled(pair) else { finish(batch, with: [:]); return }
        let requests = items.enumerated().map { TranslationSession.Request(sourceText: $0.element.text, clientIdentifier: String($0.offset)) }
        if #available(iOS 26.0, *) {
            let session = session(for: pair)
            let responses = try? await session.translations(from: requests)
            finish(batch, with: Self.match(responses ?? []))
        } else {
            // Before iOS 26 a session only comes from a view; the host on the library root runs it.
            let source = Locale.Language(identifier: pair.source), target = Locale.Language(identifier: pair.target)
            if configuration?.source == source, configuration?.target == target {
                configuration?.invalidate()
            } else {
                configuration = .init(source: source, target: target)
            }
            // A host that is not on screen never runs it: give up rather than hold the list.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(8))
                if running?.id == batch.id { finish(batch, with: [:]) }
            }
        }
    }

    /// Runs the waiting batch in the session the host was handed.
    func run(_ session: TranslationSession) async {
        guard let batch = running else { return }
        let requests = batch.items.enumerated().map { TranslationSession.Request(sourceText: $0.element.text, clientIdentifier: String($0.offset)) }
        let responses = try? await session.translations(from: requests)
        guard running?.id == batch.id else { return }
        finish(batch, with: Self.match(responses ?? []))
    }

    @available(iOS 26.0, *)
    private func session(for pair: Pair) -> TranslationSession {
        if let session = sessions[pair] as? TranslationSession { return session }
        let source = Locale.Language(identifier: pair.source), target = Locale.Language(identifier: pair.target)
        let session: TranslationSession
        if #available(iOS 26.4, *) {
            session = TranslationSession(installedSource: source, target: target, preferredStrategy: .lowLatency)
        } else {
            session = TranslationSession(installedSource: source, target: target)
        }
        sessions[pair] = session
        return session
    }

    private func isInstalled(_ pair: Pair) async -> Bool {
        if let known = installed[pair] { return known }
        let status = await LanguageAvailability().status(from: Locale.Language(identifier: pair.source), to: Locale.Language(identifier: pair.target))
        installed[pair] = status == .installed
        return status == .installed
    }

    private static func match(_ responses: [TranslationSession.Response]) -> [Int: String] {
        var matched: [Int: String] = [:]
        for response in responses {
            guard let id = response.clientIdentifier.flatMap(Int.init) else { continue }
            let text = response.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { matched[id] = text }
        }
        return matched
    }

    private func finish(_ batch: Batch, with results: [Int: String]) {
        guard running?.id == batch.id else { return }
        running = nil
        for (index, pending) in batch.items.enumerated() {
            let text = results[index]
            if let text, text != pending.text { remember(text, for: Self.key(pending.text, pending.pair.target)) }
            let shown = text == pending.text ? nil : text
            for continuation in pending.waiters.values { continuation.resume(returning: shown) }
            pending.waiters = [:]
        }
        schedule()
    }

    // MARK: Cache, kept between launches

    private static var cacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("feed-title-translations.plist")
    }

    private func loadCache() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: Self.cacheURL),
              let stored = try? PropertyListDecoder().decode([[String]].self, from: data) else { return }
        for pair in stored where pair.count == 2 {
            if cache.updateValue(pair[1], forKey: pair[0]) == nil { cacheOrder.append(pair[0]) }
        }
    }

    private func remember(_ text: String, for key: String) {
        loadCache()
        if cache.updateValue(text, forKey: key) == nil { cacheOrder.append(key) }
        if cacheOrder.count > Self.cacheLimit {
            let dropped = cacheOrder.prefix(cacheOrder.count - Self.cacheLimit)
            for key in dropped { cache[key] = nil }
            cacheOrder.removeFirst(dropped.count)
        }
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            let rows = cacheOrder.compactMap { key in cache[key].map { [key, $0] } }
            let url = Self.cacheURL
            Task.detached(priority: .utility) {
                if let data = try? PropertyListEncoder().encode(rows) { try? data.write(to: url, options: .atomic) }
            }
        }
    }
}

/// An invisible view on the library root that hands the translator a session before iOS 26.
@available(iOS 18.0, *)
struct FeedTitleTranslationHost: View {
    private var translator: FeedTitleTranslator { .shared }
    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .translationTask(translator.configuration) { session in await translator.run(session) }
    }
}

// MARK: - Settings

/// The switch on a library's Language & Translation page. Turning it on asks once to download the
/// languages most titles are in, so lists never stop to ask.
struct FeedTitleTranslationSettings: View {
    let video: Bool
    @SwiftUI.AppStorage private var enabled: Bool
    @SwiftUI.AppStorage private var language: String
    @State private var preparing: [String] = []

    init(video: Bool) {
        self.video = video
        _enabled = SwiftUI.AppStorage(wrappedValue: FeedTitleTranslation.isOnByDefault(video: video), FeedTitleTranslation.key(video: video), store: FeedTitleTranslation.store(video: video))
        _language = SwiftUI.AppStorage(wrappedValue: "system", FeedTitleTranslation.languageKey(video: video), store: FeedTitleTranslation.store(video: video))
    }

    var body: some View {
        if #available(iOS 18.0, *) {
            Section {
                Toggle(isOn: $enabled) {
                    Label(L10n.text("Translate Titles in Lists"), systemImage: "text.bubble")
                }
                .accessibilityIdentifier(video ? "video.settings.translateTitles" : "settings.translateTitles")
                .onChange(of: enabled) { _, on in if on { prepare() } }
            } footer: {
                Text(L10n.text(video ? "feed.titleTranslation.footer.video" : "feed.titleTranslation.footer.comics"))
            }
            .background { FeedTitleLanguagePreparer(queue: $preparing) }
        }
    }

    private func prepare() {
        let target = ReaderTranslationLanguage.resolved(language)
        preparing = FeedTitleTranslation.commonSources.filter {
            Locale.Language(identifier: $0).languageCode != Locale.Language(identifier: target).languageCode
        }.map { $0 + "\u{1}" + target }
    }
}

/// Offers the system download for each language pair in turn; pairs already on the device pass without a sheet.
@available(iOS 18.0, *)
private struct FeedTitleLanguagePreparer: View {
    @Binding var queue: [String]
    @State private var configuration: TranslationSession.Configuration?

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .translationTask(configuration) { session in
                try? await session.prepareTranslation()
                FeedTitleTranslator.shared.languagesChanged()
                if !queue.isEmpty { queue.removeFirst() }
            }
            .onChange(of: queue, initial: true) { _, pairs in Task { await advance(pairs) } }
    }

    private func advance(_ pairs: [String]) async {
        var pairs = pairs
        while let first = pairs.first {
            let parts = first.components(separatedBy: "\u{1}")
            guard parts.count == 2 else { pairs.removeFirst(); continue }
            let source = Locale.Language(identifier: parts[0]), target = Locale.Language(identifier: parts[1])
            // Only a pair that can be downloaded and is not yet asks; the rest pass silently.
            if await LanguageAvailability().status(from: source, to: target) == .supported {
                if pairs != queue { queue = pairs }
                configuration = .init(source: source, target: target)
                return
            }
            pairs.removeFirst()
        }
        if !queue.isEmpty { queue = [] }
        configuration = nil
    }
}
