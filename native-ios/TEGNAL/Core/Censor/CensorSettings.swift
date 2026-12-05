import Foundation

/// How a found part is covered.
enum CensorEffect: String, CaseIterable, Identifiable, Codable, Sendable {
    case mosaic, blur, black
    /// One long black bar over finds that sit side by side, such as a pair of eyes, turned along them. Its own area.
    case band
    var id: String { rawValue }
    var title: String {
        switch self {
        case .mosaic: L10n.text("Mosaic")
        case .blur: L10n.text("Blur")
        case .black: L10n.text("censor.effect.black")
        case .band: L10n.text("censor.effect.band")
        }
    }
    /// Mosaic and blur have a strength; black and the band do not.
    var hasStrength: Bool { self == .mosaic || self == .blur }
    /// Where a window starts, and where a character's switch to this effect starts: a 3% mosaic, a 2% blur.
    var defaultStrength: Double { self == .blur ? 0.02 : 0.03 }
}

/// The area covered around each find.
enum CensorShape: String, CaseIterable, Identifiable, Codable, Sendable {
    /// The part's outline, where the model gives one; its box otherwise.
    case outline
    /// The whole box around the part.
    case box
    /// The oval that fills the box around the part.
    case circle
    /// The whole image, as soon as anything is found. Covering only.
    case whole
    var id: String { rawValue }
    var title: String {
        switch self {
        case .outline: L10n.text("Part Outline")
        case .box: L10n.text("Box")
        case .circle: L10n.text("Circle")
        case .whole: L10n.text("Whole Image")
        }
    }
}

/// What a layer does with its finds.
enum CensorMode: String, CaseIterable, Identifiable, Codable, Sendable {
    /// The found parts are covered.
    case cover
    /// The found parts stay visible and everything else is covered; with no find, all of it.
    case keep
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cover: L10n.text("censor.mode.cover")
        case .keep: L10n.text("censor.mode.keep")
        }
    }
}

/// Groups the part list in Settings.
enum CensorPartCategory: String, CaseIterable, Identifiable, Sendable {
    case explicit, body, pose, head, act, other
    var id: String { rawValue }
    var title: String {
        switch self {
        case .explicit: L10n.text("Exposed Parts")
        case .body: L10n.text("Body Areas")
        case .pose: L10n.text("Poses")
        case .head: L10n.text("Heads and Faces")
        case .act: L10n.text("Acts")
        case .other: L10n.text("Other")
        }
    }
}

/// One part a person can turn off. Each is one class of one or more models; classes that certainly
/// mean the same thing in different models (nipple, nipples, nipple_f) share a part.
struct CensorPart: Identifiable, Hashable, Sendable {
    let id: String
    let classNames: [String]
    let category: CensorPartCategory
    /// English text; also the localization key.
    let titleKey: String
    /// The model's author never described this class; the name is our reading of what it finds.
    var estimated = false

    var title: String {
        let name = L10n.text(titleKey)
        return estimated ? L10n.text("%@ (estimated, %@)", name, classNames.joined(separator: ", ")) : name
    }

    /// Every class of every model TEGNAL offers or has offered.
    static let catalog: [CensorPart] = [
        // Exposed parts
        .init(id: "nipples", classNames: ["nipples", "nipple", "nipple_f"], category: .explicit, titleKey: "Nipples"),
        .init(id: "vulva", classNames: ["pussy", "vagina"], category: .explicit, titleKey: "Vulva"),
        .init(id: "penis", classNames: ["penis"], category: .explicit, titleKey: "Penis"),
        .init(id: "testicles", classNames: ["testicles"], category: .explicit, titleKey: "Testicles"),
        .init(id: "anus", classNames: ["anus"], category: .explicit, titleKey: "Anus"),
        .init(id: "pubicHair", classNames: ["pubic hair"], category: .explicit, titleKey: "Pubic Hair"),
        .init(id: "xray", classNames: ["x-ray"], category: .explicit, titleKey: "X-ray View"),
        .init(id: "crossSection", classNames: ["cross-section"], category: .explicit, titleKey: "Cross-section View"),
        .init(id: "bareBreasts", classNames: ["boob"], category: .explicit, titleKey: "Bare Breasts"),
        .init(id: "bareSideBreast", classNames: ["sideb"], category: .explicit, titleKey: "Bare Breast from the Side"),
        .init(id: "bareCrotch", classNames: ["nopan"], category: .explicit, titleKey: "Bare Crotch"),
        .init(id: "bareButtocks", classNames: ["ass"], category: .explicit, titleKey: "Bare Buttocks"),
        // Body areas, mostly clothed
        .init(id: "chest", classNames: ["bust"], category: .body, titleKey: "Chest"),
        .init(id: "shoulder", classNames: ["shld"], category: .body, titleKey: "Shoulder and Side"),
        .init(id: "belly", classNames: ["belly"], category: .body, titleKey: "Belly to Hips"),
        .init(id: "buttocks", classNames: ["butt"], category: .body, titleKey: "Buttocks"),
        .init(id: "hip", classNames: ["hip"], category: .body, titleKey: "Hip from the Side"),
        .init(id: "feet", classNames: ["foot"], category: .body, titleKey: "Feet"),
        // Poses
        .init(id: "legsApart", classNames: ["split"], category: .pose, titleKey: "Legs Apart"),
        .init(id: "legsApartBare", classNames: ["sprd"], category: .pose, titleKey: "Legs Apart, Exposed"),
        .init(id: "standingSplit", classNames: ["vsplt"], category: .pose, titleKey: "Standing Split"),
        .init(id: "standingSplitBare", classNames: ["vsprd"], category: .pose, titleKey: "Standing Split, Exposed"),
        .init(id: "jackO", classNames: ["jacko"], category: .pose, titleKey: "Jack-o' Pose"),
        .init(id: "jackOBehind", classNames: ["jackx"], category: .pose, titleKey: "Jack-o' Pose from Behind"),
        // Heads and faces
        .init(id: "eyes", classNames: ["eye"], category: .head, titleKey: "Eyes"),
        .init(id: "head", classNames: ["head"], category: .head, titleKey: "Head"),
        .init(id: "femaleFace", classNames: ["female face"], category: .head, titleKey: "Female Face"),
        .init(id: "maleFace", classNames: ["male face"], category: .head, titleKey: "Male Face"),
        .init(id: "catHead", classNames: ["hcat"], category: .head, titleKey: "Cat Head"),
        .init(id: "foxHead", classNames: ["hfox"], category: .head, titleKey: "Fox or Dog Head"),
        .init(id: "rabbitHead", classNames: ["hrabb"], category: .head, titleKey: "Rabbit Head"),
        .init(id: "bearHead", classNames: ["hbear"], category: .head, titleKey: "Bear Head"),
        .init(id: "ponyHead", classNames: ["hpony"], category: .head, titleKey: "Pony Head"),
        .init(id: "horseHead", classNames: ["hhorse"], category: .head, titleKey: "Horse Head"),
        .init(id: "dragonHead", classNames: ["hdrago"], category: .head, titleKey: "Dragon Head"),
        .init(id: "birdHead", classNames: ["hbird"], category: .head, titleKey: "Bird Head"),
        // Acts: the booru_yolo author left these classes undocumented.
        .init(id: "actPenis", classNames: ["pns"], category: .act, titleKey: "Penis", estimated: true),
        .init(id: "actSpread", classNames: ["spr"], category: .act, titleKey: "Spread Genitals", estimated: true),
        .init(id: "actPenetration", classNames: ["ptr"], category: .act, titleKey: "Penetration", estimated: true),
        .init(id: "actFingering", classNames: ["fng"], category: .act, titleKey: "Fingering", estimated: true),
        .init(id: "actCunnilingus", classNames: ["cun"], category: .act, titleKey: "Cunnilingus", estimated: true),
        .init(id: "actPaizuri", classNames: ["pzu"], category: .act, titleKey: "Paizuri", estimated: true),
        .init(id: "actHandjob", classNames: ["hjb"], category: .act, titleKey: "Handjob", estimated: true),
        .init(id: "actOral", classNames: ["orl"], category: .act, titleKey: "Oral", estimated: true),
        .init(id: "actUnknown", classNames: ["trb"], category: .act, titleKey: "Unknown", estimated: true),
        // Other
        .init(id: "wings", classNames: ["wing"], category: .other, titleKey: "Wings"),
        .init(id: "animalBody", classNames: ["feral"], category: .other, titleKey: "Animal Body"),
    ]

    /// The catalog parts some of these models find, in catalog order.
    static func parts(for classNames: Set<String>) -> [CensorPart] {
        catalog.filter { !Set($0.classNames).isDisjoint(with: classNames) }
    }

    static func named(_ id: String) -> CensorPart? { catalog.first { $0.id == id } }

    /// The classes of the published models, so presets and blocks are known before the model list loads.
    static let publishedClasses: [String: [String]] = [
        "deepghs-eye-v1-n": ["eye"],
        "booru-yolo-aa22": ["head", "bust", "boob", "shld", "sideb", "belly", "nopan", "butt", "ass", "split", "sprd", "vsplt", "vsprd",
                            "hip", "wing", "feral", "hdrago", "hpony", "hfox", "hrabb", "hcat", "hbear", "jacko", "jackx", "hhorse", "hbird"],
        "deepghs-censor-v1-n": ["nipple_f", "penis", "pussy"],
        "foot-anime-v3": ["foot"],
    ]

    /// The models (by id) that find this part, among these listings or, before they load, the published ones.
    func models(in classes: [String: [String]]) -> [String] {
        classes.filter { !Set($0.value).isDisjoint(with: classNames) }.keys.sorted()
    }
}

/// One step of covering, like one action in a shortcut: the blocks (parts) it acts on and how it covers them.
/// A layer is not tied to a model: every installed model that finds one of its blocks looks for it. Layers are
/// drawn from the bottom up, so a higher layer's effect lies over a lower one's.
struct CensorLayer: Codable, Equatable, Identifiable, Sendable {
    var id: String
    /// What a built-in layer is for (`eyes`, `body`, `exposed`, `feet`), so the chatbots' tool can name it; nil for layers a person made.
    var kind: String?
    /// A person's own name for the layer; empty names it after its blocks.
    var title = ""
    /// `CensorPart` ids, in the order they were added.
    var blocks: [String]
    var enabled = true
    var mode = CensorMode.cover
    var effect = CensorEffect.mosaic
    var shape = CensorShape.box
    /// Mosaic block or blur radius, as a share of the image's longer side.
    var strength = CensorSettings.defaultStrength
    /// How far each find reaches past the part, as a share of the image's longer side. In Keep mode
    /// it widens what stays visible.
    var margin = CensorSettings.defaultMargin
    /// Words repeated in rows over the covered area (along each bar with the band); empty for none.
    var text = ""
    /// The words' height, as a share of the image's longer side. The band fits them to its bar instead.
    var textSize = CensorSettings.defaultTextSize

    init(id: String = UUID().uuidString, kind: String? = nil, blocks: [String], effect: CensorEffect = .mosaic, shape: CensorShape = .box,
         mode: CensorMode = .cover, margin: Double = CensorSettings.defaultMargin, strength: Double = CensorSettings.defaultStrength) {
        self.id = id; self.kind = kind; self.blocks = blocks; self.effect = effect; self.shape = shape; self.mode = mode
        self.margin = margin; self.strength = strength
    }

    /// Every model class this layer's blocks find.
    var classNames: Set<String> { Set(blocks.compactMap(CensorPart.named).flatMap(\.classNames)) }
    /// Whole Image has no meaning when keeping parts; such a layer keeps boxes. The band draws its own bars.
    var effectiveShape: CensorShape { mode == .keep && shape == .whole ? .box : shape }
    /// The repeated words, trimmed and kept to one line.
    var overlayText: String {
        String(text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces).prefix(CensorSettings.maximumText))
    }
    /// The person's name, or the first blocks' names.
    var displayTitle: String {
        let own = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !own.isEmpty { return own }
        if let kind, CensorLayer.kinds.contains(kind) { return L10n.text("censor.layer." + kind) }
        let names = blocks.compactMap(CensorPart.named).map(\.title)
        guard let first = names.first else { return L10n.text("censor.layer.empty") }
        return names.count == 1 ? first : L10n.text("censor.layer.titleMore", first, String(names.count - 1))
    }
    static let kinds = ["eyes", "body", "exposed", "feet"]

    // Missing keys keep their defaults, so layers saved by an older build still read.
    enum CodingKeys: String, CodingKey { case id, kind, title, blocks, enabled, mode, effect, shape, strength, margin, text, textSize }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: (try? values.decode(String.self, forKey: .id)) ?? UUID().uuidString,
                  blocks: (try? values.decode([String].self, forKey: .blocks)) ?? [])
        kind = try? values.decode(String.self, forKey: .kind)
        title = String(((try? values.decode(String.self, forKey: .title)) ?? "").prefix(CensorSettings.maximumText))
        enabled = (try? values.decode(Bool.self, forKey: .enabled)) ?? true
        mode = (try? values.decode(CensorMode.self, forKey: .mode)) ?? .cover
        effect = (try? values.decode(CensorEffect.self, forKey: .effect)) ?? .mosaic
        shape = (try? values.decode(CensorShape.self, forKey: .shape)) ?? .box
        strength = Self.clamp((try? values.decode(Double.self, forKey: .strength)) ?? CensorSettings.defaultStrength, CensorSettings.strengthRange)
        margin = Self.clamp((try? values.decode(Double.self, forKey: .margin)) ?? CensorSettings.defaultMargin, CensorSettings.marginRange)
        text = String(((try? values.decode(String.self, forKey: .text)) ?? "").prefix(CensorSettings.maximumText))
        textSize = Self.clamp((try? values.decode(Double.self, forKey: .textSize)) ?? CensorSettings.defaultTextSize, CensorSettings.textSizeRange)
    }
    static func clamp(_ value: Double, _ range: ClosedRange<Double>) -> Double { min(max(value, range.lowerBound), range.upperBound) }

    /// Changes whenever this layer would draw differently. The id and name do not draw.
    var signature: String {
        guard enabled, !blocks.isEmpty else { return "off" }
        let strength = effect.hasStrength ? (strength * 1000).rounded() : 0
        let shape = effect == .band ? "band" : effectiveShape.rawValue
        let words = overlayText.isEmpty ? "" : ":\(Data(overlayText.utf8).base64EncodedString()):\(effect == .band ? 0 : (textSize * 1000).rounded())"
        return "\(mode.rawValue):\(effect.rawValue):\(shape):\(strength):\((margin * 1000).rounded()):\(classNames.sorted().joined(separator: ","))\(words)"
    }

    /// The same layer under a new id, for copying.
    func copy() -> CensorLayer { var made = self; made.id = UUID().uuidString; return made }
}

/// Layers, top first: one preset's, or the one a person assembles in Advanced.
struct CensorRecipe: Codable, Equatable, Sendable {
    var layers: [CensorLayer]
    var signature: String { layers.map(\.signature).joined(separator: "|") }
    /// Every block some enabled layer uses.
    var usedBlocks: Set<String> { Set(layers.filter(\.enabled).flatMap(\.blocks)) }
}

/// A ready-made window, chosen with one tap. It keeps one charged part visible and mosaics the rest. `tags` are the
/// searches that put that part in the picture: a search that names none of them gets the first one added, and any other
/// tags stay after it. Without the part, Keep covers the whole image. Layers can be changed on its own page and put back.
struct CensorPreset: Identifiable, Sendable {
    let id: String
    let symbol: String
    /// Booru tags that find pictures of the part this window keeps. Empty when the preset does not search.
    let tags: [String]
    let recipe: CensorRecipe
    var title: String { L10n.text("censor.preset." + id) }
    var summary: String { L10n.text("censor.preset." + id + ".summary") }

    /// The window a new censor starts on.
    static let standardID = "face"
    /// The Advanced recipe a person assembles from blocks.
    static let customID = "custom"

    // Blocks by group, from the published models.
    static let exposed = ["nipples", "vulva", "penis"]
    static let bare = ["bareBreasts", "bareSideBreast", "bareCrotch", "bareButtocks"]
    static let poses = ["legsApart", "legsApartBare", "standingSplit", "standingSplitBare", "jackO", "jackOBehind"]
    static let clothed = ["chest", "shoulder", "belly", "buttocks", "hip"]
    static let heads = ["head", "catHead", "foxHead", "rabbitHead", "bearHead", "ponyHead", "horseHead", "dragonHead", "birdHead"]
    static let others = ["wings", "animalBody"]
    /// Every block of the body model, in its class order.
    static let body = CensorPart.parts(for: Set(CensorPart.publishedClasses["booru-yolo-aa22"] ?? [])).map(\.id)

    /// The old full cover, kept so a chat tool can still name a body layer and so an old per-model save can be read.
    /// It is not a choice in the list.
    static let cover = CensorRecipe(layers: [
        CensorLayer(id: "cover.eyes", kind: "eyes", blocks: ["eyes"], effect: .band, margin: 0.01),
        CensorLayer(id: "cover.body", kind: "body", blocks: body, margin: 0.02),
        CensorLayer(id: "cover.exposed", kind: "exposed", blocks: exposed, shape: .circle, margin: 0.03),
        CensorLayer(id: "cover.feet", kind: "feet", blocks: ["feet"], margin: 0.02),
    ])

    /// Round by default: a kept part reads as a peephole, a covered one as a sticker. Every window puts the black band over
    /// the eyes, on top, and it carries the character's words. Mosaic starts at 3%.
    static let all: [CensorPreset] = [
        CensorPreset(id: "face", symbol: "face.smiling", tags: ["ahegao", "torogao"], recipe: CensorRecipe(layers: [
            CensorLayer(id: "face.band", kind: "eyes", blocks: ["eyes"], effect: .band, margin: 0.01),
            CensorLayer(id: "face.keep", kind: "keep", blocks: ["head"], shape: .circle, mode: .keep, margin: 0.04, strength: 0.03),
        ])),
        CensorPreset(id: "breasts", symbol: "drop.fill", tags: ["breasts", "nipples", "huge_breasts"], recipe: CensorRecipe(layers: [
            CensorLayer(id: "breasts.band", kind: "eyes", blocks: ["eyes"], effect: .band, margin: 0.01),
            CensorLayer(id: "breasts.nipples", kind: "exposed", blocks: ["nipples"], shape: .circle, margin: 0.015),
            CensorLayer(id: "breasts.keep", kind: "keep", blocks: ["bareBreasts", "bareSideBreast", "nipples"], shape: .circle, mode: .keep, margin: 0.05, strength: 0.03),
        ])),
        CensorPreset(id: "crotch", symbol: "circle.circle", tags: ["pussy", "cum_in_pussy", "cumdrip", "spread_legs"], recipe: CensorRecipe(layers: [
            CensorLayer(id: "crotch.band", kind: "eyes", blocks: ["eyes"], effect: .band, margin: 0.01),
            CensorLayer(id: "crotch.vulva", kind: "exposed", blocks: ["vulva"], shape: .circle, margin: 0.015),
            CensorLayer(id: "crotch.keep", kind: "keep", blocks: ["bareCrotch", "vulva"], shape: .circle, mode: .keep, margin: 0.06, strength: 0.03),
        ])),
        CensorPreset(id: "penis", symbol: "arrow.up", tags: ["penis", "erection"], recipe: CensorRecipe(layers: [
            CensorLayer(id: "penis.band", kind: "eyes", blocks: ["eyes"], effect: .band, margin: 0.01),
            CensorLayer(id: "penis.keep", kind: "keep", blocks: ["penis"], shape: .circle, mode: .keep, margin: 0.04, strength: 0.03),
        ])),
        CensorPreset(id: "ass", symbol: "circle.bottomhalf.filled", tags: ["ass", "ass_focus"], recipe: CensorRecipe(layers: [
            CensorLayer(id: "ass.band", kind: "eyes", blocks: ["eyes"], effect: .band, margin: 0.01),
            CensorLayer(id: "ass.genitals", kind: "exposed", blocks: ["vulva", "penis"], shape: .circle, margin: 0.02),
            CensorLayer(id: "ass.keep", kind: "keep", blocks: ["bareButtocks"], shape: .circle, mode: .keep, margin: 0.05, strength: 0.03),
        ])),
        CensorPreset(id: "armpit", symbol: "figure.arms.open", tags: ["armpits"], recipe: CensorRecipe(layers: [
            CensorLayer(id: "armpit.band", kind: "eyes", blocks: ["eyes"], effect: .band, margin: 0.01),
            CensorLayer(id: "armpit.nipples", kind: "exposed", blocks: ["nipples"], shape: .circle, margin: 0.015),
            CensorLayer(id: "armpit.keep", kind: "keep", blocks: ["shoulder"], shape: .circle, mode: .keep, margin: 0.05, strength: 0.03),
        ])),
        CensorPreset(id: "feet", symbol: "shoeprints.fill", tags: ["barefoot", "pantyhose", "soles", "toes", "footjob"], recipe: CensorRecipe(layers: [
            CensorLayer(id: "feet.band", kind: "eyes", blocks: ["eyes"], effect: .band, margin: 0.01),
            CensorLayer(id: "feet.keep", kind: "keep", blocks: ["feet"], shape: .circle, mode: .keep, margin: 0.05, strength: 0.03),
        ])),
    ]

    /// Ids of windows that were renamed, so a saved choice still finds its window.
    static let renamed = ["pussy": "crotch"]

    static func named(_ id: String) -> CensorPreset? { all.first { $0.id == id } }
}

/// The censor choices, kept with Image Mode's other preferences on this device and used by every mode: on or off,
/// the chosen preset or Advanced, each preset's own changes, and the Advanced recipe.
struct CensorSettings: Codable, Equatable, Sendable {
    static let enabledKey = "censor.enabled"
    static let lockedKey = "censor.locked"
    /// The person opened the lock themselves. The next censor line tells the character.
    static let brokenKey = "censor.lockBroken"
    static let recipesKey = "censor.recipes.v2"
    /// Per-model layers saved before blocks; read once into the new form.
    static let legacyLayersKey = "censor.layers"

    static let strengthRange = 0.01...0.12, defaultStrength = 0.03
    static let marginRange = 0.0...0.25, defaultMargin = 0.03
    static let textSizeRange = 0.015...0.1, defaultTextSize = 0.035
    /// The longest repeated words a layer keeps.
    static let maximumText = 40
    /// The most layers a recipe holds.
    static let maximumLayers = 12
    /// A part counts as found from this score up, unless a model's listing sets its own. Far below the
    /// 0.5–0.8 model authors suggest for inpainting: here a missed part shows what should be covered,
    /// while a false find only covers a little more.
    static let threshold: Float = 0.15
    /// Overlapping finds of the same part above this overlap are one find.
    static let overlap: Float = 0.7

    var enabled = false
    /// On, with a layer that keeps parts (a window): a picture where none of them is found shows nothing.
    var keepsParts: Bool { enabled && layers.contains { $0.enabled && $0.mode == .keep && !$0.blocks.isEmpty } }
    /// A preset id, or `CensorPreset.customID` for Advanced.
    var selection = CensorPreset.standardID
    /// Presets changed on their own page, by id.
    var edits: [String: CensorRecipe] = [:]
    /// The Advanced recipe; it starts as the standard preset.
    var custom = CensorPreset.named(CensorPreset.standardID)!.recipe

    /// The recipe of a preset (with its changes) or of Advanced.
    func recipe(for id: String) -> CensorRecipe {
        if id == CensorPreset.customID { return custom }
        return edits[id] ?? CensorPreset.named(id)?.recipe ?? custom
    }
    mutating func setRecipe(_ recipe: CensorRecipe, for id: String) {
        if id == CensorPreset.customID { custom = recipe; return }
        let original = CensorPreset.named(id)?.recipe
        edits[id] = recipe == original ? nil : recipe
    }
    func isEdited(_ presetID: String) -> Bool { edits[presetID] != nil }

    /// The recipe in use.
    var recipe: CensorRecipe {
        get { recipe(for: selection) }
        set { setRecipe(newValue, for: selection) }
    }
    /// The layers in use, top first.
    var layers: [CensorLayer] {
        get { recipe.layers }
        set { recipe.layers = newValue }
    }

    /// Changes whenever the covered picture would change, so cached results are not reused across it.
    var signature: String { recipe.signature }

    private struct Stored: Codable { var selection: String; var edits: [String: CensorRecipe]; var custom: CensorRecipe; var version: Int? }
    /// Goes up when the built-in windows are redrawn. 2: round windows, the eye band, covered nipples and genitals, crotch.
    /// 3: the eye band on every window, a 3% mosaic.
    static let presetsVersion = 3

    /// For the paths every picture takes: off, the plain settings without reading the stored
    /// recipes, so Censor costs nothing while it is off.
    static func loadIfEnabled(_ defaults: UserDefaults = ReaderPreferences.booruDefaults) -> CensorSettings {
        defaults.bool(forKey: enabledKey) ? load(defaults) : CensorSettings()
    }

    static func load(_ defaults: UserDefaults = ReaderPreferences.booruDefaults) -> CensorSettings {
        var settings = CensorSettings()
        settings.enabled = defaults.bool(forKey: enabledKey)
        if let data = defaults.data(forKey: recipesKey), let stored = try? JSONDecoder().decode(Stored.self, from: data) {
            let selection = CensorPreset.renamed[stored.selection] ?? stored.selection
            settings.selection = selection == CensorPreset.customID || CensorPreset.named(selection) != nil ? selection : CensorPreset.standardID
            // Changes kept for windows drawn before the current ones are dropped, so the new windows show.
            settings.edits = (stored.version ?? 1) < presetsVersion ? [:] : stored.edits.filter { CensorPreset.named($0.key) != nil }
            settings.custom = stored.custom
        } else if let data = defaults.data(forKey: legacyLayersKey), let legacy = try? JSONDecoder().decode([LegacyLayer].self, from: data) {
            settings.adopt(legacy)
        }
        return settings
    }

    func save(_ defaults: UserDefaults = ReaderPreferences.booruDefaults) {
        defaults.set(enabled, forKey: Self.enabledKey)
        if let data = try? JSONEncoder().encode(Stored(selection: selection, edits: edits, custom: custom, version: Self.presetsVersion)) { defaults.set(data, forKey: Self.recipesKey) }
    }

    /// One model's layer as builds before blocks saved it.
    struct LegacyLayer: Decodable {
        var modelID: String
        var enabled: Bool?
        var mode: CensorMode?
        var effect: CensorEffect?
        var shape: CensorShape?
        var strength: Double?
        var margin: Double?
        var disabledParts: Set<String>?
        var text: String?
        var textSize: Double?
    }

    /// The old per-model layers as blocks: the standard preset when they were never changed, Advanced otherwise.
    mutating func adopt(_ legacy: [LegacyLayer]) {
        let kinds = ["deepghs-eye-v1-n": "eyes", "booru-yolo-aa22": "body", "deepghs-censor-v1-n": "exposed", "foot-anime-v3": "feet"]
        let standard = CensorPreset.cover
        var layers: [CensorLayer] = []
        for old in legacy {
            guard let classes = CensorPart.publishedClasses[old.modelID] else { continue }
            let kind = kinds[old.modelID]
            var layer = standard.layers.first { $0.kind == kind }.map { $0.copy() } ?? CensorLayer(blocks: [])
            layer.kind = kind
            layer.blocks = CensorPart.parts(for: Set(classes)).map(\.id).filter { !(old.disabledParts ?? []).contains($0) }
            layer.enabled = old.enabled ?? true
            layer.mode = old.mode ?? .cover
            layer.effect = old.effect ?? layer.effect
            layer.shape = old.shape ?? layer.shape
            layer.strength = CensorLayer.clamp(old.strength ?? layer.strength, Self.strengthRange)
            layer.margin = CensorLayer.clamp(old.margin ?? layer.margin, Self.marginRange)
            layer.text = String((old.text ?? "").prefix(Self.maximumText))
            layer.textSize = CensorLayer.clamp(old.textSize ?? layer.textSize, Self.textSizeRange)
            layers.append(layer)
        }
        // Models a person never had a layer for keep the standard one, in its place.
        for layer in standard.layers where !layers.contains(where: { $0.kind == layer.kind }) {
            let rank = standard.layers.firstIndex(of: layer) ?? 0
            let index = layers.firstIndex { other in (standard.layers.firstIndex { $0.kind == other.kind } ?? .max) > rank } ?? layers.count
            layers.insert(layer.copy(), at: index)
        }
        let adopted = CensorRecipe(layers: layers)
        if adopted.signature == standard.signature {
            selection = CensorPreset.standardID
        } else {
            custom = adopted
            selection = CensorPreset.customID
        }
    }
}


/// The censor settings everyone on this device reads and changes: Settings in every mode, the AI chatbots' censor tools,
/// and each mode's pictures. Saved on every change. While `locked`, only a character (through `replace`) can change the
/// recipe; the person's own edits are put back.
@MainActor @Observable
final class CensorState {
    static let shared = CensorState()
    /// Changed through `edit` or `replace`, so a hold can refuse a person's write. Saved on every accepted change.
    private(set) var settings: CensorSettings { didSet { if settings != oldValue { settings.save(defaults) } } }
    /// A character is holding the censor. Settings and Undo do not change it until the character lets go, or the person
    /// breaks the hold on purpose.
    var locked = false { didSet { if locked != oldValue { defaults.set(locked, forKey: CensorSettings.lockedKey) } } }
    /// The person broke the hold. Cleared when a character locks or unlocks.
    var broken = false { didSet { if broken != oldValue { defaults.set(broken, forKey: CensorSettings.brokenKey) } } }
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = ReaderPreferences.booruDefaults) {
        self.defaults = defaults
        settings = CensorSettings.load(defaults)
        locked = defaults.bool(forKey: CensorSettings.lockedKey)
        broken = defaults.bool(forKey: CensorSettings.brokenKey)
    }

    /// Reads again what another part of the app wrote straight to the preferences. A hold does not block this.
    func reload() { replace(CensorSettings.load(defaults)) }

    /// The person's edit. Ignored while a character holds the censor.
    func edit(_ settings: CensorSettings) {
        guard !locked else { return }
        self.settings = settings
    }

    /// A character's change: it applies even while the censor is held.
    func replace(_ settings: CensorSettings) { self.settings = settings }

    /// The character takes the censor. A hold the person broke is forgotten.
    func hold() { broken = false; locked = true }

    /// The character gives the censor back.
    func release() { broken = false; locked = false }

    /// The person opens the lock themselves. The next censor line says so.
    func releaseByPerson() { locked = false; broken = true }
}
