import Foundation
import Observation

/// Keeps the Usage page's record: time on screen by area, and counts from the places that already notice a page turn,
/// a save or a search. Nothing is recorded while Incognito Mode is on. The record is one preferences value
/// (`usage.ledger`), so it is in every backup with the rest of the settings and stays out of iCloud and Drive sync;
/// nothing of it is ever sent anywhere.
@MainActor @Observable
final class UsageRecorder {
    static let shared = UsageRecorder()
    static let key = "usage.ledger"
    /// Time is written down at least this often while the app is on screen, so a crash loses little.
    static let checkpointInterval: TimeInterval = 60
    /// Counts wait this long before they are written, so a page turn does not rewrite the record each time.
    static let saveDelay: Duration = .seconds(10)

    private(set) var ledger: UsageLedger
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let isIncognito: () -> Bool
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let calendar: () -> Calendar
    @ObservationIgnored private(set) var area: UsageArea?
    /// When the span of time not yet written down began, while the app is on screen.
    @ObservationIgnored private var spanStart: Date?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var ticker: Task<Void, Never>?

    init(defaults: UserDefaults = ContentPreferences.defaults, isIncognito: @escaping () -> Bool = { PrivacySettings.isIncognito },
         now: @escaping () -> Date = Date.init, calendar: @escaping () -> Calendar = { .current }) {
        self.defaults = defaults; self.isIncognito = isIncognito; self.now = now; self.calendar = calendar
        ledger = Self.read(defaults)
    }

    static func read(_ defaults: UserDefaults) -> UsageLedger {
        guard let text = defaults.string(forKey: key), let data = text.data(using: .utf8),
              let value = try? JSONDecoder().decode(UsageLedger.self, from: data) else { return UsageLedger() }
        return value
    }

    var today: UsageDay { UsageDay(now(), calendar: calendar()) }

    // MARK: Time

    /// The app came to the front or left it. Leaving writes the record at once.
    func setForeground(_ active: Bool) {
        checkpoint()
        if active {
            if spanStart == nil { spanStart = now() }
            startTicker()
        } else {
            spanStart = nil
            ticker?.cancel(); ticker = nil
            save()
        }
    }

    /// The part of the app on screen: an area, or nil for the home scene.
    func setArea(_ next: UsageArea?) {
        guard next != area else { return }
        checkpoint()
        area = next
    }

    /// Writes down the time since the last checkpoint, for the area on screen. Time in Incognito Mode is dropped.
    func checkpoint() {
        guard let start = spanStart else { return }
        let end = now()
        spanStart = end
        guard end > start, !isIncognito() else { return }
        ledger.addTime(area, from: start, to: end, calendar: calendar())
        scheduleSave()
    }

    private func startTicker() {
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.checkpointInterval))
                guard !Task.isCancelled else { return }
                self?.checkpoint()
            }
        }
    }

    // MARK: Counts

    /// Adds to a count for today. Ignored in Incognito Mode.
    func add(_ kind: UsageKind, _ area: UsageArea?, _ amount: Double = 1) {
        guard amount > 0, !isIncognito() else { return }
        ledger.add(kind, area, amount, on: today)
        scheduleSave()
    }

    /// A comics reading that has ended (`TasteViewingSession.finish`): one work, the pages looked at, its time, and whether
    /// it reached the last page.
    func read(_ dwell: TasteDwell, area: UsageArea) {
        add(.opened, area)
        add(.pages, area, Double(dwell.pages))
        if dwell.finished { add(.finished, area) }
        add(.viewing, area, dwell.seconds)
    }

    // MARK: Storage

    private func scheduleSave() {
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: Self.saveDelay)
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    func save() {
        saveTask?.cancel(); saveTask = nil
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(ledger), let text = String(data: data, encoding: .utf8) else { return }
        if defaults.string(forKey: Self.key) != text { defaults.set(text, forKey: Self.key) }
    }
}

/// The Usage page's figures from the record, with the areas the app hides (Safe Mode closes Comics and Video Mode) left
/// out of every total, so a hidden mode's use cannot be read from them.
struct UsageSummary: Equatable, Sendable {
    let ledger: UsageLedger
    let today: UsageDay
    let visible: [UsageArea]

    init(ledger: UsageLedger, today: UsageDay, adultModesClosed: Bool) {
        self.ledger = ledger; self.today = today
        visible = UsageArea.allCases.filter { !adultModesClosed || ($0 != .comics && $0 != .video) }
    }

    var hidden: [UsageArea] { UsageArea.allCases.filter { !visible.contains($0) } }
    var isEmpty: Bool { ledger.isEmpty }
    var since: UsageDay? { ledger.since.flatMap(UsageDay.init(key:)) }

    /// The app's time, less the hidden areas' time.
    var totalTime: Double { max(0, ledger.value(.time) - hidden.reduce(0) { $0 + ledger.value(.time, $1) }) }
    var activeDays: Int { ledger.activeDays }
    var currentStreak: Int { ledger.currentStreak(today: today) }
    var longestStreak: Int { ledger.longestStreak }
    /// Average time on a day the app was used.
    var averagePerDay: Double { activeDays > 0 ? totalTime / Double(activeDays) : 0 }
    var todayTime: Double {
        max(0, ledger.value(UsageKind.time.key(nil), on: today) - hidden.reduce(0) { $0 + ledger.value(UsageKind.time.key($1), on: today) })
    }

    func value(_ kind: UsageKind, _ area: UsageArea) -> Double { visible.contains(area) ? ledger.value(kind, area) : 0 }
    /// A kind summed over the visible areas.
    func sum(_ kind: UsageKind) -> Double { visible.reduce(0) { $0 + ledger.value(kind, $1) } }

    /// The app's time by week, less the hidden areas' time.
    func weeklyTime(weeks: Int = 12) -> [UsageWeek] {
        let all = ledger.weekly([UsageKind.time.key(nil)], weeks: weeks, today: today)
        let hidden = ledger.weekly(hidden.map { UsageKind.time.key($0) }, weeks: weeks, today: today)
        return zip(all, hidden).map { UsageWeek(start: $0.start, value: max(0, $0.value - $1.value)) }
    }

    func weekly(_ kind: UsageKind, _ area: UsageArea, weeks: Int = 12) -> [UsageWeek] {
        let weeks = ledger.weekly([kind.key(area)], weeks: weeks, today: today)
        return visible.contains(area) ? weeks : weeks.map { UsageWeek(start: $0.start, value: 0) }
    }

    /// The visible area used most, by time.
    var favoriteArea: UsageArea? {
        visible.filter { ledger.value(.time, $0) > 0 }.max { ledger.value(.time, $0) < ledger.value(.time, $1) }
    }
}
