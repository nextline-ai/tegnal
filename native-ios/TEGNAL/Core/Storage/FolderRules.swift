import Foundation
import GRDB

/// A smart folder's rule. A folder has at most one, kept in its own row so iCloud merges
/// edits folder by folder, and folders are named by their sync identity.
struct FolderRule: Identifiable, Codable, Hashable, Sendable {
    static let keyPrefix = "folder_rule."
    var folder: String
    var query: String
    var excluded = ""
    /// Switching a rule off keeps its tags. Optional so rules saved before this still decode.
    var isEnabled: Bool?
    /// Folders the rule reads from. Absent follows wherever new saves land.
    var sources: [String]?
    /// Reads every folder, including ones made later.
    var includesOtherFolders: Bool?
    /// Comics only: a matching work also stays in the folder it came from. Rules saved before
    /// this choice existed copied, so absent reads as true; the editor always writes it.
    /// Images are in one folder at a time and always move.
    var keepsOriginal: Bool?
    /// A work or image needs one of the tags instead of every one. Absent, as in rules saved
    /// before this choice, means every tag.
    var matchesAnyTag: Bool?
    var id: String { folder }
    var matchesAny: Bool { matchesAnyTag == true }
    var isActive: Bool { isEnabled != false }
    var copies: Bool { keepsOriginal ?? true }
    var workQuery: WorkQuery { WorkQuery(query, excluding: excluded, matchingAny: matchesAny) }

    /// The mark stays with the name, so every list of folders shows it.
    static func markedName(_ name: String, isSmart: Bool) -> String { isSmart ? name + "\u{00A0}✦" : name }

    /// Parsed once, because a library is scanned on every edit of the tags.
    var postMatcher: (BooruPost) -> Bool {
        guard !workQuery.isEmpty else { return { _ in false } }
        let terms = query.split { $0.isWhitespace || $0 == "," }.map(String.init)
        // One line needs every term; a line each needs any one. A `-` term always keeps an image out.
        let wanted = matchesAny ? terms.filter { !$0.hasPrefix("-") } : terms
        let required = BooruBlacklist(matchesAny ? wanted.joined(separator: "\n") : wanted.joined(separator: " "))
        let leftOut = excluded.split { $0.isWhitespace || $0 == "," }.map(String.init) + (matchesAny ? terms.filter { $0.hasPrefix("-") }.map { String($0.dropFirst()) } : [])
        let refused = BooruBlacklist(leftOut.joined(separator: "\n"))
        return { required.contains($0) && !refused.contains($0) }
    }
}

struct SmartFolderChoice: Identifiable, Hashable {
    let id: String
    let name: String
    let canBeSmart: Bool
}

/// What a smart folder needs from either library.
protocol SmartFolderLibrary {
    func folderChoices() throws -> [SmartFolderChoice]
    /// Where new saves land, which is what a rule reads unless it says otherwise.
    func defaultRuleSources() throws -> Set<String>
    func rule(forFolder id: String) throws -> FolderRule?
    func smartRules() throws -> [FolderRule]
    func matchingCount(_ rule: FolderRule) throws -> Int
    /// Saved works that match the tags but sit in folders the rule does not look in.
    func matchingCountElsewhere(_ rule: FolderRule) throws -> Int
    func createRuleFolder(named name: String) throws -> String
    func saveRule(_ rule: FolderRule) throws
    func deleteRule(forFolder id: String) throws
    func fill(_ rule: FolderRule) throws
}

enum LibrarySavePreferences {
    static let defaultFolderKey = "library.defaultFolderIdentity"
    static let legacyDefaultFolderKey = "library.defaultFolder"
    static let rulesEnabledKey = "library.folderRules"
    static var rulesEnabled: Bool { ReaderPreferences.defaults.object(forKey: rulesEnabledKey) as? Bool ?? true }

    /// Row IDs differ between devices, so an older local choice moves to the folder's identity.
    static func defaultFolderIdentity(_ db: Database, defaults: UserDefaults = ReaderPreferences.defaults) throws -> String? {
        if let identity = defaults.string(forKey: defaultFolderKey) { return identity }
        let legacy = defaults.integer(forKey: legacyDefaultFolderKey)
        guard legacy != 0, let identity = try String.fetchOne(db, sql: "SELECT sync_id FROM folders WHERE id = ?", arguments: [legacy]) else { return nil }
        defaults.set(identity, forKey: defaultFolderKey)
        defaults.removeObject(forKey: legacyDefaultFolderKey)
        return identity
    }
}

extension AppDatabase {
    private static let legacyRulesKey = "folder_rules"

    /// A row that cannot be read, say from a newer version, never blocks a save.
    static func fetchFolderRules(_ db: Database) throws -> [FolderRule] {
        try Data.fetchAll(db, sql: "SELECT value FROM library_order WHERE key GLOB ?", arguments: [FolderRule.keyPrefix + "*"])
            .compactMap { try? JSONDecoder().decode(FolderRule.self, from: $0) }
    }

    static func storeFolderRule(_ rule: FolderRule, db: Database) throws {
        try db.execute(sql: "INSERT OR REPLACE INTO library_order VALUES (?, ?)", arguments: [FolderRule.keyPrefix + rule.folder, try JSONEncoder().encode(rule)])
    }

    /// Rules used to share one synced row. The first rule of each folder is the one kept.
    static func adoptLegacyFolderRules(_ db: Database) throws {
        guard let data = try Data.fetchOne(db, sql: "SELECT value FROM library_order WHERE key = ?", arguments: [legacyRulesKey]) else { return }
        var filled = Set(try fetchFolderRules(db).map(\.folder))
        for rule in (try? JSONDecoder().decode([FolderRule].self, from: data)) ?? [] where filled.insert(rule.folder).inserted {
            try storeFolderRule(rule, db: db)
        }
        try db.execute(sql: "DELETE FROM library_order WHERE key = ?", arguments: [legacyRulesKey])
    }

    func adoptLegacyFolderRules() throws { try dbWriter.write { try Self.adoptLegacyFolderRules($0) } }

    /// Rules whose folder was deleted, here or on another device, are skipped.
    static func folderID(ofRule rule: FolderRule, db: Database) throws -> Int64? {
        try Int64.fetchOne(db, sql: "SELECT id FROM folders WHERE sync_id = ?", arguments: [rule.folder])
    }

    static func folderIdentity(_ id: Int64, db: Database) throws -> String {
        if let identity = try String.fetchOne(db, sql: "SELECT sync_id FROM folders WHERE id = ?", arguments: [id]) { return identity }
        let name = try String.fetchOne(db, sql: "SELECT name FROM folders WHERE id = ?", arguments: [id])
        let identity = name == "미분류" ? "unsorted" : UUID().uuidString
        try db.execute(sql: "UPDATE folders SET sync_id = ? WHERE id = ?", arguments: [identity, id])
        return identity
    }

    func identity(ofFolder id: Int64) throws -> String {
        try dbWriter.write { try Self.folderIdentity(id, db: $0) }
    }

    /// Every saved work by number, with the folders it is in.
    func savedWorkFolders() throws -> [Int64: Set<Int64>] {
        try dbWriter.read { db in
            var folders: [Int64: Set<Int64>] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT w.gallery_id, fw.folder_id FROM works w LEFT JOIN folder_works fw ON fw.work_id = w.id") {
                let id: Int64 = row[0]
                folders[id, default: []].formUnion([row[1] as Int64?].compactMap { $0 })
            }
            return folders
        }
    }

    /// Takes a work out of folders, into Unfiled when no folder is left.
    func removeWork(galleryId: Int64, fromFolders folderIDs: Set<Int64>) throws {
        guard !folderIDs.isEmpty else { return }
        let left = try dbWriter.write { db -> Int in
            guard let workID = try Int64.fetchOne(db, sql: "SELECT id FROM works WHERE gallery_id = ?", arguments: [galleryId]) else { return -1 }
            try db.execute(sql: "DELETE FROM folder_works WHERE work_id = ? AND folder_id IN (\(folderIDs.map(String.init).joined(separator: ",")))", arguments: [workID])
            return try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM folder_works WHERE work_id = ?", arguments: [workID]) ?? 0
        }
        if left == 0 { try addWork(galleryId: galleryId, folderID: try unfiledFolderID()) }
    }

    /// Unfiled, where a work in no other folder belongs.
    func unfiledFolderID() throws -> Int64 {
        if let unfiled = try listFolders().first(where: { $0.name == "미분류" })?.id { return unfiled }
        guard let id = try ensureDefaultFolder().id else { throw BooruError.storage }
        return id
    }

    /// The saved works in a folder, by number.
    func galleryIDs(inFolder folderID: Int64) throws -> [Int64] {
        try dbWriter.read { try Int64.fetchAll($0, sql: "SELECT w.gallery_id FROM folder_works fw JOIN works w ON w.id = fw.work_id WHERE fw.folder_id = ?", arguments: [folderID]) }
    }

    /// Takes a work out of a folder. A work no other folder holds leaves the library, as removing
    /// its bookmark would.
    func removeWork(galleryId: Int64, fromFolder folderID: Int64) throws {
        let others = try dbWriter.write { db -> Int in
            guard let workID = try Int64.fetchOne(db, sql: "SELECT id FROM works WHERE gallery_id = ?", arguments: [galleryId]) else { return -1 }
            try db.execute(sql: "DELETE FROM folder_works WHERE folder_id = ? AND work_id = ?", arguments: [folderID, workID])
            return try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM folder_works WHERE work_id = ?", arguments: [workID]) ?? 0
        }
        if others == 0 { try deleteWork(galleryId: galleryId) }
    }

    func folderID(identity: String) throws -> Int64? {
        try dbWriter.read { try Int64.fetchOne($0, sql: "SELECT id FROM folders WHERE sync_id = ?", arguments: [identity]) }
    }

    func folderRules() throws -> [(rule: FolderRule, folder: Folder)] {
        try dbWriter.read { db in
            let folders = try Self.fetchFolders(db)
            let rules: [(rule: FolderRule, folder: Folder)] = try Self.fetchFolderRules(db).compactMap { rule in
                guard let id = try Self.folderID(ofRule: rule, db: db), let folder = folders.first(where: { $0.id == id }) else { return nil }
                return (rule, folder)
            }
            return rules.sorted { ($0.folder.sortOrder, $0.folder.id ?? 0) < ($1.folder.sortOrder, $1.folder.id ?? 0) }
        }
    }

    /// Unfiled and the default save folder: a work anywhere else was put there by someone.
    private static func landingFolderIDs(_ db: Database) throws -> [Int64] {
        var ids = try Int64.fetchAll(db, sql: "SELECT id FROM folders WHERE name = '미분류'")
        if let identity = try LibrarySavePreferences.defaultFolderIdentity(db),
           let id = try Int64.fetchOne(db, sql: "SELECT id FROM folders WHERE sync_id = ?", arguments: [identity]) { ids.append(id) }
        return ids
    }

    /// Which works a rule may take, over `works` aliased as `w`.
    private static func sourceCondition(_ rule: FolderRule, db: Database) throws -> String? {
        if rule.includesOtherFolders == true { return nil }
        func list(_ ids: [Int64]) -> String { ids.map(String.init).joined(separator: ",") }
        guard rule.sources != nil else {
            return "NOT EXISTS (SELECT 1 FROM folder_works fw WHERE fw.work_id = w.id AND fw.folder_id NOT IN (\(list(try landingFolderIDs(db)))))"
        }
        return "EXISTS (SELECT 1 FROM folder_works fw WHERE fw.work_id = w.id AND fw.folder_id IN (\(list(try sourceFolderIDs(rule, db: db)))))"
    }

    /// The folders a rule looks in, never its own: where a moving rule takes works from.
    private static func sourceFolderIDs(_ rule: FolderRule, db: Database) throws -> [Int64] {
        let own = try folderID(ofRule: rule, db: db)
        let ids: [Int64]
        if rule.includesOtherFolders == true { ids = try Int64.fetchAll(db, sql: "SELECT id FROM folders") }
        else if let sources = rule.sources {
            let marks = sources.map { _ in "?" }.joined(separator: ",")
            ids = sources.isEmpty ? [] : try Int64.fetchAll(db, sql: "SELECT id FROM folders WHERE sync_id IN (\(marks))", arguments: StatementArguments(sources))
        } else { ids = try landingFolderIDs(db) }
        return ids.filter { $0 != own }
    }

    private static func matching(_ rule: FolderRule, db: Database) throws -> (sql: String, arguments: [DatabaseValueConvertible]) {
        let (conditions, arguments) = rule.workQuery.conditions
        return (try sourceCondition(rule, db: db).map { "\(conditions) AND \($0)" } ?? conditions, arguments)
    }

    func matchingWorkCount(_ rule: FolderRule) throws -> Int {
        guard !rule.workQuery.isEmpty else { return 0 }
        return try dbWriter.read { db in
            let (conditions, arguments) = try Self.matching(rule, db: db)
            return try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM works w WHERE \(conditions)", arguments: StatementArguments(arguments)) ?? 0
        }
    }

    func matchingWorkCountElsewhere(_ rule: FolderRule) throws -> Int {
        guard !rule.workQuery.isEmpty, rule.includesOtherFolders != true else { return 0 }
        return try dbWriter.read { db in
            let (conditions, arguments) = rule.workQuery.conditions
            guard let source = try Self.sourceCondition(rule, db: db) else { return 0 }
            let own = try Self.folderID(ofRule: rule, db: db) ?? -1
            let sql = "SELECT COUNT(*) FROM works w WHERE \(conditions) AND NOT (\(source)) AND NOT EXISTS (SELECT 1 FROM folder_works fw WHERE fw.work_id = w.id AND fw.folder_id = ?)"
            return try Int.fetchOne(db, sql: sql, arguments: StatementArguments(arguments + [own])) ?? 0
        }
    }

    /// Files saved works in a folder. A copying rule leaves them where they were too; a moving
    /// rule takes them out of the folders it looked in. Either way they leave Unfiled, which holds
    /// only works in no other folder.
    func addMatchingWorks(_ rule: FolderRule, toFolder folderID: Int64) throws {
        guard !rule.workQuery.isEmpty else { return }
        let now = ISO8601DateFormatter().string(from: Date())
        try dbWriter.write { db in
            let (conditions, arguments) = try Self.matching(rule, db: db)
            let matched = try Int64.fetchAll(db, sql: "SELECT w.id FROM works w WHERE \(conditions)", arguments: StatementArguments(arguments))
            for workID in matched {
                // Filing by a rule is not a new save, so a work already there keeps its date.
                try db.execute(sql: "INSERT OR IGNORE INTO folder_works (folder_id, work_id, added_at) VALUES (?, ?, ?)", arguments: [folderID, workID, now])
            }
            if !rule.copies {
                let sources = try Self.sourceFolderIDs(rule, db: db).filter { $0 != folderID }
                if !sources.isEmpty {
                    for workID in matched {
                        try db.execute(sql: "DELETE FROM folder_works WHERE work_id = ? AND folder_id IN (\(sources.map(String.init).joined(separator: ",")))", arguments: [workID])
                    }
                }
            }
            try Self.leaveUnfiled(whenIn: folderID, db: db)
        }
    }

    private static func leaveUnfiled(whenIn folderID: Int64, db: Database) throws {
        guard let unfiled = try Int64.fetchOne(db, sql: "SELECT id FROM folders WHERE name = '미분류' ORDER BY sort_order ASC, id ASC LIMIT 1"), unfiled != folderID else { return }
        try db.execute(sql: "DELETE FROM folder_works WHERE folder_id = ? AND work_id IN (SELECT work_id FROM folder_works WHERE folder_id = ?)", arguments: [unfiled, folderID])
    }

    /// Runs once for a new save and once when its tags first arrive, so a work a person
    /// moves stays where they put it, whether or not it fits the folder's tags.
    /// Every copying rule that matches adds the work; the first moving rule in folder order
    /// takes it out of where it was, and later moving rules leave it alone.
    static func applyFolderRules(toWork workID: Int64, now: String, db: Database) throws {
        guard LibrarySavePreferences.rulesEnabled else { return }
        let order = try String.fetchAll(db, sql: "SELECT sync_id FROM folders WHERE sync_id IS NOT NULL ORDER BY sort_order, id")
        // Read once, or the first match would hide the work from every later rule.
        let rules = try fetchFolderRules(db).filter { rule in
            guard rule.isActive, !rule.workQuery.isEmpty else { return false }
            guard let source = try sourceCondition(rule, db: db) else { return true }
            return try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM works w WHERE w.id = ? AND \(source))", arguments: [workID]) == true
        }.sorted { (order.firstIndex(of: $0.folder) ?? .max) < (order.firstIndex(of: $1.folder) ?? .max) }
        let before = Set(try Int64.fetchAll(db, sql: "SELECT folder_id FROM folder_works WHERE work_id = ?", arguments: [workID]))
        var moved = false
        for rule in rules where rule.copies || !moved {
            guard let folderID = try folderID(ofRule: rule, db: db) else { continue }
            let (conditions, arguments) = rule.workQuery.conditions
            let values: [DatabaseValueConvertible] = [workID] + arguments
            guard try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM works w WHERE w.id = ? AND \(conditions))", arguments: StatementArguments(values)) == true else { continue }
            try db.execute(sql: "INSERT OR IGNORE INTO folder_works (folder_id, work_id, added_at) VALUES (?, ?, ?)", arguments: [folderID, workID, now])
            if !rule.copies {
                moved = true
                // Only folders it was in before, so a copy another smart folder just made stays.
                for source in try sourceFolderIDs(rule, db: db) where source != folderID && before.contains(source) {
                    try db.execute(sql: "DELETE FROM folder_works WHERE folder_id = ? AND work_id = ?", arguments: [source, workID])
                }
            }
            guard let unfiled = try Int64.fetchOne(db, sql: "SELECT id FROM folders WHERE name = '미분류' ORDER BY sort_order ASC, id ASC LIMIT 1"), unfiled != folderID else { continue }
            try db.execute(sql: "DELETE FROM folder_works WHERE folder_id = ? AND work_id = ?", arguments: [unfiled, workID])
        }
    }

    func folderIDs(galleryId: Int64) throws -> [Int64] {
        try dbWriter.read { try Int64.fetchAll($0, sql: "SELECT fw.folder_id FROM folder_works fw JOIN works w ON w.id = fw.work_id WHERE w.gallery_id = ? ORDER BY fw.added_at", arguments: [galleryId]) }
    }

    /// Holds and quick saves land here; a folder deleted since falls back to Unfiled. `listed` reuses
    /// a folder list already read, which is slow to read again in a library with many folders.
    func defaultSaveFolder(listed: [Folder]? = nil) throws -> Folder {
        let folders = try listed ?? listFolders()
        let chosen = try dbWriter.read { db in
            try LibrarySavePreferences.defaultFolderIdentity(db).flatMap { try Int64.fetchOne(db, sql: "SELECT id FROM folders WHERE sync_id = ?", arguments: [$0]) }
        }
        return try folders.first { $0.id == chosen } ?? folders.first { $0.name == "미분류" } ?? folders.first ?? ensureDefaultFolder()
    }

    /// Adding a work to a real folder takes it out of Unfiled.
    func addWork(galleryId: Int64, folderID: Int64) throws {
        let now = ISO8601DateFormatter().string(from: Date())
        try dbWriter.write { db in
            guard let workID = try Int64.fetchOne(db, sql: "SELECT id FROM works WHERE gallery_id = ?", arguments: [galleryId]) else { return }
            try db.execute(sql: "INSERT INTO folder_works (folder_id, work_id, added_at) VALUES (?, ?, ?) ON CONFLICT(folder_id, work_id) DO UPDATE SET added_at = MAX(added_at, excluded.added_at)", arguments: [folderID, workID, now])
            try Self.leaveUnfiled(whenIn: folderID, db: db)
        }
    }

    /// For merges, which can bring a work's Unfiled membership along with real folders.
    static func leaveUnfiled(workID: Int64, db: Database) throws {
        try db.execute(sql: """
        DELETE FROM folder_works
        WHERE work_id = ? AND folder_id IN (SELECT id FROM folders WHERE name = '미분류')
          AND EXISTS (SELECT 1 FROM folder_works fw JOIN folders f ON f.id = fw.folder_id WHERE fw.work_id = ? AND f.name != '미분류')
        """, arguments: [workID, workID])
    }
}

extension AppDatabase: SmartFolderLibrary {
    func folderChoices() throws -> [SmartFolderChoice] {
        try dbWriter.write { db in
            try Self.fetchFolders(db).compactMap { folder in
                guard let id = folder.id else { return nil }
                return SmartFolderChoice(id: try Self.folderIdentity(id, db: db), name: folder.displayName, canBeSmart: true)
            }
        }
    }

    func defaultRuleSources() throws -> Set<String> {
        try dbWriter.write { db in Set(try Self.landingFolderIDs(db).map { try Self.folderIdentity($0, db: db) }) }
    }

    func rule(forFolder id: String) throws -> FolderRule? {
        try dbWriter.read { try Self.fetchFolderRules($0).first { $0.folder == id } }
    }

    func smartRules() throws -> [FolderRule] { try folderRules().map(\.rule) }
    func matchingCount(_ rule: FolderRule) throws -> Int { try matchingWorkCount(rule) }
    func matchingCountElsewhere(_ rule: FolderRule) throws -> Int { try matchingWorkCountElsewhere(rule) }

    func createRuleFolder(named name: String) throws -> String {
        guard let id = try createFolder(name: name).id else { throw BooruError.storage }
        return try identity(ofFolder: id)
    }

    func saveRule(_ rule: FolderRule) throws {
        try dbWriter.write { try Self.storeFolderRule(rule, db: $0) }
    }

    func deleteRule(forFolder id: String) throws {
        try dbWriter.write { try $0.execute(sql: "DELETE FROM library_order WHERE key = ?", arguments: [FolderRule.keyPrefix + id]) }
    }

    func fill(_ rule: FolderRule) throws {
        guard let id = try dbWriter.read({ try Self.folderID(ofRule: rule, db: $0) }) else { return }
        try addMatchingWorks(rule, toFolder: id)
    }
}

extension BooruStore: SmartFolderLibrary {
    static func fetchFolderRules(_ db: Database) throws -> [FolderRule] {
        try String.fetchAll(db, sql: "SELECT value FROM settings WHERE key GLOB ?", arguments: [FolderRule.keyPrefix + "*"])
            .compactMap { try? JSONDecoder().decode(FolderRule.self, from: Data($0.utf8)) }
    }

    static func storeFolderRule(_ rule: FolderRule, db: Database) throws {
        try db.execute(sql: "INSERT OR REPLACE INTO settings VALUES (?, ?)", arguments: [FolderRule.keyPrefix + rule.folder, String(decoding: JSONEncoder().encode(rule), as: UTF8.self)])
    }

    /// New favorites land in each server's save folder: its Uncategorized unless another is chosen.
    static func landingFolders(_ db: Database) throws -> Set<String> {
        var result = Set(try String.fetchAll(db, sql: "SELECT id FROM folders WHERE id GLOB ? OR id = 'unsorted'", arguments: [BooruFolder.uncategorizedPrefix + "*"]))
        for server in try decodedServers(db) { if let chosen = server.saveFolder { result.insert(chosen) } }
        return result
    }

    private static func rule(_ rule: FolderRule, reads folder: String, landing: Set<String>) -> Bool {
        // Images kept only for their downloads are not favorites a rule files.
        guard folder != rule.folder, folder != BooruFolder.downloadsID else { return false }
        if rule.includesOtherFolders == true { return true }
        return rule.sources?.contains(folder) ?? landing.contains(folder)
    }

    /// An image is in one folder, so the first matching smart folder takes it: one of its server's
    /// own or a global one. Only new favorites come through here, so an image a person moves stays
    /// where they put it.
    static func smartDestination(for post: BooruPost, landing folder: String, db: Database) throws -> String {
        guard LibrarySavePreferences.rulesEnabled else { return folder }
        let landing = try landingFolders(db)
        let rules = try fetchFolderRules(db).filter { $0.isActive && rule($0, reads: folder, landing: landing) }
        guard !rules.isEmpty else { return folder }
        for row in try Row.fetchAll(db, sql: "SELECT id, server_id FROM folders ORDER BY position, name") {
            let id: String = row["id"], owner: String? = row["server_id"]
            guard owner == nil || owner == post.serverID else { continue }
            if let match = rules.first(where: { $0.folder == id }), match.postMatcher(post) { return id }
        }
        return folder
    }

    /// Saved images the rule's folder would take: those it reads, of a server the folder may hold.
    private func matches(_ rule: FolderRule) -> [BooruPost] {
        let matcher = rule.postMatcher, landing = (try? database.read { try Self.landingFolders($0) }) ?? []
        let target = folder(rule.folder)
        return favoriteRecords().compactMap {
            Self.rule(rule, reads: $0.folderID, landing: landing) && target?.holds(serverID: $0.post.serverID) != false && matcher($0.post) ? $0.post : nil
        }
    }

    /// Several servers' folders may share a name, so each is named with its server when more than one is set up.
    func labeledName(_ folder: BooruFolder) -> String {
        let server = servers.count > 1 ? serverName(ofFolder: folder) : nil
        return server.map { folder.displayName + " · " + $0 } ?? folder.displayName
    }

    func folderChoices() throws -> [SmartFolderChoice] {
        folders().map { SmartFolderChoice(id: $0.id, name: labeledName($0), canBeSmart: true) }
    }

    func defaultRuleSources() throws -> Set<String> {
        let landing = try database.read { try Self.landingFolders($0) }
        return Set(folders().map(\.id).filter(landing.contains))
    }

    func rule(forFolder id: String) throws -> FolderRule? {
        try database.read { try Self.fetchFolderRules($0).first { $0.folder == id } }
    }

    func smartRules() throws -> [FolderRule] {
        let rules = try database.read { try Self.fetchFolderRules($0) }
        return folders().compactMap { folder in rules.first { $0.folder == folder.id } }
    }

    func matchingCount(_ rule: FolderRule) throws -> Int { matches(rule).count }
    func matchingCountElsewhere(_ rule: FolderRule) throws -> Int {
        let matcher = rule.postMatcher, landing = try database.read { try Self.landingFolders($0) }
        let target = folder(rule.folder)
        return favoriteRecords().filter {
            $0.folderID != rule.folder && !Self.rule(rule, reads: $0.folderID, landing: landing) && target?.holds(serverID: $0.post.serverID) != false && matcher($0.post)
        }.count
    }
    func createRuleFolder(named name: String) throws -> String { try saveFolder(name: name) }

    func saveRule(_ rule: FolderRule) throws {
        try setSetting(FolderRule.keyPrefix + rule.folder, value: String(decoding: JSONEncoder().encode(rule), as: UTF8.self))
    }

    func deleteRule(forFolder id: String) throws { try removeSetting(FolderRule.keyPrefix + id) }
    func fill(_ rule: FolderRule) throws { try moveFavorites(matches(rule), folderID: rule.folder) }
}

/// Image folders as one server sees them, for a smart folder of that server: its own folders and
/// the global ones, and a new folder made in it. Without a server, it is every folder and a new
/// folder is global.
struct BooruServerFolders: SmartFolderLibrary {
    let store: BooruStore
    let serverID: String?
    private func shown(_ id: String) -> Bool { serverID.map { server in store.folder(id)?.holds(serverID: server) ?? false } ?? true }
    func folderChoices() throws -> [SmartFolderChoice] {
        guard let serverID else { return try store.folderChoices() }
        return store.folders(forServer: serverID).map { SmartFolderChoice(id: $0.id, name: $0.displayName, canBeSmart: true) }
    }
    func defaultRuleSources() throws -> Set<String> { try store.defaultRuleSources().filter(shown) }
    func rule(forFolder id: String) throws -> FolderRule? { try store.rule(forFolder: id) }
    func smartRules() throws -> [FolderRule] { try store.smartRules().filter { shown($0.folder) } }
    func matchingCount(_ rule: FolderRule) throws -> Int { try store.matchingCount(rule) }
    func matchingCountElsewhere(_ rule: FolderRule) throws -> Int { try store.matchingCountElsewhere(rule) }
    func createRuleFolder(named name: String) throws -> String { try store.saveFolder(name: name, serverID: store.newFolderServer(serverID)) }
    func saveRule(_ rule: FolderRule) throws { try store.saveRule(rule) }
    func deleteRule(forFolder id: String) throws { try store.deleteRule(forFolder: id) }
    func fill(_ rule: FolderRule) throws { try store.fill(rule) }
}

/// Comics works whose download is complete on this device, by number. DownloadStore keeps it
/// current; the database reads it from any thread when a work leaves the library.
final class DownloadedWorks: @unchecked Sendable {
    static let shared = DownloadedWorks()
    private let lock = NSLock()
    private var ids: Set<Int64> = []
    func set(_ new: Set<Int64>) { lock.withLock { ids = new } }
    func contains(_ id: Int64) -> Bool { lock.withLock { ids.contains(id) } }
    func intersection(_ other: Set<Int64>) -> Set<Int64> { lock.withLock { ids.intersection(other) } }
}

extension Notification.Name {
    /// Works deleted from the Downloads folder, whose downloads go with them (`object`: `Set<Int64>`).
    static let downloadedWorksDeleted = Notification.Name("tegnal.downloadedWorksDeleted")
}

/// Downloads: where a downloaded work that is saved nowhere else is kept, so Saved shows it.
/// Putting it in another folder takes it out of Downloads (a trigger does this however it gets
/// there); deleting it from another folder brings it back here; deleting it here deletes the
/// download too. Its stored name is a sentinel, shown in the app's language, like Unfiled's.
extension AppDatabase {
    static let downloadsIdentity = "downloads"
    static let downloadsName = "다운로드"

    /// Takes a work out of Downloads as soon as it is in any other folder.
    static func installDownloadsTrigger(_ db: Database) throws {
        try db.execute(sql: """
        CREATE TRIGGER IF NOT EXISTS folder_works_leave_downloads AFTER INSERT ON folder_works
        WHEN NEW.folder_id NOT IN (SELECT id FROM folders WHERE sync_id = 'downloads')
        BEGIN
          DELETE FROM folder_works WHERE work_id = NEW.work_id AND folder_id IN (SELECT id FROM folders WHERE sync_id = 'downloads');
        END
        """)
    }

    static func downloadsFolderID(_ db: Database, creating: Bool) throws -> Int64? {
        if let id = try Int64.fetchOne(db, sql: "SELECT id FROM folders WHERE sync_id = ? LIMIT 1", arguments: [downloadsIdentity]) { return id }
        guard creating else { return nil }
        let order = (try Int.fetchOne(db, sql: "SELECT MAX(sort_order) FROM folders") ?? 0) + 1
        // Names are unique: a folder someone already named so keeps its name.
        var name = downloadsName, number = 1
        while try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM folders WHERE name = ?)", arguments: [name]) == true {
            number += 1; name = "\(downloadsName) \(number)"
        }
        try db.execute(sql: "INSERT INTO folders (name, color, sort_order, created_at, sync_id) VALUES (?, ?, ?, ?, ?)",
                       arguments: [name, FolderPalette.gray, order, ISO8601DateFormatter().string(from: Date()), downloadsIdentity])
        return db.lastInsertedRowID
    }

    func downloadsFolderID() throws -> Int64? { try dbWriter.read { try Self.downloadsFolderID($0, creating: false) } }

    /// Whether a saved work is in Downloads and no other folder: kept for its download, not bookmarked.
    func isOnlyInDownloads(galleryId: Int64) throws -> Bool {
        try dbWriter.read { try Self.isOnlyInDownloads(galleryId: galleryId, db: $0) }
    }
    static func isOnlyInDownloads(galleryId: Int64, db: Database) throws -> Bool {
        let folders = try String?.fetchAll(db, sql: """
        SELECT f.sync_id FROM folder_works fw JOIN works w ON w.id = fw.work_id JOIN folders f ON f.id = fw.folder_id WHERE w.gallery_id = ?
        """, arguments: [galleryId])
        return folders == [downloadsIdentity]
    }

    /// A downloaded work deleted from another folder goes to Downloads instead of leaving the
    /// library. True when it was moved; false when it should be deleted.
    static func keepInDownloads(galleryId: Int64, db: Database) throws -> Bool {
        guard DownloadedWorks.shared.contains(galleryId), try !isOnlyInDownloads(galleryId: galleryId, db: db),
              let workID = try Int64.fetchOne(db, sql: "SELECT id FROM works WHERE gallery_id = ?", arguments: [galleryId]),
              let folder = try downloadsFolderID(db, creating: true) else { return false }
        try db.execute(sql: "DELETE FROM folder_works WHERE work_id = ?", arguments: [workID])
        try db.execute(sql: "INSERT INTO folder_works (folder_id, work_id, added_at) VALUES (?, ?, ?)",
                       arguments: [folder, workID, ISO8601DateFormatter().string(from: Date())])
        return true
    }

    /// Tells the downloads that these deleted works' files go too.
    static func announceDeletedDownloads(_ ids: Set<Int64>) {
        let downloaded = DownloadedWorks.shared.intersection(ids)
        guard !downloaded.isEmpty else { return }
        DispatchQueue.main.async { NotificationCenter.default.post(name: .downloadedWorksDeleted, object: downloaded) }
    }

    /// A finished download saved nowhere is saved to Downloads. Returns whether it was added.
    @discardableResult
    func saveToDownloads(_ gallery: NativeGallery, site: String?) throws -> Bool {
        let exists = try dbWriter.read { try Bool.fetchOne($0, sql: "SELECT EXISTS(SELECT 1 FROM works WHERE gallery_id = ?)", arguments: [gallery.id]) } ?? false
        guard !exists else { return false }
        let folder = try dbWriter.write { try Self.downloadsFolderID($0, creating: true) }
        _ = try upsertWork(galleryId: gallery.id, folderId: folder, title: gallery.title, artists: gallery.artists.joined(separator: ", "),
                           language: gallery.language, type: gallery.type, tags: gallery.tags.joined(separator: ", "),
                           metadataSource: "remote", site: site, pageCount: gallery.displayedPageCount)
        return true
    }

    /// A download deleted elsewhere takes its work out of Downloads; one saved nowhere else leaves the library.
    func leaveDownloads(galleryId: Int64) throws {
        try dbWriter.write { db in
            guard try Self.isOnlyInDownloads(galleryId: galleryId, db: db) else {
                try db.execute(sql: """
                DELETE FROM folder_works WHERE folder_id IN (SELECT id FROM folders WHERE sync_id = 'downloads')
                  AND work_id IN (SELECT id FROM works WHERE gallery_id = ?)
                """, arguments: [galleryId])
                return
            }
            try TasteStore.record(.remove, item: .comic(galleryId), db: db)
            try db.execute(sql: "DELETE FROM folder_works WHERE work_id IN (SELECT id FROM works WHERE gallery_id = ?)", arguments: [galleryId])
            try db.execute(sql: "DELETE FROM works WHERE gallery_id = ?", arguments: [galleryId])
        }
    }
}
