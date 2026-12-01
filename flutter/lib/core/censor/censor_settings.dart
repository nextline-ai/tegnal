import 'dart:convert';

import 'package:characters/characters.dart';
import 'package:flutter/foundation.dart';

import '../support/l10n.dart';
import '../support/preferences.dart';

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
}

/// One model's settings (`CensorLayer`). Layers are drawn from the bottom up, so a higher layer's effect lies over a lower one's.
@immutable
class CensorLayer {
  const CensorLayer({
    required this.modelID,
    this.enabled = true,
    this.mode = CensorMode.cover,
    this.effect = CensorEffect.mosaic,
    this.shape = CensorShape.box,
    this.strength = CensorSettings.defaultStrength,
    this.margin = CensorSettings.defaultMargin,
    this.disabledParts = const {},
    this.text = '',
    this.textSize = CensorSettings.defaultTextSize,
  });

  final String modelID;
  final bool enabled;
  final CensorMode mode;
  final CensorEffect effect;
  final CensorShape shape;

  /// Mosaic block or blur radius, as a share of the image's longer side.
  final double strength;

  /// How far each find reaches past the part, as a share of the image's longer side. In Keep mode it widens what stays visible.
  final double margin;

  /// Parts switched off. Everything else, including classes no part names, counts.
  final Set<String> disabledParts;

  /// Words repeated in rows over the covered area (along each bar with the band); empty for none.
  final String text;

  /// The words' height as a share of the image's longer side. The band fits them to its bar instead.
  final double textSize;

  CensorLayer copyWith({
    bool? enabled,
    CensorMode? mode,
    CensorEffect? effect,
    CensorShape? shape,
    double? strength,
    double? margin,
    Set<String>? disabledParts,
    String? text,
    double? textSize,
  }) => CensorLayer(
    modelID: modelID,
    enabled: enabled ?? this.enabled,
    mode: mode ?? this.mode,
    effect: effect ?? this.effect,
    shape: shape ?? this.shape,
    strength: strength ?? this.strength,
    margin: margin ?? this.margin,
    disabledParts: disabledParts ?? this.disabledParts,
    text: text ?? this.text,
    textSize: textSize ?? this.textSize,
  );

  /// Model classes this layer leaves out.
  Set<String> get excludedClassNames => {
    for (final part in CensorPart.catalog)
      if (disabledParts.contains(part.id)) ...part.classNames,
  };

  /// Whole Image has no meaning when keeping parts; such a layer keeps boxes.
  CensorShape get effectiveShape => mode == CensorMode.keep && shape == CensorShape.whole ? CensorShape.box : shape;

  /// The repeated words, trimmed and kept to one line.
  String get overlayText {
    final line = text.split(RegExp(r'[\r\n]+')).join(' ').trim();
    return line.characters.take(CensorSettings.maximumText).toString();
  }

  Map<String, Object?> toJson() => {
    'modelID': modelID,
    'enabled': enabled,
    'mode': mode.name,
    'effect': effect.name,
    'shape': shape.name,
    'strength': strength,
    'margin': margin,
    'disabledParts': disabledParts.toList()..sort(),
    'text': text,
    'textSize': textSize,
  };

  /// Missing or wrong values keep their defaults, so layers saved by an older build still read.
  static CensorLayer? fromJson(Object? json) {
    if (json is! Map || json['modelID'] is! String) return null;
    double share(Object? value, double fallback, ({double min, double max}) range) =>
        (value is num ? value.toDouble() : fallback).clamp(range.min, range.max);
    return CensorLayer(
      modelID: json['modelID'] as String,
      enabled: json['enabled'] is bool ? json['enabled'] as bool : true,
      mode: CensorMode.named(json['mode']) ?? CensorMode.cover,
      effect: CensorEffect.named(json['effect']) ?? CensorEffect.mosaic,
      shape: CensorShape.named(json['shape']) ?? CensorShape.box,
      strength: share(json['strength'], CensorSettings.defaultStrength, CensorSettings.strengthRange),
      margin: share(json['margin'], CensorSettings.defaultMargin, CensorSettings.marginRange),
      disabledParts: {
        if (json['disabledParts'] is List)
          for (final part in json['disabledParts'] as List)
            if (part is String) part,
      },
      text: json['text'] is String ? (json['text'] as String).characters.take(CensorSettings.maximumText).toString() : '',
      textSize: share(json['textSize'], CensorSettings.defaultTextSize, CensorSettings.textSizeRange),
    );
  }

  /// Changes whenever this layer would draw differently.
  String get signature {
    if (!enabled) return '$modelID:off';
    final strengthKey = effect.hasStrength ? (strength * 1000).round() : 0;
    final shapeKey = effect == CensorEffect.band ? 'band' : effectiveShape.name;
    final words = overlayText.isEmpty ? '' : ':${base64.encode(utf8.encode(overlayText))}:${effect == CensorEffect.band ? 0 : (textSize * 1000).round()}';
    return '$modelID:${mode.name}:${effect.name}:$shapeKey:$strengthKey:${(margin * 1000).round()}:${(disabledParts.toList()..sort()).join(',')}$words';
  }

  @override
  bool operator ==(Object other) => other is CensorLayer && jsonEncode(toJson()) == jsonEncode(other.toJson());

  @override
  int get hashCode => jsonEncode(toJson()).hashCode;
}

/// Image Mode's censor choices, kept with Image Mode's other preferences on this device (`CensorSettings`).
@immutable
class CensorSettings {
  const CensorSettings({this.enabled = false, this.layers = defaultLayers});

  static const enabledKey = 'censor.enabled';
  static const layersKey = 'censor.layers';

  static const strengthRange = (min: 0.01, max: 0.12);
  static const defaultStrength = 0.03;
  static const marginRange = (min: 0.0, max: 0.25);
  static const defaultMargin = 0.03;
  static const textSizeRange = (min: 0.015, max: 0.1);
  static const defaultTextSize = 0.035;
  static const maximumText = 40;

  /// A part counts as found from this score up, unless a model's listing sets its own: far below what model authors
  /// suggest, since a missed part shows what should be covered while a false find only covers a little more.
  static const threshold = 0.15;

  /// Overlapping finds of the same part above this overlap are one find.
  static const overlap = 0.7;

  /// The published models' layers as they start, top first: a band across the eyes over a mosaic of body areas over
  /// round mosaics of exposed parts.
  static const defaultLayers = [
    CensorLayer(modelID: 'deepghs-eye-v1-n', effect: CensorEffect.band, shape: CensorShape.box, margin: 0.01),
    CensorLayer(modelID: 'booru-yolo-aa22', effect: CensorEffect.mosaic, shape: CensorShape.box, margin: 0.02),
    CensorLayer(modelID: 'deepghs-censor-v1-n', effect: CensorEffect.mosaic, shape: CensorShape.circle, margin: 0.03),
    CensorLayer(modelID: 'foot-anime-v3', effect: CensorEffect.mosaic, shape: CensorShape.box, margin: 0.02),
  ];

  final bool enabled;

  /// Top first. Models without a saved layer get one in [layersFor].
  final List<CensorLayer> layers;

  CensorSettings copyWith({bool? enabled, List<CensorLayer>? layers}) =>
      CensorSettings(enabled: enabled ?? this.enabled, layers: layers ?? this.layers);

  static CensorSettings load(Preferences defaults) {
    var layers = defaultLayers;
    final saved = defaults.string(layersKey);
    if (saved != null) {
      try {
        final list = jsonDecode(saved);
        if (list is List) layers = [for (final item in list) ?CensorLayer.fromJson(item)];
      } on FormatException {
        // A damaged value reads as the defaults.
      }
    }
    return CensorSettings(enabled: defaults.boolean(enabledKey) ?? false, layers: layers);
  }

  void save(Preferences defaults) {
    defaults.set(enabledKey, enabled);
    defaults.set(layersKey, jsonEncode([for (final layer in layers) layer.toJson()]));
  }

  /// The layers for these models, top first: saved ones in their order, then any model without one, at its default place
  /// when it has one.
  List<CensorLayer> layersFor(List<String> modelIDs) {
    final result = [
      for (final layer in layers)
        if (modelIDs.contains(layer.modelID)) layer,
    ];
    final order = [for (final layer in defaultLayers) layer.modelID];
    int rank(String id) => order.contains(id) ? order.indexOf(id) : order.length;
    for (final id in modelIDs) {
      if (result.any((layer) => layer.modelID == id)) continue;
      final layer = defaultLayers.where((layer) => layer.modelID == id).firstOrNull ?? CensorLayer(modelID: id);
      final index = result.indexWhere((other) => rank(other.modelID) > rank(id));
      result.insert(index < 0 ? result.length : index, layer);
    }
    return result;
  }

  CensorLayer layer(String modelID) =>
      layers.where((layer) => layer.modelID == modelID).firstOrNull ??
      defaultLayers.where((layer) => layer.modelID == modelID).firstOrNull ??
      CensorLayer(modelID: modelID);

  CensorSettings update(CensorLayer layer) {
    final index = layers.indexWhere((other) => other.modelID == layer.modelID);
    final next = [...layers];
    if (index < 0) {
      next.add(layer);
    } else {
      next[index] = layer;
    }
    return copyWith(layers: next);
  }

  /// Changes whenever the covered picture would change, so cached results are not reused across it.
  String get signature => [for (final layer in layers) layer.signature].join('|');

  @override
  bool operator ==(Object other) => other is CensorSettings && other.enabled == enabled && listEquals(other.layers, layers);

  @override
  int get hashCode => Object.hash(enabled, Object.hashAll(layers));
}

/// The censor settings everyone on this device reads and changes: Settings, the chatbots' censor tool, and the app root that
/// closes Comics and Video Mode while censor is on. Saved on every change.
class CensorState extends ChangeNotifier {
  CensorState(this._defaults) : _settings = CensorSettings.load(_defaults);

  /// Set once the app's preferences are open (`TegnalApp`).
  static CensorState? shared;

  final Preferences _defaults;
  CensorSettings _settings;

  CensorSettings get settings => _settings;
  set settings(CensorSettings value) {
    if (value == _settings) return;
    _settings = value;
    value.save(_defaults);
    notifyListeners();
  }

  bool get enabled => _settings.enabled;
}
