import 'dart:convert';

import 'package:characters/characters.dart';
import 'package:flutter/foundation.dart';

import '../support/l10n.dart';
import '../support/preferences.dart';
import '../support/swift_json.dart' show uuidString;

/// How a found part is covered (`CensorEffect`).
enum CensorEffect {
  mosaic,
  blur,
  black,

  /// One long black bar over finds that sit side by side, such as a pair of eyes, turned along them. Its own area.
  band;

  String get title => switch (this) {
    mosaic => L10n.text('Mosaic'),
    blur => L10n.text('Blur'),
    black => L10n.text('censor.effect.black'),
    band => L10n.text('censor.effect.band'),
  };

  /// Mosaic and blur have a strength; black and the band do not.
  bool get hasStrength => this == mosaic || this == blur;

  /// Where a window starts, and where a character's switch to this effect starts: a 3% mosaic, a 2% blur.
  double get defaultStrength => this == blur ? 0.02 : 0.03;

  static CensorEffect? named(Object? name) => values.where((value) => value.name == name).firstOrNull;
}

/// The area covered around each find (`CensorShape`).
enum CensorShape {
  /// The part's outline, where the model gives one; its box otherwise.
  outline,
  box,
  circle,

  /// The whole image, as soon as anything is found. Covering only.
  whole;

  String get title => switch (this) {
    outline => L10n.text('Part Outline'),
    box => L10n.text('Box'),
    circle => L10n.text('Circle'),
    whole => L10n.text('Whole Image'),
  };

  static CensorShape? named(Object? name) => values.where((value) => value.name == name).firstOrNull;
}

/// What a layer does with its finds (`CensorMode`).
enum CensorMode {
  /// The found parts are covered.
  cover,

  /// The found parts stay visible and everything else is covered; with no find, all of it.
  keep;

  String get title => L10n.text('censor.mode.$name');

  static CensorMode? named(Object? name) => values.where((value) => value.name == name).firstOrNull;
}

/// Groups the part list in Settings.
enum CensorPartCategory {
  explicit,
  body,
  pose,
  head,
  act,
  other;

  String get title => switch (this) {
    explicit => L10n.text('Exposed Parts'),
    body => L10n.text('Body Areas'),
    pose => L10n.text('Poses'),
    head => L10n.text('Heads and Faces'),
    act => L10n.text('Acts'),
    other => L10n.text('Other'),
  };
}

/// One part a person can turn off: one class of one or more models (`CensorPart`).
class CensorPart {
  const CensorPart(this.id, this.classNames, this.category, this.titleKey, {this.estimated = false});
  final String id;
  final List<String> classNames;
  final CensorPartCategory category;
  final String titleKey;

  /// The model's author never described this class; the name is our reading of what it finds.
  final bool estimated;

  String get title {
    final name = L10n.text(titleKey);
    return estimated ? L10n.text('%@ (estimated, %@)', [name, classNames.join(', ')]) : name;
  }

  /// Every class of every model TEGNAL offers or has offered.
  static const catalog = [
    CensorPart('nipples', ['nipples', 'nipple', 'nipple_f'], CensorPartCategory.explicit, 'Nipples'),
    CensorPart('vulva', ['pussy', 'vagina'], CensorPartCategory.explicit, 'Vulva'),
    CensorPart('penis', ['penis'], CensorPartCategory.explicit, 'Penis'),
    CensorPart('testicles', ['testicles'], CensorPartCategory.explicit, 'Testicles'),
    CensorPart('anus', ['anus'], CensorPartCategory.explicit, 'Anus'),
    CensorPart('pubicHair', ['pubic hair'], CensorPartCategory.explicit, 'Pubic Hair'),
    CensorPart('xray', ['x-ray'], CensorPartCategory.explicit, 'X-ray View'),
    CensorPart('crossSection', ['cross-section'], CensorPartCategory.explicit, 'Cross-section View'),
    CensorPart('bareBreasts', ['boob'], CensorPartCategory.explicit, 'Bare Breasts'),
    CensorPart('bareSideBreast', ['sideb'], CensorPartCategory.explicit, 'Bare Breast from the Side'),
    CensorPart('bareCrotch', ['nopan'], CensorPartCategory.explicit, 'Bare Crotch'),
    CensorPart('bareButtocks', ['ass'], CensorPartCategory.explicit, 'Bare Buttocks'),
    CensorPart('chest', ['bust'], CensorPartCategory.body, 'Chest'),
    CensorPart('shoulder', ['shld'], CensorPartCategory.body, 'Shoulder and Side'),
    CensorPart('belly', ['belly'], CensorPartCategory.body, 'Belly to Hips'),
    CensorPart('buttocks', ['butt'], CensorPartCategory.body, 'Buttocks'),
    CensorPart('hip', ['hip'], CensorPartCategory.body, 'Hip from the Side'),
    CensorPart('feet', ['foot'], CensorPartCategory.body, 'Feet'),
    CensorPart('legsApart', ['split'], CensorPartCategory.pose, 'Legs Apart'),
    CensorPart('legsApartBare', ['sprd'], CensorPartCategory.pose, 'Legs Apart, Exposed'),
    CensorPart('standingSplit', ['vsplt'], CensorPartCategory.pose, 'Standing Split'),
    CensorPart('standingSplitBare', ['vsprd'], CensorPartCategory.pose, 'Standing Split, Exposed'),
    CensorPart('jackO', ['jacko'], CensorPartCategory.pose, "Jack-o' Pose"),
    CensorPart('jackOBehind', ['jackx'], CensorPartCategory.pose, "Jack-o' Pose from Behind"),
    CensorPart('eyes', ['eye'], CensorPartCategory.head, 'Eyes'),
    CensorPart('head', ['head'], CensorPartCategory.head, 'Head'),
    CensorPart('femaleFace', ['female face'], CensorPartCategory.head, 'Female Face'),
    CensorPart('maleFace', ['male face'], CensorPartCategory.head, 'Male Face'),
    CensorPart('catHead', ['hcat'], CensorPartCategory.head, 'Cat Head'),
    CensorPart('foxHead', ['hfox'], CensorPartCategory.head, 'Fox or Dog Head'),
    CensorPart('rabbitHead', ['hrabb'], CensorPartCategory.head, 'Rabbit Head'),
    CensorPart('bearHead', ['hbear'], CensorPartCategory.head, 'Bear Head'),
    CensorPart('ponyHead', ['hpony'], CensorPartCategory.head, 'Pony Head'),
    CensorPart('horseHead', ['hhorse'], CensorPartCategory.head, 'Horse Head'),
    CensorPart('dragonHead', ['hdrago'], CensorPartCategory.head, 'Dragon Head'),
    CensorPart('birdHead', ['hbird'], CensorPartCategory.head, 'Bird Head'),
    CensorPart('actPenis', ['pns'], CensorPartCategory.act, 'Penis', estimated: true),
    CensorPart('actSpread', ['spr'], CensorPartCategory.act, 'Spread Genitals', estimated: true),
    CensorPart('actPenetration', ['ptr'], CensorPartCategory.act, 'Penetration', estimated: true),
    CensorPart('actFingering', ['fng'], CensorPartCategory.act, 'Fingering', estimated: true),
    CensorPart('actCunnilingus', ['cun'], CensorPartCategory.act, 'Cunnilingus', estimated: true),
    CensorPart('actPaizuri', ['pzu'], CensorPartCategory.act, 'Paizuri', estimated: true),
    CensorPart('actHandjob', ['hjb'], CensorPartCategory.act, 'Handjob', estimated: true),
    CensorPart('actOral', ['orl'], CensorPartCategory.act, 'Oral', estimated: true),
    CensorPart('actUnknown', ['trb'], CensorPartCategory.act, 'Unknown', estimated: true),
    CensorPart('wings', ['wing'], CensorPartCategory.other, 'Wings'),
    CensorPart('animalBody', ['feral'], CensorPartCategory.other, 'Animal Body'),
  ];

  /// The catalog parts some of these models find, in catalog order.
  static List<CensorPart> partsFor(Set<String> classNames) => [
    for (final part in catalog)
      if (part.classNames.any(classNames.contains)) part,
  ];

  static CensorPart? named(String id) => catalog.where((part) => part.id == id).firstOrNull;

  /// The classes of the published models, so presets and blocks are known before the model list loads.
  static const publishedClasses = <String, List<String>>{
    'deepghs-eye-v1-n': ['eye'],
    'booru-yolo-aa22': [
      'head', 'bust', 'boob', 'shld', 'sideb', 'belly', 'nopan', 'butt', 'ass', 'split', 'sprd', 'vsplt', 'vsprd', //
      'hip', 'wing', 'feral', 'hdrago', 'hpony', 'hfox', 'hrabb', 'hcat', 'hbear', 'jacko', 'jackx', 'hhorse', 'hbird',
    ],
    'deepghs-censor-v1-n': ['nipple_f', 'penis', 'pussy'],
    'foot-anime-v3': ['foot'],
  };

  /// The models (by id) that find this part, among these listings or, before they load, the published ones.
  List<String> models(Map<String, List<String>> classes) => [
    for (final entry in classes.entries)
      if (entry.value.any(classNames.contains)) entry.key,
  ]..sort();
}

const Object _unset = Object();

double _clamp(double value, ({double min, double max}) range) => value.clamp(range.min, range.max).toDouble();

/// One step of covering, like one action in a shortcut: the blocks (parts) it acts on and how it covers them (`CensorLayer`).
/// A layer is not tied to a model: every installed model that finds one of its blocks looks for it. Layers are drawn from the
/// bottom up, so a higher layer's effect lies over a lower one's.
@immutable
class CensorLayer {
  const CensorLayer({
    required this.id,
    this.kind,
    this.title = '',
    required this.blocks,
    this.enabled = true,
    this.mode = CensorMode.cover,
    this.effect = CensorEffect.mosaic,
    this.shape = CensorShape.box,
    this.strength = CensorSettings.defaultStrength,
    this.margin = CensorSettings.defaultMargin,
    this.text = '',
    this.textSize = CensorSettings.defaultTextSize,
  });

  /// A new layer under a fresh id.
  factory CensorLayer.make({required List<String> blocks, CensorEffect effect = CensorEffect.mosaic}) =>
      CensorLayer(id: uuidString(), blocks: blocks, effect: effect);

  final String id;

  /// What a built-in layer is for (`eyes`, `body`, `exposed`, `feet`), so the chatbots' tool can name it; null for layers a
  /// person made.
  final String? kind;

  /// A person's own name for the layer; empty names it after its blocks.
  final String title;

  /// `CensorPart` ids, in the order they were added.
  final List<String> blocks;
  final bool enabled;
  final CensorMode mode;
  final CensorEffect effect;
  final CensorShape shape;

  /// Mosaic block or blur radius, as a share of the image's longer side.
  final double strength;

  /// How far each find reaches past the part, as a share of the image's longer side. In Keep mode it widens what stays visible.
  final double margin;

  /// Words repeated in rows over the covered area (along each bar with the band); empty for none.
  final String text;

  /// The words' height as a share of the image's longer side. The band fits them to its bar instead.
  final double textSize;

  static const kinds = ['eyes', 'body', 'exposed', 'feet'];

  CensorLayer copyWith({
    String? id,
    Object? kind = _unset,
    String? title,
    List<String>? blocks,
    bool? enabled,
    CensorMode? mode,
    CensorEffect? effect,
    CensorShape? shape,
    double? strength,
    double? margin,
    String? text,
    double? textSize,
  }) => CensorLayer(
    id: id ?? this.id,
    kind: identical(kind, _unset) ? this.kind : kind as String?,
    title: title ?? this.title,
    blocks: blocks ?? this.blocks,
    enabled: enabled ?? this.enabled,
    mode: mode ?? this.mode,
    effect: effect ?? this.effect,
    shape: shape ?? this.shape,
    strength: strength ?? this.strength,
    margin: margin ?? this.margin,
    text: text ?? this.text,
    textSize: textSize ?? this.textSize,
  );

  /// The same layer under a new id, for copying.
  CensorLayer copy() => copyWith(id: uuidString());

  /// Every model class this layer's blocks find.
  Set<String> get classNames => {for (final id in blocks) ...?CensorPart.named(id)?.classNames};

  /// Whole Image has no meaning when keeping parts; such a layer keeps boxes. The band draws its own bars.
  CensorShape get effectiveShape => mode == CensorMode.keep && shape == CensorShape.whole ? CensorShape.box : shape;

  /// The repeated words, trimmed and kept to one line.
  String get overlayText {
    final line = text.split(RegExp(r'[\r\n]+')).join(' ').trim();
    return line.characters.take(CensorSettings.maximumText).toString();
  }

  /// The person's name, or the first blocks' names.
  String get displayTitle {
    final own = title.trim();
    if (own.isNotEmpty) return own;
    if (kind case final kind? when kinds.contains(kind)) return L10n.text('censor.layer.$kind');
    final names = [for (final id in blocks) ?CensorPart.named(id)?.title];
    if (names.isEmpty) return L10n.text('censor.layer.empty');
    return names.length == 1 ? names.first : L10n.text('censor.layer.titleMore', [names.first, '${names.length - 1}']);
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'kind': ?kind,
    'title': title,
    'blocks': blocks,
    'enabled': enabled,
    'mode': mode.name,
    'effect': effect.name,
    'shape': shape.name,
    'strength': strength,
    'margin': margin,
    'text': text,
    'textSize': textSize,
  };

  /// Missing or wrong values keep their defaults, so layers saved by an older build (or by iOS) still read.
  static CensorLayer? fromJson(Object? json) {
    if (json is! Map) return null;
    double share(Object? value, double fallback, ({double min, double max}) range) => _clamp(value is num ? value.toDouble() : fallback, range);
    String limited(Object? value) => value is String ? value.characters.take(CensorSettings.maximumText).toString() : '';
    return CensorLayer(
      id: json['id'] is String ? json['id'] as String : uuidString(),
      kind: json['kind'] is String ? json['kind'] as String : null,
      title: limited(json['title']),
      blocks: [
        if (json['blocks'] is List)
          for (final block in json['blocks'] as List)
            if (block is String) block,
      ],
      enabled: json['enabled'] is bool ? json['enabled'] as bool : true,
      mode: CensorMode.named(json['mode']) ?? CensorMode.cover,
      effect: CensorEffect.named(json['effect']) ?? CensorEffect.mosaic,
      shape: CensorShape.named(json['shape']) ?? CensorShape.box,
      strength: share(json['strength'], CensorSettings.defaultStrength, CensorSettings.strengthRange),
      margin: share(json['margin'], CensorSettings.defaultMargin, CensorSettings.marginRange),
      text: limited(json['text']),
      textSize: share(json['textSize'], CensorSettings.defaultTextSize, CensorSettings.textSizeRange),
    );
  }

  /// Changes whenever this layer would draw differently. The id and name do not draw.
  String get signature {
    if (!enabled || blocks.isEmpty) return 'off';
    final strengthKey = effect.hasStrength ? (strength * 1000).round() : 0;
    final shapeKey = effect == CensorEffect.band ? 'band' : effectiveShape.name;
    final words = overlayText.isEmpty ? '' : ':${base64.encode(utf8.encode(overlayText))}:${effect == CensorEffect.band ? 0 : (textSize * 1000).round()}';
    return '${mode.name}:${effect.name}:$shapeKey:$strengthKey:${(margin * 1000).round()}:${(classNames.toList()..sort()).join(',')}$words';
  }

  @override
  bool operator ==(Object other) => other is CensorLayer && jsonEncode(toJson()) == jsonEncode(other.toJson());

  @override
  int get hashCode => jsonEncode(toJson()).hashCode;
}

/// Layers, top first: one preset's, or the one a person assembles in Advanced (`CensorRecipe`).
@immutable
class CensorRecipe {
  const CensorRecipe(this.layers);
  final List<CensorLayer> layers;

  String get signature => [for (final layer in layers) layer.signature].join('|');

  /// Every block some enabled layer uses.
  Set<String> get usedBlocks => {
    for (final layer in layers)
      if (layer.enabled) ...layer.blocks,
  };

  Map<String, Object?> toJson() => {
    'layers': [for (final layer in layers) layer.toJson()],
  };

  static CensorRecipe? fromJson(Object? json) {
    if (json is! Map || json['layers'] is! List) return null;
    return CensorRecipe([for (final item in json['layers'] as List) ?CensorLayer.fromJson(item)]);
  }

  @override
  bool operator ==(Object other) => other is CensorRecipe && listEquals(other.layers, layers);

  @override
  int get hashCode => Object.hashAll(layers);
}

/// A ready-made recipe, chosen with one tap (`CensorPreset`). Its layers can be changed on its own page and put back.
class CensorPreset {
  const CensorPreset._(this.id, this.recipe, [this.tags = const []]);
  final String id;
  final CensorRecipe recipe;

  /// Searches that put this window's part in the picture. A search that names none of them gets the first one added.
  final List<String> tags;

  String get title => L10n.text('censor.preset.$id');
  String get summary => L10n.text('censor.preset.$id.summary');

  /// The window a new censor starts on.
  static const standardID = 'face';

  /// The Advanced recipe a person assembles from blocks.
  static const customID = 'custom';

  // Blocks by group, from the published models.
  static const exposed = ['nipples', 'vulva', 'penis'];
  static const bare = ['bareBreasts', 'bareSideBreast', 'bareCrotch', 'bareButtocks'];
  static const poses = ['legsApart', 'legsApartBare', 'standingSplit', 'standingSplitBare', 'jackO', 'jackOBehind'];
  static const clothed = ['chest', 'shoulder', 'belly', 'buttocks', 'hip'];
  static const heads = ['head', 'catHead', 'foxHead', 'rabbitHead', 'bearHead', 'ponyHead', 'horseHead', 'dragonHead', 'birdHead'];
  static const others = ['wings', 'animalBody'];

  /// Every block of the body model, in catalog order.
  static final body = [for (final part in CensorPart.partsFor(CensorPart.publishedClasses['booru-yolo-aa22']!.toSet())) part.id];

  /// The old full cover, kept so a chat tool can still name a body layer and so an old per-model save can be read.
  /// It is not a choice in the list.
  static final cover = CensorRecipe([
    const CensorLayer(id: 'cover.eyes', kind: 'eyes', blocks: ['eyes'], effect: CensorEffect.band, margin: 0.01),
    CensorLayer(id: 'cover.body', kind: 'body', blocks: body, margin: 0.02),
    const CensorLayer(id: 'cover.exposed', kind: 'exposed', blocks: exposed, shape: CensorShape.circle, margin: 0.03),
    const CensorLayer(id: 'cover.feet', kind: 'feet', blocks: ['feet'], margin: 0.02),
  ]);

  /// Round by default: a kept part reads as a peephole, a covered one as a sticker. Every window puts the black band over
  /// the eyes, on top, and it carries the character's words. Mosaic starts at 3%.
  static final all = <CensorPreset>[
    const CensorPreset._(
      'face',
      CensorRecipe([
        CensorLayer(id: 'face.band', kind: 'eyes', blocks: ['eyes'], effect: CensorEffect.band, margin: 0.01),
        CensorLayer(id: 'face.keep', kind: 'keep', blocks: ['head'], shape: CensorShape.circle, mode: CensorMode.keep, margin: 0.04, strength: 0.03),
      ]),
      ['ahegao', 'torogao'],
    ),
    const CensorPreset._(
      'breasts',
      CensorRecipe([
        CensorLayer(id: 'breasts.band', kind: 'eyes', blocks: ['eyes'], effect: CensorEffect.band, margin: 0.01),
        CensorLayer(id: 'breasts.nipples', kind: 'exposed', blocks: ['nipples'], shape: CensorShape.circle, margin: 0.015),
        CensorLayer(
          id: 'breasts.keep',
          kind: 'keep',
          blocks: ['bareBreasts', 'bareSideBreast', 'nipples'],
          shape: CensorShape.circle,
          mode: CensorMode.keep,
          margin: 0.05,
          strength: 0.03,
        ),
      ]),
      ['breasts', 'nipples', 'huge_breasts'],
    ),
    const CensorPreset._(
      'crotch',
      CensorRecipe([
        CensorLayer(id: 'crotch.band', kind: 'eyes', blocks: ['eyes'], effect: CensorEffect.band, margin: 0.01),
        CensorLayer(id: 'crotch.vulva', kind: 'exposed', blocks: ['vulva'], shape: CensorShape.circle, margin: 0.015),
        CensorLayer(
          id: 'crotch.keep',
          kind: 'keep',
          blocks: ['bareCrotch', 'vulva'],
          shape: CensorShape.circle,
          mode: CensorMode.keep,
          margin: 0.06,
          strength: 0.03,
        ),
      ]),
      ['pussy', 'cum_in_pussy', 'cumdrip', 'spread_legs'],
    ),
    const CensorPreset._(
      'penis',
      CensorRecipe([
        CensorLayer(id: 'penis.band', kind: 'eyes', blocks: ['eyes'], effect: CensorEffect.band, margin: 0.01),
        CensorLayer(id: 'penis.keep', kind: 'keep', blocks: ['penis'], shape: CensorShape.circle, mode: CensorMode.keep, margin: 0.04, strength: 0.03),
      ]),
      ['penis', 'erection'],
    ),
    const CensorPreset._(
      'ass',
      CensorRecipe([
        CensorLayer(id: 'ass.band', kind: 'eyes', blocks: ['eyes'], effect: CensorEffect.band, margin: 0.01),
        CensorLayer(id: 'ass.genitals', kind: 'exposed', blocks: ['vulva', 'penis'], shape: CensorShape.circle, margin: 0.02),
        CensorLayer(id: 'ass.keep', kind: 'keep', blocks: ['bareButtocks'], shape: CensorShape.circle, mode: CensorMode.keep, margin: 0.05, strength: 0.03),
      ]),
      ['ass', 'ass_focus'],
    ),
    const CensorPreset._(
      'armpit',
      CensorRecipe([
        CensorLayer(id: 'armpit.band', kind: 'eyes', blocks: ['eyes'], effect: CensorEffect.band, margin: 0.01),
        CensorLayer(id: 'armpit.nipples', kind: 'exposed', blocks: ['nipples'], shape: CensorShape.circle, margin: 0.015),
        CensorLayer(id: 'armpit.keep', kind: 'keep', blocks: ['shoulder'], shape: CensorShape.circle, mode: CensorMode.keep, margin: 0.05, strength: 0.03),
      ]),
      ['armpits'],
    ),
    const CensorPreset._(
      'feet',
      CensorRecipe([
        CensorLayer(id: 'feet.band', kind: 'eyes', blocks: ['eyes'], effect: CensorEffect.band, margin: 0.01),
        CensorLayer(id: 'feet.keep', kind: 'keep', blocks: ['feet'], shape: CensorShape.circle, mode: CensorMode.keep, margin: 0.05, strength: 0.03),
      ]),
      ['barefoot', 'pantyhose', 'soles', 'toes', 'footjob'],
    ),
  ];

  /// Ids of windows that were renamed, so a saved choice still finds its window.
  static const renamed = {'pussy': 'crotch'};

  static CensorPreset? named(String id) => all.where((preset) => preset.id == id).firstOrNull;

  /// The window a new censor starts on.
  static CensorRecipe get standard => named(standardID)!.recipe;
}

/// One model's layer as builds before blocks saved it (`CensorSettings.LegacyLayer`).
class CensorLegacyLayer {
  const CensorLegacyLayer({
    required this.modelID,
    this.enabled,
    this.mode,
    this.effect,
    this.shape,
    this.strength,
    this.margin,
    this.disabledParts,
    this.text,
    this.textSize,
  });
  final String modelID;
  final bool? enabled;
  final CensorMode? mode;
  final CensorEffect? effect;
  final CensorShape? shape;
  final double? strength;
  final double? margin;
  final Set<String>? disabledParts;
  final String? text;
  final double? textSize;

  static CensorLegacyLayer? fromJson(Object? json) {
    if (json is! Map || json['modelID'] is! String) return null;
    double? number(Object? value) => value is num ? value.toDouble() : null;
    return CensorLegacyLayer(
      modelID: json['modelID'] as String,
      enabled: json['enabled'] is bool ? json['enabled'] as bool : null,
      mode: CensorMode.named(json['mode']),
      effect: CensorEffect.named(json['effect']),
      shape: CensorShape.named(json['shape']),
      strength: number(json['strength']),
      margin: number(json['margin']),
      disabledParts: json['disabledParts'] is List
          ? {
              for (final part in json['disabledParts'] as List)
                if (part is String) part,
            }
          : null,
      text: json['text'] is String ? json['text'] as String : null,
      textSize: number(json['textSize']),
    );
  }
}

/// The censor choices, kept with Image Mode's other preferences on this device (`CensorSettings`): on or off, the chosen
/// preset or Advanced, each preset's own changes, and the Advanced recipe.
@immutable
class CensorSettings {
  CensorSettings({this.enabled = false, this.selection = CensorPreset.standardID, this.edits = const {}, CensorRecipe? custom})
    : custom = custom ?? CensorPreset.standard;

  static const enabledKey = 'censor.enabled';
  static const lockedKey = 'censor.locked';

  /// The person opened the lock themselves. The next censor line tells the character.
  static const brokenKey = 'censor.lockBroken';
  static const recipesKey = 'censor.recipes.v2';

  /// Per-model layers saved before blocks; read once into the new form.
  static const legacyLayersKey = 'censor.layers';

  static const strengthRange = (min: 0.01, max: 0.12);
  static const defaultStrength = 0.03;
  static const marginRange = (min: 0.0, max: 0.25);
  static const defaultMargin = 0.03;
  static const textSizeRange = (min: 0.015, max: 0.1);
  static const defaultTextSize = 0.035;
  static const maximumText = 40;

  /// The most layers a recipe holds.
  static const maximumLayers = 12;

  /// A part counts as found from this score up, unless a model's listing sets its own: far below what model authors
  /// suggest, since a missed part shows what should be covered while a false find only covers a little more.
  static const threshold = 0.15;

  /// Overlapping finds of the same part above this overlap are one find.
  static const overlap = 0.7;

  final bool enabled;

  /// A preset id, or [CensorPreset.customID] for Advanced.
  final String selection;

  /// Presets changed on their own page, by id.
  final Map<String, CensorRecipe> edits;

  /// The Advanced recipe; it starts as the standard preset.
  final CensorRecipe custom;

  CensorSettings copyWith({bool? enabled, String? selection, Map<String, CensorRecipe>? edits, CensorRecipe? custom}) =>
      CensorSettings(enabled: enabled ?? this.enabled, selection: selection ?? this.selection, edits: edits ?? this.edits, custom: custom ?? this.custom);

  /// The recipe of a preset (with its changes) or of Advanced.
  CensorRecipe recipeFor(String id) {
    if (id == CensorPreset.customID) return custom;
    return edits[id] ?? CensorPreset.named(id)?.recipe ?? custom;
  }

  /// These settings with `recipe` as the recipe of `id`; a preset put back as it started keeps no change.
  CensorSettings withRecipe(CensorRecipe recipe, String id) {
    if (id == CensorPreset.customID) return copyWith(custom: recipe);
    final original = CensorPreset.named(id)?.recipe;
    final next = {...edits}..remove(id);
    if (recipe != original) next[id] = recipe;
    return copyWith(edits: next);
  }

  bool isEdited(String presetID) => edits.containsKey(presetID);

  /// The recipe in use.
  CensorRecipe get recipe => recipeFor(selection);

  /// The layers in use, top first.
  List<CensorLayer> get layers => recipe.layers;

  /// On, with a layer that keeps parts (a window): a picture where none of them is found shows nothing.
  bool get keepsParts => enabled && layers.any((layer) => layer.enabled && layer.mode == CensorMode.keep && layer.blocks.isNotEmpty);
  CensorSettings withLayers(List<CensorLayer> layers) => withRecipe(CensorRecipe(layers), selection);

  /// Changes whenever the covered picture would change, so cached results are not reused across it.
  String get signature => recipe.signature;

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'selection': selection,
    'edits': {for (final entry in edits.entries) entry.key: entry.value.toJson()},
    'custom': custom.toJson(),
    'version': presetsVersion,
  };

  /// Goes up when the built-in windows are redrawn. 2: round windows, the eye band, covered nipples and genitals, crotch.
  /// 3: the eye band on every window, a 3% mosaic.
  static const presetsVersion = 3;

  /// The stored choices (as iOS keeps them under the same key); null when they do not read.
  static CensorSettings? fromJson(Object? json, {bool? enabled}) {
    if (json is! Map) return null;
    final custom = CensorRecipe.fromJson(json['custom']);
    final saved = json['selection'];
    if (custom == null || saved is! String) return null;
    final selection = CensorPreset.renamed[saved] ?? saved;
    final version = json['version'] is int ? json['version'] as int : 1;
    // Changes kept for windows drawn before the current ones are dropped, so the new windows show.
    final edits = <String, CensorRecipe>{
      if (version >= presetsVersion && json['edits'] is Map)
        for (final entry in (json['edits'] as Map).entries)
          if (entry.key is String && CensorPreset.named(entry.key as String) != null) entry.key as String: ?CensorRecipe.fromJson(entry.value),
    };
    return CensorSettings(
      enabled: enabled ?? json['enabled'] == true,
      selection: selection == CensorPreset.customID || CensorPreset.named(selection) != null ? selection : CensorPreset.standardID,
      edits: edits,
      custom: custom,
    );
  }

  static CensorSettings load(Preferences defaults) {
    final enabled = defaults.boolean(enabledKey) ?? false;
    final saved = defaults.string(recipesKey);
    if (saved != null) {
      try {
        if (fromJson(jsonDecode(saved), enabled: enabled) case final settings?) return settings;
      } on FormatException {
        // A damaged value reads as the defaults.
      }
    }
    final legacy = defaults.string(legacyLayersKey);
    if (legacy != null) {
      try {
        final list = jsonDecode(legacy);
        if (list is List) return CensorSettings(enabled: enabled).adopt([for (final item in list) ?CensorLegacyLayer.fromJson(item)]);
      } on FormatException {
        // A damaged value reads as the defaults.
      }
    }
    return CensorSettings(enabled: enabled);
  }

  void save(Preferences defaults) {
    defaults.set(enabledKey, enabled);
    final stored = toJson()..remove('enabled');
    defaults.set(recipesKey, jsonEncode(stored));
  }

  /// The old per-model layers as blocks: the standard preset when they were never changed, Advanced otherwise.
  CensorSettings adopt(List<CensorLegacyLayer> legacy) {
    const kinds = {'deepghs-eye-v1-n': 'eyes', 'booru-yolo-aa22': 'body', 'deepghs-censor-v1-n': 'exposed', 'foot-anime-v3': 'feet'};
    final standard = CensorPreset.cover;
    final layers = <CensorLayer>[];
    for (final old in legacy) {
      final classes = CensorPart.publishedClasses[old.modelID];
      if (classes == null) continue;
      final kind = kinds[old.modelID];
      final base = standard.layers.where((layer) => layer.kind == kind).firstOrNull?.copy() ?? CensorLayer.make(blocks: const []);
      final off = old.disabledParts ?? const <String>{};
      layers.add(
        base.copyWith(
          kind: kind,
          blocks: [
            for (final part in CensorPart.partsFor(classes.toSet()))
              if (!off.contains(part.id)) part.id,
          ],
          enabled: old.enabled ?? true,
          mode: old.mode ?? CensorMode.cover,
          effect: old.effect ?? base.effect,
          shape: old.shape ?? base.shape,
          strength: _clamp(old.strength ?? base.strength, strengthRange),
          margin: _clamp(old.margin ?? base.margin, marginRange),
          text: (old.text ?? '').characters.take(maximumText).toString(),
          textSize: _clamp(old.textSize ?? base.textSize, textSizeRange),
        ),
      );
    }
    // Models a person never had a layer for keep the standard one, in its place.
    int rank(String? kind) {
      final index = standard.layers.indexWhere((layer) => layer.kind == kind);
      return index < 0 ? 1 << 30 : index;
    }

    for (final (place, layer) in standard.layers.indexed) {
      if (layers.any((other) => other.kind == layer.kind)) continue;
      final index = layers.indexWhere((other) => rank(other.kind) > place);
      layers.insert(index < 0 ? layers.length : index, layer.copy());
    }
    final adopted = CensorRecipe(layers);
    if (adopted.signature == standard.signature) return copyWith(selection: CensorPreset.standardID);
    return copyWith(custom: adopted, selection: CensorPreset.customID);
  }

  @override
  bool operator ==(Object other) =>
      other is CensorSettings && other.enabled == enabled && other.selection == selection && mapEquals(other.edits, edits) && other.custom == custom;

  @override
  int get hashCode => Object.hash(enabled, selection, Object.hashAllUnordered(edits.entries.map((entry) => Object.hash(entry.key, entry.value))), custom);
}

/// The censor settings everyone on this device reads and changes: Settings, the chatbots' censor tools, and the app root that
/// closes Comics and Video Mode while censor is on. Saved on every change.
class CensorState extends ChangeNotifier {
  CensorState(this._defaults)
    : _settings = CensorSettings.load(_defaults),
      _locked = _defaults.boolean(CensorSettings.lockedKey) ?? false,
      _broken = _defaults.boolean(CensorSettings.brokenKey) ?? false;

  /// Set once the app's preferences are open (`TegnalApp`).
  static CensorState? shared;

  final Preferences _defaults;
  CensorSettings _settings;
  bool _locked;
  bool _broken;

  /// Changed through [edit] or [replace], so a hold can refuse a person's write. Saved on every accepted change.
  CensorSettings get settings => _settings;

  bool get enabled => _settings.enabled;

  /// A character is holding the censor. Settings and Undo do not change it until the character lets go, or the person
  /// breaks the hold on purpose.
  bool get locked => _locked;

  /// The person broke the hold. Cleared when a character locks or unlocks.
  bool get broken => _broken;

  /// The person's edit. Ignored while a character holds the censor.
  void edit(CensorSettings value) {
    if (_locked) return;
    _write(value);
  }

  /// A character's change, or the app's own (a model download turning it on): it applies even while the censor is held.
  void replace(CensorSettings value) => _write(value);

  /// The character takes the censor. A hold the person broke is forgotten.
  void hold() => _hold(locked: true, broken: false);

  /// The character gives the censor back.
  void release() => _hold(locked: false, broken: false);

  /// The person opens the lock themselves. The next censor line says so.
  void releaseByPerson() => _hold(locked: false, broken: true);

  void _write(CensorSettings value) {
    if (value == _settings) return;
    _settings = value;
    value.save(_defaults);
    notifyListeners();
  }

  void _hold({required bool locked, required bool broken}) {
    if (locked == _locked && broken == _broken) return;
    _locked = locked;
    _broken = broken;
    _defaults.set(CensorSettings.lockedKey, locked);
    _defaults.set(CensorSettings.brokenKey, broken);
    notifyListeners();
  }
}
