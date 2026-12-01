import AppIntents
import CoreSpotlight
import SwiftUI

/// Whether the comics library may reach Spotlight and Siri: its saved works and folders in the search index, and the work
/// on screen named to Siri when asked about "this". Off unless turned on in Privacy & Security; kept on this device only.
/// Off, or in Safe Mode, nothing of the library is indexed and what was is removed.
@MainActor enum SiriLibraryIndex {
    static let key = "privacy.siriLibrary"
    static var isEnabled: Bool { ContentPreferences.defaults.bool(forKey: key) }

    private static var running: Task<Void, Never>?
    private static var again = false

    /// Brings the index in step with the library. Called as the app starts and leaves, and when the setting changes.
    static func refresh(env: AppEnvironment) {
        guard #available(iOS 18.0, *) else { return }
        #if DEBUG
        if ContentUITestSupport.enabled || ContentUITestSupport.unitTestsEnabled { return }
        #endif
        if running != nil { again = true; return }
        let library = SiriLibrary(database: env.database, safeMode: env.adultModesClosed), enabled = isEnabled
        running = Task(priority: .utility) {
            await SiriIndexWriter(index: CSSearchableIndex(name: "TEGNAL.library"), state: SiriIndexState.standard).sync(library: library, enabled: enabled)
            running = nil
            if again { again = false; refresh(env: env) }
        }
    }
}

/// What was last put in the index, as a fingerprint for each work, so a later pass only sends what changed.
struct SiriIndexState: Sendable {
    let url: URL
    static var standard: SiriIndexState {
        SiriIndexState(url: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("SiriLibraryIndex.json"))
    }
    func load() -> [String: Int]? { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: Int].self, from: $0) } }
    func save(_ value: [String: Int]) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
    func clear() { try? FileManager.default.removeItem(at: url) }
}

/// The changes one pass sends: works to (re)index and works to remove. Without a record of the last pass everything of
/// the kind is removed first, so nothing deleted meanwhile is left behind.
struct SiriIndexPlan: Equatable {
    var index: [String]
    var remove: [String]
    var resetAll: Bool

    static func fingerprint(_ work: SavedWorkEntity) -> Int {
        // Not Hasher, which is seeded anew at each launch: the value has to match across launches.
        return (work.title + "\u{1}" + work.artists).unicodeScalars.reduce(5381) { ($0 &* 33) &+ Int($1.value) }
    }

    static func make(current: [String: Int], previous: [String: Int]?) -> SiriIndexPlan {
        guard let previous else { return SiriIndexPlan(index: current.keys.sorted(), remove: [], resetAll: true) }
        let changed = current.filter { previous[$0.key] != $0.value }.keys.sorted()
        let removed = previous.keys.filter { current[$0] == nil }.sorted()
        return SiriIndexPlan(index: changed, remove: removed, resetAll: false)
    }
}

@available(iOS 18.0, *)
struct SiriIndexWriter {
    let index: CSSearchableIndex
    let state: SiriIndexState
    static let batch = 200

    func sync(library: SiriLibrary, enabled: Bool) async {
        guard enabled, !library.safeMode else {
            try? await index.deleteAppEntities(ofType: SavedWorkEntity.self)
            try? await index.deleteAppEntities(ofType: LibraryFolderEntity.self)
            state.clear()
            return
        }
        do {
            let works = try library.indexRows()
            var current: [String: Int] = [:]
            var byID: [String: SavedWorkEntity] = [:]
            for work in works { current[work.id] = SiriIndexPlan.fingerprint(work); byID[work.id] = work }
            let plan = SiriIndexPlan.make(current: current, previous: state.load())
            if plan.resetAll { try await index.deleteAppEntities(ofType: SavedWorkEntity.self) }
            if !plan.remove.isEmpty { try await index.deleteAppEntities(identifiedBy: plan.remove, ofType: SavedWorkEntity.self) }
            var start = 0
            while start < plan.index.count {
                let slice = plan.index[start..<min(start + Self.batch, plan.index.count)].compactMap { byID[$0] }
                try await index.indexAppEntities(slice)
                start += Self.batch
            }
            // Folders are few: they are sent again whole.
            try await index.deleteAppEntities(ofType: LibraryFolderEntity.self)
            try await index.indexAppEntities(try library.folders())
            state.save(current)
        } catch {
            // The next pass starts again from nothing rather than trust a half-written index.
            state.clear()
        }
    }
}

// MARK: - The setting

/// The switch in Privacy & Security. Shown where Spotlight can index entities (iOS 18 and later).
struct SiriLibraryPrivacySection: View {
    @Environment(AppEnvironment.self) private var env
    @SwiftUI.AppStorage(SiriLibraryIndex.key, store: ContentPreferences.defaults) private var shown = false

    var body: some View {
        if #available(iOS 18.0, *) {
            Section {
                Toggle(L10n.text("siri.settings.library"), isOn: $shown)
                    .accessibilityIdentifier("privacy.siriLibrary")
            } footer: {
                Text(L10n.text("siri.settings.library.footer"))
            }
            .onChange(of: shown) { _, _ in SiriLibraryIndex.refresh(env: env) }
        }
    }
}

// MARK: - What is on screen

extension View {
    /// Names the comic on screen to Siri, so "add this to a folder" knows what "this" is. Only while the library may reach Siri.
    func siriOnScreen(work galleryID: Int64) -> some View { modifier(SiriOnScreenWork(galleryID: galleryID)) }
    /// Names the AI lab card on screen to Siri. Learning mode has nothing private, so this is always on.
    func siriOnScreen(episode id: String) -> some View { modifier(SiriOnScreenEpisode(id: id)) }
}

private struct SiriOnScreenWork: ViewModifier {
    let galleryID: Int64
    @SwiftUI.AppStorage(SiriLibraryIndex.key, store: ContentPreferences.defaults) private var shown = false
    func body(content: Content) -> some View {
        if #available(iOS 18.4, *) {
            content.appEntityIdentifier(shown ? EntityIdentifier(for: SavedWorkEntity.self, identifier: String(galleryID)) : nil)
        } else {
            content
        }
    }
}

private struct SiriOnScreenEpisode: ViewModifier {
    let id: String
    func body(content: Content) -> some View {
        if #available(iOS 18.4, *) {
            content.appEntityIdentifier(EntityIdentifier(for: LabEpisodeEntity.self, identifier: id))
        } else {
            content
        }
    }
}
