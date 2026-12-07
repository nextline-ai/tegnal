import Foundation
import GRDB

/// Cheap change tokens avoid re-decoding the entire library on idle sync polls.
/// Read on the writer connection: total_changes is connection-local, while
/// data_version also detects edits from the share extension or another connection.
@MainActor
final class LibrarySyncSnapshotCache {
    private struct DatabaseVersion: Equatable {
        let identity: ObjectIdentifier
        let local: Int64
        let external: Int64
    }
    private struct Signature: Equatable {
        let manga: DatabaseVersion
        let booru: DatabaseVersion
        let preferences: [String: Data]
    }
    private var signature: Signature?
    private var rows: [String: LibrarySyncRow] = [:]
    private(set) var snapshotCount = 0

    func snapshot(_ adapter: LibrarySyncAdapter) throws -> [String: LibrarySyncRow] {
        let before = try signature(for: adapter)
        if signature == before { return rows }
        let next = try adapter.snapshot()
        snapshotCount += 1
        let after = try signature(for: adapter)
        // A concurrent database edit must be read by the next pass.
        signature = before == after ? after : nil
        rows = next
        return next
    }

    func invalidate() { signature = nil; rows.removeAll() }

    private func signature(for adapter: LibrarySyncAdapter) throws -> Signature {
        func version(_ writer: any DatabaseWriter) throws -> DatabaseVersion {
            try writer.writeWithoutTransaction { db in
                .init(identity: ObjectIdentifier(writer),
                      local: try Int64.fetchOne(db, sql: "SELECT total_changes()") ?? 0,
                      external: try Int64.fetchOne(db, sql: "PRAGMA data_version") ?? 0)
            }
        }
        var preferences: [String: Data] = [:]
        for (mode, defaults, keys) in [("manga", adapter.mangaDefaults, LibrarySyncAdapter.commonPreferences + [RecentWorks.key]),
                                       ("booru", adapter.booruDefaults, LibrarySyncAdapter.booruPreferences + [RecentImages.key])] {
            for key in keys {
                if let value = defaults.object(forKey: key) {
                    preferences[mode + ":" + key] = try PropertyListSerialization.data(fromPropertyList: ["value": value], format: .binary, options: 0)
                }
            }
        }
        return try .init(manga: version(adapter.manga.dbWriter), booru: version(adapter.booru.database), preferences: preferences)
    }
}

/// Explicit allowlists keep caches, API keys, cookies, onboarding and device layout local.
struct LibrarySyncAdapter {
    let manga: AppDatabase
    let booru: BooruStore
    let mangaDefaults: UserDefaults
    let booruDefaults: UserDefaults
    static let commonPreferences = ["site_verified", "app.language", "app_theme", "booru.app_theme", "video.app_theme", "manga.defaultTags", "manga.defaultExcludedTags", "manga.artistLanguage", "manga.tagLanguage", "search.retentionDays", "search.rememberHistory", "reader.translationLanguage", CloudTranslationSwitch.key, LibrarySavePreferences.defaultFolderKey, LibrarySavePreferences.rulesEnabledKey, RecentWorks.limitKey, SiteFavoriteFolders.mangaKeys.kept]
    static let booruPreferences = ["search.retentionDays", "reader.translationLanguage", "booru.rememberHistory", "booru.showNotes", RecentImages.limitKey, SiteFavoriteFolders.booruKeys.kept,
                                   // 2D AI 배우기: the daily goal, sound and whether the welcome has been seen go with the learner.
                                   "study.goal", "study.sound", "study.welcomed"]
    static let columns: [String: [String]] = [
        "manga.library_order": ["key", "value"],
        "manga.folders": ["sync_id", "name", "description", "color", "sort_order", "created_at", "source_group_id"],
        "manga.works": ["gallery_id", "title", "artists", "language", "type", "series", "groups", "tags", "note", "bookmarked_at", "published_at", "metadata_source", "catalog_matched", "thumb_page", "site", "page_count"],
        "manga.folder_works": ["folder_id", "work_id", "added_at"],
        "manga.artists": ["name", "kind", "note", "bookmarked_at"],
        "manga.search_history": ["query", "used_at"], "manga.saved_searches": ["query"],
        "booru.challenges": ["id", "payload"],
        "booru.servers": ["id", "payload", "position"], "booru.folders": ["id", "name", "color", "position", "server_id"],
        "booru.favorites": ["server_id", "post_id", "payload", "saved_at", "folder_id"],
        "booru.history": ["server_id", "query", "used_at"], "booru.saved_tags": ["server_id", "name", "kind"],
        "booru.settings": ["key", "value"],
        // What has been learned travels; what servers said about tags is a cache and stays on the device.
        "booru.study_progress": ["tag", "step", "due", "correct", "wrong", "seen"],
        "booru.study_days": ["day", "answered", "correct", "xp"],
        "booru.study_lessons": ["lesson", "stars", "runs", "finished"],
        "booru.study_awards": ["id", "earned", "seen"],
        "booru.study_stats": ["name", "value"],
        // The AI lab's cards, 망작, purchases and state (see LabRecords.swift).
        "booru.lab_records": ["key", "value", "text", "at"],
        // Video mode: what is saved and where, what was watched and where it was left, Up Next, who is
        // followed, searches and kept tags. What Smart learned stays on the device that learned it.
        "booru.video_saved": ["id", "payload", "saved_at", "folder_id"],
        "booru.video_folders": ["id", "name", "position", "color", "site"],
        "booru.video_history": ["id", "payload", "watched_at", "position", "duration"],
        "booru.video_queue": ["id", "payload", "position"],
        "booru.video_follows": ["id", "payload", "followed_at"],
        "booru.video_searches": ["query", "used_at"],
        "booru.video_topics": ["id", "payload", "position"],
        "booru.video_settings": ["key", "value"],
        "booru.video_sites": ["id", "payload", "position"]
    ]
    static let videoTables = ["video_folders", "video_saved", "video_history", "video_queue", "video_follows", "video_searches", "video_topics", "video_settings", "video_sites"]
    /// Columns a peer that does not know the value yet sends empty: they fill in, never clear.
    static let keepsKnownValue: Set<String> = ["site", "page_count"]

    private func assignFolderIdentities() throws {
        // Also assigns identities to legacy imports and share-extension-created folders.
        try manga.dbWriter.write { db in
            for row in try Row.fetchAll(db, sql: "SELECT id, name FROM folders WHERE sync_id IS NULL") {
                let name: String = row["name"]
                try db.execute(sql: "UPDATE folders SET sync_id = ? WHERE id = ?", arguments: [name == "미분류" ? "unsorted" : UUID().uuidString, row["id"] as Int64])
            }
            _ = try LibrarySavePreferences.defaultFolderIdentity(db, defaults: mangaDefaults)
        }
    }

    /// Image settings stay local unless they describe the library itself.
    private static func travelsUnchanged(_ key: String?) -> Bool { key == "folder_order" || key?.hasPrefix(FolderRule.keyPrefix) == true }

    func snapshot() throws -> [String: LibrarySyncRow] {
        try assignFolderIdentities()
        var rows = try manga.dbWriter.read { db -> [LibrarySyncRow] in
            var result: [LibrarySyncRow] = []
            for (table, columns) in Self.columns where table.hasPrefix("manga.") {
                let local = String(table.dropFirst(6))
                let sql = local == "folder_works"
                    ? "SELECT f.sync_id AS folder_id, w.gallery_id AS work_id, fw.added_at FROM folder_works fw JOIN folders f ON f.id = fw.folder_id JOIN works w ON w.id = fw.work_id"
                    : "SELECT \(columns.joined(separator: ",")) FROM \(local)"
                result += try Row.fetchAll(db, sql: sql).compactMap { row in
                    let values = Dictionary(uniqueKeysWithValues: columns.map { ($0, SyncValue(row[$0] as DatabaseValue)) })
                    // Works read from a folder on this device stay on it: other devices can't open them.
                    if let id = (values["gallery_id"] ?? values["work_id"])?.integer, LocalFolders.isWorkID(id) { return nil }
                    return LibrarySyncRow(table: table, values: values)
                }
            }
            return result
        }
        rows += try booru.database.read { db -> [LibrarySyncRow] in
            let servers = try Row.fetchAll(db, sql: "SELECT payload FROM servers").map { try JSONDecoder().decode(BooruServer.self, from: $0["payload"] as Data) }
            let addresses = Dictionary(uniqueKeysWithValues: servers.map { ($0.id, $0.canonicalAddress) })
            // A folder on this device and what was saved from it stay on this device.
            let folders = Set(servers.filter { LocalFolders.isServer($0.baseURL) }.map(\.id))
            var result: [LibrarySyncRow] = []
            for (table, columns) in Self.columns where table.hasPrefix("booru.") {
                let local = String(table.dropFirst(6))
                for row in try Row.fetchAll(db, sql: "SELECT \(columns.joined(separator: ",")) FROM \(local)") {
                    var values = Dictionary(uniqueKeysWithValues: columns.map { ($0, SyncValue(row[$0] as DatabaseValue)) })
                    if let id = values["server_id"]?.string, folders.contains(id) { continue }
                    if local == "settings", let key = values["key"]?.string, key.hasPrefix("blacklist."), folders.contains(String(key.dropFirst(10))) { continue }
                    if local == "servers", let raw = values["payload"]?.data {
                        var server = try JSONDecoder().decode(BooruServer.self, from: raw)
                        if folders.contains(server.id) { continue }
                        server.id = server.canonicalAddress
                        values["id"] = .text(server.id); values["payload"] = .blob(try Self.encode(server))
                    }
                    if let id = values["server_id"]?.string, let address = addresses[id] {
                        values["server_id"] = .text(address)
                        if let raw = values["payload"]?.data {
                            let post = try JSONDecoder().decode(BooruPost.self, from: raw).onServer(address).cloudMetadata
                            values["payload"] = .blob(try Self.encode(post))
                        }
                    }
                    if local == "settings", !Self.travelsUnchanged(values["key"]?.string) {
                        guard let key = values["key"]?.string, key.hasPrefix("blacklist."), let address = addresses[String(key.dropFirst(10))] else { continue }
                        values["key"] = .text("blacklist." + address)
                    }
                    result.append(.init(table: table, values: values))
                }
            }
            // One row per recently opened image, so opens on two devices merge. A server that
            // is no longer in the list cannot place its image on another device.
            for entry in RecentImage.stored(in: booruDefaults) where !folders.contains(entry.post.serverID) {
                guard let address = addresses[entry.post.serverID] else { continue }
                let post = entry.post.onServer(address).cloudMetadata
                result.append(.init(table: "recent.images", values: ["server_id": .text(address), "post_id": .integer(post.postID),
                                                                     "payload": .blob(try Self.encode(RecentImage(post: post, openedAt: entry.openedAt)))]))
            }
            return result
        }
        for entry in RecentWork.stored(in: mangaDefaults) where !LocalFolders.isWorkID(entry.id) {
            rows.append(.init(table: "recent.works", values: ["id": .integer(entry.id), "payload": .blob(try Self.encode(entry))]))
        }
        for (mode, defaults, keys) in [("manga", mangaDefaults, Self.commonPreferences), ("booru", booruDefaults, Self.booruPreferences)] {
            for key in keys {
                if let value = defaults.object(forKey: key) {
                    let data = try PropertyListSerialization.data(fromPropertyList: ["value": value], format: .binary, options: 0)
                    rows.append(.init(table: "preferences." + mode, values: ["key": .text(key), "value": .blob(data)]))
                }
            }
        }
        return Dictionary(rows.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Normalize old peer records as well as new snapshots before re-uploading them.
    static func mediaFreeChanges(_ changes: [String: LibrarySyncChange]) throws -> [String: LibrarySyncChange] {
        try changes.mapValues(mediaFree)
    }

    /// The same, for one change; a payload this version cannot read is passed on as it came (rule 5).
    static func mediaFreeOrUnchanged(_ change: LibrarySyncChange) -> LibrarySyncChange { (try? mediaFree(change)) ?? change }

    private static func mediaFree(_ change: LibrarySyncChange) throws -> LibrarySyncChange {
            if change.row.table == "manga.folders" {
                var row = change.row
                row.values = MangaImportMetadata.normalized(row.values)
                return .init(row: row, timestamp: change.timestamp, device: change.device, deleted: change.deleted)
            }
            guard !change.deleted, ["booru.favorites", "recent.images"].contains(change.row.table),
                  let data = change.row.values["payload"]?.data else { return change }
            var row = change.row
            if change.row.table == "recent.images" {
                var entry = try JSONDecoder().decode(RecentImage.self, from: data)
                entry.post = entry.post.cloudMetadata
                row.values["payload"] = .blob(try encode(entry))
            } else {
                row.values["payload"] = .blob(try encode(JSONDecoder().decode(BooruPost.self, from: data).cloudMetadata))
            }
            return .init(row: row, timestamp: change.timestamp, device: change.device, deleted: change.deleted)
    }

    /// Puts changes in place. A row this version cannot read or validate is skipped and counted, never
    /// stopping the rest (docs/features/library-data-safety.md, rule 5): it stays in the record and goes
    /// on to other devices unchanged. Returns how many rows were skipped.
    @discardableResult
    func apply(_ changes: [String: LibrarySyncChange]) throws -> Int {
        try assignFolderIdentities()
        let values = Array(changes.values)
        var skipped = 0
        func each(_ body: () throws -> Void) throws {
            do { try body() } catch let error as DatabaseError where Self.failsTheDatabase(error) {
                // The database itself failing is not one bad row: the transaction rolls back and the pass stops.
                throw error
            } catch { skipped += 1 }
        }
        try manga.dbWriter.write { db in
            // Remove dependent links before parents; never replace a whole database.
            for table in ["folder_works", "artists", "works", "folders", "search_history", "saved_searches", "library_order"] {
                for change in values where change.deleted && change.row.table == "manga." + table { try each {
                    var row = change.row
                    if table == "folders", row.values["sync_id"]?.string == "unsorted",
                       try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM folder_works JOIN folders ON folders.id = folder_works.folder_id WHERE folders.sync_id = 'unsorted')") == true { return }
                    if table == "folder_works" {
                        guard let folder = try localFolder(row.values["folder_id"], db), let work = try localWork(row.values["work_id"], db) else { return }
                        row.values["folder_id"] = .integer(folder); row.values["work_id"] = .integer(work)
                    }
                    try Self.delete(row, db: db)
                } }
            }
            for table in ["folders", "works", "artists", "folder_works", "search_history", "saved_searches", "library_order"] {
                for change in values.sorted(by: { $0.row.key < $1.row.key }) where !change.deleted && change.row.table == "manga." + table { try each {
                    var row = change.row
                    if table == "folders", let uid = row.values["sync_id"]?.string, let name = row.values["name"]?.string {
                        if let conflict = try String.fetchOne(db, sql: "SELECT sync_id FROM folders WHERE name = ?", arguments: [name]), conflict != uid {
                            row.values["name"] = .text(name + " (" + String(uid.prefix(8)) + ")")
                        }
                    }
                    if table == "folder_works" {
                        guard let folder = try localFolder(row.values["folder_id"], db), let work = try localWork(row.values["work_id"], db) else { return }
                        row.values["folder_id"] = .integer(folder); row.values["work_id"] = .integer(work)
                    }
                    try Self.upsert(row, db: db)
                } }
            }
            if let data = try Data.fetchOne(db, sql: "SELECT value FROM library_order WHERE key = 'folders'"), let order = try? JSONDecoder().decode([String].self, from: data) {
                let others = try String.fetchAll(db, sql: "SELECT sync_id FROM folders ORDER BY sort_order, id").filter { !order.contains($0) }
                for (position, uid) in (order + others).enumerated() { try db.execute(sql: "UPDATE folders SET sort_order = ? WHERE sync_id = ?", arguments: [position, uid]) }
            }
            // Concurrent folder deletion cannot orphan an independently saved work.
            if try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM works WHERE id NOT IN (SELECT work_id FROM folder_works))") == true {
                let unfiled = try AppDatabase.unfiledFolder(in: db).id!
                try db.execute(sql: "INSERT INTO folder_works (folder_id, work_id, added_at) SELECT ?, id, bookmarked_at FROM works WHERE id NOT IN (SELECT work_id FROM folder_works) ON CONFLICT(folder_id, work_id) DO UPDATE SET added_at = MAX(added_at, excluded.added_at)", arguments: [unfiled])
            }
        }
        try booru.database.write { db in
            var servers = try Row.fetchAll(db, sql: "SELECT payload FROM servers").map { try JSONDecoder().decode(BooruServer.self, from: $0["payload"] as Data) }
            var mapping = Dictionary(servers.map { ($0.canonicalAddress, $0.id) }, uniquingKeysWith: { a, _ in a })
            for change in values where change.row.table == "booru.servers" { try each {
                guard let address = change.row.values["id"]?.string else { return }
                if change.deleted {
                    if let id = mapping[address] {
                        for table in ["favorites", "history", "saved_tags"] { try db.execute(sql: "DELETE FROM \(table) WHERE server_id = ?", arguments: [id]) }
                        try db.execute(sql: "DELETE FROM servers WHERE id = ?", arguments: [id])
                        mapping.removeValue(forKey: address)
                    }
                } else if let data = change.row.values["payload"]?.data {
                    var server = try JSONDecoder().decode(BooruServer.self, from: data)
                    _ = try BooruServer.validatedURL(server.baseURL.absoluteString)
                    guard server.canonicalAddress == address else { throw BooruError.invalidServer }
                    server.id = mapping[address] ?? UUID().uuidString
                    mapping[address] = server.id
                    var row = change.row; row.values["id"] = .text(server.id); row.values["payload"] = .blob(try Self.encode(server))
                    try Self.upsert(row, db: db)
                }
            } }
            servers.removeAll()
            for table in ["folders", "favorites", "history", "saved_tags", "settings", "challenges", "study_progress", "study_days", "study_lessons", "study_awards", "study_stats", "lab_records"] + Self.videoTables {
                for change in values where change.row.table == "booru." + table { try each {
                    var row = change.row
                    if table.hasPrefix("video_") {
                        if change.deleted {
                            // A folder gone leaves its videos saved, filed nowhere.
                            if table == "video_folders", let id = row.values["id"]?.string {
                                try db.execute(sql: "UPDATE video_saved SET folder_id = '' WHERE folder_id = ?", arguments: [id])
                            }
                            try Self.delete(row, db: db)
                        } else if VideoStore.accepts(table: table, values: row.values) {
                            try Self.upsert(row, db: db)
                        }
                        return
                    }
                    if table == "study_progress", !change.deleted {
                        guard let tag = row.values["tag"]?.string, !tag.isEmpty, tag.count <= 200,
                              let step = row.values["step"]?.integer, (0...Int64(StudyProgress.lastStep)).contains(step) else { return }
                    }
                    if table == "study_days", !change.deleted {
                        guard let day = row.values["day"]?.string, day.count == 10, (row.values["answered"]?.integer ?? -1) >= 0 else { return }
                    }
                    if table == "study_lessons", !change.deleted {
                        guard let lesson = row.values["lesson"]?.string, !lesson.isEmpty, lesson.count <= 200,
                              (row.values["stars"]?.integer ?? -1) >= 0, (row.values["runs"]?.integer ?? -1) >= 0 else { return }
                    }
                    if table == "study_awards", !change.deleted {
                        guard let id = row.values["id"]?.string, !id.isEmpty, id.count <= 200 else { return }
                        // It was celebrated on the device that earned it; it is not celebrated again here.
                        row.values["seen"] = .integer(1)
                    }
                    if table == "study_stats", !change.deleted {
                        guard let name = row.values["name"]?.string, !name.isEmpty, name.count <= 200, (row.values["value"]?.integer ?? -1) >= 0 else { return }
                    }
                    if table == "lab_records", !change.deleted {
                        guard let key = row.values["key"]?.string, !key.isEmpty, key.count <= 200, (row.values["value"]?.integer ?? -1) >= 0,
                              (row.values["text"]?.string?.count ?? 0) <= 2000, row.values["at"] != nil else { return }
                    }
                    // The shared Uncategorized from before folder ownership never comes back; its images go to their servers' own.
                    if table == "folders", row.values["id"]?.string == "unsorted" { return }
                    if let address = row.values["server_id"]?.string {
                        guard let id = mapping[address] else { return }
                        row.values["server_id"] = .text(id)
                        if let data = row.values["payload"]?.data {
                            row.values["payload"] = .blob(try Self.encode(JSONDecoder().decode(BooruPost.self, from: data).onServer(id)))
                        }
                    }
                    if table == "settings", !Self.travelsUnchanged(row.values["key"]?.string) {
                        guard let key = row.values["key"]?.string, key.hasPrefix("blacklist."), let id = mapping[String(key.dropFirst(10))] else { return }
                        row.values["key"] = .text("blacklist." + id)
                    }
                    if table == "challenges", !change.deleted {
                        guard let data = row.values["payload"]?.data, data.count <= ChallengeBackup.maximumBytes else { throw ChallengeError.unsupported }
                        let game = try JSONDecoder().decode(ChallengeDefinition.self, from: data)
                        try game.validate()
                        guard game.id == row.values["id"]?.string else { throw ChallengeError.invalid("Challenges") }
                    }
                    if change.deleted {
                        if table == "challenges", let id = row.values["id"]?.string {
                            try db.execute(sql: "DELETE FROM challenge_sessions WHERE id = ?", arguments: [id])
                        }
                        if table == "folders", let id = row.values["id"]?.string { try BooruStore.moveImages(outOf: id, db: db) }
                        try Self.delete(row, db: db)
                    } else {
                        try Self.upsert(row, db: db)
                    }
                } }
            }
            // An image in a folder gone, or put by an older version into another server's folder,
            // goes to its own server's folder of that name; each server keeps its Uncategorized.
            try BooruStore.settleFolders(db: db)
            if let text = try String.fetchOne(db, sql: "SELECT value FROM settings WHERE key = 'folder_order'"), let order = try? JSONDecoder().decode([String].self, from: Data(text.utf8)) {
                let others = try String.fetchAll(db, sql: "SELECT id FROM folders ORDER BY position, name").filter { !order.contains($0) }
                for (position, id) in (order + others).enumerated() { try db.execute(sql: "UPDATE folders SET position = ? WHERE id = ?", arguments: [position, id]) }
            }
        }
        booru.invalidateSnapshots()
        for change in values where change.row.table.hasPrefix("preferences.") { try each {
            let isBooru = change.row.table == "preferences.booru"
            guard let key = change.row.values["key"]?.string, (isBooru ? Self.booruPreferences : Self.commonPreferences).contains(key) else { return }
            let defaults = isBooru ? booruDefaults : mangaDefaults
            if change.deleted { defaults.removeObject(forKey: key) }
            else if let data = change.row.values["value"]?.data, let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] { defaults.set(plist["value"], forKey: key) }
        } }
        try applyRecents(values)
        return skipped
    }

    /// Recent lists live in each mode's settings, not a database. Rows merge one entry at a
    /// time; the synced count then keeps the newest ones, as on the device that opened them.
    private func applyRecents(_ values: [LibrarySyncChange]) throws {
        let works = values.filter { $0.row.table == "recent.works" }
        if !works.isEmpty {
            var entries = Dictionary(RecentWork.stored(in: mangaDefaults).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for change in works {
                guard let id = change.row.values["id"]?.integer else { continue }
                if change.deleted { entries[id] = nil; continue }
                guard let data = change.row.values["payload"]?.data, let entry = try? JSONDecoder().decode(RecentWork.self, from: data), entry.id == id else { continue }
                entries[id] = entry
            }
            Self.storeRecents(RecentWork.merged(Array(entries.values), limit: RecentLimit.stored(RecentWorks.limitKey, in: mangaDefaults)),
                              key: RecentWorks.key, in: mangaDefaults)
        }
        let images = values.filter { $0.row.table == "recent.images" }
        if !images.isEmpty {
            let servers = try booru.database.read { db in
                try Row.fetchAll(db, sql: "SELECT payload FROM servers ORDER BY position").map { try JSONDecoder().decode(BooruServer.self, from: $0["payload"] as Data) }
            }
            var mapping: [String: String] = [:]
            for server in servers where mapping[server.canonicalAddress] == nil { mapping[server.canonicalAddress] = server.id }
            var entries = Dictionary(RecentImage.stored(in: booruDefaults).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for change in images {
                guard let address = change.row.values["server_id"]?.string, let postID = change.row.values["post_id"]?.integer,
                      let server = mapping[address] else { continue }
                let id = "\(server):\(postID)"
                if change.deleted { entries[id] = nil; continue }
                guard let data = change.row.values["payload"]?.data, var entry = try? JSONDecoder().decode(RecentImage.self, from: data),
                      entry.post.postID == postID else { continue }
                entry.post = entry.post.onServer(server)
                entries[id] = entry
            }
            Self.storeRecents(RecentImage.merged(Array(entries.values), limit: RecentLimit.stored(RecentImages.limitKey, in: booruDefaults)),
                              key: RecentImages.key, in: booruDefaults)
        }
    }
    private static func storeRecents<T: Codable & Equatable>(_ entries: [T], key: String, in defaults: UserDefaults) {
        let current = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([T].self, from: $0) } ?? []
        guard current != entries else { return }
        if entries.isEmpty { defaults.removeObject(forKey: key) }
        else if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: key) }
    }
    private func localFolder(_ value: SyncValue?, _ db: Database) throws -> Int64? {
        guard let uid = value?.string else { return nil }
        return try Int64.fetchOne(db, sql: "SELECT id FROM folders WHERE sync_id = ?", arguments: [uid])
    }
    private func localWork(_ value: SyncValue?, _ db: Database) throws -> Int64? {
        guard let id = value?.integer else { return nil }
        return try Int64.fetchOne(db, sql: "SELECT id FROM works WHERE gallery_id = ?", arguments: [id])
    }
    private static func upsert(_ incoming: LibrarySyncRow, db: Database) throws {
        var row = incoming
        if row.table == "manga.folders" { row.values = MangaImportMetadata.normalized(row.values) }
        // A device still on the earlier palette sends its colors as they were.
        if row.table.hasSuffix(".folders"), let color = row.values["color"]?.integer { row.values["color"] = .integer(FolderPalette.vivid(color)) }
        guard let allowed = columns[row.table], let keys = LibrarySyncRow.keys[row.table], keys.allSatisfy({ row.values[$0] != nil }) else { throw BooruError.invalidResponse }
        // Columns this version does not know yet, sent by a newer one, are left out rather than
        // turning the whole row away; the record itself still carries them on to other devices.
        let fields = allowed.filter { row.values[$0] != nil }
        // A folder holds a work once, saved when it was last saved there.
        let updates = fields.filter { !keys.contains($0) }.map {
            row.table == "manga.folder_works" && $0 == "added_at" ? "added_at = MAX(added_at, excluded.added_at)"
                // A day studied on two devices keeps the larger count instead of the later one.
                : ["booru.study_days", "booru.study_lessons", "booru.study_stats"].contains(row.table) ? "\($0) = MAX(\($0), excluded.\($0))"
                // A badge keeps the earlier time and, once seen anywhere, stays seen.
                : row.table == "booru.study_awards" ? ($0 == "earned" ? "earned = MIN(earned, excluded.earned)" : "seen = MAX(seen, excluded.seen)")
                // A lab record keeps the larger count and the earlier time: what was earned on either device stays earned.
                : row.table == "booru.lab_records" ? ($0 == "value" ? "value = MAX(value, excluded.value)" : $0 == "at" ? "at = MIN(at, excluded.at)" : "text = COALESCE(excluded.text, text)")
                : keepsKnownValue.contains($0) ? "\($0) = COALESCE(excluded.\($0), \($0))" : "\($0) = excluded.\($0)"
        }.joined(separator: ",")
        let sql = "INSERT INTO \(row.table.split(separator: ".")[1]) (\(fields.joined(separator: ","))) VALUES (\(fields.map { _ in "?" }.joined(separator: ","))) ON CONFLICT(\(keys.joined(separator: ","))) DO " + (updates.isEmpty ? "NOTHING" : "UPDATE SET " + updates)
        try db.execute(sql: sql, arguments: StatementArguments(fields.map { row.values[$0]!.databaseValue }))
    }
    private static func delete(_ row: LibrarySyncRow, db: Database) throws {
        guard let keys = LibrarySyncRow.keys[row.table], columns[row.table] != nil else { throw BooruError.invalidResponse }
        try db.execute(sql: "DELETE FROM \(row.table.split(separator: ".")[1]) WHERE \(keys.map { $0 + " = ?" }.joined(separator: " AND "))", arguments: StatementArguments(keys.map { row.values[$0]?.databaseValue ?? .null }))
    }
    private static func failsTheDatabase(_ error: DatabaseError) -> Bool {
        [.SQLITE_BUSY, .SQLITE_LOCKED, .SQLITE_FULL, .SQLITE_IOERR, .SQLITE_CORRUPT, .SQLITE_NOMEM, .SQLITE_READONLY, .SQLITE_CANTOPEN, .SQLITE_NOTADB]
            .contains(error.resultCode)
    }
    private static func encode<T: Encodable>(_ value: T) throws -> Data { let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return try encoder.encode(value) }
}

extension BooruPost {
    /// Imported embedded thumbnails or device-local paths must never become cloud media.
    var cloudMetadata: Self {
        var post = self
        func remote(_ url: URL?) -> URL? {
            guard let url, ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return nil }
            return url
        }
        post.previewURL = remote(previewURL)
        post.sampleURL = remote(sampleURL)
        post.fileURL = remote(fileURL)
        post.imageVariants = imageVariants?.compactMapValues(remote)
        return post
    }
}
