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
    /// What the person can answer after Done, and after Skip: the card's own (`supports` `replies`). Nil or too few: the app's.
    var doneReplies: [String]?
    var skipReplies: [String]?

    enum CodingKeys: String, CodingKey {
        case title, instruction, tags, goal, media, query
        case doneReplies = "done_replies", skipReplies = "skip_replies"
    }

    init(title: String, instruction: String, tags: [String], goal: Goal, media: String? = nil, query: String? = nil,
         doneReplies: [String]? = nil, skipReplies: [String]? = nil) {
        self.title = title; self.instruction = instruction; self.tags = tags; self.goal = goal; self.media = media; self.query = query
        self.doneReplies = doneReplies; self.skipReplies = skipReplies
    }

    /// The longest reply the server lets a card carry.
    static let maximumReply = 40

    /// The answers offered after Done (`completed`) or Skip: the card's own three or four, else the app's three.
    func replies(completed: Bool) -> [String] {
        let own = ((completed ? doneReplies : skipReplies) ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.count <= Self.maximumReply }
        var seen = Set<String>()
        let unique = own.filter { seen.insert($0).inserted }
        return unique.count >= 3 ? Array(unique.prefix(4)) : ChatExerciseText.replies(completed: completed)
    }

    /// Nil unless the input has the shape and limits §4 and §11 give (the server checks the same before sending it). Any atomic
    /// tag reads (§11.3); a video exercise needs a query.
    init?(_ input: ChatJSON) {
        guard let value = input.decoded(ChatExercise.self), !value.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              value.tags.count <= ChatTags.maximum, value.tags.allSatisfy(ChatTags.atomic) else { return nil }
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
        guard let value = input.decoded(ChatImages.self), (1...ChatTags.maximum).contains(value.tags.count), value.tags.allSatisfy(ChatTags.atomic) else { return nil }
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

    /// How many tags a search keeps. The first are the ones a short search falls back to.
    static let maximum = 5

    /// A window's part tags, then the tags an answer added. When the answer names none of the part tags, the first part
    /// tag is put in front so the kept part is in the picture. Extras stay, and the list stops at `maximum`.
    static func withPart(_ part: [String], extras: [String]) -> [String] {
        let part = part.filter(atomic), extras = extras.filter(atomic)
        var result: [String] = []
        if let first = part.first, part.allSatisfy({ !extras.contains($0) }) { result.append(first) }
        for tag in extras where !result.contains(tag) { result.append(tag) }
        return Array(result.prefix(maximum))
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
    /// The app's own answers after Done or Skip, for a card that brought none.
    static func replies(completed: Bool) -> [String] {
        (1...3).map { L10n.text("chat.finish.\(completed ? "done" : "skip").\($0)") }
    }

    /// What the app tells the coach when the user talked on before the exercise ended.
    static func note(_ outcome: ChatExerciseOutcome, kind: ChallengeGoalRule.Mode) -> String {
        guard outcome.completed else { return L10n.text("chat.result.skipped") }
        let detail = outcome.seconds.map(duration) ?? outcome.count.map { L10n.text("chat.count.of", String($0), String(outcome.goal)) } ?? ""
        return detail.isEmpty ? L10n.text("chat.result.completed") : L10n.text("chat.result.completedWith", detail)
    }
}

// MARK: - censor (§13)

/// `censor` (§13): changes the censor on this device. Every field is always there; `same` (and, for the lists, an empty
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

    /// The tool word for a layer: its kind, or its blocks in the tool's part words.
    static func layerName(_ layer: CensorLayer) -> String {
        if let kind = layer.kind { return kind }
        let names = layer.blocks.compactMap { id in parts.first { $0.ids.contains(id) }?.name }
        var seen = Set<String>()
        let unique = names.filter { seen.insert($0).inserted }
        return unique.isEmpty ? "layer" : unique.joined(separator: "+")
    }

    /// The recipe the chosen preset or Advanced started from, for `reset`: a preset's own layers, the standard ones for Advanced.
    static func original(_ settings: CensorSettings) -> CensorRecipe {
        CensorPreset.named(settings.selection)?.recipe ?? CensorPreset.cover
    }
    /// The full cover, used when a window has no layer of the kind a change names.
    static let standard = CensorPreset.cover

    /// These settings with the change made to the recipe in use. `canEnable`: a model is downloaded (without one, Censor stays off).
    func applied(to start: CensorSettings, canEnable: Bool) -> CensorSettings {
        var settings = start
        var layers = settings.layers
        let original = Self.original(settings)
        if reset {
            if layer == "all" { layers = original.layers }
            else if let fresh = (original.layers + Self.standard.layers).first(where: { $0.kind == layer }) {
                if let index = layers.firstIndex(where: { $0.kind == layer }) { layers[index] = fresh } else { layers.append(fresh) }
            }
        }
        if censor == "on" { settings.enabled = canEnable } else if censor == "off" { settings.enabled = false }
        let changesLayer = layerOn == "on" || [mode, effect, area, strength, margin, words].contains { $0 != "same" }
        // A layer the recipe lacks comes from the standard preset when asked to change it.
        if layer != "all", changesLayer, !layers.contains(where: { $0.kind == layer }), let fresh = Self.standard.layers.first(where: { $0.kind == layer }) {
            let rank = Self.standard.layers.firstIndex { $0.kind == layer } ?? 0
            let index = layers.firstIndex { other in (Self.standard.layers.firstIndex { $0.kind == other.kind } ?? .max) > rank } ?? layers.count
            layers.insert(fresh.copy(), at: index)
        }
        for index in layers.indices where layer == "all" || layers[index].kind == layer {
            var one = layers[index]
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
            layers[index] = one
        }
        let on = partsOn.flatMap { name in Self.parts.first { $0.name == name }?.ids ?? [] }
        let off = Set(partsOff.flatMap { name in Self.parts.first { $0.name == name }?.ids ?? [] }).subtracting(on)
        // Off: no layer covers the part. On: back in the layer that has it in the standard preset (its kind), or the first covering layer.
        for index in layers.indices { layers[index].blocks.removeAll { off.contains($0) } }
        for id in on where !layers.contains(where: { $0.enabled && $0.blocks.contains(id) }) {
            let kind = Self.standard.layers.first { $0.blocks.contains(id) }?.kind
            if let index = layers.firstIndex(where: { $0.kind == kind && kind != nil }) ?? layers.firstIndex(where: { $0.enabled && $0.mode == .cover }) {
                layers[index].blocks.append(id); layers[index].enabled = true
            } else if var fresh = Self.standard.layers.first(where: { $0.kind == kind })?.copy() {
                fresh.blocks = [id]; layers.append(fresh)
            }
        }
        if move != "same", layer != "all", let index = layers.firstIndex(where: { $0.kind == layer }) {
            let moving = layers.remove(at: index)
            if move == "top" { layers.insert(moving, at: 0) } else { layers.append(moving) }
        }
        settings.layers = layers
        return settings
    }

    /// The settings as the model reads them back in the tool's result: on or off, the preset, then each layer, top first.
    static func describe(_ settings: CensorSettings, missingModels: Bool) -> String {
        var text = "Censor \(settings.enabled ? "on" : "off"). Preset \(settings.selection)\(settings.isEdited(settings.selection) ? " (changed)" : "")."
        if missingModels { text += " Models not downloaded, so it cannot be on yet; the card offers the download." }
        let layers = settings.layers
        text += " Layers, top first: " + layers.map { one in
            var parts = ["\(layerName(one)) \(one.enabled ? "on" : "off")", one.mode.rawValue, one.effect.rawValue]
            if one.effect != .band { parts.append(one.effectiveShape.rawValue) }
            if one.effect.hasStrength { parts.append("strength \(Int((one.strength * 100).rounded()))%") }
            parts.append("margin \(Int((one.margin * 100).rounded()))%")
            if !one.overlayText.isEmpty { parts.append("words \"\(one.overlayText)\"") }
            return parts.joined(separator: ", ")
        }.joined(separator: "; ") + "."
        let used = Set(layers.filter(\.enabled).flatMap(\.blocks))
        let off = Self.parts.filter { part in part.ids.allSatisfy { !used.contains($0) } }.map(\.name)
        if !off.isEmpty { text += " Parts in no layer: " + off.joined(separator: ", ") + "." }
        return text
    }
}

/// `censor_preset` (§13.2): picks one of the windows and changes it broadly. Every field is always there; `same` leaves a setting
/// as it is. Effect, strength, margin and words act on every layer of the window in use.
struct ChatCensorPreset: Codable, Equatable, Sendable {
    var preset: String
    var effect: String
    var strength: String
    var margin: String
    var words: String

    static let presets = CensorPreset.all.map(\.id) + Array(CensorPreset.renamed.keys) + [CensorPreset.customID, "off", "same"]
    static let effects = ["mosaic", "blur", "black", "same"]
    static let strengths = ["lower", "higher", "same"]
    static let margins = ["smaller", "larger", "same"]

    init?(_ input: ChatJSON) {
        guard let value = input.decoded(ChatCensorPreset.self), Self.presets.contains(value.preset), Self.effects.contains(value.effect),
              Self.strengths.contains(value.strength), Self.margins.contains(value.margin), value.words.count <= 200 else { return nil }
        self = value
    }

    func applied(to start: CensorSettings, canEnable: Bool) -> CensorSettings {
        var settings = start
        switch preset {
        case "off": settings.enabled = false
        case "same": break
        default: settings.selection = CensorPreset.renamed[preset] ?? preset; settings.enabled = canEnable
        }
        var layers = settings.layers
        // Words go on the eye band when the window has one, else over everything it covers.
        let banded = layers.contains { $0.effect == .band }
        for index in layers.indices {
            // A switch of effect starts that effect at its own strength; higher or lower then moves from there.
            if effect != "same", layers[index].effect != .band, let value = CensorEffect(rawValue: effect), value != layers[index].effect {
                layers[index].effect = value
                layers[index].strength = value.defaultStrength
            }
            if strength == "higher" { layers[index].strength = min(CensorSettings.strengthRange.upperBound, layers[index].strength * 1.5) }
            if strength == "lower" { layers[index].strength = max(CensorSettings.strengthRange.lowerBound, layers[index].strength / 1.5) }
            // The margin is the room around the kept part; what a window covers on top keeps its own.
            if margin == "larger", layers[index].mode == .keep { layers[index].margin = min(CensorSettings.marginRange.upperBound, layers[index].margin + 0.02) }
            if margin == "smaller", layers[index].mode == .keep { layers[index].margin = max(CensorSettings.marginRange.lowerBound, layers[index].margin - 0.02) }
            if words != "same", !banded || layers[index].effect == .band { layers[index].text = String(words.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(CensorSettings.maximumText)) }
        }
        settings.layers = layers
        return settings
    }

    /// One line saying how the censor is set now, sent with every request to a bot with a censor tool and returned by this tool.
    /// The hold is named just after the preset, so it stays if the line is cut at 300 characters.
    static func state(_ settings: CensorSettings, missingModels: Bool, locked: Bool = false, broken: Bool = false) -> String {
        var text = "Image censor \(settings.enabled ? "on" : "off"), preset \(settings.selection)\(settings.isEdited(settings.selection) ? " (changed)" : "")"
        if locked { text += ", locked" }
        else if broken { text += ", the person unlocked it" }
        if let tags = CensorPreset.named(settings.selection)?.tags, !tags.isEmpty {
            text += ", part tags " + tags.joined(separator: ", ")
        }
        let used = settings.layers.filter { $0.enabled && !$0.blocks.isEmpty }
        var effects: [String] = []
        for layer in used where !effects.contains(layer.effect.rawValue) { effects.append(layer.effect.rawValue) }
        if !effects.isEmpty { text += ", effects " + effects.joined(separator: "/") }
        if let window = used.first(where: { $0.mode == .keep }) {
            text += ", strength \(Int((window.strength * 100).rounded()))%, margin \(Int((window.margin * 100).rounded()))%"
        }
        let words = Set(used.map(\.overlayText).filter { !$0.isEmpty })
        if let first = words.sorted().first { text += ", words \"\(first)\"" }
        text += "."
        if missingModels { text += " Models not downloaded, so it cannot be on yet; the card offers the download." }
        return text
    }
}

/// What a censor tool did on this device, kept with the tool so its card can show it and undo it.
struct ChatCensorRecord: Codable, Equatable, Sendable {
    /// The settings before the change; nil in records an older build kept, which have no Undo.
    var before: CensorSettings?
    /// Censor was asked to turn on but no model is downloaded: the card offers the download.
    var needsModels: Bool
    /// The person undid the change from the card.
    var undone = false

    init(before: CensorSettings?, needsModels: Bool, undone: Bool = false) {
        self.before = before; self.needsModels = needsModels; self.undone = undone
    }
    enum CodingKeys: String, CodingKey { case before, needsModels, undone }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        before = try? values.decode(CensorSettings.self, forKey: .before)
        needsModels = (try? values.decode(Bool.self, forKey: .needsModels)) ?? false
        undone = (try? values.decode(Bool.self, forKey: .undone)) ?? false
    }
}

/// `censor_lock`: the character holds the censor, or gives it back. `same` leaves the hold as it is. The person cannot
/// change a held censor; the character's other censor tools still can.
struct ChatCensorLock: Codable, Equatable, Sendable {
    var lock: String
    static let values = ["on", "off", "same"]

    init?(_ input: ChatJSON) {
        guard let value = input.decoded(ChatCensorLock.self), Self.values.contains(value.lock) else { return nil }
        self = value
    }
}

/// Applies a censor tool to this device's settings (`CensorState`).
@MainActor
enum ChatCensorTool {
    /// The tool's result for the model and the record for its card; nil when the input does not read (the server checks it).
    static func apply(_ tool: String, _ input: ChatJSON, state: CensorState = .shared, models: CensorModelStore = .shared) -> (result: String, record: ChatCensorRecord)? {
        if tool == ChatCapability.censorLock.rawValue {
            guard let change = ChatCensorLock(input) else { return nil }
            switch change.lock {
            case "on": state.hold()
            case "off": state.release()
            default: break
            }
            return (stateLine(state), ChatCensorRecord(before: nil, needsModels: false))
        }
        let before = state.settings
        let canEnable = !models.installed.isEmpty
        let after: CensorSettings, asksOn: Bool, preset: Bool
        if tool == ChatCapability.censorPreset.rawValue {
            guard let change = ChatCensorPreset(input) else { return nil }
            after = change.applied(to: before, canEnable: canEnable); asksOn = !["off", "same"].contains(change.preset); preset = true
        } else {
            guard let change = ChatCensor(input) else { return nil }
            after = change.applied(to: before, canEnable: canEnable); asksOn = change.censor == "on"; preset = false
        }
        state.replace(after)
        let needsModels = asksOn && !canEnable
        let result = preset ? stateLine(state, missingModels: needsModels) : ChatCensor.describe(after, missingModels: needsModels)
        return (result, ChatCensorRecord(before: before, needsModels: needsModels))
    }

    /// A character's task starts: she takes the censor, and turns it on when a model is here. A window she chose while the
    /// censor was off (or one only kept as the selection) covers nothing until then.
    static func hold(state: CensorState = .shared, canEnable: Bool) {
        if canEnable, !state.settings.enabled {
            var settings = state.settings
            settings.enabled = true
            state.replace(settings)
        }
        state.hold()
    }

    /// The line sent with requests (§13.3).
    static func state(_ state: CensorState = .shared, models: CensorModelStore = .shared) -> String {
        stateLine(state)
    }

    /// The card's Undo: the settings before, and a result that tells the model so. A held censor stays as it is.
    static func undo(_ record: ChatCensorRecord, state: CensorState = .shared) -> String {
        if state.locked {
            return "The censor is locked, so this was not undone. " + stateLine(state)
        }
        if let before = record.before { state.replace(before) }
        return "The person undid this change. " + stateLine(state)
    }

    private static func stateLine(_ state: CensorState, missingModels: Bool = false) -> String {
        ChatCensorPreset.state(state.settings, missingModels: missingModels, locked: state.locked, broken: state.broken)
    }
}
