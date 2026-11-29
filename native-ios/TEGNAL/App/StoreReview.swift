import Foundation
import StoreKit
import SwiftUI
import UIKit

/// When TEGNAL may ask for an App Store rating. Only the system's own prompt is used (a custom "do you like it?" step is
/// against the App Store rules), and only after something went well, once the person has come back on a few days.
struct StoreReviewPolicy: Equatable, Sendable {
    /// Days the app was opened on, counted once a day.
    static let minimumDays = 3
    /// Time since the first use, so a new person is never asked in their first days.
    static let minimumAge: TimeInterval = 4 * 86_400
    /// Works read to the end, lessons and lab episodes finished since the last ask.
    static let minimumSuccesses = 3
    /// The system shows its prompt at most three times a year; TEGNAL asks far less.
    static let spacing: TimeInterval = 120 * 86_400

    var firstUse: Date?
    var activeDays = 0
    var lastDay: String?
    var successes = 0
    var lastAsked: Date?
    var askedBuild: Int?

    func shouldAsk(now: Date, build: Int) -> Bool {
        guard let firstUse, now.timeIntervalSince(firstUse) >= Self.minimumAge,
              activeDays >= Self.minimumDays, successes >= Self.minimumSuccesses, askedBuild != build else { return false }
        return lastAsked.map { now.timeIntervalSince($0) >= Self.spacing } ?? true
    }

    /// Counts the day once and remembers the first use.
    mutating func opened(on date: Date, calendar: Calendar = .current) {
        if firstUse == nil { firstUse = date }
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let day = "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
        if day != lastDay { lastDay = day; activeDays += 1 }
    }

    mutating func asked(on date: Date, build: Int) {
        lastAsked = date; askedBuild = build; successes = 0
    }
}

/// Holds the rating policy's counts and asks at a quiet moment: never while a work, an image, a lesson or a lab episode is
/// on screen, only a moment after the last of them closes, and only when something went well in this session.
@MainActor final class StoreReview {
    static let shared = StoreReview()
    static let key = "review.policy"

    private let defaults: UserDefaults
    private let build: Int
    private let now: () -> Date
    /// Asks the system for its prompt. Replaced in tests.
    var request: () -> Void
    /// How long after the last play screen closes before asking, so the screen has settled.
    var delay: Duration = .milliseconds(1500)

    private(set) var policy: StoreReviewPolicy
    /// The play screens on screen now, one token each.
    private(set) var playing: Set<UUID> = []
    /// Successes counted in this session, so one work read twice counts once.
    private var counted: Set<String> = []
    /// Something went well in this session and the person has not been asked since.
    private(set) var pending = false
    private var waiting: Task<Void, Never>?

    init(defaults: UserDefaults = .standard, build: Int = AppNotice.build, now: @escaping () -> Date = Date.init,
         request: (() -> Void)? = nil) {
        self.defaults = defaults
        self.build = build
        self.now = now
        self.request = request ?? { if StoreReview.allowed { StoreReview.systemPrompt() } }
        policy = Self.load(defaults)
    }

    /// The app came to the front.
    func opened() {
        policy.opened(on: now())
        save()
    }

    /// Something went well: a work read to its last page, a lesson or a lab episode finished.
    func success(_ id: String) {
        guard counted.insert(id).inserted else { return }
        policy.successes += 1
        pending = true
        save()
    }

    /// A play screen appeared (`true`) or went away (`false`).
    func play(_ token: UUID, _ visible: Bool) {
        if visible { playing.insert(token); waiting?.cancel(); waiting = nil; return }
        playing.remove(token)
        // Waits only when the moment could come: most closings start nothing.
        guard playing.isEmpty, pending, policy.shouldAsk(now: now(), build: build) else { return }
        waiting?.cancel()
        waiting = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: self.delay)
            guard !Task.isCancelled else { return }
            self.askIfDue()
        }
    }

    /// Asks when nothing is being played and the policy allows it.
    func askIfDue() {
        waiting = nil
        guard playing.isEmpty, pending, policy.shouldAsk(now: now(), build: build) else { return }
        pending = false
        policy.asked(on: now(), build: build)
        save()
        request()
    }

    /// UI tests and unit tests never see the system's prompt.
    private static var allowed: Bool {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || arguments.contains(where: { $0.contains("ui-test") || $0.hasPrefix("--lab-") }) {
            return arguments.contains("--store-review-test")
        }
        #endif
        return true
    }

    private static func systemPrompt() {
        guard UIApplication.shared.applicationState == .active,
              let scene = UIApplication.shared.connectedScenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene else { return }
        AppStore.requestReview(in: scene)
    }

    private struct Stored: Codable {
        var firstUse: Date?, activeDays: Int, lastDay: String?, successes: Int, lastAsked: Date?, askedBuild: Int?
    }
    private static func load(_ defaults: UserDefaults) -> StoreReviewPolicy {
        guard let data = defaults.data(forKey: key), let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return StoreReviewPolicy() }
        return StoreReviewPolicy(firstUse: stored.firstUse, activeDays: stored.activeDays, lastDay: stored.lastDay,
                                 successes: stored.successes, lastAsked: stored.lastAsked, askedBuild: stored.askedBuild)
    }
    private func save() {
        let stored = Stored(firstUse: policy.firstUse, activeDays: policy.activeDays, lastDay: policy.lastDay,
                            successes: policy.successes, lastAsked: policy.lastAsked, askedBuild: policy.askedBuild)
        if let data = try? JSONEncoder().encode(stored) { defaults.set(data, forKey: Self.key) }
    }
}

private struct StoreReviewPlay: ViewModifier {
    @State private var token = UUID()
    func body(content: Content) -> some View {
        content
            .onAppear { StoreReview.shared.play(token, true) }
            .onDisappear { StoreReview.shared.play(token, false) }
    }
}

extension View {
    /// Marks a screen where a person reads, views or plays: the rating prompt never comes while one is open.
    func storeReviewPlay() -> some View { modifier(StoreReviewPlay()) }
}
