import Foundation

/// How the person chose to keep a backup.
enum BackupKeepChoice: String, Codable, Sendable, Hashable, CaseIterable {
    /// The rules decide: kept longer when it is one of the backups worth keeping longer, otherwise ordinary.
    case automatic
    /// Kept longer whatever the rules say: inside the size limit, removed only after every ordinary backup.
    case long
    /// Never removed by TEGNAL and not counted toward the size limit. Only the person deletes it.
    case always
}

/// How a backup is kept now, from the choice and the rules.
enum BackupKeep: String, Sendable, Hashable {
    case ordinary, long, always
}

/// The keep choices one device made, by backup file name. Every device writes only its own list, so
/// lists never conflict; for each backup the newest choice of any device wins.
struct BackupKeepList: Codable, Equatable, Sendable {
    struct Mark: Codable, Equatable, Sendable {
        var keep: BackupKeepChoice
        var at: Date
    }
    var device: String
    var updatedAt: Date
    var marks: [String: Mark]

    static let prefix = "keep-"
    static let fileExtension = "json"
    static func fileName(device: String) -> String { prefix + device + "." + fileExtension }
    /// The device of a list file name; nil for any other file.
    static func device(fileName: String) -> String? {
        guard fileName.hasPrefix(prefix), fileName.hasSuffix("." + fileExtension) else { return nil }
        let device = String(fileName.dropFirst(prefix.count).dropLast(fileExtension.count + 1))
        return device.isEmpty ? nil : device
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    static func decode(_ data: Data) -> BackupKeepList? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(BackupKeepList.self, from: data)
    }

    /// The newest choice for each backup across all lists. `automatic` is left out.
    static func merged(_ lists: [BackupKeepList]) -> [String: BackupKeepChoice] {
        var newest: [String: Mark] = [:]
        for list in lists {
            for (name, mark) in list.marks where newest[name].map({ mark.at > $0.at }) ?? true { newest[name] = mark }
        }
        return newest.compactMapValues { $0.keep == .automatic ? nil : $0.keep }
    }
}

/// Which backups go. Works from names, sizes and keep choices only.
///
/// Three ways a backup is kept:
/// - **Always**: chosen by the person. Never removed and not counted toward the limit.
/// - **Longer**: the backups worth keeping longer (see `longKept`) and those the person chose. They count
///   toward the limit and are not thinned; over the limit they go only after every ordinary backup,
///   oldest first, and the newest backup of each device never goes.
/// - **Ordinary**: everything else. Automatic backups made every few days are thinned as they age, so the
///   kept ones grow further apart rather than the oldest simply disappearing. Over the limit, the one whose
///   removal leaves the smallest gap for its age goes first, again widening the spacing.
enum BackupRetention {
    static let limit: Int64 = 100 * 1024 * 1024
    private static let day: TimeInterval = 24 * 3600
    /// How often an automatic backup is made while the app is used.
    static let periodicInterval: TimeInterval = 3 * day
    /// How long the newest backup made before a restore is kept longer: the time in which a restore
    /// that went wrong is noticed.
    static let safetyKeptLonger: TimeInterval = 30 * day

    /// How far apart kept automatic backups are, by age: every one for the first two weeks, then
    /// one in each two weeks until twelve weeks, one in each eight weeks until a year, and one in
    /// each 24 weeks after that.
    static let tiers: [(until: TimeInterval, spacing: TimeInterval)] = [
        (14 * day, 0), (84 * day, 14 * day), (364 * day, 56 * day), (.infinity, 168 * day),
    ]

    struct Item: Equatable, Sendable {
        var name: String
        var size: Int64
        var device: String
        var kind: BackupKind
        var date: Date
    }

    static func always(_ choices: [String: BackupKeepChoice]) -> Set<String> {
        Set(choices.filter { $0.value == .always }.keys)
    }

    /// The newest backup of each device: the latest state, whatever made it.
    static func latest(_ items: [Item]) -> Set<String> {
        Set(Dictionary(grouping: unique(items), by: \.device).values.compactMap { ofDevice in
            ofDevice.max { ($0.date, $0.name) < ($1.date, $1.name) }?.name
        })
    }

    /// Kept longer, per device: the newest backup of any kind (the latest state), the newest made
    /// before an update (the way back from it), the newest made by hand (the person asked for it), the
    /// newest made before a restore while it is under a month old (the way back from that restore),
    /// and every backup the person chose to keep longer. Always-kept backups are not in it.
    static func longKept(_ items: [Item], choices: [String: BackupKeepChoice] = [:], now: Date = Date()) -> Set<String> {
        var kept = latest(items)
        for (_, ofDevice) in Dictionary(grouping: unique(items), by: \.device) {
            let newest = ofDevice.sorted { ($0.date, $0.name) > ($1.date, $1.name) }
            if let update = newest.first(where: { $0.kind == .patch || $0.kind == .minor }) { kept.insert(update.name) }
            if let manual = newest.first(where: { $0.kind == .manual }) { kept.insert(manual.name) }
            if let safety = newest.first(where: { $0.kind == .safety }), now.timeIntervalSince(safety.date) < safetyKeptLonger {
                kept.insert(safety.name)
            }
        }
        kept.formUnion(choices.filter { $0.value == .long }.keys)
        return kept.subtracting(always(choices))
    }

    /// How each backup is kept now.
    static func keep(_ items: [Item], choices: [String: BackupKeepChoice] = [:], now: Date = Date()) -> [String: BackupKeep] {
        let long = longKept(items, choices: choices, now: now), always = always(choices)
        return Dictionary(unique(items).map { item in
            (item.name, always.contains(item.name) ? .always : long.contains(item.name) ? .long : .ordinary)
        }, uniquingKeysWith: { first, _ in first })
    }

    /// Automatic backups the spacing no longer needs. Within each window of an age tier only the
    /// oldest stays, so a window keeps the same backup as newer ones age into it. Windows are fixed
    /// in time, not counted from today, so what is kept does not shift from day to day. Backups kept
    /// longer or always are never thinned.
    static func thinned(_ items: [Item], now: Date, keeping: Set<String> = [], choices: [String: BackupKeepChoice] = [:]) -> [String] {
        let kept = longKept(items, choices: choices, now: now).union(always(choices)).union(keeping)
        var deleted: [String] = []
        for (_, ofDevice) in Dictionary(grouping: unique(items).filter { $0.kind == .periodic }, by: \.device) {
            var windows = Set<String>()
            for item in ofDevice.sorted(by: { ($0.date, $0.name) < ($1.date, $1.name) }) {
                let age = now.timeIntervalSince(item.date)
                guard let tier = tiers.firstIndex(where: { age < $0.until }), tiers[tier].spacing > 0 else { continue }
                let window = "\(tier):\(Int((item.date.timeIntervalSince1970 / tiers[tier].spacing).rounded(.down)))"
                if !windows.insert(window).inserted, !kept.contains(item.name) { deleted.append(item.name) }
            }
        }
        return deleted
    }

    /// The backups to delete until the rest fit. Always-kept backups are not counted and never go;
    /// `keeping` (the backup just made) never goes. Ordinary backups go first, each step removing the one
    /// whose removal leaves the smallest gap for its age, so older backups grow further apart; the oldest
    /// and newest of all go only when nothing else can. Then backups kept longer go, oldest first, but
    /// never the newest backup of a device.
    static func expired(_ items: [Item], limit: Int64 = limit, keeping: Set<String> = [], now: Date = Date(),
                        choices: [String: BackupKeepChoice] = [:]) -> [String] {
        let always = always(choices)
        let all = unique(items)
        var timeline = all.filter { !always.contains($0.name) }.sorted { ($0.date, $0.name) < ($1.date, $1.name) }
        var total = timeline.reduce(Int64(0)) { $0 + $1.size }
        guard total > limit else { return [] }
        let long = longKept(all, choices: choices, now: now)
        var deleted: [String] = []
        while total > limit {
            var best: (index: Int, score: Double)?
            for (index, item) in timeline.enumerated() where !long.contains(item.name) && !keeping.contains(item.name) {
                let score: Double
                if index == 0 || index == timeline.count - 1 { score = .infinity }
                else {
                    let gap = timeline[index + 1].date.timeIntervalSince(timeline[index - 1].date)
                    score = gap / max(now.timeIntervalSince(item.date), day)
                }
                // Ties go to the older backup.
                if best == nil || score < best!.score { best = (index, score) }
            }
            guard let best else { break }
            let item = timeline.remove(at: best.index)
            deleted.append(item.name); total -= item.size
        }
        let latest = latest(all)
        while total > limit, let index = timeline.firstIndex(where: { !latest.contains($0.name) && !keeping.contains($0.name) }) {
            let item = timeline.remove(at: index)
            deleted.append(item.name); total -= item.size
        }
        return deleted
    }

    /// A backup kept in two places counts once.
    private static func unique(_ items: [Item]) -> [Item] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.name).inserted }
    }
}
