import AppIntents
import CoreSpotlight
import GRDB

// The things Siri and Shortcuts can name. Library entities carry words only, never a cover: the library can be adult-oriented,
// and an intent that shows them asks for the device to be unlocked first (SiriIntents.swift).

// MARK: - Saved comics

struct SavedWorkEntity: AppEntity, Identifiable {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Saved Work")
    static let defaultQuery = SavedWorkQuery()

    /// The work's number, which names it on every connected website.
    let id: String
    @Property(title: "Title") var title: String
    @Property(title: "Artists") var artists: String
    @Property(title: "Work Number") var number: Int
    /// In the library. A work on screen in the reader need not be.
    var saved: Bool

    var galleryID: Int64 { Int64(id) ?? Int64(number) }

    init(number: Int64, title: String?, artists: String?, saved: Bool) {
        id = String(number)
        self.saved = saved
        let named = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.title = named.isEmpty ? "#\(number)" : named
        self.artists = artists ?? ""
        self.number = Int(number)
    }

    init(work: Work) { self.init(number: work.galleryId, title: work.title, artists: work.artists, saved: true) }
    init(unsaved number: Int64, title: String? = nil) { self.init(number: number, title: title, artists: nil, saved: false) }
    init(row: Row) { self.init(number: row["gallery_id"], title: row["title"], artists: row["artists"], saved: true) }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: artists.isEmpty ? "#\(id)" : "\(artists)", image: .init(systemName: "book.closed"))
    }
}

struct SavedWorkQuery: EntityStringQuery {
    func entities(for identifiers: [SavedWorkEntity.ID]) async throws -> [SavedWorkEntity] {
        try await SiriBridge.library().works(numbers: identifiers)
    }
    func entities(matching string: String) async throws -> [SavedWorkEntity] {
        try await SiriBridge.library().works(matching: string)
    }
    func suggestedEntities() async throws -> [SavedWorkEntity] {
        try await SiriBridge.library().recentWorks()
    }
}

/// Saved works reach Spotlight and Siri's index only while Settings › Privacy & Security allows it (SiriLibraryIndex).
@available(iOS 18.0, *)
extension SavedWorkEntity: IndexedEntity {
    var attributeSet: CSSearchableItemAttributeSet {
        let set = CSSearchableItemAttributeSet(contentType: .content)
        set.title = title
        set.displayName = title
        if !artists.isEmpty { set.contentDescription = artists; set.keywords = artists.components(separatedBy: ", ") }
        set.identifier = id
        return set
    }
}

// MARK: - Folders

struct LibraryFolderEntity: AppEntity, Identifiable {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Folder")
    static let defaultQuery = LibraryFolderQuery()

    let id: String
    @Property(title: "Name") var name: String
    @Property(title: "Number of Works") var workCount: Int
    var isSmart: Bool

    init(id: String, name: String, workCount: Int, isSmart: Bool) {
        self.id = id
        self.isSmart = isSmart
        self.name = name
        self.workCount = workCount
    }

    init(folder: Folder) { self.init(id: folder.id.map(String.init) ?? "", name: folder.plainName, workCount: folder.workCount, isSmart: folder.isSmart) }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(L10n.text("siri.folder.works", String(workCount)))",
                              image: .init(systemName: isSmart ? "gearshape.2" : "folder.fill"))
    }
}

struct LibraryFolderQuery: EntityStringQuery {
    func entities(for identifiers: [LibraryFolderEntity.ID]) async throws -> [LibraryFolderEntity] {
        try await SiriBridge.library().folders(ids: identifiers)
    }
    func entities(matching string: String) async throws -> [LibraryFolderEntity] {
        try await SiriBridge.library().folders(matching: string)
    }
    func suggestedEntities() async throws -> [LibraryFolderEntity] {
        try await SiriBridge.library().folders()
    }
}

@available(iOS 18.0, *)
extension LibraryFolderEntity: IndexedEntity {
    var attributeSet: CSSearchableItemAttributeSet {
        let set = CSSearchableItemAttributeSet(contentType: .folder)
        set.title = name
        set.displayName = name
        set.identifier = id
        return set
    }
}

// MARK: - Learning mode

/// One of the AI lab's cards (an episode of the course).
struct LabEpisodeEntity: AppEntity, Identifiable {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "AI Lab Card")
    static let defaultQuery = LabEpisodeQuery()

    let id: String
    @Property(title: "Title") var title: String
    @Property(title: "Card Number") var number: Int
    @Property(title: "Completed") var done: Bool
    var playable: Bool

    init(id: String, number: Int, title: String, done: Bool, playable: Bool) {
        self.id = id
        self.playable = playable
        self.title = title
        self.number = number
        self.done = done
    }

    @MainActor init(episode: LabEpisode, state: LabStore.CardState) {
        let name = episode.name.map { "\($0.text) · " } ?? ""
        self.init(id: episode.id, number: episode.number, title: name + episode.title.text, done: state == .earned, playable: state != .locked)
    }

    var displayRepresentation: DisplayRepresentation {
        let state = done ? "siri.episode.done" : playable ? "siri.episode.open" : "siri.episode.locked"
        return DisplayRepresentation(title: "\(number). \(title)", subtitle: "\(L10n.text(state))",
                                     image: .init(systemName: done ? "checkmark.seal.fill" : playable ? "rectangle.stack.fill" : "lock.fill"))
    }
}

struct LabEpisodeQuery: EntityStringQuery {
    func entities(for identifiers: [LabEpisodeEntity.ID]) async throws -> [LabEpisodeEntity] {
        let all = try await MainActor.run { try SiriBridge.learning().episodes() }
        return all.filter { identifiers.contains($0.id) }
    }
    func entities(matching string: String) async throws -> [LabEpisodeEntity] {
        let all = try await MainActor.run { try SiriBridge.learning().episodes() }
        return all.filter { $0.title.localizedCaseInsensitiveContains(string) || String($0.number) == string }
    }
    func suggestedEntities() async throws -> [LabEpisodeEntity] {
        try await MainActor.run { try SiriBridge.learning().episodes() }.filter(\.playable)
    }
}

/// A course of learning mode: the AI lab, 2D AI 배우기, and the courses bought or imported.
struct LearningCourseEntity: AppEntity, Identifiable {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Learning Course")
    static let defaultQuery = LearningCourseQuery()

    let id: String
    @Property(title: "Title") var title: String
    var owned: Bool

    init(id: String, title: String, owned: Bool) {
        self.id = id
        self.owned = owned
        self.title = title
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: owned ? nil : "\(L10n.text("siri.course.inShop"))", image: .init(systemName: "graduationcap.fill"))
    }

    @MainActor static func all() -> [LearningCourseEntity] {
        let courses = LearningCourses.shared
        return courses.all.map { LearningCourseEntity(id: $0.id, title: $0.title, owned: courses.owned($0)) }
    }
}

struct LearningCourseQuery: EntityStringQuery {
    func entities(for identifiers: [LearningCourseEntity.ID]) async throws -> [LearningCourseEntity] {
        await MainActor.run { LearningCourseEntity.all() }.filter { identifiers.contains($0.id) }
    }
    func entities(matching string: String) async throws -> [LearningCourseEntity] {
        await MainActor.run { LearningCourseEntity.all() }.filter { $0.title.localizedCaseInsensitiveContains(string) }
    }
    func suggestedEntities() async throws -> [LearningCourseEntity] {
        await MainActor.run { LearningCourseEntity.all() }
    }
}

/// A job on the AI lab's cheat sheet and the tool it recommends for it now.
struct CheatSheetEntryEntity: AppEntity, Identifiable {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Cheat Sheet Entry")
    static let defaultQuery = CheatSheetEntryQuery()

    let id: String
    @Property(title: "Job") var task: String
    @Property(title: "Recommended Tool") var pick: String
    @Property(title: "Why") var why: String
    @Property(title: "Section") var section: String

    init(id: String, task: String, pick: String, why: String, section: String) {
        self.id = id
        self.task = task
        self.pick = pick
        self.why = why
        self.section = section
    }

    init(section: LabSheetSection, index: Int, row: LabSheetRow) {
        self.init(id: "\(section.id)/\(index)", task: row.task.text, pick: row.pick, why: row.why?.text ?? "", section: section.title.text)
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(task)", subtitle: "\(pick)", image: .init(systemName: "doc.text.fill"))
    }
}

struct CheatSheetEntryQuery: EntityStringQuery {
    private func all() async throws -> [CheatSheetEntryEntity] { try await MainActor.run { try SiriBridge.learning().sheetEntries() } }
    func entities(for identifiers: [CheatSheetEntryEntity.ID]) async throws -> [CheatSheetEntryEntity] {
        try await all().filter { identifiers.contains($0.id) }
    }
    func entities(matching string: String) async throws -> [CheatSheetEntryEntity] {
        let words = string.split(whereSeparator: \.isWhitespace).map(String.init)
        return try await all().filter { entry in
            words.contains { entry.task.localizedCaseInsensitiveContains($0) || entry.section.localizedCaseInsensitiveContains($0) || entry.pick.localizedCaseInsensitiveContains($0) }
        }
    }
    func suggestedEntities() async throws -> [CheatSheetEntryEntity] { try await all() }
}

// MARK: - Fixed choices

/// The three ways of viewing.
enum ViewingModeAppEnum: String, AppEnum {
    case comics, images, videos
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Viewing Mode")
    static let caseDisplayRepresentations: [ViewingModeAppEnum: DisplayRepresentation] = [
        .comics: DisplayRepresentation(title: "Comics Mode", image: .init(systemName: "book"), synonyms: ["Comics"]),
        .images: DisplayRepresentation(title: "Image Mode", image: .init(systemName: "photo"), synonyms: ["Images"]),
        .videos: DisplayRepresentation(title: "Video Mode", image: .init(systemName: "play.rectangle"), synonyms: ["Videos"]),
    ]
    var mode: AppMode { switch self { case .comics: .manga; case .images: .booru; case .videos: .video } }
}

/// The library's tabs, the same in every viewing mode.
enum LibraryTabAppEnum: String, AppEnum {
    case saved, explore, tags, smart, settings
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Library Tab")
    static let caseDisplayRepresentations: [LibraryTabAppEnum: DisplayRepresentation] = [
        .saved: DisplayRepresentation(title: "Saved", image: .init(systemName: "folder.fill"), synonyms: ["Library"]),
        .explore: DisplayRepresentation(title: "Explore", image: .init(systemName: "globe"), synonyms: ["Browse"]),
        .tags: DisplayRepresentation(title: "Tags", image: .init(systemName: "tag")),
        .smart: DisplayRepresentation(title: "Smart", image: .init(systemName: "apple.intelligence"), synonyms: ["Recommendations"]),
        .settings: DisplayRepresentation(title: "Settings", image: .init(systemName: "gearshape")),
    ]
    var tab: AppTab { switch self { case .saved: .folders; case .explore: .works; case .tags: .artists; case .smart: .insights; case .settings: .settings } }
}

/// The AI lab's tabs.
enum LabPlaceAppEnum: String, AppEnum {
    case deck, fails, courses, shop, sheet
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "AI Lab Tab")
    static let caseDisplayRepresentations: [LabPlaceAppEnum: DisplayRepresentation] = [
        .deck: DisplayRepresentation(title: "lab.tab.deck", image: .init(systemName: "rectangle.stack.fill"), synonyms: ["Card Deck"]),
        .fails: DisplayRepresentation(title: "lab.tab.fails", image: .init(systemName: "photo.fill"), synonyms: ["Flop Gallery"]),
        .courses: DisplayRepresentation(title: "lab.tab.courses", image: .init(systemName: "square.stack.3d.up.fill")),
        .shop: DisplayRepresentation(title: "lab.tab.shop", image: .init(systemName: "bag.fill"), synonyms: ["Store"]),
        .sheet: DisplayRepresentation(title: "lab.tab.sheet", image: .init(systemName: "doc.text.fill"), synonyms: ["Tool Guide"]),
    ]
    var tab: LabTab { LabTab(rawValue: rawValue) ?? .deck }
}

/// The pages of Settings.
enum SettingsPageAppEnum: String, AppEnum {
    case browsing, viewer, appearance, language, library, importData, taste, addons, start, privacy, network, help, playback, usage
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Settings Page")
    static let caseDisplayRepresentations: [SettingsPageAppEnum: DisplayRepresentation] = [
        .browsing: DisplayRepresentation(title: "Explore & Search", image: .init(systemName: "magnifyingglass")),
        .viewer: DisplayRepresentation(title: "Viewer", image: .init(systemName: "book.fill")),
        .appearance: DisplayRepresentation(title: "Appearance & Layout", image: .init(systemName: "square.grid.2x2.fill")),
        .language: DisplayRepresentation(title: "Language & Translation", image: .init(systemName: "character.bubble.fill")),
        .library: DisplayRepresentation(title: "Library & Storage", image: .init(systemName: "externaldrive.fill")),
        .importData: DisplayRepresentation(title: "Import Data", image: .init(systemName: "square.and.arrow.down.fill")),
        .taste: DisplayRepresentation(title: "Taste Analysis", image: .init(systemName: "sparkles")),
        .addons: DisplayRepresentation(title: "Add-ons", image: .init(systemName: "puzzlepiece.extension.fill")),
        .start: DisplayRepresentation(title: "Start & Safe Mode", image: .init(systemName: "power")),
        .privacy: DisplayRepresentation(title: "Privacy & Security", image: .init(systemName: "hand.raised.fill")),
        .network: DisplayRepresentation(title: "Network", image: .init(systemName: "globe")),
        .help: DisplayRepresentation(title: "Help & About", image: .init(systemName: "questionmark")),
        .playback: DisplayRepresentation(title: "Video Playback", image: .init(systemName: "play.rectangle.fill")),
        .usage: DisplayRepresentation(title: "usage.title", image: .init(systemName: "hourglass"), synonyms: ["Statistics"]),
    ]
    var category: SettingsCategory { SettingsCategory(rawValue: rawValue) ?? .help }
}
