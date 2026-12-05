import Charts
import GRDB
import SwiftUI

/// Settings › Usage: the record of using TEGNAL, all time, at a glance. Built only from what this device keeps
/// (`UsageRecorder`, the libraries, learning mode's records and the Recap's own analysis); nothing is sent anywhere.
struct UsageDashboard: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.scenePhase) private var scenePhase
    @State private var recorder = UsageRecorder.shared
    @State private var facts = UsageFacts()
    @State private var badge = MemberBadge.shared

    private var summary: UsageSummary {
        UsageSummary(ledger: recorder.ledger, today: recorder.today, adultModesClosed: env.adultModesClosed)
    }

    var body: some View {
        let summary = summary
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                overview(summary)
                if !summary.isEmpty { weeklyTime(summary) }
                ForEach(summary.visible, id: \.self) { area in areaCard(area, summary: summary) }
                library(summary)
                highlights(summary)
                activity(summary)
                privacy(summary)
            }
            .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 32)
            .frame(maxWidth: 720).frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(L10n.text("usage.title")).navigationBarTitleDisplayMode(.inline)
        .tint(TastePresentation.accent)
        .accessibilityIdentifier("usage.dashboard")
        // The time still running is written down, so the page shows it.
        .onAppear { recorder.checkpoint() }
        .task(id: "\(env.adultModesClosed):\(scenePhase == .active)") {
            guard scenePhase == .active else { return }
            facts = await UsageFacts.load(env: env, hidden: env.adultModesClosed)
        }
    }

    // MARK: Overview

    private func overview(_ summary: UsageSummary) -> some View {
        TasteSurface {
            VStack(alignment: .leading, spacing: 16) {
                if let since = badge.since?.date {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.text("usage.withSince", UsageFormat.date(since))).font(.subheadline).foregroundStyle(.secondary)
                        Text(UsageFormat.days(MemberSince.days(since: since, now: Date())))
                            .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    }.accessibilityElement(children: .combine)
                } else {
                    Text(L10n.text("usage.title")).font(.system(.largeTitle, design: .rounded, weight: .bold))
                }
                Divider()
                if summary.isEmpty {
                    Label(L10n.text("usage.empty"), systemImage: "clock").font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 14) {
                        GridRow {
                            UsageMetric(title: "usage.totalTime", value: UsageFormat.duration(summary.totalTime), icon: "clock")
                            UsageMetric(title: "usage.today", value: UsageFormat.duration(summary.todayTime), icon: "sun.max")
                        }
                        GridRow {
                            UsageMetric(title: "usage.daysUsed", value: summary.activeDays.formatted(), icon: "calendar")
                            UsageMetric(title: "usage.dailyAverage", value: UsageFormat.duration(summary.averagePerDay), icon: "chart.bar")
                        }
                        GridRow {
                            UsageMetric(title: "usage.streak", value: UsageFormat.days(summary.currentStreak), icon: "flame")
                            UsageMetric(title: "usage.longestStreak", value: UsageFormat.days(summary.longestStreak), icon: "trophy")
                        }
                    }
                    if let since = summary.since {
                        Text(L10n.text("usage.recordedSince", UsageFormat.date(since.start()))).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func weeklyTime(_ summary: UsageSummary) -> some View {
        TasteSurface {
            VStack(alignment: .leading, spacing: 14) {
                Text(L10n.text("usage.weeklyTime")).font(.headline)
                UsageWeekChart(weeks: summary.weeklyTime(), tint: TastePresentation.accent, minutes: true, height: 150, axes: true)
                    .accessibilityLabel(L10n.text("usage.weeklyTime"))
            }
        }
    }

    // MARK: Areas

    private func areaCard(_ area: UsageArea, summary: UsageSummary) -> some View {
        TasteSurface {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    SettingsIconTile(symbol: area.symbol, tint: area.tint)
                    Text(area.title).font(.headline)
                    Spacer(minLength: 8)
                    Text(UsageFormat.duration(summary.value(.time, area))).font(.headline.monospacedDigit()).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                let metrics = metrics(area, summary: summary)
                if !metrics.isEmpty {
                    LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 12) {
                        ForEach(metrics, id: \.title) { UsageMetric(title: $0.title, value: $0.value, icon: nil) }
                    }
                }
                UsageWeekChart(weeks: summary.weekly(.time, area), tint: area.tint, minutes: true, height: 56, axes: false)
                    .accessibilityLabel(L10n.text("usage.weeklyTimeOf", area.title))
            }
        }
        .accessibilityIdentifier("usage.area." + area.rawValue)
    }

    private func metrics(_ area: UsageArea, summary: UsageSummary) -> [(title: String, value: String)] {
        func count(_ kind: UsageKind) -> String { Int(summary.value(kind, area)).formatted() }
        switch area {
        case .comics:
            return [("usage.worksRead", count(.opened)), ("usage.pagesRead", count(.pages)),
                    ("usage.finished", count(.finished)), ("usage.readingTime", UsageFormat.duration(summary.value(.viewing, area)))]
        case .image:
            return [("usage.imagesViewed", count(.opened)), ("usage.viewingTime", UsageFormat.duration(summary.value(.viewing, area)))]
        case .video:
            return [("usage.videosPlayed", count(.opened)), ("usage.watchTime", UsageFormat.duration(summary.value(.viewing, area)))]
        case .learning:
            let learning = facts.learning
            return [("usage.gemsEarned", learning.gems.formatted()), ("usage.cards", learning.cards.formatted()),
                    ("usage.lessons", learning.lessons.formatted()), ("usage.answers", learning.answers.formatted()),
                    ("usage.courses", learning.courses.formatted()), ("usage.flops", learning.fails.formatted())]
        }
    }

    // MARK: Library

    @ViewBuilder private func library(_ summary: UsageSummary) -> some View {
        let areas = summary.visible.filter { $0 != .learning }
        TasteSurface {
            VStack(alignment: .leading, spacing: 12) {
                Text(L10n.text("Library")).font(.headline)
                ForEach(areas, id: \.self) { area in
                    let counts = facts.library[area] ?? .init()
                    if area != areas.first { Divider() }
                    VStack(alignment: .leading, spacing: 8) {
                        Label(area.title, systemImage: area.symbol).font(.subheadline.weight(.semibold)).foregroundStyle(area.tint)
                        HStack(alignment: .top, spacing: 12) {
                            UsageMetric(title: "usage.saved", value: counts.saved.formatted(), icon: nil)
                            UsageMetric(title: "Folders", value: counts.folders.formatted(), icon: nil)
                            UsageMetric(title: "Downloads", value: counts.downloads.formatted(), icon: nil)
                        }
                        Text(L10n.text("usage.savedAllTime", Int(summary.value(.saves, area)).formatted(), Int(summary.value(.downloads, area)).formatted()))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                let bytes = areas.reduce(Int64(0)) { $0 + (facts.library[$1]?.bytes ?? 0) }
                if bytes > 0 {
                    Divider()
                    LabeledContent(L10n.text("usage.downloadStorage"), value: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)).font(.subheadline)
                }
            }
        }
    }

    // MARK: Highlights

    @ViewBuilder private func highlights(_ summary: UsageSummary) -> some View {
        let rows = facts.highlights.filter { summary.visible.contains($0.area) }
        if !rows.isEmpty {
            TasteSurface {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.text("usage.highlights")).font(.headline)
                        Text(L10n.text("usage.highlightsDetail")).font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(rows) { row in
                        VStack(alignment: .leading, spacing: 4) {
                            Label(L10n.text(row.titleKey), systemImage: row.area.symbol).font(.caption.weight(.semibold)).foregroundStyle(row.area.tint)
                            Text(row.names.joined(separator: " · ")).font(.subheadline).lineLimit(2)
                        }.accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    // MARK: Everything else

    private func activity(_ summary: UsageSummary) -> some View {
        TasteSurface {
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 14) {
                GridRow {
                    UsageMetric(title: "Searches", value: Int(summary.sum(.searches)).formatted(), icon: "magnifyingglass")
                    UsageMetric(title: "usage.chatMessages", value: Int(summary.ledger.value(.messages)).formatted(), icon: "bubble.left.and.bubble.right")
                }
                if summary.visible.contains(.comics) || summary.visible.contains(.image) {
                    GridRow {
                        UsageMetric(title: "usage.aiPages", value: Int(summary.sum(.aiPages)).formatted(), icon: "sparkles")
                        UsageMetric(title: "usage.standardPages", value: Int(summary.sum(.standardPages)).formatted(), icon: "character.bubble")
                    }
                }
            }
        }
    }

    private func privacy(_ summary: UsageSummary) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(L10n.text("usage.privacy"), systemImage: "lock").font(.footnote).foregroundStyle(.secondary)
            if PrivacySettings.isIncognito {
                Label(L10n.text("usage.incognito"), systemImage: "eye.slash").font(.footnote).foregroundStyle(.secondary)
            }
            if !summary.hidden.isEmpty {
                Label(L10n.text("usage.hiddenModes"), systemImage: "hand.raised").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Parts

extension UsageArea {
    var title: String {
        switch self {
        case .comics: L10n.text("Comics Mode")
        case .image: L10n.text("Image Mode")
        case .video: L10n.text("Video Mode")
        case .learning: L10n.text("Learning Mode")
        }
    }
    var symbol: String {
        switch self {
        case .comics: "book.fill"
        case .image: "photo.fill"
        case .video: "play.rectangle.fill"
        case .learning: "graduationcap.fill"
        }
    }
    var tint: Color {
        switch self {
        case .comics: .orange
        case .image: .blue
        case .video: .red
        case .learning: .green
        }
    }
}

struct UsageMetric: View {
    let title: String
    let value: String
    let icon: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let icon { Label(L10n.text(title), systemImage: icon).font(.caption).foregroundStyle(.secondary) }
            else { Text(L10n.text(title)).font(.caption).foregroundStyle(.secondary) }
            Text(value).font(.title3.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Weeks as bars, oldest on the left. Time is drawn in minutes.
struct UsageWeekChart: View {
    let weeks: [UsageWeek]
    let tint: Color
    var minutes = true
    var height: CGFloat = 150
    var axes = true

    /// Long weeks are drawn in hours, short ones in minutes.
    private var divisor: Double { !minutes ? 1 : (weeks.map(\.value).max() ?? 0) >= 3 * 3600 ? 3600 : 60 }

    var body: some View {
        let divisor = divisor
        Chart(weeks) { week in
            BarMark(x: .value(L10n.text("Date"), week.start.start(), unit: .weekOfYear),
                    y: .value(L10n.text(divisor == 3600 ? "usage.hours" : "usage.minutes"), week.value / divisor))
                .foregroundStyle(tint.gradient).cornerRadius(3)
        }
        .chartXAxis { AxisMarks(values: .stride(by: .weekOfYear, count: 4)) { _ in AxisValueLabel(format: .dateTime.month(.defaultDigits).day()) } }
        .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) }
        .chartXAxis(axes ? .automatic : .hidden)
        .chartYAxis(axes ? .automatic : .hidden)
        .overlay(alignment: .topTrailing) {
            if axes, minutes { Text(L10n.text(divisor == 3600 ? "usage.hours" : "usage.minutes")).font(.caption2).foregroundStyle(.secondary).offset(y: -18) }
        }
        .environment(\.locale, Locale(identifier: L10n.language))
        .frame(height: height)
    }
}

enum UsageFormat {
    static var locale: Locale { Locale(identifier: L10n.language) }
    /// "3 hr, 20 min" in the app's language; under a minute shows as 0 min.
    static func duration(_ seconds: Double) -> String {
        let whole = Int(max(0, seconds) / 60) * 60
        let units: Set<Duration.UnitsFormatStyle.Unit> = whole >= 86_400 * 2 ? [.hours] : [.hours, .minutes]
        return Duration.seconds(whole).formatted(.units(allowed: units, width: .abbreviated, zeroValueUnits: .hide).locale(locale))
            .ifEmpty(Duration.seconds(0).formatted(.units(allowed: [.minutes], width: .abbreviated, zeroValueUnits: .show(length: 1)).locale(locale)))
    }
    static func days(_ count: Int) -> String { count == 1 ? L10n.text("usage.oneDay") : L10n.text("usage.dayCount", count.formatted()) }
    static func date(_ date: Date) -> String { date.formatted(.dateTime.year().month().day().locale(locale)) }
}

private extension String {
    func ifEmpty(_ other: @autoclosure () -> String) -> String { isEmpty ? other() : self }
}

// MARK: - Facts read from the libraries

/// What the libraries and learning mode already keep, read once when the page opens.
struct UsageFacts: Equatable {
    struct Library: Equatable { var saved = 0, folders = 0, downloads = 0, bytes: Int64 = 0 }
    struct Learning: Equatable { var gems = 0, cards = 0, fails = 0, lessons = 0, answers = 0, courses = 0 }
    struct Highlight: Equatable, Identifiable {
        var area: UsageArea
        var titleKey: String
        var names: [String]
        var id: String { titleKey }
    }

    var library: [UsageArea: Library] = [:]
    var learning = Learning()
    var highlights: [Highlight] = []

    @MainActor static func load(env: AppEnvironment, hidden: Bool) async -> UsageFacts {
        var facts = UsageFacts()
        let downloads = DownloadStore.shared.items.filter { $0.status == .completed }
        let comicsDownloads = downloads.filter { $0.mode == .manga }, imageDownloads = downloads.filter { $0.mode == .booru }
        let memo = env.database.dbWriter, booru = env.booru.database
        let counts = await Task.detached(priority: .userInitiated) { () -> (comics: (Int, Int), image: (Int, Int), lessons: Int, answers: Int) in
            let comics = (try? memo.read { db in
                (try Int.fetchOne(db, sql: """
                    SELECT COUNT(*) FROM works w WHERE NOT EXISTS (SELECT 1 FROM folder_works fw WHERE fw.work_id = w.id)
                    OR EXISTS (SELECT 1 FROM folder_works fw JOIN folders f ON f.id = fw.folder_id WHERE fw.work_id = w.id AND (f.sync_id IS NULL OR f.sync_id != 'downloads'))
                    """) ?? 0,
                 try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM folders WHERE sync_id IS NULL OR sync_id NOT IN ('downloads', 'unsorted')") ?? 0)
            }) ?? (0, 0)
            let image = (try? booru.read { db in
                (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM favorites WHERE folder_id != 'downloads'") ?? 0,
                 try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM folders WHERE id != 'downloads' AND id != 'unsorted' AND id NOT LIKE 'site:%'") ?? 0)
            }) ?? (0, 0)
            let study = (try? booru.read { db in
                (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM study_lessons") ?? 0,
                 try Int.fetchOne(db, sql: "SELECT COALESCE(SUM(answered), 0) FROM study_days") ?? 0)
            }) ?? (0, 0)
            return (comics, image, study.0, study.1)
        }.value
        facts.library[.comics] = .init(saved: counts.comics.0, folders: counts.comics.1, downloads: comicsDownloads.count, bytes: comicsDownloads.reduce(0) { $0 + $1.bytes })
        facts.library[.image] = .init(saved: counts.image.0, folders: counts.image.1, downloads: imageDownloads.count, bytes: imageDownloads.reduce(0) { $0 + $1.bytes })
        let videos = VideoStore.shared
        facts.library[.video] = .init(saved: videos.allSaved.filter { $0.folderID != VideoFolder.downloadsID }.count,
                                      folders: videos.allFolders.filter { !$0.isDownloads }.count,
                                      downloads: VideoDownloads.shared.finished.count, bytes: VideoDownloads.shared.totalBytes)
        let lab = LabStore.shared
        facts.learning = .init(gems: lab.income, cards: lab.progress.cards.count, fails: lab.progress.fails.count, lessons: counts.lessons,
                               answers: counts.answers, courses: LearningCourses.shared.all.filter { LearningCourses.shared.owned($0) }.count)

        // This year's favourites, from the Recap's own analysis of each mode; a hidden mode is not read at all.
        var highlights: [Highlight] = []
        if !hidden, env.taste.control.enabled, let index = try? await env.taste.recapIndex(.comics, hiddenComics: env.hiddenMangaGalleryIDs),
           let year = index.recap(period: .year, offset: 0, rediscovers: false) {
            let artists = year.people.filter { $0.role == .artist }.prefix(3).map(\.name)
            if !artists.isEmpty { highlights.append(.init(area: .comics, titleKey: "usage.topArtists", names: artists)) }
            let tags = year.tags.prefix(5).map { RecapText.tag($0.name) }
            if !tags.isEmpty { highlights.append(.init(area: .comics, titleKey: "usage.topComicsTags", names: tags)) }
        }
        if env.taste.control.enabled, let index = try? await env.taste.recapIndex(.booru, hiddenComics: []),
           let year = index.recap(period: .year, offset: 0, rediscovers: false) {
            let tags = year.tags.prefix(5).map { RecapText.tag($0.name) }
            if !tags.isEmpty { highlights.append(.init(area: .image, titleKey: "usage.topImageTags", names: tags)) }
        }
        if !hidden, let year = VideoRecapIndex(saved: videos.allSaved, history: videos.allHistory, timeZone: .current).recap(period: .year, offset: 0) {
            let channels = year.people.prefix(3).map(\.name)
            if !channels.isEmpty { highlights.append(.init(area: .video, titleKey: "usage.topChannels", names: channels)) }
        }
        facts.highlights = highlights
        return facts
    }
}
