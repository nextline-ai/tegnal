import SwiftUI
import UIKit

// Fast scrolling through a long Saved folder, in all three modes: a handle on the trailing edge
// that shows while the list scrolls and can be dragged through the whole folder, with a label
// beside it saying where it is (a group, a month, a letter, or "N / total"), and Quick Jump's
// Top, Bottom and Go to Group…. Android: `saved_fast_scroll.dart`.

// MARK: - Where the handle is

/// Where the fast scroller's thumb sits and which line of the list it names. A line is a row of
/// cards or a group's strip, so the thumb moves through the folder about as the eye does.
enum FastScrollMap {
    /// A list gets the handle once it is this many screens tall.
    static let minimumScreens: CGFloat = 4

    static func isLong(content: CGFloat, viewport: CGFloat) -> Bool {
        viewport > 0 && content >= viewport * minimumScreens
    }

    /// The line at a place along the list, 0 at its top and 1 at its bottom.
    static func index(at fraction: Double, count: Int) -> Int {
        guard count > 1 else { return 0 }
        let clamped = fraction.isFinite ? min(1, max(0, fraction)) : 0
        return min(count - 1, Int((clamped * Double(count - 1)).rounded()))
    }

    /// Where a line is along the list.
    static func fraction(of index: Int, count: Int) -> Double {
        guard count > 1 else { return 0 }
        return Double(min(count - 1, max(0, index))) / Double(count - 1)
    }

    /// How far a list is scrolled, from 0 to 1.
    static func fraction(offset: CGFloat, content: CGFloat, viewport: CGFloat) -> Double {
        let range = content - viewport
        guard range > 0 else { return 0 }
        return Double(min(1, max(0, offset / range)))
    }

    /// The thumb's top in a track of this height.
    static func thumbTop(_ fraction: Double, track: CGFloat, thumb: CGFloat) -> CGFloat {
        max(0, track - thumb) * CGFloat(min(1, max(0, fraction)))
    }

    /// The place along the list for a thumb whose centre is at `y` in its track.
    static func fraction(thumbCenter y: CGFloat, track: CGFloat, thumb: CGFloat) -> Double {
        let range = track - thumb
        guard range > 0 else { return 0 }
        return Double(min(1, max(0, (y - thumb / 2) / range)))
    }

    /// VoiceOver's swipe up or down on the handle: to the start of the next or previous label (a
    /// group, a month, a letter), or a twentieth of the list where lines are only counted.
    static func step(from index: Int, forward: Bool, count: Int, heading: (Int) -> String?) -> Int {
        guard count > 1 else { return 0 }
        let index = min(count - 1, max(0, index))
        guard let current = heading(index) else {
            let step = max(1, count / 20)
            return min(count - 1, max(0, index + (forward ? step : -step)))
        }
        if forward {
            var next = index + 1
            while next < count, heading(next) == current { next += 1 }
            return min(next, count - 1)
        }
        // Back past the start of this label, then to the start of the one before it.
        var previous = index
        while previous >= 0, heading(previous) == current { previous -= 1 }
        guard previous > 0 else { return 0 }
        let label = heading(previous)
        while previous > 0, heading(previous - 1) == label { previous -= 1 }
        return previous
    }
}

// MARK: - What the label says

/// The label beside the handle: a line's group, or what the folder is sorted by.
enum SavedScrollHeading {
    /// "Mar 2026", "2026년 3월", "2026年3月", from a date.
    static func month(_ date: Date?) -> String? {
        guard let date else { return nil }
        let parts = Calendar(identifier: .gregorian).dateComponents(in: .current, from: date)
        guard let year = parts.year, let month = parts.month else { return nil }
        return monthTitle(year: year, month: month)
    }

    /// The same from a saved date as the library keeps it, `2026-03-…`.
    static func month(iso: String?) -> String? {
        guard let iso, iso.count >= 7 else { return nil }
        let parts = iso.prefix(7).split(separator: "-")
        guard parts.count == 2, let year = Int(parts[0]), let month = Int(parts[1]), (1...12).contains(month) else { return nil }
        return monthTitle(year: year, month: month)
    }

    /// Thousands of lines share a few months, so each is written once.
    private static func monthTitle(year: Int, month: Int) -> String {
        let key = "\(L10n.language).\(year).\(month)" as NSString
        if let known = monthCache.object(forKey: key) { return known as String }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let date = calendar.date(from: DateComponents(year: year, month: month, day: 15)) ?? Date()
        var style = Date.FormatStyle(date: .omitted, time: .omitted, locale: Locale(identifier: L10n.language), calendar: calendar, timeZone: calendar.timeZone)
        style = style.year().month(.abbreviated)
        let text = date.formatted(style)
        monthCache.setObject(text as NSString, forKey: key)
        return text
    }

    private static let monthCache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 2_000
        return cache
    }()

    private static let choseong = Array("ㄱㄱㄴㄷㄷㄹㅁㅂㅂㅅㅅㅇㅈㅈㅊㅋㅌㅍㅎ")

    /// A title's first letter as Contacts shows it: a Korean syllable by its first consonant
    /// (ㄲ under ㄱ), a Latin letter without its accent, a digit or a sign as #.
    static func initial(_ title: String) -> String {
        guard let first = title.trimmingCharacters(in: .whitespacesAndNewlines).first else { return "#" }
        if let scalar = first.unicodeScalars.first, (0xAC00...0xD7A3).contains(scalar.value) {
            return String(choseong[Int(scalar.value - 0xAC00) / 588])
        }
        guard first.isLetter else { return "#" }
        return String(first).folding(options: [.diacriticInsensitive, .widthInsensitive, .caseInsensitive], locale: nil).uppercased()
    }

    /// A saved work's label for the folder's sort; nil leaves the count.
    static func work(_ work: Work, sort: FolderArrangement.Sort, artist: String?) -> String? {
        switch sort {
        case .saved, .savedOldest: month(iso: work.bookmarkedAt)
        case .title: initial(work.hasTitle ? (work.title ?? "") : String(work.galleryId))
        case .artist: artist ?? FolderArrangement.unknownArtistName
        case .recentlyRead: month(iso: work.lastOpenedAt)
        }
    }

    /// An image's or a video's label for the folder's sort; nil leaves the count.
    static func media(_ facts: MediaFacts, saved: Date?, sort: MediaArrangement.Sort, artist: String?) -> String? {
        switch sort {
        case .saved, .savedOldest: month(saved)
        case .title: initial(facts.title)
        case .artist: artist ?? FolderArrangement.unknownArtistName
        case .score, .longest: nil
        }
    }
}

// MARK: - The lines a list is scrolled through

/// A long list's lines from top to bottom, as the fast scroller moves through them.
struct FastScrollEntries {
    /// What each line is scrolled to: the id the list gives that row or card.
    var targets: [AnyHashable]
    /// How many items come before each line, for "N / total".
    var before: [Int]
    var total: Int
    /// A line's label: its group, or what the list is sorted by. Nil shows its place in the count.
    var heading: (Int) -> String?

    var count: Int { targets.count }
    static let empty = FastScrollEntries(targets: [], before: [], total: 0, heading: { _ in nil })

    func position(_ index: Int) -> String {
        guard before.indices.contains(index) else { return "" }
        return L10n.text("fastScroll.count", (before[index] + 1).formatted(), total.formatted())
    }

    func title(_ index: Int) -> String {
        guard targets.indices.contains(index) else { return "" }
        return heading(index) ?? position(index)
    }

    /// What VoiceOver reads for the handle: the label, and the place when the label is not it.
    func accessibilityValue(_ index: Int) -> String {
        guard targets.indices.contains(index) else { return "" }
        guard let heading = heading(index) else { return position(index) }
        return heading + ", " + position(index)
    }

    /// A comics folder grouped into rows (`WorkRow`): a group's strip is labelled by the group.
    static func works(rows: [WorkRow], sort: FolderArrangement.Sort) -> FastScrollEntries {
        var before: [Int] = []
        before.reserveCapacity(rows.count)
        var total = 0
        var firsts: [Work] = []
        firsts.reserveCapacity(rows.count)
        for row in rows {
            before.append(total)
            switch row.content {
            case .cards(let works): total += works.count; firsts.append(works[0])
            case .group(let group): total += group.works.count; firsts.append(group.works[0])
            }
        }
        let artists = sort == .artist ? primaryArtists(firsts) : [:]
        return FastScrollEntries(targets: rows.map { AnyHashable($0.id) }, before: before, total: total) { index in
            if case .group(let group) = rows[index].content { return group.title }
            let work = firsts[index]
            return SavedScrollHeading.work(work, sort: sort, artist: artists[work.galleryId])
        }
    }

    /// A comics list of cards, one line per work.
    static func works(_ works: [Work], sort: FolderArrangement.Sort) -> FastScrollEntries {
        let artists = sort == .artist ? primaryArtists(works) : [:]
        return FastScrollEntries(targets: works.map { AnyHashable($0.galleryId) }, before: Array(works.indices), total: works.count) { index in
            SavedScrollHeading.work(works[index], sort: sort, artist: artists[works[index].galleryId])
        }
    }

    private static func primaryArtists(_ works: [Work]) -> [Int64: String] {
        let names = FolderArrangement.primaryNames(works, of: \.folderArtistNames)
        var result: [Int64: String] = [:]
        for (work, name) in zip(works, names) { if let name { result[work.galleryId] = name.name } }
        return result
    }

    /// An image or video folder grouped into rows (`MediaRow`).
    static func media<Item>(rows: [MediaRow<Item>], heading: @escaping (Item) -> String?) -> FastScrollEntries {
        var before: [Int] = []
        before.reserveCapacity(rows.count)
        var total = 0
        var targets: [AnyHashable] = []
        targets.reserveCapacity(rows.count)
        for row in rows {
            before.append(total)
            targets.append(AnyHashable(row.id))
            switch row {
            case .cards(let items): total += items.count
            case .group(let group): total += group.items.count
            }
        }
        return FastScrollEntries(targets: targets, before: before, total: total) { index in
            switch rows[index] {
            case .group(let group): group.title
            case .cards(let items): items.first.flatMap(heading)
            }
        }
    }

    /// An image or video list of cards, one line per item.
    static func media<Item: Identifiable>(items: [Item], heading: @escaping (Item) -> String?) -> FastScrollEntries where Item.ID == String {
        FastScrollEntries(targets: items.map { AnyHashable($0.id) }, before: Array(items.indices), total: items.count) { heading(items[$0]) }
    }

    /// The label maker for an image or video folder's sort: artists are named as the folder's own
    /// order names them (the name most of its items share).
    static func mediaHeading<Item: Identifiable>(_ items: [Item], sort: MediaArrangement.Sort?, facts: (Item) -> MediaFacts,
                                                 saved: @escaping (Item) -> Date?) -> (Item) -> String? where Item.ID == String {
        guard let sort else { return { _ in nil } }
        var known: [String: MediaFacts] = [:]
        var artists: [String: String] = [:]
        let all = items.map(facts)
        if sort == .artist {
            for (item, name) in zip(items, FolderArrangement.primaryNames(lists: all.map(\.artists))) { if let name { artists[item.id] = name.name } }
        }
        for (item, fact) in zip(items, all) { known[item.id] = fact }
        return { item in
            SavedScrollHeading.media(known[item.id] ?? MediaFacts(artists: []), saved: saved(item), sort: sort, artist: artists[item.id])
        }
    }
}

/// What a list offers its fast scroller. Its lines are worked out only when the handle is used or
/// read, since a grouped grid's rows depend on its columns; `key` says when they have changed.
struct FastScrollSource {
    let key: () -> Int
    let entries: () -> FastScrollEntries
}

// MARK: - The handle

/// The fast scroller's state, read only by the handle, so a scroll redraws the handle alone.
@MainActor @Observable final class FastScrollTracker {
    /// Where the thumb is, 0 to 1.
    var fraction: Double = 0
    var shown = false
    /// Only a list a few screens long gets the handle.
    var long = false
    var dragging = false
    var label = ""
    @ObservationIgnored var lastIndex = -1
    /// The list's visible height, which iOS 17 reads apart from where the content is.
    @ObservationIgnored var viewport: CGFloat = 0
    @ObservationIgnored private var lastOffset: CGFloat?
    @ObservationIgnored private var lastActivity = Date.distantPast
    @ObservationIgnored private var hiding: Task<Void, Never>?
    @ObservationIgnored private var cachedKey: Int?
    @ObservationIgnored private var cached = FastScrollEntries.empty

    func entries(_ source: FastScrollSource) -> FastScrollEntries {
        let key = source.key()
        if key != cachedKey { cachedKey = key; cached = source.entries() }
        return cached
    }

    func scrolled(offset: CGFloat, content: CGFloat, viewport: CGFloat) {
        let isLong = FastScrollMap.isLong(content: content, viewport: viewport)
        if isLong != long { long = isLong }
        defer { lastOffset = offset }
        guard long, !dragging else { return }
        let next = FastScrollMap.fraction(offset: offset, content: content, viewport: viewport)
        if abs(next - fraction) > 0.0005 { fraction = next }
        // Shown while the list moves, as the system's indicator is; a list growing as it lays out is not a scroll.
        if let lastOffset, abs(offset - lastOffset) > 0.5 { reveal() }
    }

    func reveal() {
        lastActivity = .now
        if !shown { shown = true }
        guard hiding == nil else { return }
        hiding = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
                guard let self else { return }
                if !self.dragging, Date.now.timeIntervalSince(self.lastActivity) > 1.5 {
                    self.shown = false
                    self.hiding = nil
                    return
                }
            }
        }
    }
}

/// The handle on a long list's trailing edge. It shows while the list scrolls; held, it says
/// where it is and moves the list as it is dragged, one line at a time, so the list jumps straight
/// to each place without laying out what lies between. VoiceOver adjusts it a label at a time.
struct FastScroller: View {
    let tracker: FastScrollTracker
    let source: FastScrollSource
    /// Scrolls to a line's target; nil is the very top.
    let scroll: (AnyHashable?) -> Void
    var began: () -> Void = {}
    var ended: () -> Void = {}

    static let thumbHeight: CGFloat = 46
    static let hitWidth: CGFloat = 34
    static let hitHeight: CGFloat = 64
    @State private var grab: CGFloat = 0
    @State private var moved = false
    @State private var haptics = UISelectionFeedbackGenerator()

    var body: some View {
        if tracker.long {
            GeometryReader { geometry in
                let track = geometry.size.height
                let top = FastScrollMap.thumbTop(tracker.fraction, track: track, thumb: Self.thumbHeight)
                thumb(track: track)
                    .offset(y: top - (Self.hitHeight - Self.thumbHeight) / 2)
            }
            .coordinateSpace(name: "fastScroll.track")
            .frame(width: Self.hitWidth)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L10n.text("fastScroll.label"))
            .accessibilityValue(accessibilityValue)
            .accessibilityHint(L10n.text("fastScroll.hint"))
            .accessibilityAdjustableAction { direction in adjust(forward: direction == .increment) }
            .accessibilityIdentifier("fastScroll")
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func thumb(track: CGFloat) -> some View {
        let dragging = tracker.dragging
        let visible = tracker.shown || dragging
        return Capsule()
            .fill(Color(uiColor: .label).opacity(dragging ? 0.62 : 0.4))
            .overlay(Capsule().strokeBorder(Color(uiColor: .systemBackground).opacity(0.35), lineWidth: 0.5))
            .frame(width: dragging ? 10 : 6, height: Self.thumbHeight)
            .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
            .frame(width: Self.hitWidth, height: Self.hitHeight, alignment: .trailing)
            .padding(.trailing, 3)
            .contentShape(Rectangle())
            .overlay(alignment: .trailing) {
                if dragging, !tracker.label.isEmpty {
                    Text(tracker.label)
                        .font(.headline).monospacedDigit().lineLimit(1)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .glassCapsule()
                        .fixedSize()
                        .offset(x: -(Self.hitWidth + 6))
                        .allowsHitTesting(false)
                        .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .trailing)))
                        .accessibilityIdentifier("fastScroll.label")
                }
            }
            .opacity(visible ? 1 : 0)
            .animation(.easeOut(duration: 0.2), value: visible)
            .animation(.snappy(duration: 0.18), value: dragging)
            .allowsHitTesting(visible)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("fastScroll.track"))
                    .onChanged { value in drag(value, track: track) }
                    .onEnded { _ in end() }
            )
    }

    private func drag(_ value: DragGesture.Value, track: CGFloat) {
        let top = FastScrollMap.thumbTop(tracker.fraction, track: track, thumb: Self.thumbHeight)
        if !tracker.dragging {
            // The thumb stays under the finger where it was taken hold of.
            grab = value.startLocation.y - (top + Self.thumbHeight / 2)
            moved = false
            tracker.dragging = true
            haptics.prepare()
            let entries = tracker.entries(source)
            tracker.lastIndex = FastScrollMap.index(at: tracker.fraction, count: entries.count)
            tracker.label = entries.title(tracker.lastIndex)
            began()
        }
        // A touch that has not moved only shows where the list is.
        if !moved, abs(value.translation.height) < 3 { return }
        moved = true
        let fraction = FastScrollMap.fraction(thumbCenter: value.location.y - grab, track: track, thumb: Self.thumbHeight)
        tracker.fraction = fraction
        go(to: FastScrollMap.index(at: fraction, count: tracker.entries(source).count))
    }

    private func go(to index: Int) {
        let entries = tracker.entries(source)
        guard entries.count > 0, index != tracker.lastIndex else { return }
        tracker.lastIndex = index
        let label = entries.title(index)
        if label != tracker.label {
            tracker.label = label
            haptics.selectionChanged()
        }
        scroll(index == 0 ? nil : entries.targets[index])
    }

    private func end() {
        tracker.dragging = false
        tracker.lastIndex = -1
        tracker.reveal()
        ended()
    }

    private var currentIndex: Int {
        FastScrollMap.index(at: tracker.fraction, count: tracker.entries(source).count)
    }

    /// The lines are worked out once per layout, so this costs a lookup as the list scrolls.
    private var accessibilityValue: String { tracker.entries(source).accessibilityValue(currentIndex) }

    private func adjust(forward: Bool) {
        let entries = tracker.entries(source)
        guard entries.count > 0 else { return }
        let index = FastScrollMap.step(from: currentIndex, forward: forward, count: entries.count, heading: entries.heading)
        tracker.fraction = FastScrollMap.fraction(of: index, count: entries.count)
        scroll(index == 0 ? nil : entries.targets[index])
        AccessibilityNotification.Announcement(entries.accessibilityValue(index)).post()
    }
}

// MARK: - Quick Jump in Saved

/// Saved's Quick Jump in every mode, in the place and shape of Explore's (`ExploreJumpMenu`): the
/// top, the bottom, a group of a grouped folder, and the months things were saved in. Saved's
/// lists have no pages, so there is no Go to Page….
struct SavedJumpMenu: View {
    let identifier: String
    let top: () -> Void
    let bottom: () -> Void
    /// Offered when the folder is grouped.
    var groups: (() -> Void)? = nil
    var savedDate: (() -> Void)? = nil

    var body: some View {
        Menu {
            Button(L10n.text("Jump to Top"), systemImage: "arrow.up.to.line", action: top)
                .accessibilityIdentifier(identifier + ".top")
            Button(L10n.text("Jump to Bottom"), systemImage: "arrow.down.to.line", action: bottom)
                .accessibilityIdentifier(identifier + ".bottom")
            if let groups {
                Button(L10n.text("Go to Group…"), systemImage: "person.crop.rectangle.stack", action: groups)
                    .accessibilityIdentifier(identifier + ".group")
            }
            if let savedDate {
                Button(L10n.text("Browse by Saved Date"), systemImage: "calendar", action: savedDate)
                    .accessibilityIdentifier(identifier + ".savedDate")
            }
        } label: { Image(systemName: "arrow.up.arrow.down") }
        .frame(height: 32)
        .accessibilityLabel(L10n.text("Quick Jump"))
        .accessibilityIdentifier(identifier)
    }
}

/// One group of a grouped folder, as Go to Group… lists it.
struct SavedGroupDestination: Identifiable {
    let id: String
    let title: String
    let count: Int
    /// The row the list scrolls to.
    let target: AnyHashable

    static func works(_ lines: [FolderArrangement.Line]) -> [Self] {
        lines.compactMap { line in
            guard case .group(let group) = line, let first = group.works.first else { return nil }
            return Self(id: group.id, title: group.title, count: group.works.count, target: AnyHashable(first.galleryId))
        }
    }

    static func media<Item>(_ lines: [MediaLine<Item>]) -> [Self] {
        lines.compactMap { line in
            guard case .group(let group) = line, let first = group.items.first else { return nil }
            return Self(id: group.id, title: group.title, count: group.items.count, target: AnyHashable(first.id))
        }
    }
}

/// Go to Group…: a grouped folder's groups in the order it shows them, searchable by name.
struct SavedGroupJumpView: View {
    @Environment(\.dismiss) private var dismiss
    let groups: [SavedGroupDestination]
    let identifier: String
    let countText: (Int) -> String
    let jump: (AnyHashable) -> Void
    @State private var query = ""

    private var shown: [SavedGroupDestination] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return groups }
        return groups.filter { group in
            let title = group.title.lowercased()
            return words.allSatisfy { title.contains($0) }
        }
    }

    var body: some View {
        NavigationStack {
            List(shown) { group in
                Button { jump(group.target) } label: {
                    HStack {
                        Text(group.title).foregroundStyle(.primary).lineLimit(1)
                        Spacer()
                        Text(countText(group.count)).foregroundStyle(.secondary).monospacedDigit()
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("\(identifier).groupJump.\(group.id)")
            }
            .overlay {
                if shown.isEmpty { ContentUnavailableView.search(text: query) }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: L10n.text("Search Groups"))
            .navigationTitle(L10n.text("Go to Group")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Close")) { dismiss() } } }
        }.presentationDetents([.medium, .large])
    }
}
