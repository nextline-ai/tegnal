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
}

/// One model's settings. Each model is a layer: layers are drawn from the bottom up, so a
/// higher layer's effect lies over a lower one's.
struct CensorLayer: Codable, Equatable, Identifiable, Sendable {
    let modelID: String
    var enabled = true
    var mode = CensorMode.cover
    var effect = CensorEffect.mosaic
    var shape = CensorShape.box
    /// Mosaic block or blur radius, as a share of the image's longer side.
    var strength = CensorSettings.defaultStrength
    /// How far each find reaches past the part, as a share of the image's longer side. In Keep mode
    /// it widens what stays visible.
    var margin = CensorSettings.defaultMargin
    /// Parts switched off. Covering: not covered. Keeping: not kept. Everything else, including
    /// classes no part names, counts.
    var disabledParts: Set<String> = []
    /// Words repeated in rows over the covered area (along each bar with the band); empty for none.
    var text = ""
    /// The words' height, as a share of the image's longer side. The band fits them to its bar instead.
    var textSize = CensorSettings.defaultTextSize
    var id: String { modelID }

    init(modelID: String, effect: CensorEffect = .mosaic, shape: CensorShape = .box, margin: Double = CensorSettings.defaultMargin) {
        self.modelID = modelID; self.effect = effect; self.shape = shape; self.margin = margin
    }

    /// Model classes this layer leaves out.
    var excludedClassNames: Set<String> {
        Set(CensorPart.catalog.filter { disabledParts.contains($0.id) }.flatMap(\.classNames))
    }
    /// Whole Image has no meaning when keeping parts; such a layer keeps boxes. The band draws its own bars.
    var effectiveShape: CensorShape { mode == .keep && shape == .whole ? .box : shape }
    /// The repeated words, trimmed and kept to one line.
    var overlayText: String {
        String(text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces).prefix(CensorSettings.maximumText))
    }

    // Missing keys keep their defaults, so layers saved by an older build still read.
    enum CodingKeys: String, CodingKey { case modelID, enabled, mode, effect, shape, strength, margin, disabledParts, text, textSize }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(modelID: try values.decode(String.self, forKey: .modelID))
        enabled = (try? values.decode(Bool.self, forKey: .enabled)) ?? true
        mode = (try? values.decode(CensorMode.self, forKey: .mode)) ?? .cover
        effect = (try? values.decode(CensorEffect.self, forKey: .effect)) ?? .mosaic
        shape = (try? values.decode(CensorShape.self, forKey: .shape)) ?? .box
        strength = min(max((try? values.decode(Double.self, forKey: .strength)) ?? CensorSettings.defaultStrength,
                           CensorSettings.strengthRange.lowerBound), CensorSettings.strengthRange.upperBound)
        margin = min(max((try? values.decode(Double.self, forKey: .margin)) ?? CensorSettings.defaultMargin,
                         CensorSettings.marginRange.lowerBound), CensorSettings.marginRange.upperBound)
        disabledParts = (try? values.decode(Set<String>.self, forKey: .disabledParts)) ?? []
        text = String(((try? values.decode(String.self, forKey: .text)) ?? "").prefix(CensorSettings.maximumText))
        textSize = min(max((try? values.decode(Double.self, forKey: .textSize)) ?? CensorSettings.defaultTextSize,
                           CensorSettings.textSizeRange.lowerBound), CensorSettings.textSizeRange.upperBound)
    }

    /// Changes whenever this layer would draw differently.
    var signature: String {
        guard enabled else { return "\(modelID):off" }
        let strength = effect.hasStrength ? (strength * 1000).rounded() : 0
        let shape = effect == .band ? "band" : effectiveShape.rawValue
        let words = overlayText.isEmpty ? "" : ":\(Data(overlayText.utf8).base64EncodedString()):\(effect == .band ? 0 : (textSize * 1000).rounded())"
        return "\(modelID):\(mode.rawValue):\(effect.rawValue):\(shape):\(strength):\((margin * 1000).rounded()):\(disabledParts.sorted().joined(separator: ","))\(words)"
    }
}

/// Image Mode's censor choices, kept with Image Mode's other preferences on this device.
struct CensorSettings: Equatable, Sendable {
    static let enabledKey = "censor.enabled"
    static let layersKey = "censor.layers"

    static let strengthRange = 0.01...0.12, defaultStrength = 0.03
    static let marginRange = 0.0...0.25, defaultMargin = 0.03
    static let textSizeRange = 0.015...0.1, defaultTextSize = 0.035
    /// The longest repeated words a layer keeps.
    static let maximumText = 40
    /// A part counts as found from this score up, unless a model's listing sets its own. Far below the
    /// 0.5–0.8 model authors suggest for inpainting: here a missed part shows what should be covered,
    /// while a false find only covers a little more.
    static let threshold: Float = 0.15
    /// Overlapping finds of the same part above this overlap are one find.
    static let overlap: Float = 0.7

    /// The published models' layers as they start, top first: a band across the eyes over a mosaic of body areas
    /// over round mosaics of exposed parts, with feet mosaicked at the bottom.
    static let defaultLayers: [CensorLayer] = [
        CensorLayer(modelID: "deepghs-eye-v1-n", effect: .band, shape: .box, margin: 0.01),
        CensorLayer(modelID: "booru-yolo-aa22", effect: .mosaic, shape: .box, margin: 0.02),
        CensorLayer(modelID: "deepghs-censor-v1-n", effect: .mosaic, shape: .circle, margin: 0.03),
        CensorLayer(modelID: "foot-anime-v3", effect: .mosaic, shape: .box, margin: 0.02),
    ]

    var enabled = false
    /// Top first. Models without a saved layer get one in `layers(for:)`.
    var layers: [CensorLayer] = defaultLayers

    static func load(_ defaults: UserDefaults = ReaderPreferences.booruDefaults) -> CensorSettings {
        var settings = CensorSettings()
        settings.enabled = defaults.bool(forKey: enabledKey)
        if let data = defaults.data(forKey: layersKey), let saved = try? JSONDecoder().decode([CensorLayer].self, from: data) {
            settings.layers = saved
        }
        return settings
    }

    func save(_ defaults: UserDefaults = ReaderPreferences.booruDefaults) {
        defaults.set(enabled, forKey: Self.enabledKey)
        if let data = try? JSONEncoder().encode(layers) { defaults.set(data, forKey: Self.layersKey) }
    }

    /// The layers for these models, top first: saved ones in their order, then any model without one,
    /// at its default place when it has one.
    func layers(for modelIDs: [String]) -> [CensorLayer] {
        var result = layers.filter { modelIDs.contains($0.modelID) }
        for id in modelIDs where !result.contains(where: { $0.modelID == id }) {
            let layer = Self.defaultLayers.first { $0.modelID == id } ?? CensorLayer(modelID: id)
            // Before the first saved layer that comes after it by default; otherwise last.
            let order = Self.defaultLayers.map(\.modelID)
            let rank = order.firstIndex(of: id) ?? order.count
            let index = result.firstIndex { (order.firstIndex(of: $0.modelID) ?? order.count) > rank } ?? result.count
            result.insert(layer, at: index)
        }
        return result
    }

    func layer(_ modelID: String) -> CensorLayer {
        layers.first { $0.modelID == modelID } ?? Self.defaultLayers.first { $0.modelID == modelID } ?? CensorLayer(modelID: modelID)
    }

    mutating func update(_ layer: CensorLayer) {
        if let index = layers.firstIndex(where: { $0.modelID == layer.modelID }) { layers[index] = layer } else { layers.append(layer) }
    }

    /// Changes whenever the covered picture would change, so cached results are not reused across it.
    var signature: String { layers.map(\.signature).joined(separator: "|") }
}


/// The censor settings everyone on this device reads and changes: Settings, the AI chatbots' censor tool, and the
/// environment that closes Comics and Video Mode while censor is on. Saved on every change.
@MainActor @Observable
final class CensorState {
    static let shared = CensorState()
    var settings: CensorSettings { didSet { if settings != oldValue { settings.save(defaults) } } }
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = ReaderPreferences.booruDefaults) {
        self.defaults = defaults
        settings = CensorSettings.load(defaults)
    }

    /// Reads again what another part of the app wrote straight to the preferences.
    func reload() { settings = CensorSettings.load(defaults) }
}
