import SwiftUI
import UIKit

/// An exercise running inside a conversation. The timing is Challenge Roulette's own session engine
/// (`ChallengeSessionController` started from a preset mission); the reference images are the image feed's loader with the
/// user's servers or folder, blocked tags and rating filters — or, for a video exercise (§11.2), video mode's search for the
/// exercise's query. Only the views are the chat's.
@MainActor @Observable
final class ChatExerciseRun {
    /// The conversation it belongs to.
    let threadID: UUID
    let messageID: UUID
    let toolID: UUID
    let exercise: ChatExercise
    let controller: ChallengeSessionController
    /// The tags searched: the exercise's own, fewer when they found nothing, or the user's edit.
    private(set) var tags: [String]
    private(set) var loader = BooruFeedLoader()
    private(set) var searching = true
    private(set) var place: ChatImageSource?
    @ObservationIgnored private var ticking: Task<Void, Never>?
    @ObservationIgnored private var search: Task<Void, Never>?
    @ObservationIgnored private var videoSearch: Task<Void, Never>?
    @ObservationIgnored private weak var booru: BooruStore?
    @ObservationIgnored private var source: (any BooruProviding)?
    /// §11.2: the reference videos of a video exercise, from the first page of video mode's search.
    private(set) var videos: [VideoItem] = []
    /// The search failed (the website could not be read), or video mode cannot be used now (nil source).
    private(set) var videoFailure: String?
    private(set) var videoUnavailable = false
    /// The video search is under way (the image search is `searching`).
    private(set) var searchingVideos = false
    @ObservationIgnored private(set) var videoSource: (any VideoProviding)?
    /// The task plays in Image Mode, with the timer over the app, instead of the chat's own picture panel.
    var resident = false

    /// No reference search: the pictures are Image Mode's own.
    func skipReferences() { searching = false }

    init(exercise: ChatExercise, threadID: UUID, messageID: UUID, toolID: UUID) throws {
        self.exercise = exercise; self.threadID = threadID; self.messageID = messageID; self.toolID = toolID
        tags = exercise.tags
        controller = try ChallengeSessionController(preset: exercise.mission(), title: exercise.title)
    }

    var isTime: Bool { exercise.kind == .time }
    /// The clock is stopped (time) — counts are never paused.
    var paused: Bool { isTime && controller.session.deadline == nil && controller.session.phase == .active }
    var goalReached: Bool { controller.session.phase == .ready }
    var count: Int { controller.session.count }
    func remaining(at date: Date) -> Int { controller.seconds(at: date) }

    /// Starts the clock and the tick that moves the session to "goal reached" (the same tick the roulette's controls run).
    func begin() {
        if isTime && controller.session.deadline == nil { controller.toggleTimer() }
        ticking = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let before = self.controller.session.phase
                self.controller.tick()
                if before == .active && self.controller.session.phase == .ready { Self.announceGoal() }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func end() { ticking?.cancel(); search?.cancel(); videoSearch?.cancel() }

    func togglePause() { controller.toggleTimer() }
    func adjust(_ amount: Int) {
        let before = controller.session.phase
        controller.adjust(amount)
        if before == .active && controller.session.phase == .ready { Self.announceGoal() }
    }

    func outcome(completed: Bool, now: Date = Date()) -> ChatExerciseOutcome {
        if isTime {
            return .init(completed: completed, seconds: completed ? exercise.goal.value - controller.seconds(at: now) : nil, goal: exercise.goal.value)
        }
        return .init(completed: completed, count: completed ? controller.session.count : nil, goal: exercise.goal.value)
    }

    private static func announceGoal() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        UIAccessibility.post(notification: .announcement, argument: L10n.text("chat.exercise.goalReached"))
    }

    // MARK: Reference images

    /// `videos` is video mode's reader when video mode can be used now; nil shows the quiet unavailable state.
    func prepare(chat: ChatStore, booru: BooruStore, source: any BooruProviding, videos: (any VideoProviding)?) {
        if exercise.hasVideos { prepareVideos(videos) }
        guard exercise.hasImages else { searching = false; return }
        self.booru = booru; self.source = source
        place = ChatImageSource(chat: chat, store: booru, source: source)
        refresh(fallback: true)
    }

    /// Searches again: after the image source or the tags changed.
    func refresh(fallback: Bool) {
        guard let place, let booru else { return }
        search?.cancel()
        searching = true
        let wanted = fallback ? exercise.tags : tags
        search = Task { [weak self] in
            let result = await place.tags(for: wanted, store: booru, fallback: fallback)
            guard let self, !Task.isCancelled else { return }
            self.tags = result.tags; self.loader = result.loader; self.searching = false
        }
    }

    func use(tags: [String]) {
        self.tags = Array(tags.filter(ChatTags.atomic).prefix(ChatTags.maximum))
        refresh(fallback: false)
    }

    func use(source kind: String, servers: [String], folder: String?, chat: ChatStore) {
        guard let booru, let source else { return }
        chat.setSource(kind: kind, servers: servers, folder: folder)
        controller.source(kind: kind, servers: servers, folder: folder)
        place = ChatImageSource(chat: chat, store: booru, source: source)
        refresh(fallback: true)
    }

    /// The first page of video mode's search for the query; no fallback (a search is one query, not tags to drop).
    private func prepareVideos(_ provider: (any VideoProviding)?) {
        videoSearch?.cancel()
        guard let provider else { videoUnavailable = true; searchingVideos = false; return }
        videoSource = provider
        searchingVideos = true; videoFailure = nil
        let query = exercise.videoQuery
        videoSearch = Task { [weak self] in
            let result: Result<[VideoItem], Error>
            do { result = .success(try await ChatVideoSupport.search(query, source: provider)) } catch { result = .failure(error) }
            guard let self, !Task.isCancelled else { return }
            switch result {
            case .success(let items): self.videos = items
            case .failure(let error): self.videoFailure = ChatVideoSupport.message(error)
            }
            self.searchingVideos = false
        }
    }

    func loadMore() async {
        guard let place, let booru, loader.hasMore, !loader.loading else { return }
        await loader.load(servers: place.servers, source: place.feed, query: tags.joined(separator: " "), reset: false,
                          onGoldRestricted: { booru.recordGoldRestrictions(serverID: $0, postIDs: $1) })
    }
}
