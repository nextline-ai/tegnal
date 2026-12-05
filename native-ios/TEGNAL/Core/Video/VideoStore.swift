import Foundation
import GRDB
import Observation

/// A video kept in the library, in a folder or in none.
struct VideoSaved: Identifiable, Hashable, Sendable {
    var item: VideoItem
    var savedAt: Date
    var folderID: String
    var id: String { item.id }
}

struct VideoFolder: Identifiable, Hashable, Sendable {
    /// Saved videos filed nowhere: shown as a folder, as the other libraries show theirs.
    static let unfiledID = ""
    /// Downloaded videos saved nowhere else: shown as a folder while it holds any, as comics keeps
    /// its Downloads folder. It has no row of its own; a video is in it by this folder id.
    static let downloadsID = "downloads"
    var id: String
    var name: String
    var position: Int
    var color: Int64 = FolderPalette.blue
    /// The website the folder belongs to; empty for a global one, shown whichever website is chosen.
    var site = ""
    var isGlobal: Bool { site.isEmpty }
    var isUnfiled: Bool { id == Self.unfiledID }
    var isDownloads: Bool { id == Self.downloadsID }
    func recolored(_ color: Int64) -> VideoFolder {
        var folder = self
        folder.color = color
        return folder
    }
}

/// Something kept in the Tags tab to open again: a tag, one of the website's categories, or a search.
struct VideoTopic: Identifiable, Hashable, Codable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable { case tag, category, search }
    var kind: Kind
    var name: String
    /// A category's number on the website; empty otherwise.
    var ref = ""
    var id: String { kind.rawValue + ":" + name.lowercased() }
}

/// What the person keeps coming back to, learned on this device from what they watch.
struct VideoInterest: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable { case person, category, tag }
    var kind: Kind
    var name: String
    /// A person as the website names them, or a category's number.
    var payload: Data?
    var weight: Double
    var id: String { kind.rawValue + ":" + name.lowercased() }
}

/// A video that was played, and where it was left.
struct VideoWatch: Identifiable, Hashable, Sendable {
    var item: VideoItem
    var watchedAt: Date
    var position: Double
    var duration: Double
    var id: String { item.id }
    var fraction: Double { duration > 0 ? min(1, max(0, position / duration)) : 0 }
    /// Seen to the end, or near enough that starting over is what is wanted.
    var finished: Bool { duration > 0 && (position >= duration - 15 || fraction >= 0.95) }
    /// Worth offering to carry on with: started, and not finished.
    var resumable: Bool { position >= 10 && !finished }
}

/// Video mode's library: saved videos and their folders, what was watched and where each was left,
/// what plays next, the people followed and past searches. Kept in the image database, so automatic
/// backups carry it. Everything is read into memory once; the lists are a person's own, never large.
@MainActor @Observable
final class VideoStore {
    static let shared = VideoStore()
    private static let historyLimit = 500
    private static let searchLimit = 50

    @ObservationIgnored private var database: DatabaseQueue?
    private(set) var allSaved: [VideoSaved] = []
    /// What the chosen website's library holds. Each connected website keeps its own saved videos,
    /// folders, history and Up Next, as each image server keeps its own; folders made global show
    /// under every one.
    var saved: [VideoSaved] { allSaved.filter { inScope($0.item) } }
    var folders: [VideoFolder] { allFolders.filter { $0.site.isEmpty || sites.isEmpty || $0.site == selectedSite?.id } }
    var history: [VideoWatch] { allHistory.filter { inScope($0.item) } }
    var queue: [VideoItem] { allQueue.filter(inScope) }
    func inScope(_ item: VideoItem) -> Bool { item.origin == nil || sites.isEmpty || item.origin == selectedSite?.id }
    /// Marks a video as the chosen website's, when it enters the library.
    func stamped(_ item: VideoItem) -> VideoItem {
        var item = item
        if item.origin == nil { item.origin = selectedSite?.id }
        return item
    }
    private(set) var allFolders: [VideoFolder] = []
    private(set) var allHistory: [VideoWatch] = []
    private(set) var allQueue: [VideoItem] = []
    private(set) var follows: [VideoPerson] = []
    private(set) var searches: [String] = []
    private(set) var topics: [VideoTopic] = []
    /// The video websites connected, in the person's order, and the one being browsed.
    private(set) var sites: [VideoSite] = []
    private(set) var selectedSiteID = ContentPreferences.defaults.string(forKey: "video.selectedSite") ?? ""
    var selectedSite: VideoSite? { sites.first { $0.id == selectedSiteID } ?? sites.first }
    private(set) var interests: [VideoInterest] = []
    /// The color of the folder for videos filed nowhere; it has no row of its own.
    private(set) var unfiledColor: Int64 = FolderPalette.blue
    // Observed, so a card redraws its saved mark and its watched bar when they change.
    /// Saved videos, leaving out the ones kept only in Downloads: those are not bookmarked.
    private var savedIDs: Set<String> = []
    /// Everything in the saved table, Downloads included.
    private var keptIDs: Set<String> = []
    /// Whether a video is whole on this device. Set where the downloads are known; tests set their own.
    @ObservationIgnored var isDownloaded: (VideoItem) -> Bool = { _ in false }
    /// Deletes a video's download, when the video is deleted from Downloads.
    @ObservationIgnored var deleteDownload: ((VideoItem) -> Void)?
    private var watchByID: [String: VideoWatch] = [:]

    nonisolated static func migrate(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE video_saved(id TEXT PRIMARY KEY, payload BLOB NOT NULL, saved_at REAL NOT NULL, folder_id TEXT NOT NULL DEFAULT '');
            CREATE TABLE video_folders(id TEXT PRIMARY KEY, name TEXT NOT NULL, position INTEGER NOT NULL);
            CREATE TABLE video_history(id TEXT PRIMARY KEY, payload BLOB NOT NULL, watched_at REAL NOT NULL, position REAL NOT NULL, duration REAL NOT NULL);
            CREATE TABLE video_queue(id TEXT PRIMARY KEY, payload BLOB NOT NULL, position INTEGER NOT NULL);
            CREATE TABLE video_follows(id TEXT PRIMARY KEY, payload BLOB NOT NULL, followed_at REAL NOT NULL);
            CREATE TABLE video_searches(query TEXT PRIMARY KEY, used_at REAL NOT NULL);
            """)
    }

    /// Connected websites. Videos kept before sites were connected by address are filed under their kind of website.
    nonisolated static func migrateSites(_ db: Database) throws {
        try db.execute(sql: "CREATE TABLE video_sites(id TEXT PRIMARY KEY, payload BLOB NOT NULL, position INTEGER NOT NULL)")
        let prefix = VideoEngine.tube.rawValue + ":"
        for table in ["video_saved", "video_history", "video_queue", "video_downloads"] {
            guard try db.tableExists(table) else { continue }
            try db.execute(sql: "UPDATE OR REPLACE \(table) SET id = ? || substr(id, instr(id, ':') + 1) WHERE id NOT LIKE ? AND instr(id, ':') > 0", arguments: [prefix, prefix + "%"])
        }
    }

    /// Each website keeps its own folders, as each image server does; the ones made before stay global.
    nonisolated static func migrateFolderSites(_ db: Database) throws {
        try db.execute(sql: "ALTER TABLE video_folders ADD COLUMN site TEXT NOT NULL DEFAULT ''")
    }

    /// Folder colors, the Tags tab's saved names, and what Smart learns from.
    nonisolated static func migrateLibrary(_ db: Database) throws {
        try db.execute(sql: """
            ALTER TABLE video_folders ADD COLUMN color INTEGER NOT NULL DEFAULT \(FolderPalette.blue);
            CREATE TABLE video_topics(id TEXT PRIMARY KEY, payload BLOB NOT NULL, position INTEGER NOT NULL);
            CREATE TABLE video_interests(id TEXT PRIMARY KEY, kind TEXT NOT NULL, name TEXT NOT NULL, payload BLOB, weight REAL NOT NULL, updated_at REAL NOT NULL);
            CREATE TABLE video_settings(key TEXT PRIMARY KEY, value TEXT NOT NULL);
            """)
    }

    init(database: DatabaseQueue? = nil) {
        if let database { attach(database) }
    }

    func attach(_ database: DatabaseQueue) {
        self.database = database
        reload()
    }

    /// Reads everything again, after a restored backup replaced the database's rows.
    func reload() {
        guard let database else { return }
        let decoder = JSONDecoder()
        try? database.read { db in
            allSaved = try Row.fetchAll(db, sql: "SELECT payload, saved_at, folder_id FROM video_saved ORDER BY saved_at DESC").compactMap { row in
                (try? decoder.decode(VideoItem.self, from: row["payload"] as Data)).map {
                    VideoSaved(item: $0, savedAt: Date(timeIntervalSince1970: row["saved_at"]), folderID: row["folder_id"])
                }
            }
            let folderSites = try db.columns(in: "video_folders").contains { $0.name == "site" }
            allFolders = try Row.fetchAll(db, sql: "SELECT * FROM video_folders ORDER BY position, name").map {
                VideoFolder(id: $0["id"], name: $0["name"], position: $0["position"], color: $0["color"], site: folderSites ? $0["site"] : "")
            }
            topics = try Row.fetchAll(db, sql: "SELECT payload FROM video_topics ORDER BY position").compactMap {
                try? decoder.decode(VideoTopic.self, from: $0["payload"] as Data)
            }
            interests = try Row.fetchAll(db, sql: "SELECT kind, name, payload, weight FROM video_interests ORDER BY weight DESC").compactMap { row in
                VideoInterest.Kind(rawValue: row["kind"]).map { VideoInterest(kind: $0, name: row["name"], payload: row["payload"], weight: row["weight"]) }
            }
            sites = try db.tableExists("video_sites") ? Row.fetchAll(db, sql: "SELECT payload FROM video_sites ORDER BY position").compactMap {
                try? decoder.decode(VideoSite.self, from: $0["payload"] as Data)
            } : []
            unfiledColor = try Int64.fetchOne(db, sql: "SELECT CAST(value AS INTEGER) FROM video_settings WHERE key = 'unfiledColor'") ?? FolderPalette.blue
            allHistory = try Row.fetchAll(db, sql: "SELECT payload, watched_at, position, duration FROM video_history ORDER BY watched_at DESC").compactMap { row in
                (try? decoder.decode(VideoItem.self, from: row["payload"] as Data)).map {
                    VideoWatch(item: $0, watchedAt: Date(timeIntervalSince1970: row["watched_at"]), position: row["position"], duration: row["duration"])
                }
            }
            allQueue = try Row.fetchAll(db, sql: "SELECT payload FROM video_queue ORDER BY position").compactMap {
                try? decoder.decode(VideoItem.self, from: $0["payload"] as Data)
            }
            follows = try Row.fetchAll(db, sql: "SELECT payload FROM video_follows ORDER BY followed_at DESC").compactMap {
                try? decoder.decode(VideoPerson.self, from: $0["payload"] as Data)
            }
            searches = try String.fetchAll(db, sql: "SELECT query FROM video_searches ORDER BY used_at DESC LIMIT ?", arguments: [Self.searchLimit])
        }
        // A video's kind of website is one this version reads; anything older is the first kind.
        func settle(_ item: inout VideoItem) { if VideoEngine(rawValue: item.site) == nil { item.site = VideoEngine.tube.rawValue } }
        for index in allSaved.indices { settle(&allSaved[index].item) }
        for index in allHistory.indices { settle(&allHistory[index].item) }
        for index in allQueue.indices { settle(&allQueue[index]) }
        index()
        applySelectedSite()
    }

    // MARK: Websites

    /// Points the reader at the chosen website; with none connected it points nowhere.
    private func applySelectedSite() {
        let site = selectedSite
        guard VideoSources.currentSite != site || site == nil && TubeParser.base.host != "video.invalid" else { return }
        VideoSources.select(site)
        // The tube reader is one for all tube websites: it follows the chosen one.
        if site?.engine ?? .tube == .tube {
            let base = site?.baseURL ?? URL(string: "https://video.invalid")!
            guard TubeParser.base != base else { return }
            TubeParser.base = base
            Task { await TubeClient.shared.accountChanged() }
        }
    }

    /// Connects a website, or returns the one already connected at that address.
    @discardableResult func connect(_ url: URL, name: String = "", engine: VideoEngine) -> VideoSite? {
        guard let home = VideoSite.home(url) else { return nil }
        if let existing = sites.first(where: { $0.baseURL == home }) { select(existing); return existing }
        let site = VideoSite(id: UUID().uuidString, name: name.isEmpty ? VideoSite.domain(of: home) : name, baseURL: home, engine: engine)
        if sites.isEmpty { adopt(into: site) }
        sites.append(site)
        let position = sites.count - 1
        write { try $0.execute(sql: "INSERT OR REPLACE INTO video_sites VALUES (?, ?, ?)", arguments: [site.id, Self.payload(site), position]) }
        select(site)
        return site
    }

    /// A site's name as the app shows it.
    func rename(_ site: VideoSite, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = sites.firstIndex(where: { $0.id == site.id }), sites[index].name != name else { return }
        sites[index].name = name
        let changed = sites[index]
        write { try $0.execute(sql: "UPDATE video_sites SET payload = ? WHERE id = ?", arguments: [Self.payload(changed), changed.id]) }
    }

    /// The first website connected takes what the library already held: it all came from there.
    private func adopt(into site: VideoSite) {
        for index in allSaved.indices where allSaved[index].item.origin == nil { allSaved[index].item.origin = site.id }
        for index in allHistory.indices where allHistory[index].item.origin == nil { allHistory[index].item.origin = site.id }
        for index in allQueue.indices where allQueue[index].origin == nil { allQueue[index].origin = site.id }
        let saved = allSaved.map { ($0.id, Self.payload($0.item)) }, history = allHistory.map { ($0.id, Self.payload($0.item)) }
        write { db in
            for row in saved { try db.execute(sql: "UPDATE video_saved SET payload = ? WHERE id = ?", arguments: [row.1, row.0]) }
            for row in history { try db.execute(sql: "UPDATE video_history SET payload = ? WHERE id = ?", arguments: [row.1, row.0]) }
        }
        persistQueue()
    }

    func select(_ site: VideoSite) {
        selectedSiteID = site.id
        ContentPreferences.defaults.set(site.id, forKey: "video.selectedSite")
        applySelectedSite()
    }

    /// Disconnects a website. What was saved from it stays in the library.
    func disconnect(_ site: VideoSite) {
        sites.removeAll { $0.id == site.id }
        write { try $0.execute(sql: "DELETE FROM video_sites WHERE id = ?", arguments: [site.id]) }
        applySelectedSite()
    }

    private func index() {
        savedIDs = Set(allSaved.filter { $0.folderID != VideoFolder.downloadsID }.map(\.id))
        keptIDs = Set(allSaved.map(\.id))
        watchByID = Dictionary(allHistory.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private func write(_ work: (Database) throws -> Void) {
        try? database?.write(work)
    }

    private static func payload<T: Encodable>(_ value: T) -> Data { (try? JSONEncoder().encode(value)) ?? Data() }

    // MARK: Saved

    /// Saved in a folder; a video kept only in Downloads is not.
    func isSaved(_ item: VideoItem) -> Bool { savedIDs.contains(item.id) }
    /// Kept only for its download, in Downloads and nowhere else.
    func isOnlyInDownloads(_ item: VideoItem) -> Bool { keptIDs.contains(item.id) && !savedIDs.contains(item.id) }
    func folderID(of item: VideoItem) -> String? { allSaved.first { $0.id == item.id }?.folderID }
    func saved(in folderID: String?) -> [VideoSaved] { folderID.map { id in saved.filter { $0.folderID == id } } ?? saved }

    /// `readsPage`: a video saved without its tags has its own page read once, as opening it would,
    /// so its tags are kept; videos brought in from an account in bulk are left for when they open.
    func save(_ item: VideoItem, folderID: String = "", at date: Date = Date(), readsPage: Bool = true) {
        var item = stamped(item)
        // Saved again from a list, it keeps the tags it already has.
        if item.tags == nil, let kept = allSaved.first(where: { $0.id == item.id })?.item { item.tags = kept.tags; item.categories = kept.categories }
        // A video newly kept in the library; Downloads and account imports (`readsPage` off) are not saves of their own.
        if readsPage, folderID != VideoFolder.downloadsID, !savedIDs.contains(item.id) { UsageRecorder.shared.add(.saves, .video) }
        allSaved.removeAll { $0.id == item.id }
        allSaved.insert(VideoSaved(item: item, savedAt: date, folderID: folderID), at: 0)
        index()
        write { try $0.execute(sql: "INSERT OR REPLACE INTO video_saved VALUES (?, ?, ?, ?)", arguments: [item.id, Self.payload(item), date.timeIntervalSince1970, folderID]) }
        VideoThumbnailCache.shared.keep(item)
        if readsPage, item.tags == nil, let readPage {
            let saved = item
            Task { if let detail = await readPage(saved) { self.remember(detail) } }
        }
    }

    /// Reads a video's own page, for the tags of one just saved. Set where the website is known.
    @ObservationIgnored var readPage: (@Sendable (VideoItem) async -> VideoDetail?)?

    /// Keeps a saved video's tags and categories from its own page, so library search finds them.
    func remember(_ detail: VideoDetail) {
        guard let index = allSaved.firstIndex(where: { $0.id == detail.item.id }) else { return }
        let tags = detail.tags, categories = detail.categories.map(\.name)
        guard !(tags.isEmpty && categories.isEmpty), allSaved[index].item.tags != tags || allSaved[index].item.categories != categories else { return }
        allSaved[index].item.tags = tags
        allSaved[index].item.categories = categories
        let item = allSaved[index].item
        write { try $0.execute(sql: "UPDATE video_saved SET payload = ? WHERE id = ?", arguments: [Self.payload(item), item.id]) }
    }

    /// Takes a video out of Saved. A downloaded one moves to Downloads instead, keeping what is known
    /// of it; one deleted from Downloads leaves the library and its download is deleted with it.
    func unsave(_ item: VideoItem) {
        let onlyInDownloads = isOnlyInDownloads(item)
        if !onlyInDownloads, keptIDs.contains(item.id), isDownloaded(item) { move(item, to: VideoFolder.downloadsID); return }
        forgetSaved(item)
        if onlyInDownloads { deleteDownload?(item) }
    }

    private func forgetSaved(_ item: VideoItem) {
        allSaved.removeAll { $0.id == item.id }
        index()
        write { try $0.execute(sql: "DELETE FROM video_saved WHERE id = ?", arguments: [item.id]) }
        releasePicture(item)
    }

    // MARK: Downloads folder

    /// A finished download saved nowhere is kept in Downloads. True when it was added.
    @discardableResult func keepDownloaded(_ item: VideoItem) -> Bool {
        guard !keptIDs.contains(item.id) else { return false }
        save(item, folderID: VideoFolder.downloadsID, readsPage: false)
        return true
    }

    /// A download deleted elsewhere takes its video out of Downloads, and so out of the library;
    /// a video saved in another folder stays there.
    func leaveDownloads(_ item: VideoItem) {
        guard isOnlyInDownloads(item) else { return }
        forgetSaved(item)
    }

    /// Downloads finished before the folder existed are brought in, once.
    func adoptDownloads(_ items: [VideoItem], defaults: UserDefaults = ContentPreferences.defaults) {
        let key = "video.downloadsFolderAdopted"
        guard !defaults.bool(forKey: key) else { return }
        for item in items { keepDownloaded(item) }
        defaults.set(true, forKey: key)
    }

    /// Saves it, or takes it out of the library; true when it is saved afterwards.
    @discardableResult func toggleSaved(_ item: VideoItem) -> Bool {
        if isSaved(item) { unsave(item); return false }
        save(item); return true
    }

    func move(_ item: VideoItem, to folderID: String) {
        guard let index = allSaved.firstIndex(where: { $0.id == item.id }) else { save(item, folderID: folderID); return }
        allSaved[index].folderID = folderID
        self.index()
        write { try $0.execute(sql: "UPDATE video_saved SET folder_id = ? WHERE id = ?", arguments: [folderID, item.id]) }
    }

    @discardableResult func addFolder(_ name: String) -> VideoFolder? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        // A name is taken only within the chosen website's own folders and the global ones.
        if let existing = folders.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { return existing }
        // Colors far apart first, as the other libraries hand them out; the unfiled folder holds the first.
        let order = FolderPalette.assignmentOrder
        let folder = VideoFolder(id: UUID().uuidString, name: name, position: (allFolders.map(\.position).max() ?? -1) + 1,
                                 color: order[(folders.count + 1) % order.count], site: selectedSite?.id ?? "")
        allFolders.append(folder)
        write { try $0.execute(sql: "INSERT INTO video_folders(id, name, position, color, site) VALUES (?, ?, ?, ?, ?)", arguments: [folder.id, folder.name, folder.position, folder.color, folder.site]) }
        return folder
    }

    /// The folders Saved shows: the one for videos filed nowhere, Downloads while it holds anything
    /// (`downloads`: what it holds besides the videos kept there), then the person's own in their order.
    func shownFolders(unfiledName: String, downloadsName: String? = nil, downloads: Int = 0) -> [VideoFolder] {
        var shown = [VideoFolder(id: VideoFolder.unfiledID, name: unfiledName, position: -1, color: unfiledColor)]
        if let downloadsName, downloads > 0 || !saved(in: VideoFolder.downloadsID).isEmpty {
            shown.append(VideoFolder(id: VideoFolder.downloadsID, name: downloadsName, position: -1, color: FolderPalette.gray))
        }
        return shown + folders
    }

    /// Saved in a folder or kept in Downloads.
    func isKept(_ item: VideoItem) -> Bool { keptIDs.contains(item.id) }

    func recolor(_ folder: VideoFolder, to color: Int64) {
        if folder.isUnfiled {
            unfiledColor = color
            write { try $0.execute(sql: "INSERT OR REPLACE INTO video_settings VALUES ('unfiledColor', ?)", arguments: [String(color)]) }
            return
        }
        guard let index = allFolders.firstIndex(where: { $0.id == folder.id }) else { return }
        allFolders[index].color = color
        write { try $0.execute(sql: "UPDATE video_folders SET color = ? WHERE id = ?", arguments: [color, folder.id]) }
    }

    /// Makes a folder show under every website, or gives it back to the chosen one.
    func setGlobal(_ folder: VideoFolder, _ global: Bool) {
        guard let index = allFolders.firstIndex(where: { $0.id == folder.id }) else { return }
        let site = global ? "" : (selectedSite?.id ?? "")
        allFolders[index].site = site
        write { try $0.execute(sql: "UPDATE video_folders SET site = ? WHERE id = ?", arguments: [site, folder.id]) }
    }

    func reorderFolders(_ ids: [String]) {
        let places = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
        for index in allFolders.indices { allFolders[index].position = places[allFolders[index].id] ?? ids.count + index }
        allFolders.sort { $0.position < $1.position }
        let rows = allFolders.map { ($0.position, $0.id) }
        write { db in for row in rows { try db.execute(sql: "UPDATE video_folders SET position = ? WHERE id = ?", arguments: [row.0, row.1]) } }
    }

    func move(_ items: [VideoItem], to folderID: String) { for item in items { move(item, to: folderID) } }
    func unsave(_ items: [VideoItem]) { for item in items { unsave(item) } }

    /// Saved videos whose title or uploader holds every word of the search.
    func saved(in folderID: String?, matching text: String) -> [VideoSaved] {
        let words = text.lowercased().split(whereSeparator: \.isWhitespace)
        let listed = saved(in: folderID)
        guard !words.isEmpty else { return listed }
        return listed.filter { entry in
            let item = entry.item
            let words = words, hay = ([item.title, item.uploader?.name ?? ""] + (item.tags ?? []) + (item.categories ?? [])).joined(separator: " ").lowercased()
            return words.allSatisfy { hay.contains($0) }
        }
    }

    func rename(_ folder: VideoFolder, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = allFolders.firstIndex(where: { $0.id == folder.id }) else { return }
        allFolders[index].name = name
        write { try $0.execute(sql: "UPDATE video_folders SET name = ? WHERE id = ?", arguments: [name, folder.id]) }
    }

    /// Removes the folder; its videos stay saved, in no folder.
    func remove(_ folder: VideoFolder) {
        allFolders.removeAll { $0.id == folder.id }
        for index in allSaved.indices where allSaved[index].folderID == folder.id { allSaved[index].folderID = "" }
        write { db in
            try db.execute(sql: "DELETE FROM video_folders WHERE id = ?", arguments: [folder.id])
            try db.execute(sql: "UPDATE video_saved SET folder_id = '' WHERE folder_id = ?", arguments: [folder.id])
        }
    }

    // MARK: History

    func watch(for item: VideoItem) -> VideoWatch? { watchByID[item.id] }

    /// Where to start a video: where it was left, unless that is the very start or the end.
    func resumePosition(for item: VideoItem) -> Double {
        guard let watch = watchByID[item.id], watch.resumable else { return 0 }
        return max(0, watch.position - 3)
    }

    /// Notes where a video is being watched. Nothing is noted in Incognito Mode.
    func record(_ item: VideoItem, position: Double, duration: Double, at date: Date = Date()) {
        guard !PrivacySettings.isIncognito, position.isFinite, duration.isFinite, duration > 0 else { return }
        let item = stamped(item)
        let watch = VideoWatch(item: item, watchedAt: date, position: max(0, position), duration: duration)
        allHistory.removeAll { $0.id == item.id }
        allHistory.insert(watch, at: 0)
        var dropped: [VideoWatch] = []
        if allHistory.count > Self.historyLimit { dropped = Array(allHistory[Self.historyLimit...]); allHistory.removeLast(allHistory.count - Self.historyLimit) }
        index()
        write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO video_history VALUES (?, ?, ?, ?, ?)",
                           arguments: [item.id, Self.payload(item), date.timeIntervalSince1970, watch.position, duration])
            for old in dropped { try db.execute(sql: "DELETE FROM video_history WHERE id = ?", arguments: [old.id]) }
        }
        VideoThumbnailCache.shared.keep(item)
        for old in dropped { releasePicture(old.item) }
    }

    func forget(_ item: VideoItem) {
        allHistory.removeAll { $0.id == item.id }
        index()
        write { try $0.execute(sql: "DELETE FROM video_history WHERE id = ?", arguments: [item.id]) }
        releasePicture(item)
    }

    func clearHistory() {
        // The chosen website's history; another website's is its own.
        let old = history
        allHistory.removeAll { inScope($0.item) }
        interests = []
        index()
        let ids = old.map(\.id)
        write { db in
            for id in ids { try db.execute(sql: "DELETE FROM video_history WHERE id = ?", arguments: [id]) }
            try db.execute(sql: "DELETE FROM video_interests")
        }
        for watch in old { releasePicture(watch.item) }
    }

    /// Videos started and left part-way, newest first.
    var continuing: [VideoWatch] { history.filter(\.resumable) }

    // MARK: Up Next

    func isQueued(_ item: VideoItem) -> Bool { allQueue.contains { $0.id == item.id } }

    func enqueue(_ item: VideoItem, next: Bool = false) {
        let item = stamped(item)
        allQueue.removeAll { $0.id == item.id }
        if next { allQueue.insert(item, at: 0) } else { allQueue.append(item) }
        persistQueue()
        VideoThumbnailCache.shared.keep(item)
    }

    func dequeue(_ item: VideoItem) {
        allQueue.removeAll { $0.id == item.id }
        persistQueue()
        releasePicture(item)
    }

    func moveQueue(from source: IndexSet, to destination: Int) {
        // Moved within the chosen website's list; the others' videos keep their places after it.
        var shown = queue
        shown.move(fromOffsets: source, toOffset: destination)
        allQueue = shown + allQueue.filter { !inScope($0) }
        persistQueue()
    }

    /// Takes the first waiting video off the list, to play it.
    func popQueue() -> VideoItem? {
        // The first waiting video of the chosen website's own list.
        guard let item = queue.first else { return nil }
        allQueue.removeAll { $0.id == item.id }
        persistQueue()
        return item
    }

    func clearQueue() {
        let old = queue
        allQueue.removeAll(where: inScope)
        persistQueue()
        for item in old { releasePicture(item) }
    }

    private func persistQueue() {
        let rows = allQueue.enumerated().map { ($1.id, Self.payload($1), $0) }
        write { db in
            try db.execute(sql: "DELETE FROM video_queue")
            for row in rows { try db.execute(sql: "INSERT INTO video_queue VALUES (?, ?, ?)", arguments: [row.0, row.1, row.2]) }
        }
    }

    // MARK: Following

    func isFollowing(_ person: VideoPerson) -> Bool { follows.contains { $0.id == person.id } }

    @discardableResult func toggleFollow(_ person: VideoPerson, at date: Date = Date()) -> Bool {
        if isFollowing(person) {
            follows.removeAll { $0.id == person.id }
            write { try $0.execute(sql: "DELETE FROM video_follows WHERE id = ?", arguments: [person.id]) }
            return false
        }
        follows.insert(person, at: 0)
        write { try $0.execute(sql: "INSERT OR REPLACE INTO video_follows VALUES (?, ?, ?)", arguments: [person.id, Self.payload(person), date.timeIntervalSince1970]) }
        return true
    }

    /// Keeps a followed person's picture and counts as their page last gave them.
    func refresh(_ person: VideoPerson) {
        guard let index = follows.firstIndex(where: { $0.id == person.id }), follows[index] != person else { return }
        follows[index] = person
        write { try $0.execute(sql: "UPDATE video_follows SET payload = ? WHERE id = ?", arguments: [Self.payload(person), person.id]) }
    }

    // MARK: Searches

    func recordSearch(_ text: String, at date: Date = Date()) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !PrivacySettings.isIncognito else { return }
        searches.removeAll { $0.caseInsensitiveCompare(text) == .orderedSame }
        searches.insert(text, at: 0)
        if searches.count > Self.searchLimit { searches.removeLast(searches.count - Self.searchLimit) }
        let kept = searches
        write { db in
            try db.execute(sql: "DELETE FROM video_searches")
            for (offset, query) in kept.enumerated() {
                try db.execute(sql: "INSERT OR REPLACE INTO video_searches VALUES (?, ?)", arguments: [query, date.timeIntervalSince1970 - Double(offset)])
            }
        }
    }

    func removeSearch(_ text: String) {
        searches.removeAll { $0 == text }
        write { try $0.execute(sql: "DELETE FROM video_searches WHERE query = ?", arguments: [text]) }
    }

    func clearSearches() {
        searches = []
        write { try $0.execute(sql: "DELETE FROM video_searches") }
    }

    // MARK: Tags

    func isSaved(_ topic: VideoTopic) -> Bool { topics.contains { $0.id == topic.id } }
    func topics(_ kind: VideoTopic.Kind) -> [VideoTopic] { topics.filter { $0.kind == kind } }

    @discardableResult func toggle(_ topic: VideoTopic) -> Bool {
        if isSaved(topic) { remove(topic); return false }
        topics.append(topic)
        persistTopics()
        return true
    }

    func remove(_ topic: VideoTopic) {
        topics.removeAll { $0.id == topic.id }
        persistTopics()
    }

    func moveTopics(_ kind: VideoTopic.Kind, from source: IndexSet, to destination: Int) {
        var listed = topics(kind)
        listed.move(fromOffsets: source, toOffset: destination)
        topics = topics.filter { $0.kind != kind } + listed
        persistTopics()
    }

    private func persistTopics() {
        let rows = topics.enumerated().map { ($1.id, Self.payload($1), $0) }
        write { db in
            try db.execute(sql: "DELETE FROM video_topics")
            for row in rows { try db.execute(sql: "INSERT OR REPLACE INTO video_topics VALUES (?, ?, ?)", arguments: [row.0, row.1, row.2]) }
        }
    }

    // MARK: Smart

    /// Notes who and what a watched video was, so Smart can offer more of it. Nothing is noted in
    /// Incognito Mode, and nothing leaves the device.
    func learn(from detail: VideoDetail, at date: Date = Date()) {
        guard !PrivacySettings.isIncognito else { return }
        var gains: [VideoInterest] = []
        for person in detail.performers { gains.append(VideoInterest(kind: .person, name: person.name, payload: Self.payload(person), weight: 1.5)) }
        if let uploader = detail.item.uploader, uploader.kind != .user, !detail.performers.contains(where: { $0.id == uploader.id }) {
            gains.append(VideoInterest(kind: .person, name: uploader.name, payload: Self.payload(uploader), weight: 1))
        }
        for category in detail.categories.prefix(6) { gains.append(VideoInterest(kind: .category, name: category.name, payload: Self.payload(category), weight: 1)) }
        for tag in detail.tags.prefix(8) { gains.append(VideoInterest(kind: .tag, name: tag, payload: nil, weight: 0.5)) }
        guard !gains.isEmpty else { return }
        // Older habits fade a little each time, so the list follows what is watched lately.
        var byID = Dictionary(interests.map { ($0.id, VideoInterest(kind: $0.kind, name: $0.name, payload: $0.payload, weight: $0.weight * 0.97)) }, uniquingKeysWith: { first, _ in first })
        for gain in gains {
            var entry = byID[gain.id] ?? VideoInterest(kind: gain.kind, name: gain.name, payload: gain.payload, weight: 0)
            entry.weight += gain.weight
            if gain.payload != nil { entry.payload = gain.payload }
            byID[gain.id] = entry
        }
        interests = Array(byID.values.sorted { $0.weight == $1.weight ? $0.id < $1.id : $0.weight > $1.weight }.prefix(200))
        let rows = interests
        write { db in
            try db.execute(sql: "DELETE FROM video_interests")
            for row in rows {
                try db.execute(sql: "INSERT OR REPLACE INTO video_interests VALUES (?, ?, ?, ?, ?, ?)",
                               arguments: [row.id, row.kind.rawValue, row.name, row.payload, row.weight, date.timeIntervalSince1970])
            }
        }
    }

    func remove(_ interest: VideoInterest) {
        interests.removeAll { $0.id == interest.id }
        write { try $0.execute(sql: "DELETE FROM video_interests WHERE id = ?", arguments: [interest.id]) }
    }

    func clearInterests() {
        interests = []
        write { try $0.execute(sql: "DELETE FROM video_interests") }
    }

    /// Whether the library shows the video anywhere: saved, watched or waiting.
    func holds(_ item: VideoItem) -> Bool {
        keptIDs.contains(item.id) || watchByID[item.id] != nil || allQueue.contains { $0.id == item.id }
    }

    // MARK: Pictures

    /// A kept picture is let go once nothing in the library shows the video any more.
    private func releasePicture(_ item: VideoItem) {
        guard !keptIDs.contains(item.id), watchByID[item.id] == nil, !allQueue.contains(where: { $0.id == item.id }) else { return }
        VideoThumbnailCache.shared.release(item)
    }
}

// MARK: Sync and backup

extension VideoStore {
    /// Whether a row from another device, or from a backup, is one this library can hold.
    nonisolated static func accepts(table: String, values: [String: SyncValue]) -> Bool {
        func text(_ key: String, limit: Int = 200) -> String? {
            guard let value = values[key]?.string, !value.isEmpty, value.count <= limit else { return nil }
            return value
        }
        func decodes<T: Decodable>(_ type: T.Type) -> Bool {
            guard let data = values["payload"]?.data, data.count <= 64 * 1024 else { return false }
            return (try? JSONDecoder().decode(type, from: data)) != nil
        }
        func number(_ key: String) -> Double? {
            switch values[key] {
            case .real(let value)?: return value.isFinite ? value : nil
            case .integer(let value)?: return Double(value)
            default: return nil
            }
        }
        switch table {
        case "video_saved": return text("id") != nil && decodes(VideoItem.self) && number("saved_at") != nil && (values["folder_id"]?.string?.count ?? 0) <= 200
        case "video_history": return text("id") != nil && decodes(VideoItem.self) && number("watched_at") != nil && (number("position") ?? -1) >= 0 && (number("duration") ?? 0) > 0
        case "video_queue": return text("id") != nil && decodes(VideoItem.self) && number("position") != nil
        case "video_follows": return text("id") != nil && decodes(VideoPerson.self) && number("followed_at") != nil
        case "video_topics": return text("id") != nil && decodes(VideoTopic.self) && number("position") != nil
        case "video_folders": return text("id") != nil && text("name") != nil && number("position") != nil && (0...0xFFFFFFFF).contains(values["color"]?.integer ?? -1)
        case "video_searches": return text("query") != nil && number("used_at") != nil
        case "video_settings": return text("key") == "unfiledColor" && text("value") != nil
        case "video_sites":
            guard text("id") != nil, number("position") != nil, let data = values["payload"]?.data, data.count <= 4096,
                  let site = try? JSONDecoder().decode(VideoSite.self, from: data) else { return false }
            return VideoSite.home(site.baseURL) == site.baseURL
        default: return false
        }
    }

    /// Video mode's part of a library backup: each table's rows as sync carries them.
    nonisolated static func exportBackup(_ db: Database) throws -> [String: [[String: SyncValue]]]? {
        var tables: [String: [[String: SyncValue]]] = [:]
        for table in LibrarySyncAdapter.videoTables {
            guard let columns = LibrarySyncAdapter.columns["booru." + table] else { continue }
            let rows = try Row.fetchAll(db, sql: "SELECT \(columns.joined(separator: ",")) FROM \(table)").map { row in
                Dictionary(uniqueKeysWithValues: columns.map { ($0, SyncValue(row[$0] as DatabaseValue)) })
            }
            if !rows.isEmpty { tables[table] = rows }
        }
        return tables.isEmpty ? nil : tables
    }

    /// Adds a backup's videos to the library. What is here stays; a video in both keeps the backup's
    /// folder and the place it was left, as restoring a backup means going back to it.
    nonisolated static func restoreBackup(_ tables: [String: [[String: SyncValue]]], db: Database) throws {
        for table in LibrarySyncAdapter.videoTables {
            guard let columns = LibrarySyncAdapter.columns["booru." + table], let keys = LibrarySyncRow.keys["booru." + table] else { continue }
            for values in tables[table] ?? [] where accepts(table: table, values: values) {
                let fields = columns.filter { values[$0] != nil }
                guard keys.allSatisfy(fields.contains) else { continue }
                let updates = fields.filter { !keys.contains($0) }.map { "\($0) = excluded.\($0)" }.joined(separator: ",")
                try db.execute(sql: "INSERT INTO \(table) (\(fields.joined(separator: ","))) VALUES (\(fields.map { _ in "?" }.joined(separator: ","))) ON CONFLICT(\(keys.joined(separator: ","))) DO UPDATE SET \(updates)",
                               arguments: StatementArguments(fields.map { values[$0]!.databaseValue }))
            }
        }
        // A video filed in a folder the backup did not carry is filed nowhere.
        // Downloads has no row of its own and is kept.
        try db.execute(sql: "UPDATE video_saved SET folder_id = '' WHERE folder_id NOT IN ('', ?) AND folder_id NOT IN (SELECT id FROM video_folders)",
                       arguments: [VideoFolder.downloadsID])
    }
}
