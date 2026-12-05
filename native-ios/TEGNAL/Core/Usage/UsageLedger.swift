import Foundation

/// The parts of TEGNAL the Usage page counts apart. Time on the home scene counts only toward the app's total.
enum UsageArea: String, CaseIterable, Codable, Sendable {
    case comics, image, video, learning
}

/// What is counted: time, and the things done in each area. A key is `<area>.<kind>`, or the kind alone for the whole app.
enum UsageKind: String, CaseIterable, Sendable {
    /// Seconds on screen: the app's whole time, or one area's.
    case time
    /// Comics: works read (a few seconds or more). Image mode: pictures opened. Video mode: videos played.
    case opened
    /// Comics pages looked at, counted once each per reading.
    case pages
    /// Works read to their last page.
    case finished
    /// Seconds in the viewer (comics, pictures) or of playback (video).
    case viewing
    case searches, saves, downloads
    /// Pages translated by AI translation, and pages read with the standard translation.
    case aiPages = "translated.ai"
    case standardPages = "translated.standard"
    /// Gems earned in learning mode.
    case gems
    /// Messages sent to the AI chatbots.
    case messages

    func key(_ area: UsageArea?) -> String { area.map { $0.rawValue + "." + rawValue } ?? rawValue }
}

/// A calendar day, as days since 1970-01-01 of the proleptic Gregorian calendar. The day is read in the device's time
/// zone when it is counted, and kept as plain numbers afterwards, so a move to another time zone or a clock change
/// never shifts or splits past days.
struct UsageDay: Hashable, Comparable, Sendable {
    let number: Int

    init(number: Int) { self.number = number }

    init(_ date: Date, calendar: Calendar = .current) {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        number = Self.number(year: parts.year ?? 1970, month: parts.month ?? 1, day: parts.day ?? 1)
    }

    /// `yyyy-MM-dd`.
    init?(key: String) {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        number = Self.number(year: parts[0], month: parts[1], day: parts[2])
    }

    var key: String {
        let (year, month, day) = civil
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    /// The Monday that starts this day's week (weeks start on Monday, as the Recap's do).
    var weekStart: UsageDay { UsageDay(number: number - Self.weekday(number)) }
    /// 0 for Monday … 6 for Sunday. 1970-01-01 was a Thursday.
    static func weekday(_ number: Int) -> Int { ((number + 3) % 7 + 7) % 7 }

    func adding(_ days: Int) -> UsageDay { UsageDay(number: number + days) }
    static func < (lhs: UsageDay, rhs: UsageDay) -> Bool { lhs.number < rhs.number }

    /// The day's first moment in a calendar's time zone.
    func start(in calendar: Calendar = .current) -> Date {
        let (year, month, day) = civil
        return calendar.date(from: DateComponents(year: year, month: month, day: day)) ?? Date(timeIntervalSince1970: Double(number) * 86_400)
    }

    // Howard Hinnant's days-from-civil and civil-from-days, the same arithmetic on Android.
    static func number(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    var civil: (year: Int, month: Int, day: Int) {
        let z = number + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = doy - (153 * mp + 2) / 5 + 1
        let month = mp < 10 ? mp + 3 : mp - 9
        return (yoe + era * 400 + (month <= 2 ? 1 : 0), month, day)
    }
}

/// The cumulative record behind the Usage page: all-time totals, per-day totals for the last `keptDays`, and the days the
/// app was used. Only sums are kept, never which work or page; it stays on this device (and in its backups).
/// A value type with no clock of its own, so tests drive it day by day.
struct UsageLedger: Codable, Equatable, Sendable {
    static let keptDays = 400

    var version = 1
    /// The first day anything was recorded (`yyyy-MM-dd`).
    var since: String?
    /// All-time totals by key.
    var total: [String: Double] = [:]
    /// Totals by day (`yyyy-MM-dd`) and key, the last `keptDays` only. Older days live on in `total` and the day counts.
    var days: [String: [String: Double]] = [:]
    /// Days on which TEGNAL was used, all time.
    var activeDays = 0
    /// Days in a row ending on `lastDay`, and the longest such run.
    var streak = 0
    var longestStreak = 0
    var lastDay: String?

    var isEmpty: Bool { since == nil }

    func value(_ key: String) -> Double { total[key] ?? 0 }
    func value(_ kind: UsageKind, _ area: UsageArea? = nil) -> Double { value(kind.key(area)) }
    func value(_ key: String, on day: UsageDay) -> Double { days[day.key]?[key] ?? 0 }

    /// Adds to a total, on a day. Anything above zero also marks the day as used.
    mutating func add(_ key: String, _ amount: Double, on day: UsageDay) {
        guard amount > 0, amount.isFinite else { return }
        total[key, default: 0] += amount
        days[day.key, default: [:]][key, default: 0] += amount
        touch(day)
    }

    mutating func add(_ kind: UsageKind, _ area: UsageArea?, _ amount: Double = 1, on day: UsageDay) {
        add(kind.key(area), amount, on: day)
    }

    /// Time on screen from `start` to `end`, split at each midnight so every day gets its own share; an area's time also
    /// counts toward the app's.
    mutating func addTime(_ area: UsageArea?, from start: Date, to end: Date, calendar: Calendar = .current) {
        var moment = start
        while moment < end {
            let day = UsageDay(moment, calendar: calendar)
            let next = min(end, day.adding(1).start(in: calendar))
            // A calendar that cannot move forward (it never should) ends the split rather than looping.
            guard next > moment else { break }
            let seconds = next.timeIntervalSince(moment)
            add(UsageKind.time.key(nil), seconds, on: day)
            if let area { add(UsageKind.time.key(area), seconds, on: day) }
            moment = next
        }
    }

    /// Marks a day as used: the day count, the run of days and its longest.
    mutating func touch(_ day: UsageDay) {
        if since.flatMap(UsageDay.init(key:)).map({ day < $0 }) ?? true { since = day.key }
        guard let last = lastDay.flatMap(UsageDay.init(key:)) else {
            lastDay = day.key; activeDays = 1; streak = 1; longestStreak = max(longestStreak, 1)
            return
        }
        // The same day, or a clock set back: the days already counted stand.
        guard day > last else { return }
        streak = day.number == last.number + 1 ? streak + 1 : 1
        activeDays += 1
        longestStreak = max(longestStreak, streak)
        lastDay = day.key
        trim(before: day.adding(-Self.keptDays))
    }

    /// Days in a row up to today: the run still counts on a day not yet used, until it is missed.
    func currentStreak(today: UsageDay) -> Int {
        guard let last = lastDay.flatMap(UsageDay.init(key:)) else { return 0 }
        return today.number - last.number <= 1 ? streak : 0
    }

    private mutating func trim(before limit: UsageDay) {
        for key in days.keys where (UsageDay(key: key).map { $0 < limit } ?? true) { days.removeValue(forKey: key) }
    }

    /// The sum of keys over each of the last `count` weeks, oldest first; the last is the week holding `today`.
    func weekly(_ keys: [String], weeks count: Int, today: UsageDay) -> [UsageWeek] {
        let current = today.weekStart
        return (0..<max(0, count)).reversed().map { back in
            let start = current.adding(-7 * back)
            let value = (0..<7).reduce(0.0) { sum, offset in
                let entry = days[start.adding(offset).key]
                return sum + keys.reduce(0.0) { $0 + (entry?[$1] ?? 0) }
            }
            return UsageWeek(start: start, value: value)
        }
    }
}

struct UsageWeek: Equatable, Sendable, Identifiable {
    var start: UsageDay
    var value: Double
    var id: Int { start.number }
}
