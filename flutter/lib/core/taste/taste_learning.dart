import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../content/manga_urls.dart';
import '../support/l10n.dart';
import '../support/swift_json.dart';
import 'recommendation_service.dart';
import 'taste_models.dart';
import 'taste_recap.dart';

/// Why a work was chosen, in terms a person can check against their own activity.
sealed class RecommendationWhy {
  const RecommendationWhy();

  /// SF Symbol name of the reason's icon.
  String get icon => switch (this) {
    WhyTaste() => 'heart',
    WhyRecent() => 'flame',
    WhyHidden() => 'sparkles',
    WhyComeback() => 'arrow.uturn.backward',
    WhyPair() => 'link',
    WhyPerson() => 'paintpalette',
    WhyNovel() => 'safari',
    WhySimilar() => 'square.on.square',
    WhyPopular() => 'chart.line.uptrend.xyaxis',
  };

  /// A few words that fit under a card.
  String get label => switch (this) {
    WhyTaste(:final tag) ||
    WhyRecent(:final tag) ||
    WhyHidden(:final tag) ||
    WhyComeback(:final tag) ||
    WhyNovel(:final tag) ||
    WhySimilar(:final tag) => RecapText.tag(tag),
    WhyPair(:final first, :final second) => '${RecapText.tag(first)} × ${RecapText.tag(second)}',
    WhyPerson(:final name) => RecapText.capitalized(RecapText.tag(name)),
    WhyPopular() => L10n.text('Popular now'),
  };

  /// The full sentence, drawn only from counted facts.
  String get sentence => switch (this) {
    WhyTaste(:final tag) => L10n.text('You often save works tagged %@.', [RecapText.tag(tag)]),
    WhyRecent(:final tag) => L10n.text('You have been saving %@ lately.', [RecapText.tag(tag)]),
    WhyHidden(:final tag) => L10n.text('You keep saving %@ without searching for it.', [RecapText.tag(tag)]),
    WhyComeback(:final tag) => L10n.text("You loved %@ before and haven't visited in a while.", [RecapText.tag(tag)]),
    WhyPair(:final first, :final second) => L10n.text('%@ and %@ often appear together in what you save.', [RecapText.tag(first), RecapText.tag(second)]),
    WhyPerson(:final name, :final count) => L10n.text('You saved %@ works by %@.', ['$count', RecapText.capitalized(RecapText.tag(name))]),
    WhyNovel(:final tag) => L10n.text('A step outside your usual taste, by way of %@.', [RecapText.tag(tag)]),
    WhySimilar(:final tag) => L10n.text('Close to the work you picked, through %@.', [RecapText.tag(tag)]),
    WhyPopular() => L10n.text('Popular on this site while we learn your taste.'),
  };
}

class WhyTaste extends RecommendationWhy {
  const WhyTaste(this.tag);
  final String tag;
  @override
  bool operator ==(Object other) => other is WhyTaste && other.tag == tag;
  @override
  int get hashCode => Object.hash('taste', tag);
}

class WhyRecent extends RecommendationWhy {
  const WhyRecent(this.tag);
  final String tag;
  @override
  bool operator ==(Object other) => other is WhyRecent && other.tag == tag;
  @override
  int get hashCode => Object.hash('recent', tag);
}

class WhyHidden extends RecommendationWhy {
  const WhyHidden(this.tag);
  final String tag;
  @override
  bool operator ==(Object other) => other is WhyHidden && other.tag == tag;
  @override
  int get hashCode => Object.hash('hidden', tag);
}

class WhyComeback extends RecommendationWhy {
  const WhyComeback(this.tag);
  final String tag;
  @override
  bool operator ==(Object other) => other is WhyComeback && other.tag == tag;
  @override
  int get hashCode => Object.hash('comeback', tag);
}

class WhyPair extends RecommendationWhy {
  const WhyPair(this.first, this.second);
  final String first;
  final String second;
  @override
  bool operator ==(Object other) => other is WhyPair && other.first == first && other.second == second;
  @override
  int get hashCode => Object.hash('pair', first, second);
}

class WhyPerson extends RecommendationWhy {
  const WhyPerson(this.name, this.role, this.count);
  final String name;
  final RecapRole role;
  final int count;
  @override
  bool operator ==(Object other) => other is WhyPerson && other.name == name && other.role == role && other.count == count;
  @override
  int get hashCode => Object.hash('person', name, role, count);
}

class WhyNovel extends RecommendationWhy {
  const WhyNovel(this.tag);
  final String tag;
  @override
  bool operator ==(Object other) => other is WhyNovel && other.tag == tag;
  @override
  int get hashCode => Object.hash('novel', tag);
}

class WhySimilar extends RecommendationWhy {
  const WhySimilar(this.tag);
  final String tag;
  @override
  bool operator ==(Object other) => other is WhySimilar && other.tag == tag;
  @override
  int get hashCode => Object.hash('similar', tag);
}

class WhyPopular extends RecommendationWhy {
  const WhyPopular();
  @override
  bool operator ==(Object other) => other is WhyPopular;
  @override
  int get hashCode => 'popular'.hashCode;
}

enum RecommendationFactorKind { tag, person, boosted, reduced, fresh }

/// One line of the explanation sheet. `strength` is relative within a work.
class RecommendationFactor {
  const RecommendationFactor({required this.kind, required this.name, required this.key, required this.strength});
  final RecommendationFactorKind kind;
  final String name;
  final String key;
  final double strength;
  String get id => kind.name + key;
}

/// A temporary lens over the feed. It never changes what the profile has learned.
class TasteFocus {
  const TasteFocus({required this.seed, required this.why});
  final TasteTag seed;
  final RecommendationWhy why;

  @override
  bool operator ==(Object other) => other is TasteFocus && other.seed.id == seed.id && other.why == why;
  @override
  int get hashCode => Object.hash(seed.id, why);
}

class TasteLearnedTag {
  TasteLearnedTag({required this.source, required this.name, required this.weight, this.saves = 0, this.recent = 0});
  String source;
  String name;

  /// Recency-weighted evidence. Saves count most, then finished and long views.
  double weight;
  int saves;
  int recent;
  String get id => TasteControl.tagKey(source: source, tag: name);
}

class TasteLearnedPerson {
  TasteLearnedPerson({required this.source, required this.name, required this.role, required this.weight, this.saves = 0});
  String source;
  String name;
  RecapRole role;
  double weight;
  int saves;
  String get id => role.name + TasteControl.tagKey(source: source, tag: name);
  String get query {
    final spoken = name.replaceAll(' ', '_');
    return source == MangaUrls.source ? '${role.name}:$spoken' : spoken;
  }

  String get key => TasteControl.tagKey(source: source, tag: query);
}

enum TasteShelfKind { recent, person, pair, hidden, comeback }

/// A named row of the Smart tab. Every shelf states why it exists.
class TasteShelfPlan {
  const TasteShelfPlan({required this.kind, required this.source, required this.seed, required this.why});
  final TasteShelfKind kind;
  final String source;
  final TasteTag seed;
  final RecommendationWhy why;
  String get id => kind.name + seed.id;
  String get title => switch (why) {
    WhyRecent(:final tag) || WhyHidden(:final tag) => RecapText.tag(tag),
    WhyPerson(:final name) => RecapText.capitalized(RecapText.tag(name)),
    WhyPair(:final first, :final second) => '${RecapText.tag(first)} × ${RecapText.tag(second)}',
    WhyComeback(:final tag) => L10n.text('Back to %@', [RecapText.tag(tag)]),
    _ => why.label,
  };
}

/// Every weight of the taste model in one place. iOS's `TasteWeights` holds the same
/// numbers; both apps' tests pin the results. Reasoning: docs/features/taste-algorithm.md.
abstract final class TasteWeights {
  /// A dislike fades more slowly than a like: half its pull after three months.
  static const dislikeHalfLife = 90.0;

  /// Not interested lands mostly on who made the work.
  static const artistShare = 0.8;

  /// A circle beside named artists; with no artist named, the circle takes `artistShare`.
  static const groupShare = 0.3;
  static const seriesShare = 0.15;
  static const characterShare = 0.05;

  /// Per tag and per *further* artist: the first artist behind a disliked tag adds nothing.
  static const tagShare = 0.15;

  /// A comic opened and left on its first page, by an artist never read or saved.
  static const bounce = 0.1;

  /// Fewer pages than this was not a read.
  static const readPages = 2;

  /// Later readings of a work add this share of a first reading, at most `rereads` times.
  static const reread = 0.35;
  static const rereads = 2;

  /// Image viewing: only deliberate actions count; a bare view is worth nothing.
  static const actions = {'zoom': 0.2, 'download': 0.5, 'share': 0.5};
  static const actionCap = 0.7;

  /// How much an everywhere tag is discounted (1 would discount it to nothing).
  static const ubiquity = 0.8;

  /// Credits that name nobody in particular.
  static const anonymous = {'anonymous', 'unknown', 'unknown_artist', 'artist_request', 'original'};

  // Ideas taken from X's open recommender (2026-12-01): several actions predicted per
  // candidate, the latest actions as their own input, shown-but-ignored fatigue and an
  // author decay down to a floor. The numbers are judgement, not fitted.
  /// Per-author action estimates lean on the mode's average as this many works.
  static const actionPrior = 4.0;

  /// Each action's lift over the mode's average: saving, reading through (comics) or acting
  /// on an image, and leaving a comic on its first page.
  static const saveWeight = 1.2;
  static const readWeight = 0.8;
  static const bounceWeight = 1.0;

  /// A comic reading counts as read through when finished or this deep.
  static const readThrough = 0.8;

  /// Current interest: the last positive actions, fading by half every three days.
  static const sessionLength = 20;
  static const sessionHalfLife = 3.0;
  static const sessionWeight = 0.6;

  /// Works shown on screen stay out of the feed this many days; at most this many are kept.
  static const shownDays = 7.0;
  static const shownLimit = 2000;

  /// How long a showing of an artist's work is remembered (half-life, days).
  static const exposureHalfLife = 14.0;

  /// Fatigue: showings that cost nothing, showings forgiven per work opened, and the curve.
  static const fatigueFree = 2.0;
  static const fatiguePerOpen = 3.0;
  static const fatigueScale = 4.0;
  static const fatigueWeight = 0.5;

  /// Feed order: each earlier pick by the same artist multiplies relevance by `authorDecay`,
  /// never below `authorFloor`.
  static const authorDecay = 0.6;
  static const authorFloor = 0.25;

  /// A discovery slot leans toward an artist the person has never met.
  static const newAuthorBoost = 0.1;

  /// How much the saved library's tag match (the recommender before 2026-12) still counts.
  /// Lowered on purpose so current interest and per-artist actions lead.
  static const libraryMatch = 0.5;

  /// Putting a work in the reading list: interest, less than a save.
  static const queueAdd = 0.4;

  /// Reading or saving a work after putting it in the reading list: a deliberate return,
  /// added on top of the reading or save itself, once each.
  static const queueReturn = 0.3;

  /// A comic reading's worth: zero below two pages, then depth, pace and finishing.
  static double read(TasteDwell dwell) {
    if (dwell.pages < readPages) return 0;
    final total = dwell.total;
    final depth = total != null ? math.min(1.0, dwell.pages / math.max(readPages, total)) : math.min(1.0, dwell.pages / 24);
    final pace = math.min(1.0, dwell.seconds / 45);
    return pace * (0.2 + 0.4 * depth + (dwell.finished ? 0.2 : 0));
  }

  /// An image viewing's worth: only what was done with it.
  static double image(TasteDwell dwell) {
    final names = {...?dwell.actions}.toList()..sort();
    return math.min(actionCap, names.fold(0.0, (sum, name) => sum + (actions[name] ?? 0)));
  }
}

/// The parts of a work a signal can land on. Credits come from the work's own record
/// (`TasteItem.credits`), the saved library, namespaced comics tags and, on image sites,
/// tags that are known artist names. Everything else is a plain tag.
class TasteFacets {
  TasteFacets._(this.artists, this.groups, this.series, this.characters, this.tags, this.author);

  factory TasteFacets({
    required String key,
    required TasteItem item,
    required List<String> tags,
    RecapWorkInfo? library,
    Set<String> knownArtists = const {},
  }) {
    final artists = <String>[], groups = <String>[], series = <String>[], characters = <String>[];
    void add(List<String> list, String name) {
      final value = TasteTagPolicy.normalize(name);
      if (value.isNotEmpty && !TasteWeights.anonymous.contains(value) && !list.contains(value)) list.add(value);
    }

    for (final credit in item.credits ?? const <String>[]) {
      final colon = credit.indexOf(':');
      if (colon < 0) continue;
      final name = credit.substring(colon + 1);
      switch (credit.substring(0, colon)) {
        case 'artist':
          add(artists, name);
        case 'series':
          add(series, name);
        case 'character':
          add(characters, name);
        case 'group':
          add(groups, name);
      }
    }
    for (final name in library?.artists ?? const <String>[]) {
      add(artists, name);
    }
    for (final name in library?.series ?? const <String>[]) {
      add(series, name);
    }
    for (final name in library?.characters ?? const <String>[]) {
      add(characters, name);
    }
    final plain = <String>[];
    for (final tag in tags) {
      final colon = tag.indexOf(':');
      if (colon >= 0) {
        final name = tag.substring(colon + 1);
        final handled = switch (tag.substring(0, colon)) {
          'artist' => artists,
          'group' => groups,
          'series' || 'parody' => series,
          'character' => characters,
          _ => null,
        };
        if (handled != null) {
          add(handled, name);
          continue;
        }
      }
      if (knownArtists.contains(tag)) {
        add(artists, tag);
        continue;
      }
      plain.add(tag);
    }
    final credited = {...artists, ...series, ...characters, ...groups};
    final author = artists.isNotEmpty
        ? 'artist:${([...artists]..sort()).join(',')}'
        : groups.isNotEmpty
        ? 'group:${([...groups]..sort()).join(',')}'
        : 'work:$key';
    return TasteFacets._(artists, groups, series, characters, plain.where((tag) => !credited.contains(tag)).toList(), author);
  }

  final List<String> artists;
  final List<String> groups;
  final List<String> series;
  final List<String> characters;
  final List<String> tags;

  /// Who stands behind the work when tag dislikes are corroborated: its artists, else its
  /// circle, else the work itself (an unknown artist is never assumed to be a known one).
  final String author;

  static String keyOf({required String source, required String role, required String name}) => TasteControl.tagKey(source: source, tag: '$role:$name');

  /// Facet keys: authors (artists and circles), series and characters.
  (List<String> authors, List<String> series, List<String> characters) keys(String source) => (
    [
      for (final name in artists) keyOf(source: source, role: 'artist', name: name),
      for (final name in groups) keyOf(source: source, role: 'group', name: name),
    ],
    [for (final name in series) keyOf(source: source, role: 'series', name: name)],
    [for (final name in characters) keyOf(source: source, role: 'character', name: name)],
  );
}

/// What the Smart feed put on screen, kept in the mode's taste database on this device
/// (never synced). Works shown stay out of the feed for a week; artists shown often and never
/// opened slowly tire.
class TasteImpressions {
  TasteImpressions({this.epoch = '', Map<String, double>? shown, Map<String, double>? exposure, this.updated = 0})
    : shown = shown ?? {},
      exposure = exposure ?? {};

  static const key = 'impressions';
  String epoch;

  /// Work key → when it was last counted as shown.
  Map<String, double> shown;

  /// Author facet key → showings, decayed to `updated`.
  Map<String, double> exposure;
  double updated;

  static double _fade(double seconds) => math.pow(0.5, math.max(0, seconds) / 86400 / TasteWeights.exposureHalfLife).toDouble();

  /// Counts a work once per `shownDays`, and each of its authors once with it.
  /// Returns false when nothing changed.
  bool note(String id, {required List<String> authors, required double at}) {
    const window = TasteWeights.shownDays * 86400;
    final last = shown[id];
    if (last != null && at - last < window) return false;
    final factor = _fade(at - updated);
    exposure = {
      for (final MapEntry(:key, :value) in exposure.entries)
        if (value * factor >= 0.05) key: value * factor,
    };
    updated = at;
    for (final author in authors.toSet()) {
      exposure[author] = (exposure[author] ?? 0) + 1;
    }
    shown[id] = at;
    shown.removeWhere((_, value) => at - value >= window);
    if (shown.length > TasteWeights.shownLimit) {
      final kept = shown.entries.toList()..sort((a, b) => a.value == b.value ? a.key.compareTo(b.key) : b.value.compareTo(a.value));
      shown = {for (final entry in kept.take(TasteWeights.shownLimit)) entry.key: entry.value};
    }
    return true;
  }

  Set<String> recentlyShown(double at) => {
    for (final MapEntry(:key, :value) in shown.entries)
      if (at - value < TasteWeights.shownDays * 86400) key,
  };

  double exposureOf(String key, double at) => (exposure[key] ?? 0) * _fade(at - updated);

  /// This device's showings joined with other devices' (each device uploads only its own, so
  /// nothing is counted twice). Showings from another analysis epoch are left out.
  static TasteImpressions merged(TasteImpressions local, List<TasteImpressions> others, {required double at}) {
    final own = _fade(at - local.updated);
    final result = TasteImpressions(
      epoch: local.epoch,
      shown: {...local.shown},
      exposure: {for (final MapEntry(:key, :value) in local.exposure.entries) key: value * own},
      updated: at,
    );
    for (final other in others) {
      if (other.epoch != local.epoch) continue;
      for (final MapEntry(:key, :value) in other.shown.entries) {
        result.shown[key] = math.max(result.shown[key] ?? 0, value);
      }
      final factor = _fade(at - other.updated);
      for (final MapEntry(:key, :value) in other.exposure.entries) {
        result.exposure[key] = (result.exposure[key] ?? 0) + value * factor;
      }
    }
    const window = TasteWeights.shownDays * 86400;
    result.shown.removeWhere((_, value) => at - value >= window);
    if (result.shown.length > TasteWeights.shownLimit) {
      final kept = result.shown.entries.toList()..sort((a, b) => a.value == b.value ? a.key.compareTo(b.key) : b.value.compareTo(a.value));
      result.shown = {for (final entry in kept.take(TasteWeights.shownLimit)) entry.key: entry.value};
    }
    result.exposure.removeWhere((_, value) => value < 0.05);
    return result;
  }

  TasteImpressions copy() => TasteImpressions(epoch: epoch, shown: {...shown}, exposure: {...exposure}, updated: updated);

  factory TasteImpressions.fromJson(JsonObject json) => TasteImpressions(
    epoch: json.stringOrNull('epoch') ?? '',
    shown: {for (final MapEntry(:key, :value) in (json.objectOrNull('shown') ?? const {}).entries) key: (value as num).toDouble()},
    exposure: {for (final MapEntry(:key, :value) in (json.objectOrNull('exposure') ?? const {}).entries) key: (value as num).toDouble()},
    updated: json.numberOrNull('updated') ?? 0,
  );

  JsonObject toJson() => {'epoch': epoch, 'shown': shown, 'exposure': exposure, 'updated': updated};

  @override
  bool operator ==(Object other) =>
      other is TasteImpressions && other.epoch == epoch && other.updated == updated && mapEquals(other.shown, shown) && mapEquals(other.exposure, exposure);

  @override
  int get hashCode => Object.hash(epoch, updated, shown.length, exposure.length);
}

/// One device's feed state in the cloud (`taste-feed-<device>.json`): what its Smart feeds
/// showed and the day's picks, per mode. Other devices merge it; nobody edits another's file.
class TasteFeedFile {
  TasteFeedFile({this.version = 1, required this.epoch, required this.device, Map<String, TasteImpressions>? impressions, Map<String, TodayPicksStored>? picks})
    : impressions = impressions ?? {},
      picks = picks ?? {};

  static const prefix = 'taste-feed-';
  static String fileName(String device) => '$prefix$device.json';

  /// The device a feed file belongs to, or null for any other file name.
  static String? deviceOf(String name) {
    if (!name.startsWith(prefix) || !name.endsWith('.json')) return null;
    final device = name.substring(prefix.length, name.length - '.json'.length);
    return device.isEmpty ? null : device;
  }

  int version;
  String epoch;
  String device;
  Map<String, TasteImpressions> impressions;
  Map<String, TodayPicksStored> picks;

  factory TasteFeedFile.fromJson(JsonObject json) => TasteFeedFile(
    version: (json.numberOrNull('version') ?? 1).toInt(),
    epoch: json.stringOrNull('epoch') ?? '',
    device: json.stringOrNull('device') ?? '',
    impressions: {
      for (final MapEntry(:key, :value) in (json.objectOrNull('impressions') ?? const {}).entries)
        if (value is Map) key: TasteImpressions.fromJson(JsonObject.from(value)),
    },
    picks: {for (final MapEntry(:key, :value) in (json.objectOrNull('picks') ?? const {}).entries) key: ?TodayPicksStored.fromJson(value)},
  );

  JsonObject toJson() => {
    'version': version,
    'epoch': epoch,
    'device': device,
    'impressions': {for (final MapEntry(:key, :value) in impressions.entries) key: value.toJson()},
    'picks': {for (final MapEntry(:key, :value) in picks.entries) key: value.toJson()},
  };

  @override
  bool operator ==(Object other) =>
      other is TasteFeedFile &&
      other.version == version &&
      other.epoch == epoch &&
      other.device == device &&
      mapEquals(other.impressions, impressions) &&
      mapEquals(other.picks, picks);

  @override
  int get hashCode => Object.hash(version, epoch, device, impressions.length, picks.length);
}

/// Decayed counts of what happened to the works of one author (or, as `baseline`, all works).
class TasteActionCount {
  double works = 0, saves = 0, reads = 0, bounces = 0;
}

/// What the app has learned, rebuilt from history on every refresh. Nothing here
/// is sent anywhere, and every number traces back to events the person can delete.
class TasteLearning {
  /// Taste moves. A save loses half its pull every six weeks.
  static const halfLife = 45.0;

  final tags = <String, TasteLearnedTag>{};
  List<TasteLearnedPerson> people = [];
  List<(TasteLearnedTag first, TasteLearnedTag second, int count)> pairs = [];
  final seen = <String>{};
  final dismissed = <String>{};

  /// Decayed negative evidence by facet key (`TasteFacets.keyOf`).
  final aversion = <String, double>{};

  /// Decayed positive evidence by the same facet keys, which a dislike is weighed against.
  final fondness = <String, double>{};

  /// Corroborated tag dislike by tag key.
  final tagAversion = <String, double>{};
  final _personOf = <String, List<TasteLearnedPerson>>{};
  final _knownArtists = <String, Set<String>>{};
  final _frequency = <String, int>{};
  int _corpus = 0;
  final Map<String, int> _boosts;
  final int level;
  double _peak = 1;
  int _libraryCount = 0;

  /// What happened to each author's works (`TasteFacets` author keys) and to all works.
  final actions = <String, TasteActionCount>{};
  TasteActionCount baseline = TasteActionCount();

  /// Tag key → current interest from the latest positive actions (0...1).
  final session = <String, double>{};
  final TasteImpressions _impressions;
  final double _clock;

  int get discoverySlots => const [1, 3, 5][level];

  TasteLearning({required RecapIndex index, required TasteControl control, DateTime? now, TasteImpressions? impressions})
    : _boosts = {...?control.tasteBoosts},
      level = math.min(2, math.max(0, control.discoveryLevel ?? 1)),
      _clock = unixSecondsOf(now ?? DateTime.now()),
      // Showings from before a reset of the analysis are forgotten with it.
      _impressions = impressions != null && impressions.epoch == control.epoch ? impressions.copy() : TasteImpressions() {
    final clock = _clock;
    double decay(double at, [double life = halfLife]) => math.pow(0.5, math.max(0, clock - at) / 86400 / life).toDouble();
    // First pass: who is known as an artist, and how common each tag is among the works met.
    final artists = <String, Set<String>>{}, works = <String, Set<String>>{};
    for (final MapEntry(:key, value: info) in index.library.entries) {
      final hash = key.lastIndexOf('#');
      if (hash < 0) continue;
      artists.putIfAbsent(key.substring(0, hash), () => {}).addAll(info.artists.map(TasteTagPolicy.normalize));
    }
    for (final entry in index.entries) {
      if (entry.kind == TasteEventKind.search) continue;
      for (final credit in entry.item.credits ?? const <String>[]) {
        if (credit.startsWith('artist:')) artists.putIfAbsent(entry.item.source, () => {}).add(credit.substring(7));
      }
      if (entry.signal == null &&
          const {TasteEventKind.save, TasteEventKind.seed, TasteEventKind.imported, TasteEventKind.open}.contains(entry.kind)) {
        works.putIfAbsent(entry.key, () => {}).addAll(entry.tags);
      }
    }
    for (final names in artists.values) {
      names.removeAll(TasteWeights.anonymous);
    }
    _knownArtists.addAll(artists);
    for (final MapEntry(:key, value: names) in works.entries) {
      final hash = key.lastIndexOf('#');
      final source = hash < 0 ? '' : key.substring(0, hash);
      for (final name in names) {
        final tag = TasteControl.tagKey(source: source, tag: name);
        _frequency[tag] = (_frequency[tag] ?? 0) + 1;
      }
    }
    _corpus = works.length;
    TasteFacets facets(RecapIndexEntry entry) => TasteFacets(
      key: entry.key,
      item: entry.item,
      tags: entry.tags,
      library: index.library[entry.key],
      knownArtists: artists[entry.item.source] ?? const {},
    );

    final persons = <String, TasteLearnedPerson>{};
    final active = <String, RecapIndexEntry>{};
    final together = <String, int>{};
    final savedCredit = <String, (double, bool)>{};
    final reads = <String, int>{}, engaged = <String>{};
    final dismissals = <String, RecapIndexEntry>{}, bounces = <String, RecapIndexEntry>{};
    // Per work: its latest entry and whether it was read through; the latest positive actions.
    final met = <String, RecapIndexEntry>{}, readThrough = <String>{};
    final positives = <(RecapIndexEntry, double)>[];
    // Reading-list adds, and the returns already counted (read, saved) per work.
    final queuedAt = <String, double>{}, returned = <String>{};
    void credit(RecapIndexEntry entry, double amount, {required bool saved}) {
      for (final name in entry.tags) {
        final key = TasteControl.tagKey(source: entry.item.source, tag: name);
        final tag = tags[key] ??= TasteLearnedTag(source: entry.item.source, name: name, weight: 0);
        tag.weight += amount;
        if (saved) {
          tag.saves += 1;
          if (clock - entry.at < 30 * 86400) tag.recent += 1;
        }
      }
      final parts = facets(entry).keys(entry.item.source);
      for (final key in [...parts.$1, ...parts.$2, ...parts.$3]) {
        fondness[key] = (fondness[key] ?? 0) + amount;
      }
      final info = index.library[entry.key];
      if (info == null) return;
      void credited(String name, RecapRole role) {
        if (const {'anonymous', 'unknown', 'original'}.contains(TasteTagPolicy.normalize(name))) return;
        final id = role.name + TasteControl.tagKey(source: entry.item.source, tag: name);
        final person = persons[id] ??= TasteLearnedPerson(source: entry.item.source, name: name, role: role, weight: 0);
        person.weight += amount;
        if (saved) person.saves += 1;
      }

      for (final name in info.artists) {
        credited(name, RecapRole.artist);
      }
      for (final name in info.series) {
        credited(name, RecapRole.series);
      }
      for (final name in info.characters) {
        credited(name, RecapRole.character);
      }
    }

    void returning(RecapIndexEntry entry, String kind) {
      final at = queuedAt[entry.key];
      if (at == null || entry.at < at || !returned.add(kind + entry.key)) return;
      credit(entry, TasteWeights.queueReturn * decay(entry.at), saved: false);
    }

    for (final entry in index.entries) {
      final fade = decay(entry.at);
      switch (entry.kind) {
        case TasteEventKind.save:
          final amount = (entry.context.preferenceAction ? 1 : 0.7) * fade;
          credit(entry, amount, saved: true);
          savedCredit[entry.key] = (amount, clock - entry.at < 30 * 86400);
          active[entry.key] = entry;
          engaged.add(entry.key);
          met[entry.key] = entry;
          positives.add((entry, 1.0));
          returning(entry, 'save');
          if (clock - entry.at < 120 * 86400) {
            final names = entry.tags.take(16).toList();
            for (var offset = 0; offset < names.length; offset++) {
              for (final second in names.skip(offset + 1)) {
                final key = '${entry.item.source}\n${names[offset]}\n$second';
                together[key] = (together[key] ?? 0) + 1;
              }
            }
          }
        case TasteEventKind.seed || TasteEventKind.imported:
          // A library arriving all at once says little about today.
          final amount = 0.2 * math.max(fade, 0.25);
          credit(entry, amount, saved: true);
          active[entry.key] = entry;
          engaged.add(entry.key);
          savedCredit[entry.key] = (amount, clock - entry.at < 30 * 86400);
          met.putIfAbsent(entry.key, () => entry);
        case TasteEventKind.remove:
          // Unsaving takes back exactly what the save gave.
          final earlier = savedCredit.remove(entry.key);
          if (earlier != null) {
            credit(entry, -earlier.$1, saved: false);
            for (final name in entry.tags) {
              final tag = tags[TasteControl.tagKey(source: entry.item.source, tag: name)];
              if (tag == null) continue;
              tag.saves -= 1;
              if (earlier.$2) tag.recent -= 1;
            }
          }
          active.remove(entry.key);
        case TasteEventKind.open:
          if (entry.signal == TasteSignal.dismissed.name) {
            // Only the latest word on a work counts, so an undo takes it back exactly.
            dismissed.add(entry.key);
            dismissals[entry.key] = entry;
          } else if (entry.signal == TasteSignal.restored.name) {
            dismissed.remove(entry.key);
            dismissals.remove(entry.key);
          } else if (entry.signal == TasteSignal.queued.name) {
            // Interest before reading. It is already in the reading list, so it stays out of
            // recommendations like an opened work.
            seen.add(entry.key);
            if (!queuedAt.containsKey(entry.key)) {
              credit(entry, TasteWeights.queueAdd * fade, saved: false);
              positives.add((entry, TasteWeights.queueAdd));
              met.putIfAbsent(entry.key, () => entry);
              queuedAt[entry.key] = entry.at;
            }
          } else {
            seen.add(entry.key);
            met[entry.key] = entry;
            final dwell = entry.dwell;
            if (dwell == null) break;
            if (index.mode == TasteMode.comics) {
              // Fewer than two pages was not a read. A first reading counts fully,
              // later ones (re-reads, resumed reading) add a smaller share.
              final value = TasteWeights.read(dwell);
              if (value <= 0) {
                if (dwell.pages < TasteWeights.readPages) bounces[entry.key] = entry;
                break;
              }
              final count = reads[entry.key] ?? 0;
              reads[entry.key] = count + 1;
              engaged.add(entry.key);
              final share = count == 0
                  ? 1.0
                  : count <= TasteWeights.rereads
                  ? TasteWeights.reread
                  : 0.0;
              if (share > 0) {
                credit(entry, value * share * fade, saved: false);
                positives.add((entry, share));
                returning(entry, 'read');
              }
              final total = dwell.total;
              final depth = total != null ? dwell.pages / math.max(1, total) : dwell.pages / 24;
              if (dwell.finished || depth >= TasteWeights.readThrough) readThrough.add(entry.key);
            } else {
              // Having viewed an image is not liking it: only what was done with it counts.
              final value = TasteWeights.image(dwell);
              if (value > 0) {
                credit(entry, value * fade, saved: false);
                engaged.add(entry.key);
                readThrough.add(entry.key);
                positives.add((entry, 1.0));
              }
            }
          }
        default:
          break;
      }
    }
    final votes = <String, Map<String, double>>{};
    for (final key in dismissals.keys.toList()..sort()) {
      final entry = dismissals[key]!;
      final fade = decay(entry.at, TasteWeights.dislikeHalfLife), parts = facets(entry), source = entry.item.source;
      void spread(List<String> names, String role, double share) {
        for (final name in names) {
          final facet = TasteFacets.keyOf(source: source, role: role, name: name);
          aversion[facet] = (aversion[facet] ?? 0) + share * fade / names.length;
        }
      }

      if (parts.artists.isEmpty) {
        spread(parts.groups, 'group', TasteWeights.artistShare);
      } else {
        spread(parts.artists, 'artist', TasteWeights.artistShare);
        spread(parts.groups, 'group', TasteWeights.groupShare);
      }
      spread(parts.series, 'series', TasteWeights.seriesShare);
      spread(parts.characters, 'character', TasteWeights.characterShare);
      for (final name in parts.tags) {
        final authors = votes.putIfAbsent(TasteControl.tagKey(source: source, tag: name), () => {});
        authors[parts.author] = math.max(authors[parts.author] ?? 0, fade);
      }
    }
    for (final key in bounces.keys.toList()..sort()) {
      if (engaged.contains(key) || dismissals.containsKey(key)) continue;
      final entry = bounces[key]!;
      final parts = facets(entry), fade = decay(entry.at);
      final names = parts.artists.isEmpty ? [for (final name in parts.groups) ('group', name)] : [for (final name in parts.artists) ('artist', name)];
      for (final (role, name) in names) {
        final facet = TasteFacets.keyOf(source: entry.item.source, role: role, name: name);
        aversion[facet] = (aversion[facet] ?? 0) + TasteWeights.bounce * fade / names.length;
      }
    }
    // Several actions per author, not one affinity: of the works met, how many were saved,
    // read through (or acted on) and left on the first page. Recency-weighted.
    for (final key in met.keys.toList()..sort()) {
      final entry = met[key]!;
      final fade = decay(entry.at);
      final saved = active.containsKey(key) ? fade : 0.0, read = readThrough.contains(key) ? fade : 0.0;
      final bounced = bounces.containsKey(key) && !engaged.contains(key) ? fade : 0.0;
      baseline
        ..works += fade
        ..saves += saved
        ..reads += read
        ..bounces += bounced;
      for (final author in facets(entry).keys(entry.item.source).$1) {
        actions.putIfAbsent(author, TasteActionCount.new)
          ..works += fade
          ..saves += saved
          ..reads += read
          ..bounces += bounced;
      }
    }
    // Current interest: the latest positive actions, fading by half every few days, so
    // one fresh save is full interest and last month's are none.
    final current = <String, double>{};
    for (final (entry, amount) in positives.skip(math.max(0, positives.length - TasteWeights.sessionLength))) {
      final weight = amount * decay(entry.at, TasteWeights.sessionHalfLife);
      for (final name in entry.tags) {
        final key = TasteControl.tagKey(source: entry.item.source, tag: name);
        current[key] = (current[key] ?? 0) + weight;
      }
    }
    for (final MapEntry(:key, :value) in current.entries) {
      if (math.min(1.0, value) >= 0.05) session[key] = math.min(1.0, value);
    }
    for (final MapEntry(key: tag, value: authors) in votes.entries) {
      // The strongest artist behind a tag is set aside: one artist's works say nothing
      // about the tag itself. Each further artist adds a share.
      final values = authors.values.toList()..sort();
      final total = values.take(values.length - 1).fold(0.0, (sum, value) => sum + value);
      if (total > 0) tagAversion[tag] = TasteWeights.tagShare * informativenessOf(_frequency[tag] ?? 0, corpus: _corpus) * total;
    }
    _peak = tags.isEmpty ? 1 : math.max(1, tags.values.map((tag) => tag.weight).reduce(math.max));
    people = persons.values.where((person) => person.saves >= 2).toList()
      ..sort((a, b) => a.weight == b.weight ? a.id.compareTo(b.id) : b.weight.compareTo(a.weight));
    for (final person in people) {
      _personOf.putIfAbsent(TasteControl.tagKey(source: person.source, tag: TasteTagPolicy.normalize(person.name)), () => []).add(person);
      _personOf.putIfAbsent(TasteControl.tagKey(source: person.source, tag: TasteTagPolicy.normalize(person.query)), () => []).add(person);
    }
    _libraryCount = active.length;
    final total = math.max(1, active.length).toDouble();
    final found = <(TasteLearnedTag, TasteLearnedTag, int)>[];
    for (final MapEntry(:key, value: count) in together.entries) {
      final parts = key.split('\n');
      if (count < 3 || parts.length != 3) continue;
      final first = tags[TasteControl.tagKey(source: parts[0], tag: parts[1])], second = tags[TasteControl.tagKey(source: parts[0], tag: parts[2])];
      if (first == null || second == null) continue;
      // A tag on everything pairs with everything; lift keeps the meaningful ones.
      final lift = count * total / (math.max(1, first.saves) * math.max(1, second.saves));
      if (lift >= 1.2 && math.max(first.saves, second.saves) * 5 < active.length * 4 + 5) found.add((first, second, count));
    }
    pairs = found..sort((a, b) => a.$3 == b.$3 ? (a.$1.id + a.$2.id).compareTo(b.$1.id + b.$2.id) : b.$3.compareTo(a.$3));
  }

  static double unixSecondsOf(DateTime date) => date.microsecondsSinceEpoch / 1e6;

  /// 1 for a tag met on a single work, falling toward 0.2 for a tag on every work met.
  static double informativenessOf(int frequency, {required int corpus}) => 1 - TasteWeights.ubiquity * math.max(0, frequency - 1) / (corpus + 3);
  double informativeness(String key) => informativenessOf(_frequency[key] ?? 0, corpus: _corpus);

  /// A dislike in 0..<1 shrunk toward nothing: one event moves it only part of the way,
  /// and liking the same thing offsets it.
  static double shrunk(double negative, {required double against}) => negative <= 0 ? 0 : negative / (negative + math.max(0, against) + 1);

  /// How much the person avoids a facet (`TasteFacets.keyOf`).
  double dislike(String key) => shrunk(aversion[key] ?? 0, against: fondness[key] ?? 0);
  double artistDislike({required String source, required String name}) =>
      dislike(TasteFacets.keyOf(source: source, role: 'artist', name: TasteTagPolicy.normalize(name)));
  double tagDislike({required String source, required String tag}) {
    final key = TasteControl.tagKey(source: source, tag: tag);
    return shrunk(tagAversion[key] ?? 0, against: tags[key]?.weight ?? 0);
  }

  /// Someone passed on more than enjoyed loses their shelf and their credit in reasons.
  bool isAverse(TasteLearnedPerson person) =>
      dislike(TasteFacets.keyOf(source: person.source, role: person.role.name, name: TasteTagPolicy.normalize(person.name))) >= 0.2;
  TasteFacets facets(TasteItem item, List<String> names) =>
      TasteFacets(key: item.key, item: item, tags: names, knownArtists: _knownArtists[item.source] ?? const {});

  int boost(String key) => _boosts[key] ?? 0;
  bool isMuted(TasteTag tag) => boost(tag.id) < 0;

  /// Current interest moves a tag up the seed order as far as a strong long-term favorite.
  double seedWeight(TasteTag tag) => (tags[tag.id]?.weight ?? 0) + sessionInterest(tag.id) * 2 * _peak + boost(tag.id) * 2 * _peak;

  /// The same model seeing other feed showings (tests and previews).
  TasteLearning withImpressions(TasteImpressions value, {String? epoch}) =>
      TasteLearning._copy(this, value.epoch == (epoch ?? TasteControl().epoch) ? value.copy() : TasteImpressions());

  TasteLearning._copy(TasteLearning other, this._impressions)
    : _boosts = other._boosts,
      level = other.level,
      _clock = other._clock,
      people = other.people,
      pairs = other.pairs,
      baseline = other.baseline {
    tags.addAll(other.tags);
    seen.addAll(other.seen);
    dismissed.addAll(other.dismissed);
    aversion.addAll(other.aversion);
    fondness.addAll(other.fondness);
    tagAversion.addAll(other.tagAversion);
    _personOf.addAll(other._personOf);
    _knownArtists.addAll(other._knownArtists);
    _frequency.addAll(other._frequency);
    _corpus = other._corpus;
    _peak = other._peak;
    _libraryCount = other._libraryCount;
    actions.addAll(other.actions);
    session.addAll(other.session);
  }

  /// The rates of the mode as a whole: what an unknown artist is expected to get.
  ({double save, double read, double bounce}) get baselineRates {
    if (baseline.works <= 0) return (save: 0, read: 0, bounce: 0);
    return (save: baseline.saves / baseline.works, read: baseline.reads / baseline.works, bounce: baseline.bounces / baseline.works);
  }

  /// Expected save, read-through and bounce rates for a work by these authors, each shrunk
  /// toward the mode's rates (`actionPrior` works), from the author with the most evidence.
  ({double save, double read, double bounce})? actionRates(List<String> authors) {
    TasteActionCount? count;
    for (final author in authors) {
      final value = actions[author];
      if (value != null && (count == null || value.works > count.works)) count = value;
    }
    if (count == null || count.works <= 0) return null;
    final base = baselineRates;
    const prior = TasteWeights.actionPrior;
    final works = count.works;
    double rate(double value, double mean) => (value + prior * mean) / (works + prior);
    return (save: rate(count.saves, base.save), read: rate(count.reads, base.read), bounce: rate(count.bounces, base.bounce));
  }

  /// The weighted sum of each action's lift over the mode's average; 0 for an unknown artist.
  double actionLift(List<String> authors) {
    final rates = actionRates(authors);
    if (rates == null) return 0;
    final base = baselineRates;
    return TasteWeights.saveWeight * (rates.save - base.save) +
        TasteWeights.readWeight * (rates.read - base.read) -
        TasteWeights.bounceWeight * (rates.bounce - base.bounce);
  }

  /// An artist shown again and again in the feed and never opened tires, up to `fatigueWeight`.
  double fatigue(List<String> authors) {
    var result = 0.0;
    for (final key in authors) {
      final excess = _impressions.exposureOf(key, _clock) - TasteWeights.fatigueFree - TasteWeights.fatiguePerOpen * (actions[key]?.works ?? 0);
      if (excess > 0) result = math.max(result, TasteWeights.fatigueWeight * excess / (excess + TasteWeights.fatigueScale));
    }
    return result;
  }

  /// Whether none of these authors has been met in this mode.
  bool isNewAuthor(List<String> authors) => authors.isNotEmpty && authors.every((key) => (actions[key]?.works ?? 0) == 0 && (fondness[key] ?? 0) <= 0);

  /// Current interest in a tag; none for a tag the person turned down.
  double sessionInterest(String key) => boost(key) < 0 ? 0 : session[key] ?? 0;

  /// The tag of strongest current interest in a source, if any.
  TasteTag? currentTag(String source) {
    TasteLearnedTag? best;
    var strength = 0.0;
    for (final MapEntry(:key, :value) in session.entries) {
      if (value < 0.3 || boost(key) < 0) continue;
      final learned = tags[key];
      if (learned == null || learned.source != source || _personOf[key] != null) continue;
      if (best == null || value > strength || (value == strength && learned.id.compareTo(best.id) < 0)) {
        best = learned;
        strength = value;
      }
    }
    return best == null ? null : TasteTag(source: best.source, name: best.name, general: best.saves);
  }

  /// The artists a person keeps saving and has not turned down: the feed's "following".
  List<TasteLearnedPerson> followedPeople(String source) =>
      people.where((person) => person.source == source && person.role == RecapRole.artist && boost(person.key) >= 0 && !isAverse(person)).take(6).toList();

  /// Retrieval from the people a person keeps saving: the feed's "following" source.
  List<TasteTag> followedSeeds(String source) =>
      followedPeople(source).map((person) => TasteTag(source: person.source, name: person.query, general: person.saves)).toList();

  /// The lenses Smart offers over its feed, strongest evidence first.
  List<({TasteFocus focus, String kind})> lenses(String source, {List<TasteTag> discovery = const []}) {
    final result = <({TasteFocus focus, String kind})>[];
    final current = currentTag(source);
    if (current != null) result.add((focus: TasteFocus(seed: current, why: WhyRecent(current.name)), kind: 'recent'));
    for (final person in followedPeople(source).take(2)) {
      result.add((
        focus: TasteFocus(
          seed: TasteTag(source: source, name: person.query, general: person.saves),
          why: WhyPerson(person.name, person.role, person.saves),
        ),
        kind: 'person',
      ));
    }
    final pair = pairSeeds(source).firstOrNull;
    if (pair != null) {
      final found = pairs.where((value) => '${value.$1.name} ${value.$2.name}' == pair.name).firstOrNull;
      if (found != null) result.add((focus: TasteFocus(seed: pair, why: WhyPair(found.$1.name, found.$2.name)), kind: 'pair'));
    }
    final reach = [...fringe(source), ...discovery.where((tag) => tag.source == source)].firstOrNull;
    if (reach != null) result.add((focus: TasteFocus(seed: reach, why: WhyNovel(reach.name)), kind: 'novel'));
    return result;
  }

  /// Retrieval from tags that keep appearing together: small clusters of a person's taste.
  List<TasteTag> pairSeeds(String source) => pairs
      .where((pair) => pair.$1.source == source && boost(pair.$1.id) >= 0 && boost(pair.$2.id) >= 0)
      .take(6)
      .map((pair) => TasteTag(source: source, name: '${pair.$1.name} ${pair.$2.name}', general: pair.$3))
      .toList();

  /// Tags known but rarely saved: the near edge of a person's taste.
  List<TasteTag> fringe(String source) =>
      (tags.values.where((tag) => tag.source == source && tag.saves >= 1 && tag.saves <= 3 && boost(tag.id) >= 0).toList()
            ..sort((a, b) => a.weight == b.weight ? a.id.compareTo(b.id) : b.weight.compareTo(a.weight)))
          .take(6)
          .map((tag) => TasteTag(source: tag.source, name: tag.name, general: tag.saves))
          .toList();

  /// Credits have their own shelf, and a tag on nearly everything says nothing.
  bool _isDistinct(TasteLearnedTag tag) => _personOf[tag.id] == null && tag.saves * 5 < _libraryCount * 4 + 5;

  List<TasteLearnedTag> get recentTags => tags.values.where((tag) => tag.recent >= 2 && boost(tag.id) >= 0 && _isDistinct(tag)).toList()
    ..sort((first, second) {
      final a = first.recent / math.max(3, first.saves), b = second.recent / math.max(3, second.saves);
      return a == b ? first.id.compareTo(second.id) : b.compareTo(a);
    });

  List<TasteLearnedTag> get dormantTags =>
      tags.values.where((tag) => tag.saves >= 5 && tag.recent == 0 && boost(tag.id) >= 0 && _isDistinct(tag)).toList()
        ..sort((a, b) => a.saves == b.saves ? a.id.compareTo(b.id) : b.saves.compareTo(a.saves));

  /// Strongest first, for the tuner and the focus row.
  List<TasteLearnedTag> ranked([String? source]) =>
      tags.values.where((tag) => (source == null || tag.source == source) && tag.weight > 0 && _personOf[tag.id] == null).toList()
        ..sort((a, b) => a.weight == b.weight ? a.id.compareTo(b.id) : b.weight.compareTo(a.weight));

  /// Shelves rotate daily so the page has something new without a refresh.
  List<TasteShelfPlan> shelves({required List<String> sources, required List<TasteTag> tags, required int offset, int limit = 4}) {
    TasteTag tag(TasteLearnedTag learned) => TasteTag(source: learned.source, name: learned.name, general: learned.saves);
    final allowed = sources.toSet();
    final pool = <List<TasteShelfPlan>>[
      recentTags
          .where((value) => allowed.contains(value.source))
          .take(4)
          .map((value) => TasteShelfPlan(kind: TasteShelfKind.recent, source: value.source, seed: tag(value), why: WhyRecent(value.name)))
          .toList(),
      people
          .where((person) => allowed.contains(person.source) && boost(person.key) >= 0 && !isAverse(person))
          .take(5)
          .map(
            (person) => TasteShelfPlan(
              kind: TasteShelfKind.person,
              source: person.source,
              seed: TasteTag(source: person.source, name: person.query, general: person.saves),
              why: WhyPerson(person.name, person.role, person.saves),
            ),
          )
          .toList(),
      pairs
          .where((pair) => allowed.contains(pair.$1.source))
          .take(4)
          .map(
            (pair) => TasteShelfPlan(
              kind: TasteShelfKind.pair,
              source: pair.$1.source,
              seed: TasteTag(source: pair.$1.source, name: '${pair.$1.name} ${pair.$2.name}', general: pair.$3),
              why: WhyPair(pair.$1.name, pair.$2.name),
            ),
          )
          .toList(),
      tags
          .where((value) => value.discovery && allowed.contains(value.source))
          .take(3)
          .map((value) => TasteShelfPlan(kind: TasteShelfKind.hidden, source: value.source, seed: value, why: WhyHidden(value.name)))
          .toList(),
      dormantTags
          .where((value) => allowed.contains(value.source))
          .take(4)
          .map((value) => TasteShelfPlan(kind: TasteShelfKind.comeback, source: value.source, seed: tag(value), why: WhyComeback(value.name)))
          .toList(),
    ];
    final start = math.max(0, offset);
    final seenSeeds = <String>{};
    final result = <TasteShelfPlan>[];
    for (var index = 0; index < pool.length; index++) {
      final family = pool[(index + start) % pool.length];
      if (family.isEmpty) continue;
      final plan = family[start % family.length];
      if (seenSeeds.add(plan.seed.id)) result.add(plan);
      if (result.length == limit) break;
    }
    return result;
  }

  /// Reranks one candidate and records the facts behind its score. The profile
  /// score stays the base, so personal learning sharpens it without replacing it.
  TasteRecommendation personalize(TasteRecommendation candidate, {RecommendationWhy? why}) {
    final result = candidate.copy();
    final source = candidate.item.source;
    final names = candidate.rankingTags ?? candidate.item.eligibleTags.toSet();
    final factors = <RecommendationFactor>[];
    var affinity = 0.0, penalty = 0.0, known = 0, explicit = 0.0;
    TasteLearnedPerson? credited;
    for (final name in names) {
      final key = TasteControl.tagKey(source: source, tag: name);
      final learned = tags[key];
      if (learned != null && learned.weight > 0) {
        // A tag on nearly every work met says little, so it lends less.
        known += 1;
        affinity += math.min(learned.weight, _peak) * informativeness(key);
        if (_personOf[key] == null) {
          factors.add(RecommendationFactor(kind: RecommendationFactorKind.tag, name: name, key: key, strength: learned.weight / _peak));
        }
      }
      final person = _personOf[key]?.firstOrNull;
      if (person != null && !isAverse(person) && (credited == null || person.weight > credited.weight)) credited = person;
      final steered = _boosts[key] ?? 0;
      if (steered != 0) {
        explicit += steered > 0 ? 0.3 : -0.6;
        factors.add(
          RecommendationFactor(kind: steered > 0 ? RecommendationFactorKind.boosted : RecommendationFactorKind.reduced, name: name, key: key, strength: 1),
        );
      }
      penalty += tagDislike(source: source, tag: name);
    }
    // Not interested mostly marks who made a work, so that weighs most.
    final parts = facets(candidate.item, names.toList()..sort()).keys(source);
    double strongest(List<String> keys) => keys.fold(0.0, (value, key) => math.max(value, dislike(key)));
    final author = strongest(parts.$1), series = strongest(parts.$2), character = strongest(parts.$3);
    final spread = math.sqrt(math.max(1, names.length));
    // Current interest, the author's action estimates and feed fatigue.
    final current = names.fold(0.0, (total, name) {
      final key = TasteControl.tagKey(source: source, tag: name);
      return total + sessionInterest(key) * informativeness(key);
    });
    final lift = actionLift(parts.$1), tired = fatigue(parts.$1);
    result.freshAuthor = isNewAuthor(parts.$1);
    final novelty = names.isEmpty ? 0.0 : 1 - known / names.length;
    result.novel = names.isNotEmpty && novelty >= 0.6;
    final reach = (level - 1) * 0.3 * novelty;
    result.score =
        TasteWeights.libraryMatch * candidate.score +
        0.6 * affinity / _peak / spread +
        (credited == null ? 0 : 0.2) +
        explicit -
        0.5 * penalty / spread -
        1.0 * author -
        0.3 * series -
        0.1 * character +
        reach +
        TasteWeights.sessionWeight * current / spread +
        lift -
        tired;
    if (credited != null) {
      factors.add(
        RecommendationFactor(kind: RecommendationFactorKind.person, name: credited.name, key: credited.key, strength: math.min(1, credited.weight / _peak)),
      );
    }
    factors.sort((a, b) => a.strength == b.strength ? a.id.compareTo(b.id) : b.strength.compareTo(a.strength));
    result
      ..factors = factors.take(6).toList()
      ..why = why ?? _explanation(candidate, credited, novel: result.novel);
    return result;
  }

  RecommendationWhy _explanation(TasteRecommendation candidate, TasteLearnedPerson? credited, {required bool novel}) {
    final seed = candidate.reason;
    if (seed.name.isEmpty) return const WhyPopular();
    // Found through an artist the person keeps saving, or a pair of tags they keep together.
    if (credited != null && seed.id == credited.key) return WhyPerson(credited.name, credited.role, credited.saves);
    final pair = pairs.where((pair) => pair.$1.source == seed.source && '${pair.$1.name} ${pair.$2.name}' == seed.name).firstOrNull;
    if (pair != null) return WhyPair(pair.$1.name, pair.$2.name);
    if (credited != null && credited.saves >= 3) return WhyPerson(credited.name, credited.role, credited.saves);
    if (seed.discovery) return WhyHidden(seed.name);
    if (novel) return WhyNovel(seed.name);
    final learned = tags[seed.id];
    if (learned != null && learned.recent >= 2 && learned.recent * 3 >= learned.saves) return WhyRecent(seed.name);
    return WhyTaste(seed.name);
  }
}
