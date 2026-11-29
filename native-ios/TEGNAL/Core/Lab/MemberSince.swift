import Foundation
import Observation
import Security
import StoreKit

/// Since when this person has used TEGNAL, for the member badge (user, 2026-11-29). No account and no server: the date is the
/// earliest of what the device can show, and it is kept so that it only ever moves earlier.
///
/// Evidence, strongest first:
/// - `appStore`: the App Store's signed record of the first download by this Apple Account (`AppTransaction.originalPurchaseDate`,
///   verified by StoreKit, production only). Survives reinstalls and new devices; it cannot predate the App Store release
///   (2026-11-09), so it never shows an earlier TestFlight start.
/// - `saved`: a date worked out earlier, kept in iCloud Keychain (survives deleting the app; follows the Apple Account) and in the
///   lab's records (`state:memberSince`, in iCloud sync and backups, merged to the earlier of two devices).
/// - `install`: when this install's data folders were made, the first launch on this device (an update keeps it; a reinstall
///   or a new phone resets it).
/// - `learning`: the oldest learning-mode records (cards, 망작, purchases, the diagnosis), which sync from other devices.
/// - `backups`: the oldest automatic backup in the vault (iCloud), made by this app.
/// Library dates (saved works, history, favorites) are not used: imports from other apps and websites bring older dates that
/// say nothing about TEGNAL. Anything before `floor` or after now is ignored for the same reason.
enum MemberSince {
    enum Source: String, Sendable, CaseIterable { case appStore, saved, install, learning, backups, firstLaunch }

    struct Evidence: Equatable, Sendable {
        var date: Date
        var source: Source
        /// The app version of the first download, when the App Store says it (iOS: the build number).
        var version: String? = nil
    }

    /// Before TEGNAL's first builds: no date earlier than this is believed.
    static let floor = day(2026, 10, 1)
    /// The App Store release (1.4, build 38). Earlier users came in through TestFlight or a direct install.
    static let storeLaunch = day(2026, 11, 9)
    /// The end of the first year on the stores.
    static let firstYearEnd = day(2027, 11, 9)

    static func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    /// The earliest believable evidence; with none, `now` as this first launch.
    static func resolve(_ evidence: [Evidence], now: Date) -> Evidence {
        let believable = evidence.filter { $0.date >= floor && $0.date <= now.addingTimeInterval(86_400) }
        // Earliest wins; on a tie the stronger source (earlier in `Source`) names it.
        let order = Source.allCases
        return believable.min { ($0.date, order.firstIndex(of: $0.source)!) < ($1.date, order.firstIndex(of: $1.source)!) }
            ?? Evidence(date: now, source: .firstLaunch)
    }

    /// How a member is named, by when they started.
    enum Tier: String, Sendable, CaseIterable {
        /// Before the App Store release: TestFlight and the first builds.
        case founder
        /// In the first year on the stores.
        case early
        case member

        static func of(_ since: Date) -> Tier { since < storeLaunch ? .founder : since < firstYearEnd ? .early : .member }
    }

    /// Whole years since the start, 0 in the first year.
    static func years(since: Date, now: Date, calendar: Calendar = .current) -> Int {
        max(0, calendar.dateComponents([.year], from: since, to: now).year ?? 0)
    }

    /// Days since the start, counting the first day as day 1.
    static func days(since: Date, now: Date, calendar: Calendar = .current) -> Int {
        max(1, (calendar.dateComponents([.day], from: calendar.startOfDay(for: since), to: calendar.startOfDay(for: now)).day ?? 0) + 1)
    }
}

/// The badge's state: the date found, how it was found, and the tier it gives.
@MainActor @Observable
final class MemberBadge {
    static let shared = MemberBadge()

    private(set) var since: MemberSince.Evidence?
    var tier: MemberSince.Tier? { since.map { MemberSince.Tier.of($0.date) } }
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var lastRun: Date?

    /// Gathers the evidence, keeps the earliest date in iCloud Keychain and the lab's records, and shows it.
    func refresh(backups: [Date] = []) async {
        // The library changes often; the evidence does not.
        guard !refreshing, lastRun.map({ Date().timeIntervalSince($0) > 60 }) ?? true else { return }
        lastRun = Date()
        refreshing = true
        defer { refreshing = false }
        var evidence: [MemberSince.Evidence] = []
        #if DEBUG
        // `--member-since=yyyy-MM-dd` stands in for the App Store's record, for screenshots and tests.
        if let value = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--member-since=") })?.dropFirst(15) {
            let format = DateFormatter(); format.dateFormat = "yyyy-MM-dd"; format.locale = Locale(identifier: "en_US_POSIX")
            if let date = format.date(from: String(value)) { evidence.append(.init(date: date, source: .appStore, version: "38")) }
        }
        #endif
        if let store = await Self.appStore() { evidence.append(store) }
        if let kept = MemberKeychain.read() { evidence.append(.init(date: kept, source: .saved)) }
        let lab = LabStore.shared.progress
        if let kept = lab.memberSince { evidence.append(.init(date: kept, source: .saved)) }
        if let installed = Self.installDate() { evidence.append(.init(date: installed, source: .install)) }
        let learned = Array(lab.cards.values) + Array(lab.fails.values) + lab.purchases.values.map(\.date) + [lab.diagnosed].compactMap { $0 }
        if let oldest = learned.filter({ $0.timeIntervalSince1970 > 0 }).min() { evidence.append(.init(date: oldest, source: .learning)) }
        if let oldest = backups.min() { evidence.append(.init(date: oldest, source: .backups)) }
        var found = MemberSince.resolve(evidence, now: Date())
        // The App Store's version is worth showing even when another source is earlier.
        if found.version == nil { found.version = evidence.first { $0.source == .appStore }?.version }
        LabStore.shared.noteMemberSince(found.date)
        if MemberKeychain.read().map({ $0 > found.date }) ?? true { MemberKeychain.write(found.date) }
        if since != found { since = found }
    }

    /// The App Store's signed first download, when the app came from the App Store. Never asks to sign in.
    private static func appStore() async -> MemberSince.Evidence? {
        #if targetEnvironment(simulator)
        return nil
        #else
        guard case .verified(let transaction)? = try? await AppTransaction.shared, transaction.environment == .production else { return nil }
        return .init(date: transaction.originalPurchaseDate, source: .appStore, version: transaction.originalAppVersion)
        #endif
    }

    /// When this install's folders were made: its first launch.
    private static func installDate() -> Date? {
        let manager = FileManager.default
        let folders = [manager.urls(for: .documentDirectory, in: .userDomainMask).first,
                       manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first].compactMap { $0 }
        return folders.compactMap { try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate }.min()
    }
}

/// The start date in iCloud Keychain: kept when the app is deleted, and on the person's other devices.
enum MemberKeychain {
    private static let service = "work.nextline.tegnal.member"
    private static let account = "since"

    private static func query() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: kSecAttrSynchronizableAny]
    }

    static func read() -> Date? {
        var query = query()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data,
              let seconds = Double(String(decoding: data, as: UTF8.self)) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    static func write(_ date: Date) {
        let data = Data(String(Int(date.timeIntervalSince1970)).utf8)
        SecItemDelete(query() as CFDictionary)
        var item = query()
        item[kSecAttrSynchronizable as String] = true
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        item[kSecValueData as String] = data
        SecItemAdd(item as CFDictionary, nil)
    }
}
