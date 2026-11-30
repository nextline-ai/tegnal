import Foundation

/// Video mode's recap issues, built from its own library: what was saved, and what was watched
/// and how far. The same magazine as the other modes, with the pages a video library can fill.
/// Pure and deterministic: tests feed it saved videos and history.
struct VideoRecapIndex: Sendable {
    static let source = "video"
    let saved: [VideoSaved]
    let history: [VideoWatch]
    let timeZone: TimeZone
    /// The library's videos by recap key, for pictures and for playing them from the story.
    let items: [String: VideoItem]

    init(saved: [VideoSaved], history: [VideoWatch], timeZone: TimeZone) {
        self.saved = saved; self.history = history; self.timeZone = timeZone
        var items: [String: VideoItem] = [:]
        for watch in history { items[Self.key(watch.item)] = watch.item }
        for kept in saved { items[Self.key(kept.item)] = kept.item }
        self.items = items
    }

    /// A stable number for a video, so its recap key is the same on every launch.
    static func number(_ item: VideoItem) -> Int64 {
        let hash = item.id.utf8.reduce(UInt64(1469598103934665603)) { ($0 ^ UInt64($1)) &* 1099511628211 }
        return Int64(bitPattern: hash & 0x7FFF_FFFF_FFFF_FFFF)
    }
    static func key(_ item: VideoItem) -> String { taste(item).key }
    static func taste(_ item: VideoItem) -> TasteItem { TasteItem(source: source, id: number(item), tags: []) }

    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian); value.timeZone = timeZone; value.firstWeekday = 2; value.minimumDaysInFirstWeek = 4
        return value
    }

    func recap(period: TastePeriod, offset: Int, now: Date = Date()) -> TasteRecap? {
        guard let interval = period.interval(offset: offset, now: now, timeZone: timeZone.identifier),
              let previous = period.interval(offset: offset - 1, now: now, timeZone: timeZone.identifier) else { return nil }
        var result = TasteRecap(mode: .comics, period: period, offset: offset, interval: interval, isComplete: now >= interval.end)
        result.isVideo = true
        let calendar = calendar
        let kept = saved.filter { interval.contains($0.savedAt) && $0.savedAt < interval.end }.sorted { $0.savedAt > $1.savedAt }
        let watched = history.filter { interval.contains($0.watchedAt) && $0.watchedAt < interval.end }
        result.saves = kept.count
        result.previousSaves = saved.filter { previous.contains($0.savedAt) && $0.savedAt < previous.end }.count
        result.opens = watched.count
        result.previousOpens = history.filter { previous.contains($0.watchedAt) && $0.watchedAt < previous.end }.count
        result.seconds = watched.reduce(0) { $0 + min($1.position, $1.duration) }
        result.finished = watched.filter(\.finished).count

        var days: [Date: RecapDay] = [:], touched: [Date: Set<String>] = [:]
        func note(_ moment: Date, _ item: VideoItem, saved: Bool) {
            let day = calendar.startOfDay(for: moment)
            touched[day, default: []].insert(item.id)
            if saved { days[day, default: .init(date: day)].saved += 1 }
            result.hours[calendar.component(.hour, from: moment)] += 1
        }
        for entry in kept { note(entry.savedAt, entry.item, saved: true) }
        for entry in watched { note(entry.watchedAt, entry.item, saved: false) }
        for (day, ids) in touched { days[day, default: .init(date: day)].touched = ids.count }
        var filled: [RecapDay] = [], day = interval.start
        while day < interval.end {
            filled.append(days[day] ?? .init(date: day))
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        result.days = filled
        result.activeDays = days.count
        var best = 0, run = 0
        for day in filled { run = day.touched > 0 ? run + 1 : 0; best = max(best, run) }
        result.longestStreak = best

        let seconds = Dictionary(watched.map { ($0.item.id, min($0.position, $0.duration)) }, uniquingKeysWith: max)
        result.saved = kept.map { entry in
            RecapWork(item: Self.taste(entry.item),
                      info: RecapWorkInfo(title: entry.item.title, artists: entry.item.uploader.map { [$0.name] } ?? [], savedAt: entry.savedAt),
                      opens: seconds[entry.item.id] == nil ? 0 : 1, seconds: seconds[entry.item.id] ?? 0)
        }

        // The channel or performer behind the most videos saved or watched.
        var byPerson: [String: (person: VideoPerson, videos: Set<String>, saved: [String])] = [:]
        for entry in kept { if let person = entry.item.uploader { byPerson[person.id, default: (person, [], [])].videos.insert(entry.item.id); byPerson[person.id]?.saved.append(Self.key(entry.item)) } }
        for entry in watched { if let person = entry.item.uploader { byPerson[person.id, default: (person, [], [])].videos.insert(entry.item.id) } }
        result.people = byPerson.values
            .sorted { $0.videos.count == $1.videos.count ? $0.person.name < $1.person.name : $0.videos.count > $1.videos.count }
            .prefix(5)
            .map { RecapPerson(name: $0.person.name, role: .channel, count: $0.videos.count, works: $0.saved) }

        result.persona = RecapIndex.persona(result, now: now, calendar: calendar)
        return result
    }

    /// Every month with activity, newest first, numbered like a magazine's run.
    func issues(period: TastePeriod = .month, now: Date = Date(), limit: Int = 36) -> [TasteRecap] {
        let moments = saved.map(\.savedAt) + history.map(\.watchedAt)
        guard let first = moments.min() else { return [] }
        let calendar = calendar, unit: Calendar.Component = period == .week ? .weekOfYear : period == .year ? .year : .month
        let startOfFirst = calendar.dateInterval(of: unit, for: first)?.start ?? first
        let startOfNow = calendar.dateInterval(of: unit, for: now)?.start ?? now
        let span = calendar.dateComponents([unit], from: startOfFirst, to: startOfNow).value(for: unit) ?? 0
        var result: [TasteRecap] = []
        for offset in stride(from: 0, through: -max(0, span), by: -1) {
            if result.count >= limit { break }
            if let recap = recap(period: period, offset: offset, now: now), recap.hasActivity { result.append(recap) }
        }
        for index in result.indices { result[index].issue = result.count - index }
        return result
    }
}
