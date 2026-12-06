import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../booru/booru_models.dart';
import '../support/preferences.dart';
import '../video/video_models.dart';
import 'folder_arrangement.dart';

/// `MediaArrangement`: how image and video mode's Saved folders list what they hold, as comics
/// folders do ([FolderArrangement]): an order, and the items that belong together, by one artist
/// or uploader, one series or one story, shown as one strip that sits where its first item would.
///
/// Each folder keeps its own choice on this device only, by the folder's identifier
/// (`images.folder_view.<folder or all>`, `videos.folder_view.<folder or downloads>`), with the
/// same JSON as iOS.
@immutable
class MediaArrangement {
  const MediaArrangement({this.sort = MediaSort.saved, this.grouping = MediaGrouping.auto});

  final MediaSort sort;

  /// Grouped automatically, by artist or uploader, unless the folder chose otherwise.
  final MediaGrouping grouping;

  MediaArrangement copyWith({MediaSort? sort, MediaGrouping? grouping}) => MediaArrangement(sort: sort ?? this.sort, grouping: grouping ?? this.grouping);

  Map<String, Object?> toJson() => {'sort': sort.raw, 'grouping': grouping.raw};

  /// A value this version does not know reads as the default.
  factory MediaArrangement.fromJson(Object? json) {
    if (json is! Map) return const MediaArrangement();
    return MediaArrangement(sort: MediaSort.parse(json['sort']), grouping: MediaGrouping.parse(json['grouping']));
  }

  /// Only choices the library offers; another reads as its default.
  MediaArrangement fitted(MediaLibrary library) => MediaArrangement(
    sort: library.sorts.contains(sort) ? sort : MediaSort.saved,
    grouping: library.groupings.contains(grouping) ? grouping : MediaGrouping.auto,
  );

  @override
  bool operator ==(Object other) => other is MediaArrangement && other.sort == sort && other.grouping == grouping;
  @override
  int get hashCode => Object.hash(sort, grouping);
  @override
  String toString() => 'MediaArrangement(${sort.raw}, ${grouping.raw})';

  // MARK: Storage

  static String key(MediaLibrary library, String? folder) => '${library.name}.folder_view.${folder ?? 'all'}';

  static MediaArrangement stored(Preferences defaults, MediaLibrary library, String? folder) {
    final text = defaults.string(key(library, folder));
    if (text == null) return const MediaArrangement();
    try {
      return MediaArrangement.fromJson(jsonDecode(text)).fitted(library);
    } on Object {
      return const MediaArrangement();
    }
  }

  /// The default keeps nothing.
  static void store(Preferences defaults, MediaArrangement arrangement, MediaLibrary library, String? folder) {
    final name = key(library, folder);
    if (arrangement == const MediaArrangement()) {
      defaults.remove(name);
    } else {
      defaults.set(name, jsonEncode(arrangement.toJson()));
    }
  }

  // MARK: Order and groups

  /// [items] arrive newest save first. Returns the items in the order shown (the viewer pages
  /// through them so) and, when grouped, the lines.
  ({List<T> items, List<MediaLine<T>> lines}) arrange<T>(List<T> items, {required MediaFacts Function(T item) facts, required String Function(T item) id}) {
    final known = [for (final item in items) facts(item)];
    final order = MediaArrangement.order(known, sort);
    final sorted = [for (final index in order) items[index]];
    if (grouping == MediaGrouping.none || sorted.isEmpty) return (items: sorted, lines: const []);
    final lines = MediaArrangement.lines(sorted, [for (final index in order) known[index]], grouping, id: id);
    return (items: [for (final line in lines) ...line.items], lines: lines);
  }

  /// Every item of one group, in the folder's order (a story from its first part).
  List<T> members<T>(MediaGroupPage page, List<T> items, {required MediaFacts Function(T item) facts}) {
    final known = [for (final item in items) facts(item)];
    final keys = groupKeys(known, page.grouping);
    final found = [
      for (var index = 0; index < items.length; index++)
        if (keys[index]?.key == page.key) index,
    ];
    final order = MediaArrangement.order([for (final index in found) known[index]], page.grouping == MediaGrouping.story ? MediaSort.title : sort);
    return [for (final index in order) items[found[index]]];
  }

  /// Positions in the order shown.
  static List<int> order(List<MediaFacts> facts, MediaSort sort) {
    final indices = List<int>.generate(facts.length, (index) => index);
    switch (sort) {
      case MediaSort.saved:
        return indices;
      case MediaSort.savedOldest:
        return indices.reversed.toList();
      case MediaSort.title:
        final titles = [for (final fact in facts) FolderArrangement.naturalKey(fact.title)];
        return indices..sort((a, b) {
          final order = titles[a].compareTo(titles[b]);
          return order != 0 ? order : a.compareTo(b);
        });
      case MediaSort.score:
        return indices..sort((a, b) => facts[a].score != facts[b].score ? facts[b].score.compareTo(facts[a].score) : a.compareTo(b));
      case MediaSort.longest:
        return indices..sort((a, b) => facts[a].duration != facts[b].duration ? facts[b].duration.compareTo(facts[a].duration) : a.compareTo(b));
      case MediaSort.artist:
        // Items by nobody named go last, in the order saved.
        final artists = [
          for (final name in FolderArrangement.primaryNamesOf([for (final fact in facts) fact.artists]))
            name == null ? null : FolderArrangement.naturalKey(name.name),
        ];
        return indices..sort((a, b) {
          final x = artists[a], y = artists[b];
          if (x == null && y == null) return a.compareTo(b);
          if (x == null) return 1;
          if (y == null) return -1;
          return x != y ? x.compareTo(y) : a.compareTo(b);
        });
    }
  }

  static List<({String key, String name})?> groupKeys(List<MediaFacts> facts, MediaGrouping grouping) {
    switch (grouping) {
      case MediaGrouping.none:
        return List.filled(facts.length, null);
      case MediaGrouping.auto:
        // Items whose artist nobody named stay loose, where they are, as comics works do.
        return FolderArrangement.primaryNamesOf([for (final fact in facts) fact.artists]);
      case MediaGrouping.artist:
        // Items whose artist nobody named make one group of their own.
        final unknown = FolderArrangement.unknownArtistName;
        return [
          for (final name in FolderArrangement.primaryNamesOf([for (final fact in facts) fact.artists]))
            name ?? (key: FolderArrangement.unknownArtistKey, name: unknown),
        ];
      case MediaGrouping.series:
        return FolderArrangement.primaryNamesOf([for (final fact in facts) fact.series]);
      case MediaGrouping.story:
        final artists = FolderArrangement.primaryNamesOf([for (final fact in facts) fact.artists]);
        return [
          for (var index = 0; index < facts.length; index++)
            () {
              final story = FolderArrangement.storyTitle(facts[index].title);
              if (story.runes.length < 2) return null;
              return (key: '${artists[index]?.key ?? ''}\u0000${FolderArrangement.fold(story)}', name: story);
            }(),
        ];
    }
  }

  /// Lines in the order given. A group takes the place of its first item; items no group takes
  /// stay where they are, between the groups. Only two or more items make a group.
  static List<MediaLine<T>> lines<T>(List<T> items, List<MediaFacts> facts, MediaGrouping grouping, {required String Function(T item) id}) {
    final keys = groupKeys(facts, grouping);
    final counts = <String, int>{};
    for (final key in keys) {
      if (key != null) counts[key.key] = (counts[key.key] ?? 0) + 1;
    }
    // A slot is a run of loose positions, or the key of a group.
    final slots = <Object>[];
    final members = <String, List<int>>{};
    final titles = <String, String>{};
    for (var index = 0; index < items.length; index++) {
      final key = keys[index];
      if (key != null && (counts[key.key] ?? 0) >= 2) {
        if (!members.containsKey(key.key)) {
          slots.add(key.key);
          titles[key.key] = key.name;
          members[key.key] = [];
        }
        members[key.key]!.add(index);
      } else if (slots.isNotEmpty && slots.last is List<int>) {
        (slots.last as List<int>).add(index);
      } else {
        slots.add(<int>[index]);
      }
    }
    return [
      for (final slot in slots)
        if (slot is List<int>)
          MediaLine<T>.loose('loose.${id(items[slot.first])}', [for (final position in slot) items[position]])
        else
          () {
            final key = slot as String;
            var positions = members[key] ?? const <int>[];
            // A story plays from its first part, whatever order the folder is in.
            if (grouping == MediaGrouping.story) {
              final order = MediaArrangement.order([for (final position in positions) facts[position]], MediaSort.title);
              positions = [for (final index in order) positions[index]];
            }
            return MediaLine<T>.group(
              MediaGroup<T>(grouping: grouping, key: key, title: titles[key] ?? key, items: [for (final position in positions) items[position]]),
            );
          }(),
    ];
  }
}

/// The library a folder belongs to, and the choices it offers.
enum MediaLibrary {
  images,
  videos;

  List<MediaSort> get sorts => switch (this) {
    MediaLibrary.images => const [MediaSort.saved, MediaSort.savedOldest, MediaSort.artist, MediaSort.score],
    MediaLibrary.videos => const [MediaSort.saved, MediaSort.savedOldest, MediaSort.artist, MediaSort.title, MediaSort.longest],
  };

  List<MediaGrouping> get groupings => switch (this) {
    MediaLibrary.images => const [MediaGrouping.auto, MediaGrouping.none, MediaGrouping.artist, MediaGrouping.series],
    MediaLibrary.videos => const [MediaGrouping.auto, MediaGrouping.none, MediaGrouping.artist, MediaGrouping.story],
  };
}

/// `MediaArrangement.Sort`; the raw values are iOS's.
enum MediaSort {
  saved('saved'),
  savedOldest('savedOldest'),
  artist('artist'),
  title('title'),
  score('score'),
  longest('longest');

  const MediaSort(this.raw);
  final String raw;

  static MediaSort parse(Object? raw) => values.where((sort) => sort.raw == raw).firstOrNull ?? saved;
}

/// `MediaArrangement.Grouping`; the raw values are iOS's.
enum MediaGrouping {
  /// The default: one artist's or uploader's items together; an item by nobody named stays
  /// loose. Images and videos name no circle to fall back on, so this is By Artist without its
  /// Unknown Artist group.
  auto('auto'),
  none('none'),

  /// The artist or uploader; items by nobody named make one Unknown Artist group.
  artist('artist'),
  series('series'),
  story('story');

  const MediaGrouping(this.raw);
  final String raw;

  static MediaGrouping parse(Object? raw) => values.where((grouping) => grouping.raw == raw).firstOrNull ?? auto;
}

/// What an image or a video gives to be ordered and grouped.
@immutable
class MediaFacts {
  const MediaFacts({required this.artists, this.artistsKnown = true, this.series = const [], this.title = '', this.score = 0, this.duration = 0});
  final List<String> artists;

  /// Whether its artists are known at all: an image from a website that does not say has none
  /// listed without being by nobody.
  final bool artistsKnown;
  final List<String> series;
  final String title;
  final int score;
  final int duration;
}

/// One group's own page, opened from its strip.
@immutable
class MediaGroupPage {
  const MediaGroupPage({required this.grouping, required this.key, required this.title});
  final MediaGrouping grouping;
  final String key;
  final String title;
  String get id => '${grouping.raw}.$key';

  @override
  bool operator ==(Object other) => other is MediaGroupPage && other.grouping == grouping && other.key == key && other.title == title;
  @override
  int get hashCode => Object.hash(grouping, key, title);
}

@immutable
class MediaGroup<T> {
  const MediaGroup({required this.grouping, required this.key, required this.title, required this.items});
  final MediaGrouping grouping;
  final String key;
  final String title;
  final List<T> items;
  String get id => '${grouping.raw}.$key';
  MediaGroupPage get page => MediaGroupPage(grouping: grouping, key: key, title: title);
}

/// A run of loose items, or one group.
@immutable
class MediaLine<T> {
  const MediaLine.loose(this.id, this.items) : group = null;
  MediaLine.group(MediaGroup<T> this.group) : id = group.id, items = group.items;
  final String id;
  final List<T> items;
  final MediaGroup<T>? group;
}

/// A grouped grid's rows: loose items cut into rows of the grid's columns, each group one strip.
@immutable
class MediaRow<T> {
  const MediaRow.cards(this.id, List<T> this.cards) : group = null;
  const MediaRow.group(this.id, MediaGroup<T> this.group) : cards = null;

  /// Named by its first item, so scrolling to that item finds the row.
  final String id;
  final List<T>? cards;
  final MediaGroup<T>? group;

  static List<MediaRow<T>> rows<T>(List<MediaLine<T>> lines, int columns, {required String Function(T item) id}) {
    final perRow = columns < 1 ? 1 : columns;
    final rows = <MediaRow<T>>[];
    for (final line in lines) {
      final group = line.group;
      if (group != null) {
        if (group.items.isNotEmpty) rows.add(MediaRow<T>.group(id(group.items.first), group));
        continue;
      }
      for (var start = 0; start < line.items.length; start += perRow) {
        final cards = line.items.sublist(start, (start + perRow).clamp(0, line.items.length));
        rows.add(MediaRow<T>.cards(id(cards.first), cards));
      }
    }
    return rows;
  }
}

/// The last arrangement worked out for a screen, so the many reads of one build (the grid, the
/// selection, the viewer) order and group a large folder once.
class MediaArrangedCache<T> {
  List<String> _ids = const [];
  MediaArrangement? _arrangement;
  MediaGroupPage? _page;
  ({List<T> items, List<MediaLine<T>> lines}) _cached = (items: const [], lines: const []);

  ({List<T> items, List<MediaLine<T>> lines}) value(
    List<T> items, {
    required MediaArrangement arrangement,
    required MediaGroupPage? page,
    required MediaFacts Function(T item) facts,
    required String Function(T item) id,
  }) {
    final ids = [for (final item in items) id(item)];
    if (listEquals(ids, _ids) && arrangement == _arrangement && page == _page) return _cached;
    _ids = ids;
    _arrangement = arrangement;
    _page = page;
    _cached = page != null ? (items: arrangement.members(page, items, facts: facts), lines: const []) : arrangement.arrange(items, facts: facts, id: id);
    return _cached;
  }
}

// MARK: - Facts

extension BooruPostArrangement on BooruPost {
  MediaFacts get arrangementFacts {
    final categories = tagCategories ?? const <String, int>{};
    return MediaFacts(
      artists: [for (final artist in artists) readableTag(artist)],
      artistsKnown: artists.isNotEmpty || tagCategories != null,
      series: [
        for (final tag in tags)
          if (categories[tag] == 3) readableTag(tag),
      ],
      score: score,
    );
  }

  /// Artist tags as an Explore run groups them: null while the website has not said who drew it.
  List<String>? get runArtists => artists.isNotEmpty || tagCategories != null ? artists : null;

  /// A tag as a heading shows it: "some_artist" reads "some artist".
  static String readableTag(String tag) => tag.replaceAll('_', ' ');
}

extension VideoItemArrangement on VideoItem {
  MediaFacts get arrangementFacts {
    final name = uploader?.name.trim() ?? '';
    return MediaFacts(artists: name.isEmpty ? const [] : [name], title: title, duration: duration);
  }
}
