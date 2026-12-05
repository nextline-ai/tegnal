import XCTest
@testable import TEGNAL

/// The Usage page's record: days, time split at midnight, streaks, Incognito Mode, storage and the summary's figures.
@MainActor
final class UsageTests: XCTestCase {
    private var suites: [String] = []

    override func tearDown() {
        for suite in suites { UserDefaults.standard.removePersistentDomain(forName: suite) }
        suites = []
        super.tearDown()
    }

    private var seoul: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
        return calendar
    }

    private func date(_ text: String, calendar: Calendar? = nil) -> Date {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = (calendar ?? seoul).timeZone
        format.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return format.date(from: text)!
    }

    private func defaults() -> UserDefaults {
        let name = "work.nextline.tegnal.usage-tests." + UUID().uuidString
        suites.append(name)
        return UserDefaults(suiteName: name)!
    }

    // MARK: Days

    func testDaysReadAndWriteTheirKeysAndKnowTheirWeek() {
        XCTAssertEqual(UsageDay(key: "1970-01-01")?.number, 0)
        XCTAssertEqual(UsageDay(key: "2026-12-06")?.key, "2026-12-06")
        XCTAssertEqual(UsageDay(number: -1).key, "1969-12-31")
        XCTAssertEqual(UsageDay(key: "2024-02-29")?.adding(1).key, "2024-03-01", "leap day")
        XCTAssertNil(UsageDay(key: "2026-13-01"))
        // 2026-12-06 is a Sunday; its week started on Monday the 30th of November.
        XCTAssertEqual(UsageDay(key: "2026-12-06")?.weekStart.key, "2026-11-30")
        XCTAssertEqual(UsageDay(key: "2026-11-30")?.weekStart.key, "2026-11-30")
        XCTAssertEqual(UsageDay(date("2026-12-06 23:59:59"), calendar: seoul).key, "2026-12-06")
        XCTAssertEqual(UsageDay(date("2026-12-07 00:00:00"), calendar: seoul).key, "2026-12-07")
    }

    // MARK: Time

    func testTimeAcrossMidnightIsSplitBetweenTheTwoDays() {
        var ledger = UsageLedger()
        ledger.addTime(.comics, from: date("2026-12-06 23:50:00"), to: date("2026-12-07 00:20:00"), calendar: seoul)
        let sunday = UsageDay(key: "2026-12-06")!, monday = UsageDay(key: "2026-12-07")!
        XCTAssertEqual(ledger.value("time", on: sunday), 600)
        XCTAssertEqual(ledger.value("time", on: monday), 1200)
        XCTAssertEqual(ledger.value("comics.time", on: monday), 1200)
        XCTAssertEqual(ledger.value(.time), 1800)
        XCTAssertEqual(ledger.value(.time, .comics), 1800)
        XCTAssertEqual(ledger.activeDays, 2)
        XCTAssertEqual(ledger.streak, 2)
        XCTAssertEqual(ledger.since, "2026-12-06")
    }

    func testHomeSceneTimeCountsOnlyTowardTheAppsTotal() {
        var ledger = UsageLedger()
        ledger.addTime(nil, from: date("2026-12-06 10:00:00"), to: date("2026-12-06 10:01:00"), calendar: seoul)
        XCTAssertEqual(ledger.value(.time), 60)
        XCTAssertTrue(UsageArea.allCases.allSatisfy { ledger.value(.time, $0) == 0 })
    }

    // MARK: Streaks

    func testStreaksCountDaysInARowAndKeepTheLongest() {
        var ledger = UsageLedger()
        let first = UsageDay(key: "2026-12-01")!
        for offset in 0..<3 { ledger.add(.opened, .image, on: first.adding(offset)) }
        ledger.add(.opened, .image, on: first.adding(2))
        XCTAssertEqual(ledger.activeDays, 3, "a second count on the same day is the same day")
        XCTAssertEqual(ledger.streak, 3)
        // A missed day starts the run again; the longest stays.
        ledger.add(.opened, .image, on: first.adding(4))
        XCTAssertEqual(ledger.streak, 1)
        XCTAssertEqual(ledger.longestStreak, 3)
        XCTAssertEqual(ledger.activeDays, 4)
        XCTAssertEqual(ledger.currentStreak(today: first.adding(4)), 1)
        XCTAssertEqual(ledger.currentStreak(today: first.adding(5)), 1, "the run still stands on a day not yet used")
        XCTAssertEqual(ledger.currentStreak(today: first.adding(6)), 0, "a missed day ends it")
        // A clock set back counts the amount but not another day.
        ledger.add(.opened, .image, on: first)
        XCTAssertEqual(ledger.activeDays, 4)
        XCTAssertEqual(ledger.value(.opened, .image), 6)
    }

    func testOldDaysLeaveTheDetailButNotTheTotals() {
        var ledger = UsageLedger()
        let first = UsageDay(key: "2025-01-01")!
        ledger.add(.pages, .comics, 10, on: first)
        ledger.add(.pages, .comics, 5, on: first.adding(UsageLedger.keptDays + 1))
        XCTAssertNil(ledger.days[first.key])
        XCTAssertEqual(ledger.value(.pages, .comics), 15)
        XCTAssertEqual(ledger.activeDays, 2)
        XCTAssertEqual(ledger.since, first.key)
    }

    func testWeeksSumTheirDaysOldestFirst() {
        var ledger = UsageLedger()
        let today = UsageDay(key: "2026-12-06")!
        ledger.add("time", 60, on: today)
        ledger.add("time", 120, on: today.adding(-6))
        ledger.add("time", 30, on: today.adding(-7))
        let weeks = ledger.weekly(["time"], weeks: 3, today: today)
        XCTAssertEqual(weeks.map(\.start.key), ["2026-11-16", "2026-11-23", "2026-11-30"])
        XCTAssertEqual(weeks.map(\.value), [0, 30, 180])
    }

    // MARK: Recorder

    func testRecorderWritesTimeForTheAreaOnScreenAndKeepsItAcrossLaunches() {
        let store = defaults()
        var clock = date("2026-12-06 09:00:00")
        let recorder = UsageRecorder(defaults: store, isIncognito: { false }, now: { clock }, calendar: { self.seoul })
        recorder.setArea(.comics)
        recorder.setForeground(true)
        clock += 300
        recorder.setArea(.learning)
        clock += 120
        recorder.setForeground(false)
        clock += 3600
        recorder.setForeground(false)
        recorder.add(.pages, .comics, 12)
        recorder.save()
        XCTAssertEqual(recorder.ledger.value(.time), 420)
        XCTAssertEqual(recorder.ledger.value(.time, .comics), 300)
        XCTAssertEqual(recorder.ledger.value(.time, .learning), 120)

        let relaunched = UsageRecorder(defaults: store, isIncognito: { false }, now: { clock }, calendar: { self.seoul })
        XCTAssertEqual(relaunched.ledger, recorder.ledger)
        XCTAssertEqual(relaunched.ledger.value(.pages, .comics), 12)
    }

    func testNothingIsRecordedInIncognitoMode() {
        let store = defaults()
        var clock = date("2026-12-06 09:00:00")
        var incognito = true
        let recorder = UsageRecorder(defaults: store, isIncognito: { incognito }, now: { clock }, calendar: { self.seoul })
        recorder.setArea(.image)
        recorder.setForeground(true)
        recorder.add(.opened, .image)
        recorder.add(.searches, .image)
        recorder.read(TasteDwell(seconds: 40, pages: 3, finished: true), area: .comics)
        clock += 600
        recorder.setForeground(false)
        XCTAssertTrue(recorder.ledger.isEmpty)
        XCTAssertEqual(recorder.ledger.activeDays, 0)

        incognito = false
        recorder.setForeground(true)
        clock += 60
        recorder.add(.opened, .image)
        recorder.setForeground(false)
        XCTAssertEqual(recorder.ledger.value(.time, .image), 60)
        XCTAssertEqual(recorder.ledger.value(.opened, .image), 1)
    }

    func testAComicsReadingAddsItsWorkPagesTimeAndEnding() {
        let recorder = UsageRecorder(defaults: defaults(), isIncognito: { false }, now: { self.date("2026-12-06 09:00:00") }, calendar: { self.seoul })
        recorder.read(TasteDwell(seconds: 95, pages: 14, finished: true), area: .comics)
        recorder.read(TasteDwell(seconds: 30, pages: 2), area: .comics)
        XCTAssertEqual(recorder.ledger.value(.opened, .comics), 2)
        XCTAssertEqual(recorder.ledger.value(.pages, .comics), 16)
        XCTAssertEqual(recorder.ledger.value(.finished, .comics), 1)
        XCTAssertEqual(recorder.ledger.value(.viewing, .comics), 125)
    }

    // MARK: Summary

    func testSafeModeLeavesHiddenModesOutOfEveryFigure() {
        var ledger = UsageLedger()
        let today = UsageDay(key: "2026-12-06")!
        ledger.add("time", 1000, on: today)
        ledger.add("comics.time", 400, on: today)
        ledger.add("video.time", 100, on: today)
        ledger.add("image.time", 300, on: today)
        ledger.add(.searches, .comics, 5, on: today)
        ledger.add(.searches, .image, 2, on: today)
        ledger.add(.aiPages, .comics, 7, on: today)

        let open = UsageSummary(ledger: ledger, today: today, adultModesClosed: false)
        XCTAssertEqual(open.visible, [.comics, .image, .video, .learning])
        XCTAssertEqual(open.totalTime, 1000)
        XCTAssertEqual(open.sum(.searches), 7)
        XCTAssertEqual(open.favoriteArea, .comics)
        XCTAssertEqual(open.averagePerDay, 1000)

        let closed = UsageSummary(ledger: ledger, today: today, adultModesClosed: true)
        XCTAssertEqual(closed.visible, [.image, .learning])
        XCTAssertEqual(closed.totalTime, 500, "comics and video time leave the total")
        XCTAssertEqual(closed.todayTime, 500)
        XCTAssertEqual(closed.weeklyTime(weeks: 1).last?.value, 500)
        XCTAssertEqual(closed.sum(.searches), 2)
        XCTAssertEqual(closed.sum(.aiPages), 0)
        XCTAssertEqual(closed.value(.time, .comics), 0)
        XCTAssertEqual(closed.weekly(.time, .video, weeks: 1).last?.value, 0)
        XCTAssertEqual(closed.favoriteArea, .image)
    }
}
