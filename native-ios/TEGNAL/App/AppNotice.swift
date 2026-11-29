import Foundation
import Observation
import SwiftUI

/// A notice TEGNAL can publish to ask older copies of the app to update (`v1/app/notice.json`, signed with the add-on key).
/// It applies to the builds in the range given for this platform, between optional dates. Format: `docs/features/live-shop.md` §3.
/// Every field after `message` is optional, so a notice written for this version still reads in older apps.
struct AppNotice: Decodable, Equatable, Sendable {
    static let format = "tegnal-app-notice"
    static let schemaVersion = 1
    static let maximumBytes = 64 * 1024
    static let url = AddonMarket.liveBase.appending(path: "app/notice.json")
    /// Where the app is sold, for a notice that names no address.
    static let storeURL = URL(string: "https://apps.apple.com/app/id6825935560")!

    enum Level: String, Decodable, Sendable {
        /// Cannot be closed: the only way on is to update.
        case required
        /// Can be put off; the same notice is not shown again once put off, unless it asks to remind.
        case recommended
        /// An announcement: closed with OK, and opens the address when one is given. Older apps ignore it.
        case info
    }

    struct Platform: Decodable, Equatable, Sendable {
        /// Builds below this number see the notice.
        var below: Int
        /// Builds at or above this number see it, so one notice can name a range. None means every older build.
        var atLeast: Int?
        var url: URL?
    }

    var id: String
    var level: Level
    var title: LabText
    var message: LabText
    /// What is new, in Markdown. With it the notice opens as a card instead of an alert.
    var details: LabText?
    /// The button that opens the store (or the address), and the one that closes the notice.
    var updateLabel: LabText?
    var laterLabel: LabText?
    /// Days after "Later" before the same notice shows again. None or 0: never again.
    var remindDays: Int?
    /// First and last days the notice shows, `yyyy-MM-dd` in the device's time zone, both included.
    var start: String?
    var end: String?
    var ios: Platform?
    var android: Platform?

    /// True when this build is in the notice's range and today is within its days.
    func applies(to build: Int, on date: Date = .now, calendar: Calendar = .current) -> Bool {
        guard let ios, build < ios.below, build >= (ios.atLeast ?? 0) else { return false }
        if let first = start.flatMap({ Self.day($0, calendar: calendar) }), date < first { return false }
        if let last = end.flatMap({ Self.day($0, calendar: calendar) }),
           let after = calendar.date(byAdding: .day, value: 1, to: last), date >= after { return false }
        return true
    }
    var store: URL { ios?.url.flatMap { ["https"].contains($0.scheme) ? $0 : nil } ?? Self.storeURL }
    /// An announcement opens its address only when it gives one; an update always has the store.
    var opensAddress: Bool { level != .info || ios?.url?.scheme == "https" }
    var hasDetails: Bool { !(details?.isEmpty ?? true) }

    var actionTitle: String {
        updateLabel.flatMap { $0.isEmpty ? nil : $0.text } ?? L10n.text(level == .info ? "notice.open" : "notice.update")
    }
    var closeTitle: String {
        laterLabel.flatMap { $0.isEmpty ? nil : $0.text } ?? L10n.text(level == .info && !opensAddress ? "OK" : level == .info ? "Close" : "notice.later")
    }

    /// The start of a `yyyy-MM-dd` day.
    static func day(_ text: String, calendar: Calendar = .current) -> Date? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, text.count == 10 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    static func decode(_ data: Data) throws -> AppNotice {
        struct Head: Decodable { var format: String; var schemaVersion: Int }
        guard let head = try? JSONDecoder().decode(Head.self, from: data), head.format == format, (1...schemaVersion).contains(head.schemaVersion),
              let notice = try? JSONDecoder().decode(AppNotice.self, from: data), !notice.id.isEmpty, notice.id.count <= 64,
              notice.start.map({ day($0) != nil }) ?? true, notice.end.map({ day($0) != nil }) ?? true,
              (notice.remindDays ?? 0) >= 0 else { throw LabShopError.invalid }
        return notice
    }

    static var build: Int { Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0 }
}

/// Reads TEGNAL's update notice when the app opens or comes back, at most once an hour, and holds the one to show.
@MainActor @Observable
final class AppNotices {
    static let shared = AppNotices()
    static let putOffKey = "app.notice.putOff"
    static let putOffDateKey = "app.notice.putOffAt"

    /// The notice to show now, if any.
    private(set) var current: AppNotice?
    /// The last notice read, shown or not. The shop's "update the app" button uses its store address.
    private(set) var latest: AppNotice?
    @ObservationIgnored private var checked: Date?
    @ObservationIgnored private let fetch: @Sendable () async throws -> Data
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let build: Int
    @ObservationIgnored private let now: () -> Date

    init(defaults: UserDefaults = .standard, build: Int = AppNotice.build, now: @escaping () -> Date = Date.init,
         fetch: @escaping @Sendable () async throws -> Data = { try await AddonMarket.live.fetch(AppNotice.url, AppNotice.maximumBytes * 2) }) {
        self.defaults = defaults
        self.build = build
        self.now = now
        self.fetch = fetch
    }

    var storeURL: URL { latest?.store ?? AppNotice.storeURL }

    func check(force: Bool = false) async {
        #if DEBUG
        if let notice = Self.debugNotice() { show(notice); return }
        if ProcessInfo.processInfo.arguments.contains(where: { $0.contains("ui-test") || $0.hasPrefix("--lab-") }) { return }
        #endif
        if !force, let checked, Date().timeIntervalSince(checked) < 3600 { return }
        checked = Date()
        guard let file = try? await fetch(),
              let payload = try? LabSigned.payload(file, key: AddonMarket.live.publicKey, limit: AppNotice.maximumBytes),
              let notice = try? AppNotice.decode(payload) else { return }
        show(notice)
    }

    /// Takes a notice read and decides whether it is shown.
    func show(_ notice: AppNotice) {
        latest = notice
        guard notice.applies(to: build, on: now()) else { current = nil; return }
        if notice.level != .required, defaults.string(forKey: Self.putOffKey) == notice.id {
            let days = notice.remindDays ?? 0
            let putOff = Date(timeIntervalSince1970: defaults.double(forKey: Self.putOffDateKey))
            if days <= 0 || now().timeIntervalSince(putOff) < TimeInterval(days) * 86_400 { current = nil; return }
        }
        current = notice
    }

    /// "Later" (or OK) on a notice that can be closed: it is not shown again, or not until its reminder is due.
    func putOff() {
        guard let current, current.level != .required else { return }
        defaults.set(current.id, forKey: Self.putOffKey)
        defaults.set(now().timeIntervalSince1970, forKey: Self.putOffDateKey)
        self.current = nil
    }

    #if DEBUG
    /// `--app-notice=required`, `=recommended` or `=info` shows a sample notice, for tests and screenshots; `--app-notice-details`
    /// adds what is new, so it opens as a card.
    private static func debugNotice() -> AppNotice? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let level = arguments.first(where: { $0.hasPrefix("--app-notice=") })?.dropFirst(13),
              let parsed = AppNotice.Level(rawValue: String(level)) else { return nil }
        return AppNotice(id: "test", level: parsed, title: LabText(values: ["ko": "업데이트가 필요합니다", "en": "Update Required"]),
                         message: LabText(values: ["ko": "테스트 알림입니다.", "en": "This is a test notice."]),
                         details: arguments.contains("--app-notice-details") ? LabText(values: ["ko": "## 새로운 점\n- 읽기 목록에서 바로 저장\n- 태그 접기", "en": "## What's New\n- Save from Up Next\n- Folded tags"]) : nil,
                         ios: .init(below: Int.max, url: nil), android: nil)
    }
    #endif
}

/// Shows TEGNAL's update notice over the whole app: a recommended one as an alert, a required one as a screen that stays.
struct AppNoticeModifier: ViewModifier {
    let active: Bool
    @State private var notices = AppNotices.shared
    @Environment(\.openURL) private var openURL

    private var closable: Bool { notices.current.map { $0.level != .required } ?? false }

    func body(content: Content) -> some View {
        content
            .task(id: active) { if active { await notices.check() } }
            .alert(notices.current?.title.text ?? "", isPresented: Binding(get: { active && closable && notices.current?.hasDetails == false },
                                                                         set: { if !$0 { notices.putOff() } })) {
                if let notice = notices.current {
                    if notice.opensAddress { Button(notice.actionTitle) { openURL(notices.storeURL); notices.putOff() } }
                    Button(notice.closeTitle, role: .cancel) { notices.putOff() }
                }
            } message: { Text(notices.current?.message.text ?? "") }
            // What is new reads better as a card than in an alert.
            .sheet(isPresented: Binding(get: { active && closable && notices.current?.hasDetails == true }, set: { if !$0 { notices.putOff() } })) {
                if let notice = notices.current {
                    AppNoticeCard(notice: notice, open: { openURL(notices.storeURL); notices.putOff() }, close: { notices.putOff() })
                }
            }
            .fullScreenCover(isPresented: Binding(get: { active && notices.current?.level == .required }, set: { _ in })) {
                AppNoticeScreen(notice: notices.current) { openURL(notices.storeURL) }
                    .interactiveDismissDisabled()
            }
    }
}

/// The screen a required update leaves: what happened, and the one way on.
struct AppNoticeScreen: View {
    let notice: AppNotice?
    let update: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "arrow.down.app.fill").font(.system(size: 64, weight: .semibold)).foregroundStyle(.tint).symbolRenderingMode(.hierarchical)
            Text(notice?.title.text ?? "").font(.title2.bold()).multilineTextAlignment(.center).accessibilityIdentifier("notice.title")
            Text(notice?.message.text ?? "").font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let details = notice?.details, !details.isEmpty {
                ScrollView { LabMarkdown(text: details.text).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 260)
                    .padding(16)
                    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            Spacer()
            Button(action: update) {
                Text(notice?.actionTitle ?? L10n.text("notice.update")).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
            .accessibilityIdentifier("notice.update")
        }
        .padding(.horizontal, 28).padding(.bottom, 24)
    }
}

/// A notice that tells what is new: its title and message, the Markdown details, and its buttons at the bottom.
struct AppNoticeCard: View {
    let notice: AppNotice
    let open: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Image(systemName: notice.level == .info ? "megaphone.fill" : "arrow.down.app.fill")
                        .font(.system(size: 44, weight: .semibold)).foregroundStyle(.tint).symbolRenderingMode(.hierarchical)
                        .frame(maxWidth: .infinity)
                    Text(notice.title.text).font(.title2.bold()).frame(maxWidth: .infinity).multilineTextAlignment(.center)
                        .accessibilityIdentifier("notice.title")
                    if !notice.message.isEmpty {
                        Text(notice.message.text).foregroundStyle(.secondary).frame(maxWidth: .infinity).multilineTextAlignment(.center)
                    }
                    if let details = notice.details {
                        LabMarkdown(text: details.text)
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    }
                }
                .padding(.horizontal, 24).padding(.top, 32).padding(.bottom, 12)
            }
            VStack(spacing: 10) {
                if notice.opensAddress {
                    Button(action: open) { Text(notice.actionTitle).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6) }
                        .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
                        .accessibilityIdentifier("notice.update")
                }
                Button(action: close) { Text(notice.closeTitle).frame(maxWidth: .infinity).padding(.vertical, 6) }
                    .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.large)
                    .accessibilityIdentifier("notice.later")
            }
            .padding(.horizontal, 24).padding(.bottom, 20).padding(.top, 8)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

extension View {
    /// Shows TEGNAL's update notice when one applies to this build.
    func appNotice(active: Bool) -> some View { modifier(AppNoticeModifier(active: active)) }
}
