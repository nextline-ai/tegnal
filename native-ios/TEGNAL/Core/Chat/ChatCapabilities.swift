import Foundation

// The tools a bot can call (`docs/features/chatbots.md` §4), read from their input. A tool whose input does not read is
// shown as nothing, like one this app does not know; it stays in the history either way.

/// `exercise`: one drawing exercise, played with Challenge Roulette's timer and counter. Its own references (§11.2, revised):
/// reference images found by `tags` and/or reference videos found by `query` in video mode — either, both or neither, with no
/// other capability needed.
struct ChatExercise: Codable, Equatable, Sendable {
    struct Goal: Codable, Equatable, Sendable {
        var kind: String
        var value: Int
    }
    var title: String
    var instruction: String
    var tags: [String]
    var goal: Goal
    /// Read from the first §11 builds' stored exercises only: `image` or `video` (then `query` is its references).
    var media: String?
    /// The video search for reference videos; nil or empty: none.
    var query: String?

    init(title: String, instruction: String, tags: [String], goal: Goal, media: String? = nil, query: String? = nil) {
        self.title = title; self.instruction = instruction; self.tags = tags; self.goal = goal; self.media = media; self.query = query
    }

    /// Nil unless the input has the shape and limits §4 and §11 give (the server checks the same before sending it). Any atomic
    /// tag reads (§11.3); a video exercise needs a query.
    init?(_ input: ChatJSON) {
        guard let value = input.decoded(ChatExercise.self), !value.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              value.tags.count <= 3, value.tags.allSatisfy(ChatTags.atomic) else { return nil }
        switch value.goal.kind {
        case "time": guard (10...3600).contains(value.goal.value) else { return nil }
        case "count": guard (1...100).contains(value.goal.value) else { return nil }
        default: return nil
        }
        switch value.media {
        case nil, "image": break
        case "video": guard ChatVideos.validQuery(value.query) else { return nil }
        default: return nil
        }
        guard value.videoQuery.count <= ChatVideos.maximumQuery else { return nil }
        self = value
    }

    var videoQuery: String { query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
    /// Reference videos come with it (a query).
    var hasVideos: Bool { !videoQuery.isEmpty }
    /// Reference images come with it: tags, or neither tags nor a query (as before §11, the feed without tags).
    var hasImages: Bool { !tags.isEmpty || !hasVideos }

    var kind: ChallengeGoalRule.Mode { goal.kind == "count" ? .count : .time }
    var goalText: String { ChallengeMission.goalText(kind: kind, value: goal.value) }

    /// The roulette's mission for this exercise, searching `tags` (the exercise's own, or fewer after `ChatTags.attempts`).
    func mission(tags: [String]? = nil) -> ChallengeMission {
        let text = instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? title : instruction
        return ChallengeMission(selections: [ChallengeOption(text: title, tags: tags ?? self.tags)], kind: kind, goal: goal.value, text: text)
    }
}

/// `images`: a few pictures for the tags, inside the conversation.
struct ChatImages: Codable, Equatable, Sendable {
    var tags: [String]
    var caption: String

    init?(_ input: ChatJSON) {
        guard let value = input.decoded(ChatImages.self), (1...3).contains(value.tags.count), value.tags.allSatisfy(ChatTags.atomic) else { return nil }
        self = value
    }
}

/// `videos` (§11.2): a few videos for a search, inside the conversation, from video mode.
struct ChatVideos: Codable, Equatable, Sendable {
    var query: String
    var caption: String

    init(query: String, caption: String) { self.query = query; self.caption = caption }

    init?(_ input: ChatJSON) {
        guard let value = input.decoded(ChatVideos.self), Self.validQuery(value.query) else { return nil }
        self = value
    }

    static let maximumQuery = 80
    /// A search the server would send: 1–80 characters once trimmed.
    static func validQuery(_ query: String?) -> Bool {
        guard let query = query?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return !query.isEmpty && query.count <= maximumQuery
    }
}

/// `choices`: replies offered as buttons under the answer.
struct ChatChoices: Codable, Equatable, Sendable {
    var options: [String]

    init?(_ input: ChatJSON) {
        guard let value = input.decoded(ChatChoices.self), (2...4).contains(value.options.count),
              value.options.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.count <= 80 }) else { return nil }
        self = value
    }
}

enum ChatTags {
    /// The challenge's rule: no spaces, `:`, braces, or `-`/`~` in front, so a tag never changes the user's own filters. Since
    /// §11.3 this is the only rule: a tag need not be in the bot's list (an artist's name, say).
    static func atomic(_ tag: String) -> Bool {
        !tag.isEmpty && tag.count <= 64 && !tag.contains(where: { $0.isWhitespace || $0 == ":" || $0 == "{" || $0 == "}" })
            && !tag.hasPrefix("-") && !tag.hasPrefix("~")
    }

    /// The searches to try in order when one finds nothing (§4): all tags, then one fewer from the end each time, down to none.
    static func attempts(_ tags: [String]) -> [[String]] {
        (0...tags.count).reversed().map { Array(tags.prefix($0)) }
    }

    /// The first attempt `finds` says has images. A search that fails (nil) is passed over like an empty one: a server that
    /// allows only two tags to a guest answers three with an error. When none has images, the full list, so the feed
    /// shows its own empty state or error.
    static func firstWithResults(_ tags: [String], finds: ([String]) async -> Bool?) async -> [String] {
        for attempt in attempts(tags) {
            if await finds(attempt) == true { return attempt }
        }
        return tags
    }
}

/// How exercise goals and results read in the chat (never the roulette's wording): "5분", "1분 30초", "30초", "3장".
enum ChatExerciseText {
    static func duration(_ seconds: Int) -> String {
        let seconds = max(0, seconds)
        let minutes = seconds / 60, rest = seconds % 60
        if minutes == 0 { return L10n.text("chat.duration.seconds", String(rest)) }
        if rest == 0 { return L10n.text("chat.duration.minutes", String(minutes)) }
        return L10n.text("chat.duration.minutesSeconds", String(minutes), String(rest))
    }
    static func count(_ value: Int) -> String { L10n.text("chat.count", String(value)) }
    static func goal(_ exercise: ChatExercise) -> String {
        exercise.kind == .time ? duration(exercise.goal.value) : count(exercise.goal.value)
    }
    /// The clock face: "4:05", or "1:02:03" past an hour.
    static func clock(_ seconds: Int) -> String {
        let seconds = max(0, seconds)
        let h = seconds / 3600, m = seconds / 60 % 60, s = seconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
    /// The finished card's line: "완료 · 4분 12초", "완료 · 3/5장", "건너뜀".
    static func summary(_ outcome: ChatExerciseOutcome) -> String {
        guard outcome.completed else { return L10n.text("chat.exercise.skippedShort") }
        if let seconds = outcome.seconds { return L10n.text("chat.exercise.doneWith", duration(seconds)) }
        if let count = outcome.count {
            return L10n.text("chat.exercise.doneWith", count == outcome.goal ? self.count(count) : L10n.text("chat.count.of", String(count), String(outcome.goal)))
        }
        return L10n.text("chat.exercise.doneShort")
    }
    /// What the app tells the coach when the user talked on before the exercise ended.
    static func note(_ outcome: ChatExerciseOutcome, kind: ChallengeGoalRule.Mode) -> String {
        guard outcome.completed else { return L10n.text("chat.result.skipped") }
        let detail = outcome.seconds.map(duration) ?? outcome.count.map { L10n.text("chat.count.of", String($0), String(outcome.goal)) } ?? ""
        return detail.isEmpty ? L10n.text("chat.result.completed") : L10n.text("chat.result.completedWith", detail)
    }
}
