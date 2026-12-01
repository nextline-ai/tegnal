import AppIntents
import Foundation
import GRDB
import SwiftUI

// What Siri, Shortcuts and Spotlight reach in the app: the stores they read, the places they open, and the
// errors they explain. The intents themselves are in SiriIntents.swift; docs/features/siri.md has the whole picture.

/// Why an intent could not do what was asked, in words Siri can say.
enum SiriError: Error, CustomLocalizedStringResourceConvertible {
    case notReady, safeMode, censor, noSite, notFound, notSaved, smartFolder, locked, nothingToContinue, finished, noWork

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notReady: "TEGNAL is still starting. Try again in a moment."
        case .safeMode: "Safe Mode is on, so the comics library is closed."
        case .censor: "Censor is on, so the comics library is closed."
        case .noSite: "Connect a comics website in TEGNAL first."
        case .notFound: "That isn’t in your library."
        case .notSaved: "That work isn’t saved."
        case .smartFolder: "Smart folders fill themselves. Choose another folder."
        case .locked: "That card isn’t open yet."
        case .nothingToContinue: "You haven’t read anything yet."
        case .finished: "You’ve finished the course."
        case .noWork: "No work number or link was found."
        }
    }
}

/// Text Siri says, from the app's own strings, so a reply reads as the screen does.
func siriDialog(_ key: String, _ arguments: String...) -> IntentDialog {
    let text = L10n.text(key, arguments: arguments)
    return IntentDialog("\(text)")
}

/// The app's one environment, handed over when the app starts, so intents read and change the same stores as the screens.
/// The system starts the app for an intent the same way, so it is there before any intent runs.
@MainActor enum SiriBridge {
    private(set) static var environment: AppEnvironment?

    static func attach(_ environment: AppEnvironment) { self.environment = environment }

    static func env() throws -> AppEnvironment {
        guard let environment else { throw SiriError.notReady }
        return environment
    }

    /// The comics library, closed while Safe Mode keeps comics websites out of sight.
    static func library() throws -> SiriLibrary {
        let env = try env()
        return SiriLibrary(database: env.database, safeMode: env.adultModesClosed, closedReason: env.booruSafeMode ? .safeMode : .censor)
    }

    /// Learning mode's records, read from the image database where they are kept.
    static func learning() throws -> SiriLearning {
        let env = try env()
        let store = LabStore(course: .bundled, shop: nil, diagnosis: nil, records: LabDatabaseRecords(database: env.booru.database))
        return SiriLearning(store: store, study: env.booru.studyStore)
    }
}

// MARK: - The comics library

/// Saved comics and their folders, as Siri sees them. Nothing here shows a cover.
struct SiriLibrary: Sendable {
    let database: AppDatabase
    let safeMode: Bool
    /// Why the library is closed when `safeMode` is set: Safe Mode itself, or Image Mode's censor.
    var closedReason: SiriError = .safeMode

    /// Works by number. A number not in the library still names a work (as the reader on screen does), so it can be saved.
    func works(numbers: [String]) throws -> [SavedWorkEntity] {
        guard !safeMode else { return [] }
        return try numbers.compactMap(Int64.init).map { id in
            try database.getWork(galleryId: id).map(SavedWorkEntity.init(work:)) ?? SavedWorkEntity(unsaved: id)
        }
    }

    /// Saved works whose title, artist or number contains the words, most recently read first.
    func works(matching text: String, limit: Int = 30) throws -> [SavedWorkEntity] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !safeMode, !query.isEmpty else { return [] }
        // What was typed is matched as written: a % or _ in it is not a wildcard.
        let escaped = query.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
        let like = "%\(escaped)%"
        return try database.dbWriter.read { db in
            try Row.fetchAll(db, sql: """
            SELECT gallery_id, title, artists FROM works
            WHERE title LIKE ?1 ESCAPE '\\' OR artists LIKE ?1 ESCAPE '\\' OR groups LIKE ?1 ESCAPE '\\' OR series LIKE ?1 ESCAPE '\\'
               OR CAST(gallery_id AS TEXT) = ?2
            ORDER BY \(Self.recentFirst) LIMIT ?3
            """, arguments: [like, query, limit])
        }.map(SavedWorkEntity.init(row:))
    }

    /// Works read lately first, newest first; then the rest, saved most lately first.
    private static let recentFirst = "last_opened_at IS NULL, last_opened_at DESC, bookmarked_at DESC, id DESC"

    /// The works read or saved most lately, for pickers.
    func recentWorks(limit: Int = 12) throws -> [SavedWorkEntity] {
        guard !safeMode else { return [] }
        return try database.dbWriter.read { db in
            try Row.fetchAll(db, sql: "SELECT gallery_id, title, artists FROM works ORDER BY \(Self.recentFirst) LIMIT ?", arguments: [limit])
        }.map(SavedWorkEntity.init(row:))
    }

    /// The saved work opened last, when the list of recently read works has nothing.
    func lastOpened() throws -> SavedWorkEntity? {
        guard !safeMode else { return nil }
        return try database.dbWriter.read { db in
            try Row.fetchOne(db, sql: "SELECT gallery_id, title, artists FROM works WHERE last_opened_at IS NOT NULL ORDER BY last_opened_at DESC LIMIT 1")
        }.map(SavedWorkEntity.init(row:))
    }

    /// Every saved work's number, title and artists, for the Spotlight index. Small rows only: a library can be large.
    func indexRows() throws -> [SavedWorkEntity] {
        guard !safeMode else { return [] }
        return try database.dbWriter.read { db in
            try Row.fetchAll(db, sql: "SELECT gallery_id, title, artists FROM works ORDER BY id")
        }.map(SavedWorkEntity.init(row:))
    }

    func folders(matching text: String? = nil) throws -> [LibraryFolderEntity] {
        guard !safeMode else { return [] }
        let all = try database.listFolders().map(LibraryFolderEntity.init(folder:))
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return all }
        return all.filter { $0.name.localizedCaseInsensitiveContains(text) }
    }

    func folders(ids: [String]) throws -> [LibraryFolderEntity] {
        let wanted = Set(ids)
        return try folders().filter { wanted.contains($0.id) }
    }

    func folder(_ entity: LibraryFolderEntity) throws -> Folder {
        guard !safeMode else { throw closedReason }
        guard let folder = try database.listFolders().first(where: { $0.id.map(String.init) == entity.id }) else { throw SiriError.notFound }
        return folder
    }

    enum Added: Equatable { case saved, added, already }

    /// Puts a work in a folder, saving it first when it is not in the library yet. Smart folders fill themselves and take nothing.
    @MainActor func add(number: Int64, to folder: LibraryFolderEntity, env: AppEnvironment) throws -> Added {
        guard !safeMode else { throw closedReason }
        let target = try self.folder(folder)
        guard let folderID = target.id else { throw SiriError.notFound }
        guard !target.isSmart else { throw SiriError.smartFolder }
        var saved = false
        if try database.getWork(galleryId: number) == nil {
            _ = try ContentBookmarkAction.save(id: number, gallery: nil, env: env)
            saved = true
        } else if try database.folderIDs(galleryId: number).contains(folderID) {
            return .already
        }
        try database.addWork(galleryId: number, folderID: folderID)
        if saved { env.startCoverQueue() }
        return saved ? .saved : .added
    }

    /// Saves works given as numbers or share links to the library's usual folder. Returns the numbers newly saved.
    @MainActor func save(text: String, env: AppEnvironment) throws -> (saved: [Int64], already: [Int64]) {
        guard !safeMode else { throw closedReason }
        let ids = GalleryIDParser.parse(text)
        guard !ids.isEmpty else { throw SiriError.noWork }
        var saved: [Int64] = [], already: [Int64] = []
        for id in ids {
            if case .unchanged = try ContentBookmarkAction.save(id: id, gallery: nil, env: env) { already.append(id) } else { saved.append(id) }
        }
        if !saved.isEmpty { env.startCoverQueue() }
        return (saved, already)
    }
}

// MARK: - Learning mode

/// The AI lab's gems, cards and cheat sheet, and the 2D course's streak. Learning mode keeps nothing private, so these need no unlocking.
@MainActor struct SiriLearning {
    let store: LabStore
    let study: StudyStore?

    var gems: Int { store.balance }

    var streak: Int {
        StudySummary(curriculum: .init(units: []), progress: [:], days: (try? study?.days()) ?? []).streak
    }

    /// The AI lab's next card to play.
    var next: LabEpisode? { store.next }
    var finished: Bool { store.finished }

    func episodes() -> [LabEpisodeEntity] {
        store.course.episodes.map { LabEpisodeEntity(episode: $0, state: store.state($0)) }
    }

    /// The cheat sheet's rows in the sections already opened by a card; the rest stay hidden as on screen.
    func sheetEntries() -> [CheatSheetEntryEntity] {
        guard let edition = store.edition else { return [] }
        return edition.sections.filter(store.opened).flatMap { section in
            section.rows.enumerated().map { CheatSheetEntryEntity(section: section, index: $0.offset, row: $0.element) }
        }
    }
}

// MARK: - Places

/// Where an intent asked the app to go, waiting until the screen that shows it is there to take it.
@MainActor @Observable final class SiriNavigator {
    static let shared = SiriNavigator()
    /// A tab of the library.
    var tab: AppTab?
    /// A comics folder, by id, opened from Saved.
    var folder: Int64?
    /// Words to search saved comics for, shown as Saved's search results.
    var search: String?
    /// A Settings page.
    var settings: SettingsCategory?
    /// A comic to open in the reader.
    var work: Int64?
    /// An AI lab card to play.
    var episode: String?

    /// Opens the library in a mode, and on a tab, from wherever the app is: the home scene, learning mode or the library.
    func showLibrary(env: AppEnvironment, mode: AppMode? = nil, tab: AppTab? = nil) async {
        if let mode, env.mode != mode { env.mode = mode }
        if let tab { self.tab = tab }
        await Self.settleHome()
        let stage = HomeStage.shared
        if stage.enabled, stage.place == .home { stage.travelQuickly?(.library) }
        else if StudyMode.shared.active { StudyMode.shared.leave() }
    }

    /// Opens learning mode: on the course last used, on a course, or on one of the AI lab's tabs.
    func showLearning(course: String? = nil, labTab: LabTab? = nil) async {
        await Self.settleHome()
        let stage = HomeStage.shared, mode = StudyMode.shared
        if stage.enabled, stage.place == .home {
            stage.travelQuickly?(.study)
            // Arriving puts the course last used on screen; what was asked for goes on top of it.
            try? await Task.sleep(for: .milliseconds(400))
        }
        if let course, course != LearningCourse.labID {
            mode.open(course)
        } else if let labTab {
            mode.enterLab(labTab)
        } else if course == LearningCourse.labID {
            mode.enterLab()
        }
        if !mode.active, !stage.cross(to: .study) { withAnimation(.snappy(duration: 0.35)) { mode.active = true } }
    }

    /// A journey can't start while the opening blur plays or another journey runs; an app started by Siri waits for it.
    private static func settleHome() async {
        let stage = HomeStage.shared
        guard stage.enabled else { return }
        for _ in 0..<80 where !stage.introFinished || stage.moving {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
}
