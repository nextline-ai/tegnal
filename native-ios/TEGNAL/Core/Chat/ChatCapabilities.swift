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

// MARK: - censor (§13)

/// `censor` (§13): changes Image Mode's censor on this device. Every field is always there; `same` (and, for the lists, an empty
/// list) leaves a setting as it is, so a small model only names what changes. The layer fields act on `layer`.
struct ChatCensor: Codable, Equatable, Sendable {
    var censor: String
    var layer: String
    var layerOn: String
    var mode: String
    var effect: String
    var area: String
    var strength: String
    var margin: String
    var words: String
    var partsOn: [String]
    var partsOff: [String]
    var move: String
    var reset: Bool

    enum CodingKeys: String, CodingKey {
        case censor, layer, mode, effect, area, strength, margin, words, move, reset
        case layerOn = "layer_on", partsOn = "parts_on", partsOff = "parts_off"
    }

    static let switches = ["on", "off", "same"]
    static let layers = ["eyes", "body", "exposed", "feet", "all"]
    static let modes = ["cover", "keep", "same"]
    static let effects = ["mosaic", "blur", "black", "band", "same"]
    static let areas = ["box", "circle", "whole", "same"]
    static let strengths = ["lower", "higher", "same"]
    static let margins = ["smaller", "larger", "same"]
    static let moves = ["top", "bottom", "same"]
    /// The words the tool uses for parts, and the Settings parts each one switches.
    static let parts: [(name: String, ids: [String])] = [
        ("eyes", ["eyes"]), ("nipples", ["nipples"]), ("vulva", ["vulva"]), ("penis", ["penis"]),
        ("bare_breasts", ["bareBreasts"]), ("side_breasts", ["bareSideBreast"]), ("bare_crotch", ["bareCrotch"]),
        ("bare_buttocks", ["bareButtocks"]), ("chest", ["chest"]), ("shoulders", ["shoulder"]), ("belly", ["belly"]),
        ("buttocks", ["buttocks"]), ("hips", ["hip"]), ("legs_apart", ["legsApart", "legsApartBare", "standingSplit", "standingSplitBare"]),
        ("jack_o_pose", ["jackO", "jackOBehind"]), ("head", ["head"]),
        ("animal_heads", ["catHead", "foxHead", "rabbitHead", "bearHead", "ponyHead", "horseHead", "dragonHead", "birdHead"]),
        ("wings", ["wings"]), ("animal_body", ["animalBody"]), ("feet", ["feet"]),
    ]
    static let maximumWords = CensorSettings.maximumText

    /// Nil unless every field is there with a value the server would send.
    init?(_ input: ChatJSON) {
        guard let value = input.decoded(ChatCensor.self),
              Self.switches.contains(value.censor), Self.layers.contains(value.layer), Self.switches.contains(value.layerOn),
              Self.modes.contains(value.mode), Self.effects.contains(value.effect), Self.areas.contains(value.area),
              Self.strengths.contains(value.strength), Self.margins.contains(value.margin), Self.moves.contains(value.move),
              value.words.count <= 200,
              (value.partsOn + value.partsOff).allSatisfy({ name in Self.parts.contains { $0.name == name } }) else { return nil }
        self = value
    }

    /// The published layer each tool word names.
    static func modelID(_ layer: String) -> String? {
        switch layer {
        case "eyes": "deepghs-eye-v1-n"
        case "body": "booru-yolo-aa22"
        case "exposed": "deepghs-censor-v1-n"
        case "feet": "foot-anime-v3"
        default: nil
        }
    }
    static func layerName(_ modelID: String) -> String {
        switch modelID {
        case "deepghs-eye-v1-n": "eyes"
        case "booru-yolo-aa22": "body"
        case "deepghs-censor-v1-n", "deepghs-censor-v1-s": "exposed"
        case "foot-anime-v3": "feet"
        default: modelID
        }
    }

    /// These settings with the change made. `canEnable`: a model is downloaded (without one, Censor stays off).
    func applied(to start: CensorSettings, canEnable: Bool) -> CensorSettings {
        var settings = start
        if reset { settings.layers = CensorSettings.defaultLayers }
        if censor == "on" { settings.enabled = canEnable } else if censor == "off" { settings.enabled = false }
        let targets = layer == "all" ? settings.layers.map(\.modelID) : Self.modelID(layer).map { [$0] } ?? []
        for id in targets {
            var one = settings.layer(id)
            if layerOn != "same" { one.enabled = layerOn == "on" }
            if mode != "same", let value = CensorMode(rawValue: mode) { one.mode = value }
            if effect != "same", let value = CensorEffect(rawValue: effect) { one.effect = value }
            if area != "same", let value = CensorShape(rawValue: area) {
                one.shape = value
                // Choosing an area means a shape of its own: the band would ignore it.
                if effect == "same" && one.effect == .band { one.effect = .black }
            }
            if strength == "higher" { one.strength = min(CensorSettings.strengthRange.upperBound, one.strength * 1.5) }
            if strength == "lower" { one.strength = max(CensorSettings.strengthRange.lowerBound, one.strength / 1.5) }
            if margin == "larger" { one.margin = min(CensorSettings.marginRange.upperBound, one.margin + 0.02) }
            if margin == "smaller" { one.margin = max(CensorSettings.marginRange.lowerBound, one.margin - 0.02) }
            if words != "same" { one.text = String(words.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(Self.maximumWords)) }
            if one.mode == .keep && one.shape == .whole { one.shape = .box }
            settings.update(one)
        }
        let on = Set(partsOn.flatMap { name in Self.parts.first { $0.name == name }?.ids ?? [] })
        let off = Set(partsOff.flatMap { name in Self.parts.first { $0.name == name }?.ids ?? [] }).subtracting(on)
        if !on.isEmpty || !off.isEmpty {
            for id in settings.layers.map(\.modelID) {
                var one = settings.layer(id)
                one.disabledParts.subtract(on)
                one.disabledParts.formUnion(off)
                settings.update(one)
            }
        }
        if move != "same", layer != "all", let id = Self.modelID(layer), let index = settings.layers.firstIndex(where: { $0.modelID == id }) {
            let moving = settings.layers.remove(at: index)
            if move == "top" { settings.layers.insert(moving, at: 0) } else { settings.layers.append(moving) }
        }
        return settings
    }

    /// The settings as the model reads them back in the tool's result: on or off, then each layer, top first.
    static func describe(_ settings: CensorSettings, layers modelIDs: [String], missingModels: Bool) -> String {
        var text = "Censor \(settings.enabled ? "on" : "off")."
        if missingModels { text += " Models not downloaded, so it cannot be on yet; the card offers the download." }
        let layers = settings.layers(for: modelIDs.isEmpty ? CensorSettings.defaultLayers.map(\.modelID) : modelIDs)
        text += " Layers, top first: " + layers.map { one in
            var parts = ["\(layerName(one.modelID)) \(one.enabled ? "on" : "off")", one.mode.rawValue, one.effect.rawValue]
            if one.effect != .band { parts.append(one.effectiveShape.rawValue) }
            if one.effect.hasStrength { parts.append("strength \(Int((one.strength * 100).rounded()))%") }
            parts.append("margin \(Int((one.margin * 100).rounded()))%")
            if !one.overlayText.isEmpty { parts.append("words \"\(one.overlayText)\"") }
            return parts.joined(separator: ", ")
        }.joined(separator: "; ") + "."
        let off = Self.parts.filter { part in part.ids.allSatisfy { id in layers.allSatisfy { $0.disabledParts.contains(id) } } }.map(\.name)
        if !off.isEmpty { text += " Parts off: " + off.joined(separator: ", ") + "." }
        return text
    }
}

/// What a `censor` tool did on this device, kept with the tool so its card can show it and undo it.
struct ChatCensorRecord: Codable, Equatable, Sendable {
    /// The settings before the change.
    var enabled: Bool
    var layers: [CensorLayer]
    /// Censor was asked to turn on but no model is downloaded: the card offers the download.
    var needsModels: Bool
    /// The person undid the change from the card.
    var undone = false

    var settings: CensorSettings {
        var settings = CensorSettings()
        settings.enabled = enabled; settings.layers = layers
        return settings
    }
}

/// Applies a `censor` tool to this device's settings (`CensorState`).
@MainActor
enum ChatCensorTool {
    /// The tool's result for the model and the record for its card; nil when the input does not read (the server checks it).
    static func apply(_ input: ChatJSON, state: CensorState = .shared, models: CensorModelStore = .shared) -> (result: String, record: ChatCensorRecord)? {
        guard let change = ChatCensor(input) else { return nil }
        let before = state.settings
        let canEnable = !models.installed.isEmpty
        state.settings = change.applied(to: before, canEnable: canEnable)
        let needsModels = change.censor == "on" && !canEnable
        let record = ChatCensorRecord(enabled: before.enabled, layers: before.layers, needsModels: needsModels)
        return (describe(state: state, models: models, missing: needsModels), record)
    }

    static func describe(state: CensorState = .shared, models: CensorModelStore = .shared, missing: Bool) -> String {
        ChatCensor.describe(state.settings, layers: models.models.map(\.id), missingModels: missing)
    }

    /// The card's Undo: the settings before, and a result that tells the model so.
    static func undo(_ record: ChatCensorRecord, state: CensorState = .shared, models: CensorModelStore = .shared) -> String {
        state.settings = record.settings
        return "The person undid this change. " + describe(state: state, models: models, missing: false)
    }
}
