import CommonCrypto
import CryptoKit
import Foundation
import GRDB

enum LibraryBackupError: LocalizedError {
    case invalid
    var errorDescription: String? { L10n.text("This backup is invalid, too large, or uses an unsupported version.") }
}

enum LockedBackupError: LocalizedError, Equatable {
    case passwordRequired, wrongPassword
    var errorDescription: String? {
        switch self {
        case .passwordRequired: return L10n.text("This backup is locked with a password.")
        case .wrongPassword: return L10n.text("The password is incorrect.")
        }
    }
}

/// A backup locked with a password: the usual backup JSON, sealed with AES-256-GCM under a key
/// derived from the password with PBKDF2-HMAC-SHA256. The envelope is plain JSON both apps read,
/// so a locked file moves between iPhone and Android like any backup. Nothing about the password
/// is kept; a forgotten one cannot be recovered.
enum LockedBackup {
    static let format = "tegnal-locked-backup"
    static let iterations = 210_000

    struct Envelope: Codable {
        var format = LockedBackup.format
        var version = 1
        var kdf = "PBKDF2-SHA256"
        var iterations: Int
        var salt: String
        var cipher = "AES-256-GCM"
        var nonce: String
        /// The ciphertext followed by its 16-byte tag.
        var data: String
    }

    static func isLocked(_ data: Data) -> Bool {
        guard data.count < LibraryBackup.maximumBytes * 2,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
        return object["format"] as? String == format
    }

    static func lock(_ plain: Data, password: String, iterations: Int = iterations) throws -> Data {
        let salt = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        let box = try AES.GCM.seal(plain, using: key(password, salt: salt, iterations: iterations))
        let envelope = Envelope(iterations: iterations, salt: salt.base64EncodedString(), nonce: Data(box.nonce).base64EncodedString(),
                                data: (box.ciphertext + box.tag).base64EncodedString())
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(envelope)
    }

    static func unlock(_ data: Data, password: String) throws -> Data {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data), envelope.format == format, envelope.version == 1,
              envelope.kdf == "PBKDF2-SHA256", envelope.cipher == "AES-256-GCM", (1_000...10_000_000).contains(envelope.iterations),
              let salt = Data(base64Encoded: envelope.salt), let nonceData = Data(base64Encoded: envelope.nonce),
              let sealed = Data(base64Encoded: envelope.data), sealed.count >= 16 else { throw LibraryBackupError.invalid }
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonceData), ciphertext: sealed.dropLast(16), tag: sealed.suffix(16))
        do { return try AES.GCM.open(box, using: key(password, salt: salt, iterations: envelope.iterations)) }
        catch { throw LockedBackupError.wrongPassword }
    }

    static func key(_ password: String, salt: Data, iterations: Int) -> SymmetricKey {
        let secret = Array(password.utf8)
        var derived = [UInt8](repeating: 0, count: 32)
        _ = salt.withUnsafeBytes { saltBytes in
            secret.withUnsafeBufferPointer { passwordBytes in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), passwordBytes.baseAddress.map { UnsafeRawPointer($0).assumingMemoryBound(to: Int8.self) }, secret.count,
                                     saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                                     UInt32(iterations), &derived, derived.count)
            }
        }
        return SymmetricKey(data: derived)
    }
}

/// One portable document for both libraries. Media, caches and credentials stay local.
struct LibraryBackup: Codable, Sendable {
    var format = "tegnal-library"
    var version = 1
    var exportedAt = ISO8601DateFormatter().string(from: Date())
    var comics: MangaBackup
    var images: BooruBackup
    var challenges: ChallengeBackup
    static let maximumBytes = 128 * 1024 * 1024

    static func capture(database: AppDatabase, images: BooruStore, recentWorks: [RecentWork] = [], recentImages: [RecentImage] = []) throws -> Self {
        var imageBackup = try images.exportBackup()
        for index in imageBackup.favorites.indices { imageBackup.favorites[index].post = imageBackup.favorites[index].post.cloudMetadata }
        let serverIDs = Set(imageBackup.servers.map(\.id))
        let recents = recentImages.filter { serverIDs.contains($0.post.serverID) }
            .map { BooruBackup.Recent(post: $0.post.cloudMetadata, openedAt: $0.openedAt.timeIntervalSince1970) }
        // Left out when empty, so a backup without them reads exactly as before.
        imageBackup.recentImages = recents.isEmpty ? nil : recents
        var comics = try MangaBackup.capture(database)
        comics.recent_works = recentWorks.isEmpty ? nil : recentWorks.map(MangaBackup.RecentRecord.init)
        let value = try Self(comics: comics, images: imageBackup,
                             challenges: ChallengeBackup(games: ChallengeStore(images).definitions()))
        try value.validate()
        return value
    }

    func validate() throws {
        guard format == "tegnal-library", version == 1 else { throw LibraryBackupError.invalid }
        try comics.validate(); try images.validate(); try challenges.validate()
    }

    func encoded() throws -> Data {
        try validate()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        guard data.count <= Self.maximumBytes else { throw LibraryBackupError.invalid }
        return data
    }

    /// With a password the file is locked (`LockedBackup`) and named so people can tell it apart.
    static func export(database: AppDatabase, images: BooruStore, recentWorks: [RecentWork] = [], recentImages: [RecentImage] = [], password: String? = nil) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(password == nil ? "tegnal-backup.json" : "tegnal-backup-locked.json")
        var data = try capture(database: database, images: images, recentWorks: recentWorks, recentImages: recentImages).encoded()
        if let password { data = try LockedBackup.lock(data, password: password) }
        try data.write(to: url, options: .atomic)
        return url
    }
}

/// A missing mode in an older backup never clears the other mode's local library.
struct LibraryBackupImport: Sendable {
    var comics: MangaBackup?
    var images: BooruBackup?
    var challenges: ChallengeBackup?
    var workCount: Int { (comics?.works.count ?? 0) + (images?.favorites.count ?? 0) }
    var folderCount: Int { (comics?.folders.count ?? 0) + (images?.folders.count ?? 0) }

    /// A locked backup needs its password: without one this throws `LockedBackupError.passwordRequired`.
    static func read(_ url: URL, password: String? = nil) throws -> Self {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        // Sealing grows the file by its base64 text, so a locked file may be a third larger.
        guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max) <= LibraryBackup.maximumBytes * 2 else { throw LibraryBackupError.invalid }
        var data = try Data(contentsOf: url)
        if LockedBackup.isLocked(data) {
            guard let password else { throw LockedBackupError.passwordRequired }
            data = try LockedBackup.unlock(data, password: password)
        }
        return try decode(data)
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= LibraryBackup.maximumBytes,
              var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw LibraryBackupError.invalid }
        let decoder = JSONDecoder()
        let value: Self
        if object["format"] as? String == "tegnal-library" {
            let combined = try decoder.decode(LibraryBackup.self, from: data)
            try combined.validate()
            value = .init(comics: combined.comics, images: combined.images, challenges: combined.challenges)
        } else if object["format"] != nil {
            // Keep standalone image and challenge imports compatible with their existing formats.
            if let images = try? BooruBackup.decode(data) { value = .init(images: images) }
            else if let challenges = try? ChallengeBackup.decode(data) { value = .init(challenges: challenges) }
            else { throw LibraryBackupError.invalid }
        } else {
            if let folders = object["folders"] as? [[String: Any]] {
                object["folders"] = folders.map { MangaImportMetadata.normalized($0) }
            }
            value = try .init(comics: decoder.decode(MangaBackup.self, from: JSONSerialization.data(withJSONObject: object)))
        }
        try value.validate()
        return value
    }

    func validate() throws {
        guard comics != nil || images != nil || challenges != nil else { throw LibraryBackupError.invalid }
        try comics?.validate(); try images?.validate(); try challenges?.validate()
    }

    /// Validate everything before touching either library. An error during either
    /// write body rolls back both transactions; records absent from the file stay local.
    func restore(database: AppDatabase, images store: BooruStore) throws {
        try validate()
        try Task.checkCancellation()
        try database.dbWriter.write { mangaDB in
            try store.database.write { imageDB in
                try comics?.restore(in: mangaDB)
                if let images { try store.restoreBackup(images, in: imageDB) }
                if let challenges {
                    for game in challenges.games {
                        try imageDB.execute(sql: "INSERT INTO challenges (id, payload) VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET payload = excluded.payload",
                                            arguments: [game.id, try JSONEncoder().encode(game)])
                    }
                }
                try Task.checkCancellation()
            }
        }
    }
}

/// The original comics JSON shape remains readable, with portable fields only.
struct MangaBackup: Codable, Sendable {
    struct FolderRecord: Codable, Sendable {
        var id: Int64?
        var name: String
        var color: Int64?
        var sort_order: Int?
        var source_group_id: Int64?
        var description: String?
    }
    struct WorkRecord: Codable, Sendable {
        var gallery_id: Int64
        var title: String?
        var artists: String?
        var note: String?
        var bookmarked_at: String?
        var language: String?
        var type: String?
        var series: String?
        var groups: String?
        var tags: String?
        var published_at: String?
        var thumb_page: Int?
        /// The comics site the work was saved from; older backups leave it out.
        var site: String? = nil
        var folders: [String]?
    }
    struct ArtistRecord: Codable, Sendable { var name: String; var kind: Int?; var note: String? }
    struct SearchRecord: Codable, Sendable { var query: String; var used_at: Double }
    struct RuleRecord: Codable, Sendable { var folder: String; var query: String; var excluded: String?; var includesOtherFolders: Bool?; var isEnabled: Bool?; var sources: [String]?; var keepsOriginal: Bool? = nil; var matchesAnyTag: Bool? = nil }
    /// A recently opened work; `opened_at` is seconds since 1970, as both apps write it.
    struct RecentRecord: Codable, Sendable {
        var gallery_id: Int64
        var title: String
        var artists: String
        var details: String
        var site: String?
        var language: String?
        var type: String?
        var tags: [String]?
        var opened_at: Double
        init(_ work: RecentWork) {
            gallery_id = work.id; title = work.item.title; artists = work.item.artists; details = work.item.details; site = work.item.site
            language = work.language; type = work.type; tags = work.tags; opened_at = work.openedAt.timeIntervalSince1970
        }
        var work: RecentWork {
            RecentWork(item: ReadingQueueItem(id: gallery_id, title: title, artists: artists, details: details, site: site),
                       openedAt: Date(timeIntervalSince1970: opened_at), language: language, type: type, tags: tags)
        }
    }
    var version = 2
    var exported_at: String?
    var folders: [FolderRecord]
    var works: [WorkRecord]
    var artists: [ArtistRecord]
    var history: [SearchRecord]?
    var saved_searches: [String]?
    var folder_rules: [RuleRecord]?
    /// Optional so backups from before recent works still read.
    var recent_works: [RecentRecord]?

    static func capture(_ database: AppDatabase) throws -> Self {
        try database.dbWriter.read { db in
            let folders = try AppDatabase.fetchFolders(db)
            let works = try AppDatabase.fetchWorks(db)
            let artists = try ArtistMemo.order(ArtistMemo.Columns.name.asc).fetchAll(db)
            return Self(exported_at: ISO8601DateFormatter().string(from: Date()), folders: folders.map {
                .init(id: $0.id, name: $0.name, color: $0.color, sort_order: $0.sortOrder, source_group_id: $0.sourceGroupId, description: $0.description)
            }, works: works.map {
                .init(gallery_id: $0.galleryId, title: $0.title, artists: $0.artists, note: $0.note, bookmarked_at: $0.bookmarkedAt,
                      language: $0.language, type: $0.type, series: $0.series, groups: $0.groups, tags: $0.tags,
                      published_at: $0.publishedAt, thumb_page: $0.thumbPage, site: $0.site, folders: $0.folders.map(\.name))
            }, artists: artists.map { .init(name: $0.name, kind: $0.kind, note: $0.note) },
                        history: try Row.fetchAll(db, sql: "SELECT * FROM search_history ORDER BY used_at DESC").map { .init(query: $0["query"], used_at: $0["used_at"]) },
                        saved_searches: try String.fetchAll(db, sql: "SELECT query FROM saved_searches ORDER BY query"),
                        folder_rules: try AppDatabase.fetchFolderRules(db).compactMap { rule in
                            guard let id = try AppDatabase.folderID(ofRule: rule, db: db), let folder = folders.first(where: { $0.id == id }) else { return nil }
                            let sources = try rule.sources?.compactMap { try String.fetchOne(db, sql: "SELECT name FROM folders WHERE sync_id = ?", arguments: [$0]) }
                            return .init(folder: folder.name, query: rule.query, excluded: rule.excluded, includesOtherFolders: rule.includesOtherFolders, isEnabled: rule.isEnabled, sources: sources, keepsOriginal: rule.keepsOriginal, matchesAnyTag: rule.matchesAnyTag)
                        })
        }
    }

    func validate() throws {
        let names = Set(folders.map(\.name))
        guard [1, 2].contains(version), names.count == folders.count,
              folders.allSatisfy({ !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (0...0xFFFFFFFF).contains($0.color ?? 0xFF2563EB) }),
              Set(works.map(\.gallery_id)).count == works.count,
              works.allSatisfy({ $0.gallery_id > 0 && ($0.thumb_page ?? 1) > 0 && Set($0.folders ?? []).isSubset(of: names) }),
              artists.allSatisfy({ !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && SavedCollectionKind.allCases.compactMap(\.mangaKind).contains($0.kind ?? 0) }),
              Set(artists.map { $0.name + "\u{0}" + String($0.kind ?? 0) }).count == artists.count,
              (history ?? []).allSatisfy({ !$0.query.isEmpty && $0.used_at.isFinite }),
              (saved_searches ?? []).allSatisfy({ !$0.isEmpty }),
              (folder_rules ?? []).allSatisfy({ names.contains($0.folder) && !$0.query.isEmpty }),
              (recent_works ?? []).allSatisfy({ $0.gallery_id > 0 && $0.opened_at.isFinite }) else { throw LibraryBackupError.invalid }
    }

    func restore(in db: Database) throws {
        var mapping: [String: Int64] = [:]
        for record in folders {
            // A new folder from a backup that kept no color takes the next one, as a new folder does.
            var folder = try Folder.filter(Folder.Columns.name == record.name).fetchOne(db)
                ?? Folder(name: record.name, color: AppDatabase.nextFolderColor(existingColors: Int64.fetchAll(db, sql: "SELECT color FROM folders")))
            folder.color = record.color.map(FolderPalette.vivid) ?? folder.color
            folder.description = record.description ?? folder.description
            folder.sourceGroupId = record.source_group_id ?? folder.sourceGroupId
            try folder.save(db)
            let id = folder.id!
            mapping[record.name] = id
            try db.execute(sql: "UPDATE folders SET sync_id = COALESCE(sync_id, ?) WHERE id = ?",
                           arguments: [record.name == "미분류" ? "unsorted" : UUID().uuidString, id])
        }
        let importedOrder = folders.enumerated().sorted {
            ($0.element.sort_order ?? $0.offset) < ($1.element.sort_order ?? $1.offset)
        }.compactMap { mapping[$0.element.name] }
        let remaining = try Int64.fetchAll(db, sql: "SELECT id FROM folders ORDER BY sort_order, id").filter { !importedOrder.contains($0) }
        for (position, id) in (importedOrder + remaining).enumerated() {
            try db.execute(sql: "UPDATE folders SET sort_order = ? WHERE id = ?", arguments: [position, id])
        }
        let order = try String.fetchAll(db, sql: "SELECT sync_id FROM folders WHERE sync_id IS NOT NULL ORDER BY sort_order, id")
        try db.execute(sql: "INSERT OR REPLACE INTO library_order VALUES ('folders', ?)", arguments: [try JSONEncoder().encode(order)])
        for record in works {
            let existing = try Work.filter(Work.Columns.galleryId == record.gallery_id).fetchOne(db)
            var work = existing ?? Work(galleryId: record.gallery_id)
            work.title = record.title ?? work.title; work.artists = record.artists ?? work.artists
            work.note = record.note ?? work.note; work.language = record.language ?? work.language
            work.type = record.type ?? work.type; work.series = record.series ?? work.series
            work.groups = record.groups ?? work.groups; work.tags = record.tags ?? work.tags
            work.bookmarkedAt = record.bookmarked_at ?? work.bookmarkedAt
            work.publishedAt = record.published_at ?? work.publishedAt; work.thumbPage = record.thumb_page ?? work.thumbPage
            if work.site == nil { work.site = record.site }
            try work.save(db)
            var destinations = (record.folders ?? []).compactMap { mapping[$0] }
            if destinations.isEmpty, try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM folder_works WHERE work_id = ?", arguments: [work.id]) == 0 {
                destinations = [try AppDatabase.unfiledFolder(in: db).id!]
            }
            for id in destinations {
                try db.execute(sql: "INSERT INTO folder_works (folder_id, work_id, added_at) VALUES (?, ?, ?) ON CONFLICT(folder_id, work_id) DO UPDATE SET added_at = MAX(added_at, excluded.added_at)", arguments: [id, work.id, work.bookmarkedAt])
            }
            try TasteStore.record(existing == nil ? .imported : .metadata, item: .comic(work.galleryId, tags: work.tags), db: db)
        }
        for artist in artists {
            try db.execute(sql: "INSERT INTO artists (name, kind, note, bookmarked_at) VALUES (?, ?, ?, ?) ON CONFLICT(name, kind) DO UPDATE SET note = COALESCE(excluded.note, artists.note)",
                           arguments: [artist.name, artist.kind ?? 0, artist.note, ISO8601DateFormatter().string(from: Date())])
        }
        for search in history ?? [] {
            try db.execute(sql: "INSERT INTO search_history VALUES (?, ?) ON CONFLICT(query) DO UPDATE SET used_at = MAX(used_at, excluded.used_at)", arguments: [search.query, search.used_at])
        }
        for query in saved_searches ?? [] { try db.execute(sql: "INSERT OR IGNORE INTO saved_searches VALUES (?)", arguments: [query]) }
        for record in folder_rules ?? [] {
            guard let id = mapping[record.folder] else { continue }
            let sources = try record.sources?.compactMap { name in try mapping[name].map { try AppDatabase.folderIdentity($0, db: db) } }
            try AppDatabase.storeFolderRule(FolderRule(folder: try AppDatabase.folderIdentity(id, db: db), query: record.query, excluded: record.excluded ?? "", isEnabled: record.isEnabled, sources: sources, includesOtherFolders: record.includesOtherFolders, keepsOriginal: record.keepsOriginal, matchesAnyTag: record.matchesAnyTag), db: db)
        }
    }
}

/// Kept for callers which need to read/export the previous comics-only format.
enum MangaLibraryBackup {
    static func export(database: AppDatabase) throws -> URL {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tegnal-comics-\(UUID().uuidString).json")
        try encoder.encode(MangaBackup.capture(database)).write(to: url, options: .atomic)
        return url
    }
}
