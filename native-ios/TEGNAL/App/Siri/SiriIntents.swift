import AppIntents
import Foundation

// What Siri, Shortcuts, Spotlight and the Action button can do in the app.
//
// Privacy: anything that opens or names part of the comics library asks for the device to be unlocked
// (`requiresLocalDeviceAuthentication`: unlocked, on this device), says no title it was not asked for, and shows no cover. Learning mode keeps nothing
// private, so its answers work from the Lock Screen. Safe Mode closes the comics library to every intent.

// MARK: - Viewing mode

struct OpenViewingModeIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Viewing Mode"
    static let description = IntentDescription("Opens viewing mode, in comics, image or video mode.")
    static let openAppWhenRun = true
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresLocalDeviceAuthentication

    @Parameter(title: "Mode", description: "Comics, image or video mode. Leave empty for the mode used last.")
    var mode: ViewingModeAppEnum?

    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$mode)") }

    init() {}
    init(mode: ViewingModeAppEnum?) { self.mode = mode }

    @MainActor func perform() async throws -> some IntentResult {
        await SiriNavigator.shared.showLibrary(env: try SiriBridge.env(), mode: mode?.mode)
        return .result()
    }
}

struct OpenLibraryTabIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Library Tab"
    static let description = IntentDescription("Opens Saved, Explore, Tags, Smart or Settings in viewing mode.")
    static let openAppWhenRun = true
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresLocalDeviceAuthentication

    @Parameter(title: "Tab")
    var tab: LibraryTabAppEnum
    @Parameter(title: "Mode", description: "The viewing mode to open it in. Leave empty for the current one.")
    var mode: ViewingModeAppEnum?

    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$tab) in \(\.$mode)") }

    init() {}
    init(tab: LibraryTabAppEnum, mode: ViewingModeAppEnum? = nil) { self.tab = tab; self.mode = mode }

    @MainActor func perform() async throws -> some IntentResult {
        await SiriNavigator.shared.showLibrary(env: try SiriBridge.env(), mode: mode?.mode, tab: tab.tab)
        return .result()
    }
}

struct OpenFolderIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Folder"
    static let description = IntentDescription("Opens a folder of saved comics.")
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresLocalDeviceAuthentication

    @Parameter(title: "Folder")
    var target: LibraryFolderEntity

    init() {}
    init(target: LibraryFolderEntity) { self.target = target }

    @MainActor func perform() async throws -> some IntentResult {
        let env = try SiriBridge.env()
        let folder = try SiriBridge.library().folder(target)
        SiriNavigator.shared.folder = folder.id
        await SiriNavigator.shared.showLibrary(env: env, mode: .manga, tab: .folders)
        return .result()
    }
}

struct OpenSavedWorkIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Saved Work"
    static let description = IntentDescription("Opens a comic in the reader.")
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresLocalDeviceAuthentication

    @Parameter(title: "Work")
    var target: SavedWorkEntity

    init() {}
    init(target: SavedWorkEntity) { self.target = target }

    @MainActor func perform() async throws -> some IntentResult {
        let env = try SiriBridge.env()
        guard !env.adultModesClosed else { throw env.booruSafeMode ? SiriError.safeMode : SiriError.censor }
        await SiriNavigator.shared.showLibrary(env: env, mode: .manga)
        SiriNavigator.shared.work = target.galleryID
        return .result()
    }
}

struct ContinueReadingIntent: AppIntent {
    static let title: LocalizedStringResource = "Continue Reading"
    static let description = IntentDescription("Opens the comic you read last, where you left off.")
    static let openAppWhenRun = true
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresLocalDeviceAuthentication

    init() {}

    /// The comic read last: the top of the recently read list, else the saved work opened last.
    @MainActor static func lastRead(env: AppEnvironment) throws -> Int64? {
        guard !env.adultModesClosed else { throw env.booruSafeMode ? SiriError.safeMode : SiriError.censor }
        if let recent = env.recentWorks.entries.first { return recent.id }
        return try SiriBridge.library().lastOpened()?.galleryID
    }

    @MainActor func perform() async throws -> some IntentResult {
        let env = try SiriBridge.env()
        guard let id = try Self.lastRead(env: env) else { throw SiriError.nothingToContinue }
        await SiriNavigator.shared.showLibrary(env: env, mode: .manga)
        SiriNavigator.shared.work = id
        return .result()
    }
}

/// Finds saved comics and hands them on, as Shortcuts and Siri use them; it opens nothing.
struct FindSavedWorksIntent: AppIntent {
    static let title: LocalizedStringResource = "Find Saved Works"
    static let description = IntentDescription("Finds saved comics by title, artist or work number.")
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresLocalDeviceAuthentication

    @Parameter(title: "Search Text")
    var text: String

    static var parameterSummary: some ParameterSummary { Summary("Find saved works matching \(\.$text)") }

    init() {}
    init(text: String) { self.text = text }

    func perform() async throws -> some ReturnsValue<[SavedWorkEntity]> & ProvidesDialog {
        let library = try await SiriBridge.library()
        guard !library.safeMode else { throw library.closedReason }
        let found = try library.works(matching: text)
        // Only the count is said; the titles are in the result for the shortcut or Siri to show once asked.
        return .result(value: found, dialog: found.isEmpty ? siriDialog("siri.dialog.found.none") : siriDialog("siri.dialog.found", String(found.count)))
    }
}

/// Shows Saved's search results for words, in the app.
@available(iOS 17.2, *)
struct SearchLibraryIntent: ShowInAppSearchResultsIntent {
    static let title: LocalizedStringResource = "Search Saved Works"
    static let description = IntentDescription("Shows the saved comics that match, in the app.")
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresLocalDeviceAuthentication
    static let searchScopes: [StringSearchScope] = [.general]

    @Parameter(title: "Search Text")
    var criteria: StringSearchCriteria

    init() {}
    init(text: String) { criteria = StringSearchCriteria(term: text) }

    @MainActor func perform() async throws -> some IntentResult {
        let env = try SiriBridge.env()
        guard !env.adultModesClosed else { throw env.booruSafeMode ? SiriError.safeMode : SiriError.censor }
        let term = criteria.term.trimmingCharacters(in: .whitespacesAndNewlines)
        if !term.isEmpty { SiriNavigator.shared.search = term }
        await SiriNavigator.shared.showLibrary(env: env, mode: .manga, tab: .folders)
        return .result()
    }
}

struct AddToFolderIntent: AppIntent {
    static let title: LocalizedStringResource = "Add to Folder"
    static let description = IntentDescription("Adds a comic to a folder, saving it to your library first if needed.")
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresLocalDeviceAuthentication

    @Parameter(title: "Work", description: "A saved comic, or the one on screen.")
    var work: SavedWorkEntity
    @Parameter(title: "Folder")
    var folder: LibraryFolderEntity

    static var parameterSummary: some ParameterSummary { Summary("Add \(\.$work) to \(\.$folder)") }

    init() {}
    init(work: SavedWorkEntity, folder: LibraryFolderEntity) { self.work = work; self.folder = folder }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let env = try SiriBridge.env()
        let outcome = try SiriBridge.library().add(number: work.galleryID, to: folder, env: env)
        // The folder was named by the person; the work is not, so the reply names only the folder.
        switch outcome {
        case .saved: return .result(dialog: siriDialog("siri.dialog.addedSaved", folder.name))
        case .added: return .result(dialog: siriDialog("siri.dialog.added", folder.name))
        case .already: return .result(dialog: siriDialog("siri.dialog.alreadyInFolder", folder.name))
        }
    }
}

/// Saves works given by number or share link, as the share sheet does.
struct SaveWorkIntent: AppIntent {
    static let title: LocalizedStringResource = "Save Work"
    static let description = IntentDescription("Saves comics to your library from work numbers or share links.")
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresLocalDeviceAuthentication

    @Parameter(title: "Work Number or Link", description: "A work number, or a link shared from a comics website.")
    var link: String

    static var parameterSummary: some ParameterSummary { Summary("Save \(\.$link) to the library") }

    init() {}
    init(link: String) { self.link = link }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let env = try SiriBridge.env()
        let result = try SiriBridge.library().save(text: link, env: env)
        if result.saved.isEmpty { return .result(dialog: siriDialog("siri.dialog.alreadySaved")) }
        return .result(dialog: siriDialog("siri.dialog.saved", String(result.saved.count)))
    }
}

/// Starts downloading a work given by number or share link, as the reader's Download does.
struct DownloadWorkIntent: AppIntent {
    static let title: LocalizedStringResource = "Download Work"
    static let description = IntentDescription("Starts downloading a comic from its work number or share link.")
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresLocalDeviceAuthentication

    @Parameter(title: "Work Number or Link", description: "A work number, or a link shared from a comics website.")
    var link: String

    static var parameterSummary: some ParameterSummary { Summary("Download \(\.$link)") }

    init() {}
    init(link: String) { self.link = link }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let env = try SiriBridge.env()
        guard !env.adultModesClosed else { throw env.booruSafeMode ? SiriError.safeMode : SiriError.censor }
        guard env.isSiteVerified else { throw SiriError.noSite }
        guard let id = GalleryIDParser.parse(link).first else { throw SiriError.noWork }
        let gallery = try await SiteFallbackContent.shared.gallery(id)
        DownloadStore.shared.enqueue(gallery)
        return .result(dialog: siriDialog("siri.dialog.downloading"))
    }
}

struct OpenSettingsPageIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Settings Page"
    static let description = IntentDescription("Opens TEGNAL’s settings, or one of their pages.")
    static let openAppWhenRun = true
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresLocalDeviceAuthentication

    @Parameter(title: "Page")
    var page: SettingsPageAppEnum?

    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$page) settings") }

    init() {}
    init(page: SettingsPageAppEnum?) { self.page = page }

    @MainActor func perform() async throws -> some IntentResult {
        if let page { SiriNavigator.shared.settings = page.category }
        await SiriNavigator.shared.showLibrary(env: try SiriBridge.env(), tab: .settings)
        return .result()
    }
}

// MARK: - Learning mode

struct OpenLearningModeIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Learning Mode"
    static let description = IntentDescription("Opens learning mode on the course you used last.")
    static let openAppWhenRun = true

    init() {}

    @MainActor func perform() async throws -> some IntentResult {
        await SiriNavigator.shared.showLearning()
        return .result()
    }
}

struct OpenLabPlaceIntent: AppIntent {
    static let title: LocalizedStringResource = "Open AI Lab Tab"
    static let description = IntentDescription("Opens the AI Lab’s cards, flops, courses, shop or cheat sheet.")
    static let openAppWhenRun = true

    @Parameter(title: "Tab")
    var place: LabPlaceAppEnum

    static var parameterSummary: some ParameterSummary { Summary("Open the AI Lab’s \(\.$place)") }

    init() {}
    init(place: LabPlaceAppEnum) { self.place = place }

    @MainActor func perform() async throws -> some IntentResult {
        await SiriNavigator.shared.showLearning(labTab: place.tab)
        return .result()
    }
}

struct OpenCourseIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Course"
    static let description = IntentDescription("Opens a learning course. A course you don’t own yet opens in the course list, where it’s sold.")

    @Parameter(title: "Course")
    var target: LearningCourseEntity

    init() {}
    init(target: LearningCourseEntity) { self.target = target }

    @MainActor func perform() async throws -> some IntentResult {
        // A course not bought yet opens the lab's course list, where it is sold.
        await SiriNavigator.shared.showLearning(course: target.id)
        return .result()
    }
}

struct OpenEpisodeIntent: OpenIntent {
    static let title: LocalizedStringResource = "Play AI Lab Card"
    static let description = IntentDescription("Plays one of the AI Lab’s cards that is open.")

    @Parameter(title: "Card")
    var target: LabEpisodeEntity

    init() {}
    init(target: LabEpisodeEntity) { self.target = target }

    @MainActor func perform() async throws -> some IntentResult {
        guard target.playable else { throw SiriError.locked }
        await SiriNavigator.shared.showLearning(labTab: .deck)
        SiriNavigator.shared.episode = target.id
        return .result()
    }
}

/// Plays the AI lab's next card.
struct ContinueLessonIntent: AppIntent {
    static let title: LocalizedStringResource = "Continue Lesson"
    static let description = IntentDescription("Plays the AI Lab’s next card.")
    static let openAppWhenRun = true

    init() {}

    @MainActor func perform() async throws -> some IntentResult {
        let learning = try SiriBridge.learning()
        await SiriNavigator.shared.showLearning(labTab: .deck)
        if let next = learning.next { SiriNavigator.shared.episode = next.id }
        return .result()
    }
}

struct GemBalanceIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Gem Balance"
    static let description = IntentDescription("Tells how many gems you have.")

    init() {}

    @MainActor func perform() async throws -> some ReturnsValue<Int> & ProvidesDialog {
        let gems = try SiriBridge.learning().gems
        return .result(value: gems, dialog: siriDialog("siri.dialog.gems", String(gems)))
    }
}

struct StudyStreakIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Study Streak"
    static let description = IntentDescription("Tells how many days in a row you’ve studied 2D AI.")

    init() {}

    @MainActor func perform() async throws -> some ReturnsValue<Int> & ProvidesDialog {
        let streak = try SiriBridge.learning().streak
        return .result(value: streak, dialog: streak == 0 ? siriDialog("siri.dialog.streak.none") : siriDialog("siri.dialog.streak", String(streak)))
    }
}

struct NextLessonIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Next Lesson"
    static let description = IntentDescription("Tells which AI Lab card comes next.")

    init() {}

    @MainActor func perform() async throws -> some ReturnsValue<LabEpisodeEntity?> & ProvidesDialog {
        let learning = try SiriBridge.learning()
        guard let next = learning.next else {
            return .result(value: nil, dialog: siriDialog(learning.finished ? "siri.dialog.next.finished" : "siri.dialog.next.none"))
        }
        let entity = LabEpisodeEntity(episode: next, state: learning.store.state(next))
        return .result(value: entity, dialog: siriDialog("siri.dialog.next", String(next.number), entity.title))
    }
}

/// Reads a row of the AI lab's cheat sheet aloud: the tool it picks for a job, and why.
struct LookUpCheatSheetIntent: AppIntent {
    static let title: LocalizedStringResource = "Look Up in Cheat Sheet"
    static let description = IntentDescription("Tells which tool the AI Lab’s cheat sheet recommends for a job.")

    @Parameter(title: "Job")
    var entry: CheatSheetEntryEntity

    static var parameterSummary: some ParameterSummary { Summary("Look up \(\.$entry) in the cheat sheet") }

    init() {}
    init(entry: CheatSheetEntryEntity) { self.entry = entry }

    func perform() async throws -> some ReturnsValue<String> & ProvidesDialog {
        let reply = entry.why.isEmpty ? L10n.text("siri.dialog.sheet", entry.task, entry.pick) : L10n.text("siri.dialog.sheet.why", entry.task, entry.pick, entry.why)
        return .result(value: entry.pick, dialog: IntentDialog("\(reply)"))
    }
}

// MARK: - Apple Intelligence schemas (iOS 27)

/// Siri's system search, answered with Saved's search results. iOS 27 gives the system domain its in-app search.
@available(iOS 27.0, *)
@AppIntent(schema: .system.searchInApp)
struct SystemSearchLibraryIntent: ShowInAppSearchResultsIntent {
    static let searchScopes: [StringSearchScope] = [.general]
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresLocalDeviceAuthentication
    var criteria: StringSearchCriteria

    @MainActor func perform() async throws -> some IntentResult {
        let env = try SiriBridge.env()
        guard !env.adultModesClosed else { throw env.booruSafeMode ? SiriError.safeMode : SiriError.censor }
        let term = criteria.term.trimmingCharacters(in: .whitespacesAndNewlines)
        if !term.isEmpty { SiriNavigator.shared.search = term }
        await SiriNavigator.shared.showLibrary(env: env, mode: .manga, tab: .folders)
        return .result()
    }
}
