import 'dart:math' as math;

import '../content/manga_urls.dart';
import '../support/l10n.dart';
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

  int get discoverySlots => const [1, 3, 5][level];

  TasteLearning({required RecapIndex index, required TasteControl control, DateTime? now})
    : _boosts = {...?control.tasteBoosts},
      level = math.min(2, math.max(0, control.discoveryLevel ?? 1)) {
    final clock = unixSecondsOf(now ?? DateTime.now());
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
    TasteFacets facets(RecapIndexEntry entry) =>
        TasteFacets(key: entry.key, item: entry.item, tags: entry.tags, library: index.library[entry.key], knownArtists: artists[entry.item.source] ?? const {});

    final persons = <String, TasteLearnedPerson>{};
    final active = <String, RecapIndexEntry>{};
    final together = <String, int>{};
    final savedCredit = <String, (double, bool)>{};
    final reads = <String, int>{}, engaged = <String>{};
    final dismissals = <String, RecapIndexEntry>{}, bounces = <String, RecapIndexEntry>{};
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

    for (final entry in index.entries) {
      final fade = decay(entry.at);
      switch (entry.kind) {
        case TasteEventKind.save:
          final amount = (entry.context.preferenceAction ? 1 : 0.7) * fade;
          credit(entry, amount, saved: true);
          savedCredit[entry.key] = (amount, clock - entry.at < 30 * 86400);
          active[entry.key] = entry;
          engaged.add(entry.key);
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
          } else {
            seen.add(entry.key);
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
              if (share > 0) credit(entry, value * share * fade, saved: false);
            } else {
              // Having viewed an image is not liking it: only what was done with it counts.
              final value = TasteWeights.image(dwell);
              if (value > 0) {
                credit(entry, value * fade, saved: false);
                engaged.add(entry.key);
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
  double seedWeight(TasteTag tag) => (tags[tag.id]?.weight ?? 0) + boost(tag.id) * 2 * _peak;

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
    final novelty = names.isEmpty ? 0.0 : 1 - known / names.length;
    result.novel = names.isNotEmpty && novelty >= 0.6;
    final reach = (level - 1) * 0.3 * novelty;
    result.score =
        candidate.score +
        0.6 * affinity / _peak / spread +
        (credited == null ? 0 : 0.2) +
        explicit -
        0.5 * penalty / spread -
        1.0 * author -
        0.3 * series -
        0.1 * character +
        reach;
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
    if (credited != null && credited.saves >= 3) return WhyPerson(credited.name, credited.role, credited.saves);
    if (seed.discovery) return WhyHidden(seed.name);
    if (novel) return WhyNovel(seed.name);
    final learned = tags[seed.id];
    if (learned != null && learned.recent >= 2 && learned.recent * 3 >= learned.saves) return WhyRecent(seed.name);
    return WhyTaste(seed.name);
  }
}
