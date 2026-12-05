import 'dart:math' as math;

import 'package:characters/characters.dart';
import 'package:collection/collection.dart';

import '../challenge/challenge_engine.dart';
import '../challenge/challenge_models.dart';
import '../censor/censor_models.dart';
import '../censor/censor_settings.dart';
import '../support/l10n.dart';
import 'chat_models.dart';

// The tools a bot can call (`docs/features/chatbots.md` §4), read from their input. A tool whose input does not read is
// shown as nothing, like one this app does not know; it stays in the history either way.

Map<String, Object?>? _map(Object? value) => value is Map ? value.map((key, value) => MapEntry('$key', value)) : null;
List<String>? _strings(Object? value) => value is List && value.every((item) => item is String) ? value.cast<String>() : null;

/// `exercise`: one drawing exercise, played with Challenge Roulette's timer, counter and reference images — or, with
/// `media: "video"` (§11.2), reference videos found by `query` in video mode.
class ChatExercise {
  const ChatExercise({
    required this.title,
    required this.instruction,
    required this.tags,
    required this.goalKind,
    required this.goalValue,
    this.media,
    this.query,
    this.doneReplies,
    this.skipReplies,
  });
  final String title;
  final String instruction;
  final List<String> tags;

  /// `time` or `count`.
  final String goalKind;
  final int goalValue;

  /// Read from the first §11 builds' stored exercises only: `image` or `video` (then [query] is its references).
  final String? media;

  /// The video search for reference videos; null or empty: none.
  final String? query;

  /// What the person can answer after Done, and after Skip: the card's own (`supports` `replies`). Null or too few: the
  /// app's.
  final List<String>? doneReplies, skipReplies;

  /// The longest reply the server lets a card carry.
  static const maximumReply = 40;

  /// The answers offered after Done (`completed`) or Skip: the card's own three or four, else the app's three.
  List<String> replies({required bool completed}) {
    final own = [
      for (final reply in (completed ? doneReplies : skipReplies) ?? const <String>[])
        if (reply.trim().isNotEmpty && reply.trim().characters.length <= maximumReply) reply.trim(),
    ];
    final unique = <String>[];
    for (final reply in own) {
      if (!unique.contains(reply)) unique.add(reply);
    }
    return unique.length >= 3 ? unique.take(4).toList() : ChatExerciseText.replies(completed: completed);
  }

  String get videoQuery => query?.trim() ?? '';

  /// Reference videos come with it (a query) — §11.2 revised: tags and/or a query, either, both or neither.
  bool get hasVideos => videoQuery.isNotEmpty;

  /// Reference images come with it: tags, or neither tags nor a query (as before §11, the feed without tags).
  bool get hasImages => tags.isNotEmpty || !hasVideos;

  /// Null unless the input has the shape and limits §4 and §11 give (the server checks the same before sending it). Any
  /// atomic tag reads (§11.3); a video exercise needs a query.
  static ChatExercise? parse(Object? input) {
    final map = _map(input);
    final title = map?['title'], instruction = map?['instruction'], tags = _strings(map?['tags']), goal = _map(map?['goal']);
    final kind = goal?['kind'], value = goal?['value'];
    if (title is! String || instruction is! String || tags == null || kind is! String) return null;
    final whole = value is int ? value : (value is double && value == value.roundToDouble() ? value.toInt() : null);
    if (whole == null || title.trim().isEmpty || tags.length > ChatTags.maximum || !tags.every(ChatTags.atomic)) return null;
    switch (kind) {
      case 'time' when whole >= 10 && whole <= 3600:
      case 'count' when whole >= 1 && whole <= 100:
        break;
      default:
        return null;
    }
    final media = map?['media'], query = map?['query'];
    if ((media != null && media is! String) || (query != null && query is! String)) return null;
    final mediaText = media as String?, queryText = query as String?;
    switch (mediaText) {
      case null || 'image':
        break;
      case 'video' when ChatVideos.validQuery(queryText):
        break;
      default:
        return null;
    }
    if ((queryText?.trim().characters.length ?? 0) > ChatVideos.maximumQuery) return null;
    // Answers that do not read are left out: the card keeps working with the app's own.
    return ChatExercise(
      title: title,
      instruction: instruction,
      tags: tags,
      goalKind: kind,
      goalValue: whole,
      media: mediaText,
      query: queryText,
      doneReplies: _strings(map?['done_replies']),
      skipReplies: _strings(map?['skip_replies']),
    );
  }

  ChallengeGoalMode get kind => goalKind == 'count' ? ChallengeGoalMode.count : ChallengeGoalMode.time;

  /// The roulette's mission for this exercise, searching `tags` (the exercise's own, or fewer after [ChatTags.attempts]).
  ChallengeMission mission([List<String>? tags]) {
    final text = instruction.trim().isEmpty ? title : instruction;
    return ChallengeMission(
      selections: [ChallengeOption(text: title, tags: tags ?? this.tags)],
      kind: kind,
      goal: goalValue,
      text: text,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ChatExercise &&
      other.title == title &&
      other.instruction == instruction &&
      const ListEquality<String>().equals(other.tags, tags) &&
      other.goalKind == goalKind &&
      other.goalValue == goalValue &&
      other.media == media &&
      other.query == query;
  @override
  int get hashCode => Object.hash(title, instruction, Object.hashAll(tags), goalKind, goalValue, media, query);
}

/// `images`: a few pictures for the tags, inside the conversation.
class ChatImages {
  const ChatImages({required this.tags, required this.caption});
  final List<String> tags;
  final String caption;

  static ChatImages? parse(Object? input) {
    final map = _map(input);
    final tags = _strings(map?['tags']), caption = map?['caption'];
    if (tags == null || caption is! String || tags.isEmpty || tags.length > ChatTags.maximum || !tags.every(ChatTags.atomic)) return null;
    return ChatImages(tags: tags, caption: caption);
  }
}

/// `videos` (§11.2): a few videos for a search, inside the conversation, from video mode.
class ChatVideos {
  const ChatVideos({required this.query, required this.caption});
  final String query;
  final String caption;

  static const maximumQuery = 80;

  static ChatVideos? parse(Object? input) {
    final map = _map(input);
    final query = map?['query'], caption = map?['caption'];
    if (query is! String || caption is! String || !validQuery(query)) return null;
    return ChatVideos(query: query, caption: caption);
  }

  /// A search the server would send: 1–80 characters once trimmed.
  static bool validQuery(String? query) {
    final trimmed = query?.trim();
    return trimmed != null && trimmed.isNotEmpty && trimmed.characters.length <= maximumQuery;
  }

  @override
  bool operator ==(Object other) => other is ChatVideos && other.query == query && other.caption == caption;
  @override
  int get hashCode => Object.hash(query, caption);
}

/// `choices`: replies offered as buttons under the answer.
class ChatChoices {
  const ChatChoices(this.options);
  final List<String> options;

  static ChatChoices? parse(Object? input) {
    final options = _strings(_map(input)?['options']);
    if (options == null || options.length < 2 || options.length > 4) return null;
    if (!options.every((option) => option.trim().isNotEmpty && option.characters.length <= 80)) return null;
    return ChatChoices(options);
  }
}

abstract final class ChatTags {
  static final _space = RegExp(r'\s');

  /// The challenge's rule: no spaces, `:`, braces, or `-`/`~` in front, so a tag never changes the user's own filters. Since
  /// §11.3 this is the only rule: a tag need not be in the bot's list (an artist's name, say).
  static bool atomic(String tag) =>
      tag.isNotEmpty &&
      tag.characters.length <= 64 &&
      !_space.hasMatch(tag) &&
      !tag.contains(':') &&
      !tag.contains('{') &&
      !tag.contains('}') &&
      !tag.startsWith('-') &&
      !tag.startsWith('~');

  /// The searches to try in order when one finds nothing (§4): all tags, then one fewer from the end each time, down to none.
  /// How many tags a search keeps. The first are the ones a short search falls back to.
  static const maximum = 5;

  /// A window's part tags, then the tags an answer added. When the answer names none of the part tags, the first part
  /// tag is put in front so the kept part is in the picture.
  static List<String> withPart(List<String> part, List<String> extras) {
    final fitting = part.where(atomic).toList(), chosen = extras.where(atomic).toList();
    final result = <String>[];
    if (fitting.isNotEmpty && fitting.every((tag) => !chosen.contains(tag))) result.add(fitting.first);
    for (final tag in chosen) {
      if (!result.contains(tag)) result.add(tag);
    }
    return result.take(maximum).toList();
  }

  static List<List<String>> attempts(List<String> tags) => [for (var count = tags.length; count >= 0; count--) tags.take(count).toList()];

  /// The first attempt `finds` says has images. A search that fails (null) is passed over like an empty one: a server that
  /// allows only two tags to a guest answers three with an error. When none has images, the full list, so the feed
  /// shows its own empty state or error.
  static Future<List<String>> firstWithResults(List<String> tags, Future<bool?> Function(List<String> attempt) finds) async {
    for (final attempt in attempts(tags)) {
      if (await finds(attempt) == true) return attempt;
    }
    return tags;
  }
}

/// How exercise goals and results read in the chat (never the roulette's wording): "5분", "1분 30초", "30초", "3장".
abstract final class ChatExerciseText {
  static String duration(int seconds) {
    final value = seconds < 0 ? 0 : seconds;
    final minutes = value ~/ 60, rest = value % 60;
    if (minutes == 0) return L10n.text('chat.duration.seconds', ['$rest']);
    if (rest == 0) return L10n.text('chat.duration.minutes', ['$minutes']);
    return L10n.text('chat.duration.minutesSeconds', ['$minutes', '$rest']);
  }

  static String count(int value) => L10n.text('chat.count', ['$value']);
  static String goal(ChatExercise exercise) => exercise.kind == ChallengeGoalMode.time ? duration(exercise.goalValue) : count(exercise.goalValue);

  /// The clock face: "4:05", or "1:02:03" past an hour.
  static String clock(int seconds) {
    final value = seconds < 0 ? 0 : seconds;
    final h = value ~/ 3600, m = value ~/ 60 % 60, s = value % 60;
    String two(int n) => n.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '$m:${two(s)}';
  }

  /// The finished marker's line: "완료 · 4분 12초", "완료 · 3/5장", "건너뜀".
  static String summary(ChatExerciseOutcome outcome) {
    if (!outcome.completed) return L10n.text('chat.exercise.skippedShort');
    if (outcome.seconds case final seconds?) return L10n.text('chat.exercise.doneWith', [duration(seconds)]);
    if (outcome.count case final done?) {
      return L10n.text('chat.exercise.doneWith', [
        done == outcome.goal ? count(done) : L10n.text('chat.count.of', ['$done', '${outcome.goal}']),
      ]);
    }
    return L10n.text('chat.exercise.doneShort');
  }

  /// The app's own answers after Done or Skip, for a card that brought none.
  static List<String> replies({required bool completed}) => [
    for (var index = 1; index <= 3; index++) L10n.text('chat.finish.${completed ? 'done' : 'skip'}.$index'),
  ];

  /// What the app tells the coach when the user talked on before the exercise ended. The words go to the server as the
  /// user's message, so the joiners that keep Korean words whole on screen are left out.
  static String note(ChatExerciseOutcome outcome) {
    String plain(String text) => text.replaceAll('⁠', '');
    if (!outcome.completed) return plain(L10n.text('chat.result.skipped'));
    final detail = outcome.seconds != null
        ? duration(outcome.seconds!)
        : outcome.count != null
        ? L10n.text('chat.count.of', ['${outcome.count}', '${outcome.goal}'])
        : '';
    return plain(detail.isEmpty ? L10n.text('chat.result.completed') : L10n.text('chat.result.completedWith', [detail]));
  }
}

// MARK: - censor (§13)

/// `censor` (§13): changes Image Mode's censor on this device. Every field is always there; `same` (and, for the lists, an
/// empty list) leaves a setting as it is, so a small model only names what changes. The layer fields act on `layer`.
class ChatCensor {
  const ChatCensor({
    required this.censor,
    required this.layer,
    required this.layerOn,
    required this.mode,
    required this.effect,
    required this.area,
    required this.strength,
    required this.margin,
    required this.words,
    required this.partsOn,
    required this.partsOff,
    required this.move,
    required this.reset,
  });

  final String censor, layer, layerOn, mode, effect, area, strength, margin, words, move;
  final List<String> partsOn, partsOff;
  final bool reset;

  static const switches = ['on', 'off', 'same'];
  static const layers = ['eyes', 'body', 'exposed', 'feet', 'all'];
  static const modes = ['cover', 'keep', 'same'];
  static const effects = ['mosaic', 'blur', 'black', 'band', 'same'];
  static const areas = ['box', 'circle', 'whole', 'same'];
  static const strengths = ['lower', 'higher', 'same'];
  static const margins = ['smaller', 'larger', 'same'];
  static const moves = ['top', 'bottom', 'same'];

  /// The words the tool uses for parts, and the Settings parts each one switches.
  static const parts = <(String, List<String>)>[
    ('eyes', ['eyes']),
    ('nipples', ['nipples']),
    ('vulva', ['vulva']),
    ('penis', ['penis']),
    ('bare_breasts', ['bareBreasts']),
    ('side_breasts', ['bareSideBreast']),
    ('bare_crotch', ['bareCrotch']),
    ('bare_buttocks', ['bareButtocks']),
    ('chest', ['chest']),
    ('shoulders', ['shoulder']),
    ('belly', ['belly']),
    ('buttocks', ['buttocks']),
    ('hips', ['hip']),
    ('legs_apart', ['legsApart', 'legsApartBare', 'standingSplit', 'standingSplitBare']),
    ('jack_o_pose', ['jackO', 'jackOBehind']),
    ('head', ['head']),
    ('animal_heads', ['catHead', 'foxHead', 'rabbitHead', 'bearHead', 'ponyHead', 'horseHead', 'dragonHead', 'birdHead']),
    ('wings', ['wings']),
    ('animal_body', ['animalBody']),
    ('feet', ['feet']),
  ];

  static List<String> _ids(List<String> names) => [for (final name in names) ...?parts.firstWhereOrNull((part) => part.$1 == name)?.$2];

  /// Null unless every field is there with a value the server would send.
  static ChatCensor? parse(Object? input) {
    final map = input is Map ? input : null;
    if (map == null) return null;
    String? pick(String key, List<String> allowed) => map[key] is String && allowed.contains(map[key]) ? map[key] as String : null;
    List<String>? list(String key) {
      final value = map[key];
      if (value is! List || !value.every((item) => item is String && parts.any((part) => part.$1 == item))) return null;
      return value.cast<String>();
    }

    final censor = pick('censor', switches), layer = pick('layer', layers), layerOn = pick('layer_on', switches);
    final mode = pick('mode', modes), effect = pick('effect', effects), area = pick('area', areas);
    final strength = pick('strength', strengths), margin = pick('margin', margins), move = pick('move', moves);
    final words = map['words'], reset = map['reset'], partsOn = list('parts_on'), partsOff = list('parts_off');
    if (censor == null || layer == null || layerOn == null || mode == null || effect == null || area == null) return null;
    if (strength == null || margin == null || move == null || words is! String || words.characters.length > 200) return null;
    if (reset is! bool || partsOn == null || partsOff == null) return null;
    return ChatCensor(
      censor: censor,
      layer: layer,
      layerOn: layerOn,
      mode: mode,
      effect: effect,
      area: area,
      strength: strength,
      margin: margin,
      words: words,
      partsOn: partsOn,
      partsOff: partsOff,
      move: move,
      reset: reset,
    );
  }

  /// The tool word for a layer: its kind, or its blocks in the tool's part words.
  static String layerName(CensorLayer layer) {
    if (layer.kind case final kind?) return kind;
    final names = <String>[];
    for (final id in layer.blocks) {
      final name = parts.firstWhereOrNull((part) => part.$2.contains(id))?.$1;
      if (name != null && !names.contains(name)) names.add(name);
    }
    return names.isEmpty ? 'layer' : names.join('+');
  }

  /// The recipe the chosen preset or Advanced started from, for `reset`: a preset's own layers, the standard ones for Advanced.
  static CensorRecipe original(CensorSettings settings) => CensorPreset.named(settings.selection)?.recipe ?? CensorPreset.cover;

  /// These settings with the change made to the recipe in use. `canEnable`: a model is downloaded (without one, Censor stays off).
  CensorSettings applied(CensorSettings start, {required bool canEnable}) {
    var settings = start;
    final standard = CensorPreset.cover.layers;
    var layers = [...settings.layers];
    final original = ChatCensor.original(settings);
    if (reset) {
      if (layer == 'all') {
        layers = [...original.layers];
      } else if ([...original.layers, ...standard].firstWhereOrNull((one) => one.kind == layer) case final fresh?) {
        final index = layers.indexWhere((one) => one.kind == layer);
        index < 0 ? layers.add(fresh) : layers[index] = fresh;
      }
    }
    if (censor == 'on') settings = settings.copyWith(enabled: canEnable);
    if (censor == 'off') settings = settings.copyWith(enabled: false);
    int rank(String? kind) {
      final index = standard.indexWhere((one) => one.kind == kind);
      return index < 0 ? 1 << 30 : index;
    }

    final changesLayer = layerOn == 'on' || [mode, effect, area, strength, margin, words].any((value) => value != 'same');
    // A layer the recipe lacks comes from the standard preset when asked to change it.
    if (layer != 'all' && changesLayer && !layers.any((one) => one.kind == layer)) {
      if (standard.firstWhereOrNull((one) => one.kind == layer) case final fresh?) {
        final index = layers.indexWhere((other) => rank(other.kind) > rank(layer));
        layers.insert(index < 0 ? layers.length : index, fresh.copy());
      }
    }
    for (final (index, start) in layers.indexed) {
      if (layer != 'all' && start.kind != layer) continue;
      var one = start;
      if (layerOn != 'same') one = one.copyWith(enabled: layerOn == 'on');
      if (mode != 'same') one = one.copyWith(mode: CensorMode.named(mode));
      if (effect != 'same') one = one.copyWith(effect: CensorEffect.named(effect));
      if (area != 'same') {
        one = one.copyWith(shape: CensorShape.named(area));
        // Choosing an area means a shape of its own: the band would ignore it.
        if (effect == 'same' && one.effect == CensorEffect.band) one = one.copyWith(effect: CensorEffect.black);
      }
      final range = CensorSettings.strengthRange, marginRange = CensorSettings.marginRange;
      if (strength == 'higher') one = one.copyWith(strength: math.min(range.max, one.strength * 1.5));
      if (strength == 'lower') one = one.copyWith(strength: math.max(range.min, one.strength / 1.5));
      if (margin == 'larger') one = one.copyWith(margin: math.min(marginRange.max, one.margin + 0.02));
      if (margin == 'smaller') one = one.copyWith(margin: math.max(marginRange.min, one.margin - 0.02));
      if (words != 'same') one = one.copyWith(text: words.split(RegExp(r'[\r\n]+')).join(' ').characters.take(CensorSettings.maximumText).toString());
      if (one.mode == CensorMode.keep && one.shape == CensorShape.whole) one = one.copyWith(shape: CensorShape.box);
      layers[index] = one;
    }
    final on = _ids(partsOn);
    final off = _ids(partsOff).toSet().difference(on.toSet());
    // Off: no layer covers the part. On: back in the layer that has it in the standard preset (its kind), or the first covering layer.
    layers = [
      for (final one in layers)
        one.blocks.any(off.contains)
            ? one.copyWith(
                blocks: [
                  for (final id in one.blocks)
                    if (!off.contains(id)) id,
                ],
              )
            : one,
    ];
    for (final id in on) {
      if (layers.any((one) => one.enabled && one.blocks.contains(id))) continue;
      final kind = standard.firstWhereOrNull((one) => one.blocks.contains(id))?.kind;
      var index = kind == null ? -1 : layers.indexWhere((one) => one.kind == kind);
      if (index < 0) index = layers.indexWhere((one) => one.enabled && one.mode == CensorMode.cover);
      if (index >= 0) {
        layers[index] = layers[index].copyWith(blocks: [...layers[index].blocks, id], enabled: true);
      } else if (standard.firstWhereOrNull((one) => one.kind == kind) case final fresh?) {
        layers.add(fresh.copy().copyWith(blocks: [id]));
      }
    }
    if (move != 'same' && layer != 'all') {
      final index = layers.indexWhere((one) => one.kind == layer);
      if (index >= 0) {
        final moving = layers.removeAt(index);
        move == 'top' ? layers.insert(0, moving) : layers.add(moving);
      }
    }
    return settings.withLayers(layers);
  }

  /// The settings as the model reads them back in the tool's result: on or off, the preset, then each layer, top first.
  static String describe(CensorSettings settings, {required bool missingModels}) {
    var text = 'Censor ${settings.enabled ? 'on' : 'off'}. Preset ${settings.selection}${settings.isEdited(settings.selection) ? ' (changed)' : ''}.';
    if (missingModels) text += ' Models not downloaded, so it cannot be on yet; the card offers the download.';
    final layers = settings.layers;
    text +=
        ' Layers, top first: ${[
          for (final one in layers) ['${layerName(one)} ${one.enabled ? 'on' : 'off'}', one.mode.name, one.effect.name, if (one.effect != CensorEffect.band) one.effectiveShape.name, if (one.effect.hasStrength) 'strength ${(one.strength * 100).round()}%', 'margin ${(one.margin * 100).round()}%', if (one.overlayText.isNotEmpty) 'words "${one.overlayText}"'].join(', '),
        ].join('; ')}.';
    final used = {
      for (final one in layers)
        if (one.enabled) ...one.blocks,
    };
    final off = [
      for (final part in parts)
        if (part.$2.every((id) => !used.contains(id))) part.$1,
    ];
    if (off.isNotEmpty) text += ' Parts in no layer: ${off.join(', ')}.';
    return text;
  }
}

/// `censor_preset` (§13.2): picks one of the presets and changes it broadly. Every field is always there; `same` leaves a
/// setting as it is. Effect, strength and words act on every layer of the preset in use.
class ChatCensorPreset {
  const ChatCensorPreset({required this.preset, required this.effect, required this.strength, required this.margin, required this.words});
  final String preset, effect, strength, margin, words;

  static final presets = [for (final preset in CensorPreset.all) preset.id, ...CensorPreset.renamed.keys, CensorPreset.customID, 'off', 'same'];
  static const effects = ['mosaic', 'blur', 'black', 'same'];
  static const strengths = ['lower', 'higher', 'same'];
  static const margins = ['smaller', 'larger', 'same'];

  /// Null unless every field is there with a value the server would send.
  static ChatCensorPreset? parse(Object? input) {
    final map = input is Map ? input : null;
    if (map == null) return null;
    final preset = map['preset'], effect = map['effect'], strength = map['strength'], margin = map['margin'], words = map['words'];
    if (preset is! String || !presets.contains(preset) || effect is! String || !effects.contains(effect)) return null;
    if (strength is! String || !strengths.contains(strength) || margin is! String || !margins.contains(margin)) return null;
    if (words is! String || words.characters.length > 200) return null;
    return ChatCensorPreset(preset: preset, effect: effect, strength: strength, margin: margin, words: words);
  }

  CensorSettings applied(CensorSettings start, {required bool canEnable}) {
    var settings = start;
    switch (preset) {
      case 'off':
        settings = settings.copyWith(enabled: false);
      case 'same':
        break;
      default:
        settings = settings.copyWith(selection: CensorPreset.renamed[preset] ?? preset, enabled: canEnable);
    }
    final range = CensorSettings.strengthRange;
    final margins = CensorSettings.marginRange;
    // Words go on the eye band when the window has one, else over everything it covers.
    final banded = settings.layers.any((layer) => layer.effect == CensorEffect.band);
    final switched = CensorEffect.named(effect);
    final layers = [
      for (final start in settings.layers)
        () {
          var one = start;
          // A switch of effect starts that effect at its own strength; higher or lower then moves from there.
          if (effect != 'same' && one.effect != CensorEffect.band && switched != null && switched != one.effect) {
            one = one.copyWith(effect: switched, strength: switched.defaultStrength);
          }
          if (strength == 'higher') one = one.copyWith(strength: math.min(range.max, one.strength * 1.5));
          if (strength == 'lower') one = one.copyWith(strength: math.max(range.min, one.strength / 1.5));
          // The margin is the room around the kept part; what a window covers on top keeps its own.
          if (margin == 'larger' && one.mode == CensorMode.keep) one = one.copyWith(margin: math.min(margins.max, one.margin + 0.02));
          if (margin == 'smaller' && one.mode == CensorMode.keep) one = one.copyWith(margin: math.max(margins.min, one.margin - 0.02));
          if (words != 'same' && (!banded || one.effect == CensorEffect.band)) {
            one = one.copyWith(text: words.split(RegExp(r'[\r\n]+')).join(' ').characters.take(CensorSettings.maximumText).toString());
          }
          return one;
        }(),
    ];
    return settings.withLayers(layers);
  }

  /// One line saying how the censor is set now, sent with every request to a bot with a censor tool and returned by this tool.
  /// The hold is named just after the preset, so it stays if the line is cut at 300 characters.
  static String state(CensorSettings settings, {required bool missingModels, bool locked = false, bool broken = false}) {
    var text = 'Image censor ${settings.enabled ? 'on' : 'off'}, preset ${settings.selection}${settings.isEdited(settings.selection) ? ' (changed)' : ''}';
    if (locked) {
      text += ', locked';
    } else if (broken) {
      text += ', the person unlocked it';
    }
    final search = CensorPreset.named(settings.selection)?.tags ?? const <String>[];
    if (search.isNotEmpty) text += ', part tags ${search.join(', ')}';
    final used = [
      for (final layer in settings.layers)
        if (layer.enabled && layer.blocks.isNotEmpty) layer,
    ];
    final effects = <String>[];
    for (final layer in used) {
      if (!effects.contains(layer.effect.name)) effects.add(layer.effect.name);
    }
    if (effects.isNotEmpty) text += ', effects ${effects.join('/')}';
    final window = used.where((layer) => layer.mode == CensorMode.keep).firstOrNull;
    if (window != null) {
      text += ', strength ${(window.strength * 100).round()}%, margin ${(window.margin * 100).round()}%';
    }
    final words = {
      for (final layer in used)
        if (layer.overlayText.isNotEmpty) layer.overlayText,
    }.toList()..sort();
    if (words.isNotEmpty) text += ', words "${words.first}"';
    text += '.';
    if (missingModels) text += ' Models not downloaded, so it cannot be on yet; the card offers the download.';
    return text;
  }
}

/// What a censor tool did on this device, kept with the tool so its card can show it and undo it.
class ChatCensorRecord {
  ChatCensorRecord({required this.before, required this.needsModels, this.undone = false});

  /// The settings before the change; null in records an older build kept, which have no Undo.
  final CensorSettings? before;

  /// Censor was asked to turn on but no model is downloaded: the card offers the download.
  final bool needsModels;

  /// The person undid the change from the card.
  bool undone;

  static ChatCensorRecord? parse(Object? json) {
    if (json is! Map) return null;
    return ChatCensorRecord(before: CensorSettings.fromJson(json['before']), needsModels: json['needsModels'] == true, undone: json['undone'] == true);
  }

  Map<String, Object?> toJson() => {'before': ?before?.toJson(), 'needsModels': needsModels, 'undone': undone};
}

/// `censor_lock`: the character holds the censor, or gives it back. `same` leaves the hold as it is. The person cannot
/// change a held censor; the character's other censor tools still can.
class ChatCensorLock {
  const ChatCensorLock(this.lock);
  final String lock;
  static const values = ['on', 'off', 'same'];

  static ChatCensorLock? parse(Object? input) {
    final lock = input is Map ? input['lock'] : null;
    return lock is String && values.contains(lock) ? ChatCensorLock(lock) : null;
  }
}

/// Applies a censor tool to this device's settings (`CensorState`).
abstract final class ChatCensorTool {
  /// The tool's result for the model and the record for its card; null when the input does not read or there is no censor.
  static ({String result, ChatCensorRecord record})? apply(String tool, Object? input, {CensorState? state, CensorModelStore? models}) {
    final censorState = state ?? CensorState.shared, store = models ?? CensorModelStore.shared;
    if (censorState == null) return null;
    if (tool == ChatCapability.censorLock.wire) {
      final change = ChatCensorLock.parse(input);
      if (change == null) return null;
      switch (change.lock) {
        case 'on':
          censorState.hold();
        case 'off':
          censorState.release();
      }
      return (result: _line(censorState), record: ChatCensorRecord(before: null, needsModels: false));
    }
    final before = censorState.settings;
    final canEnable = store != null && store.installed.isNotEmpty;
    final CensorSettings after;
    final bool asksOn, preset = tool == ChatCapability.censorPreset.wire;
    if (preset) {
      final change = ChatCensorPreset.parse(input);
      if (change == null) return null;
      after = change.applied(before, canEnable: canEnable);
      asksOn = change.preset != 'off' && change.preset != 'same';
    } else {
      final change = ChatCensor.parse(input);
      if (change == null) return null;
      after = change.applied(before, canEnable: canEnable);
      asksOn = change.censor == 'on';
    }
    censorState.replace(after);
    final needsModels = asksOn && !canEnable;
    return (
      result: preset ? _line(censorState, missingModels: needsModels) : ChatCensor.describe(after, missingModels: needsModels),
      record: ChatCensorRecord(before: before, needsModels: needsModels),
    );
  }

  /// A character's task starts: she takes the censor, and turns it on when a model is here. A window she chose while the
  /// censor was off (or one only kept as the selection) covers nothing until then.
  static void hold({CensorState? state, required bool canEnable}) {
    final censorState = state ?? CensorState.shared;
    if (censorState == null) return;
    if (canEnable && !censorState.settings.enabled) censorState.replace(censorState.settings.copyWith(enabled: true));
    censorState.hold();
  }

  /// The line sent with requests (§13.3).
  static String? state({CensorState? state}) {
    final censorState = state ?? CensorState.shared;
    return censorState == null ? null : _line(censorState);
  }

  /// The card's Undo: the settings before, and a result that tells the model so. A held censor stays as it is.
  static String undo(ChatCensorRecord record, {CensorState? state}) {
    final censorState = state ?? CensorState.shared!;
    if (censorState.locked) return 'The censor is locked, so this was not undone. ${_line(censorState)}';
    if (record.before case final before?) censorState.replace(before);
    return 'The person undid this change. ${_line(censorState)}';
  }

  static String _line(CensorState state, {bool missingModels = false}) =>
      ChatCensorPreset.state(state.settings, missingModels: missingModels, locked: state.locked, broken: state.broken);
}
