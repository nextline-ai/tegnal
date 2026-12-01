import Foundation

/// How a found part is covered.
enum CensorEffect: String, CaseIterable, Identifiable, Sendable {
    case mosaic, blur, black
    var id: String { rawValue }
    var title: String {
        switch self {
        case .mosaic: L10n.text("Mosaic")
        case .blur: L10n.text("Blur")
        case .black: L10n.text("Black Bar")
        }
    }
}

/// The area covered around each find.
enum CensorShape: String, CaseIterable, Identifiable, Sendable {
    /// The part's outline, where the model gives one; its box otherwise.
    case outline
    /// The whole box around the part.
    case box
    /// The whole image, as soon as anything is found.
    case whole
    var id: String { rawValue }
    var title: String {
        switch self {
        case .outline: L10n.text("Part Outline")
        case .box: L10n.text("Box")
        case .whole: L10n.text("Whole Image")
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
        // Poses
        .init(id: "legsApart", classNames: ["split"], category: .pose, titleKey: "Legs Apart"),
        .init(id: "legsApartBare", classNames: ["sprd"], category: .pose, titleKey: "Legs Apart, Exposed"),
        .init(id: "standingSplit", classNames: ["vsplt"], category: .pose, titleKey: "Standing Split"),
        .init(id: "standingSplitBare", classNames: ["vsprd"], category: .pose, titleKey: "Standing Split, Exposed"),
        .init(id: "jackO", classNames: ["jacko"], category: .pose, titleKey: "Jack-o' Pose"),
        .init(id: "jackOBehind", classNames: ["jackx"], category: .pose, titleKey: "Jack-o' Pose from Behind"),
        // Heads and faces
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

/// Image Mode's censor choices, kept with Image Mode's other preferences on this device.
struct CensorSettings: Equatable, Sendable {
    static let enabledKey = "censor.enabled"
    static let effectKey = "censor.effect"
    static let shapeKey = "censor.shape"
    static let strengthKey = "censor.strength.share"
    static let marginKey = "censor.margin.share"
    static func partKey(_ part: CensorPart) -> String { "censor.part." + part.id }

    /// Mosaic block or blur radius, as a share of the image's longer side.
    static let strengthRange = 0.01...0.12, defaultStrength = 0.03
    /// How far the cover reaches past a find, as a share of the image's longer side.
    static let marginRange = 0.0...0.25, defaultMargin = 0.04
    static let defaultShape = CensorShape.box
    /// A part counts as found from this score up, unless a model's listing sets its own. Far below the
    /// 0.5–0.8 model authors suggest for inpainting: here a missed part shows what should be covered,
    /// while a false find only covers a little more.
    static let threshold: Float = 0.15
    /// Overlapping finds of the same part above this overlap are one find.
    static let overlap: Float = 0.7

    var enabled = false
    var effect = CensorEffect.mosaic
    var shape = defaultShape
    var strength = defaultStrength
    var margin = defaultMargin
    /// Parts turned off. Every part, and every class no part names, is covered unless turned off.
    var disabledParts: Set<String> = []

    static func load(_ defaults: UserDefaults = ReaderPreferences.booruDefaults) -> CensorSettings {
        var settings = CensorSettings()
        settings.enabled = defaults.bool(forKey: enabledKey)
        settings.effect = defaults.string(forKey: effectKey).flatMap(CensorEffect.init(rawValue:)) ?? .mosaic
        settings.shape = defaults.string(forKey: shapeKey).flatMap(CensorShape.init(rawValue:)) ?? defaultShape
        if let value = defaults.object(forKey: strengthKey) as? Double { settings.strength = min(max(value, strengthRange.lowerBound), strengthRange.upperBound) }
        if let value = defaults.object(forKey: marginKey) as? Double { settings.margin = min(max(value, marginRange.lowerBound), marginRange.upperBound) }
        settings.disabledParts = Set(CensorPart.catalog.filter { defaults.object(forKey: partKey($0)) as? Bool == false }.map(\.id))
        return settings
    }

    /// Model classes not to cover.
    var excludedClassNames: Set<String> {
        Set(CensorPart.catalog.filter { disabledParts.contains($0.id) }.flatMap(\.classNames))
    }

    /// Changes whenever the covered picture would change, so cached results are not reused across it.
    var signature: String {
        let off = disabledParts.sorted().joined(separator: ",")
        let strength = effect == .black ? 0 : (strength * 1000).rounded()
        return "\(effect.rawValue):\(shape.rawValue):\(strength):\((margin * 1000).rounded()):\(off)"
    }
}
