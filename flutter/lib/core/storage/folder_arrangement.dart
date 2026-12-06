import 'dart:collection';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import '../../domain/models.dart';
import '../content/gallery_content.dart' show GalleryCategory;
import '../support/l10n.dart';
import '../support/sql_database.dart';
import '../support/swift_json.dart';
import 'app_database.dart';
import 'folder_rules.dart';

/// `FolderArrangement`: how a folder lists its works: an order, and optionally the works that
/// belong together, by one artist, one story or one series, shown together as one strip. A group
/// sits where its first work in that order would, so with the newest saves first a new work
/// brings its whole group to the top.
///
/// Each folder keeps its own choice in a synced `library_order` row named by the folder's sync
/// identity (`folder_view.<sync_id>`, All: `folder_view.all`), the same row and JSON as iOS.
///
/// Folders often hold thousands of works, so everything here is plain data worked out off the
/// UI isolate ([WorksLayout.compute]), and a group shows a strip of its first works with a page
/// for the rest rather than every card at once.
@immutable
class FolderArrangement {
  const FolderArrangement({this.sort = FolderSort.saved, this.grouping = FolderGrouping.auto});

  final FolderSort sort;

  /// Grouped automatically, by artist or else circle, unless the folder chose otherwise.
  final FolderGrouping grouping;

  static const keyPrefix = 'folder_view.';
  static const allKey = 'all';

  bool get isDefault => this == const FolderArrangement();

  /// The order the library reads, with nothing grouped: nothing to work out.
  bool get isPlain => sort == FolderSort.saved && grouping == FolderGrouping.none;

  /// The group of works whose artist nobody named: the comics feed's run of them (`AuthorRuns`),
  /// and a folder's when it groups by artist. Not a name a work can have. Grouped automatically,
  /// a work by nobody named stays loose instead.
  static const unknownArtistKey = '\u0000unknown';
  static String get unknownArtistName => L10n.text('folder.group.unknownArtist');

  FolderArrangement copyWith({FolderSort? sort, FolderGrouping? grouping}) => FolderArrangement(sort: sort ?? this.sort, grouping: grouping ?? this.grouping);

  JsonObject toJson() => {'sort': sort.raw, 'grouping': grouping.raw};

  /// A value from a newer version that this one does not know reads as the default.
  factory FolderArrangement.fromJson(Object? json) {
    if (json is! Map) return const FolderArrangement();
    return FolderArrangement(sort: FolderSort.parse(json['sort']), grouping: FolderGrouping.parse(json['grouping']));
  }

  static FolderArrangement decode(List<int>? data) {
    if (data == null) return const FolderArrangement();
    try {
      return FolderArrangement.fromJson(decodeJsonValue(data));
    } on Object {
      return const FolderArrangement();
    }
  }

  @override
  bool operator ==(Object other) => other is FolderArrangement && other.sort == sort && other.grouping == grouping;
  @override
  int get hashCode => Object.hash(sort, grouping);
  @override
  String toString() => 'FolderArrangement(${sort.raw}, ${grouping.raw})';

  // MARK: - Order and groups

  /// `works` arrive newest save first, as the library reads them.
  List<ArrangementLine> lines(List<Work> works) => linesOf(sorted(works, sort), grouping);

  static List<Work> sorted(List<Work> works, FolderSort sort) {
    switch (sort) {
      case FolderSort.saved:
        return works;
      case FolderSort.savedOldest:
        return works.reversed.toList();
      case FolderSort.title:
        // Titles are compared as prepared keys, not one locale-aware comparison per step.
        final keys = [for (final work in works) naturalKey(_displayTitle(work))];
        return _byIndex(works, (a, b) {
          final order = keys[a].compareTo(keys[b]);
          return order != 0 ? order : a.compareTo(b);
        });
      case FolderSort.artist:
        final primary = primaryNames(works, (work) => work.folderArtistNames);
        final titles = [for (final work in works) naturalKey(_displayTitle(work))];
        final artists = [for (final name in primary) name == null ? null : naturalKey(name.name)];
        return _byIndex(works, (a, b) {
          final x = artists[a], y = artists[b];
          if (x == null && y != null) return 1;
          if (x != null && y == null) return -1;
          if (x != null && y != null && x != y) return x.compareTo(y);
          final order = titles[a].compareTo(titles[b]);
          return order != 0 ? order : a.compareTo(b);
        });
      case FolderSort.recentlyRead:
        String? read(Work work) => (work.lastOpenedAt?.isEmpty ?? true) ? null : work.lastOpenedAt;
        final reads = [for (final work in works) read(work)];
        return _byIndex(works, (a, b) {
          final x = reads[a], y = reads[b];
          if (x != null && y != null && x != y) return y.compareTo(x);
          if (x != null && y == null) return -1;
          if (x == null && y != null) return 1;
          return a.compareTo(b);
        });
    }
  }

  static List<Work> _byIndex(List<Work> works, int Function(int a, int b) compare) {
    final indices = List<int>.generate(works.length, (index) => index)..sort(compare);
    return [for (final index in indices) works[index]];
  }

  /// Lines in the order given. A group takes the place of its first work; works no group takes
  /// stay where they are, between the groups. Only two or more works make a group.
  static List<ArrangementLine> linesOf(List<Work> works, FolderGrouping grouping) {
    if (works.isEmpty) return const [];
    if (grouping == FolderGrouping.none) return [ArrangementLine.loose('loose.${works.first.galleryId}', works)];
    final keys = groupKeys(works, grouping);
    final counts = <String, int>{};
    for (final key in keys) {
      if (key != null) counts[key.key] = (counts[key.key] ?? 0) + 1;
    }
    // A slot is a run of loose works, or the key of a group.
    final slots = <Object>[];
    final members = <String, List<Work>>{};
    final titles = <String, String>{};
    for (var index = 0; index < works.length; index++) {
      final work = works[index];
      final key = keys[index];
      if (key != null && (counts[key.key] ?? 0) >= 2) {
        if (!members.containsKey(key.key)) {
          slots.add(key.key);
          titles[key.key] = key.name;
          members[key.key] = [];
        }
        members[key.key]!.add(work);
      } else if (slots.isNotEmpty && slots.last is List<Work>) {
        (slots.last as List<Work>).add(work);
      } else {
        slots.add(<Work>[work]);
      }
    }
    return [
      for (final slot in slots)
        if (slot is List<Work>)
          ArrangementLine.loose('loose.${slot.first.galleryId}', slot)
        else
          ArrangementLine.group(() {
            final key = slot as String;
            var groupWorks = members[key] ?? const <Work>[];
            // A story reads from its first part, whatever order the folder is in.
            if (grouping == FolderGrouping.story) groupWorks = sorted(groupWorks, FolderSort.title);
            return WorkGroup(id: '${grouping.raw}.$key', grouping: grouping, key: key, title: titles[key] ?? key, works: groupWorks);
          }()),
    ];
  }

  /// Every work of one group, in the folder's order (a story from its first part).
  static List<Work> members(GroupPage page, List<Work> works, FolderSort sort) {
    final keys = groupKeys(works, page.grouping);
    final found = [
      for (var index = 0; index < works.length; index++)
        if (keys[index]?.key == page.key) works[index],
    ];
    return sorted(found, page.grouping == FolderGrouping.story ? FolderSort.title : sort);
  }

  static List<({String key, String name})?> groupKeys(List<Work> works, FolderGrouping grouping) {
    switch (grouping) {
      case FolderGrouping.none:
        return List.filled(works.length, null);
      case FolderGrouping.auto:
        // A work without an artist groups under its circle (`folderArtistNames`); one with neither
        // stays loose, where it is, rather than in a group of works by nobody named.
        return primaryNames(works, (work) => work.folderArtistNames);
      case FolderGrouping.artist:
        // By the artist alone, never the circle; works nobody named an artist for make one group
        // of their own.
        final unknown = unknownArtistName;
        return [for (final name in primaryNames(works, (work) => work.artistOnlyNames)) name ?? (key: unknownArtistKey, name: unknown)];
      case FolderGrouping.series:
        return primaryNames(works, (work) => work.seriesNames);
      case FolderGrouping.story:
        final artists = primaryNames(works, (work) => work.folderArtistNames);
        return [
          for (var index = 0; index < works.length; index++)
            () {
              final work = works[index];
              if (!work.hasTitle) return null;
              final story = storyTitle(work.title ?? '');
              if (story.runes.length < 2) return null;
              return (key: '${artists[index]?.key ?? ''}\u0000${fold(story)}', name: story);
            }(),
        ];
    }
  }

  /// Each work's name for a list of names, such as its artists: of a work's names, the one most
  /// works in the list share, then the one it lists first.
  static List<({String key, String name})?> primaryNames(List<Work> works, List<String> Function(Work work) names) =>
      primaryNamesOf([for (final work in works) names(work)]);

  /// The same for lists of names already read, as image and video mode give them.
  static List<({String key, String name})?> primaryNamesOf(List<List<String>> names) {
    final lists = [
      for (final list in names)
        () {
          final seen = <String>{};
          return [
            for (final name in list)
              if (fold(name) case final key when key.isNotEmpty && !anonymous.contains(key) && seen.add(key)) (key: key, name: name),
          ];
        }(),
    ];
    final counts = <String, int>{};
    for (final list in lists) {
      for (final item in list) {
        counts[item.key] = (counts[item.key] ?? 0) + 1;
      }
    }
    return [
      for (final list in lists)
        () {
          if (list.length <= 1) return list.firstOrNull;
          var best = list.first;
          for (final item in list.skip(1)) {
            if ((counts[item.key] ?? 0) > (counts[best.key] ?? 0)) best = item;
          }
          return best;
        }(),
    ];
  }

  /// Names that say nobody in particular never make a group.
  static const anonymous = {'anonymous', 'unknown', 'unknown artist', 'unknown_artist', 'artist_request', 'original', 'various', 'n/a'};

  static String _displayTitle(Work work) => work.hasTitle ? (work.title ?? '') : '${work.galleryId}';

  /// Names repeat across a folder (one artist, many works), so each is folded once.
  /// Lowercase, full-width letters and digits as plain ones, Latin accents dropped, single spaces.
  static String fold(String text) => _foldCache.lookup(text, () {
    final out = StringBuffer();
    var space = false;
    var started = false;
    for (var rune in text.runes) {
      if (rune == 0x3000) {
        rune = 0x20;
      } else if (rune >= 0xFF01 && rune <= 0xFF5E) {
        rune -= 0xFEE0;
      }
      if (_isSpace(rune)) {
        space = started;
        continue;
      }
      if (space) out.write(' ');
      space = false;
      started = true;
      if (rune >= 0x41 && rune <= 0x5A) {
        out.writeCharCode(rune + 32);
      } else if (rune < 0x80) {
        out.writeCharCode(rune);
      } else {
        final lower = String.fromCharCode(rune).toLowerCase();
        out.write(_plainLetters[lower] ?? lower);
      }
    }
    return out.toString();
  });

  static bool _isSpace(int rune) =>
      rune == 0x20 ||
      (rune >= 0x09 && rune <= 0x0D) ||
      rune == 0x85 ||
      rune == 0xA0 ||
      rune == 0x1680 ||
      (rune >= 0x2000 && rune <= 0x200A) ||
      rune == 0x2028 ||
      rune == 0x2029 ||
      rune == 0x202F ||
      rune == 0x205F ||
      rune == 0x3000;

  static final Map<String, String> _plainLetters = () {
    const groups = {
      'àáâãäåāăą': 'a',
      'çćĉċč': 'c',
      'ďđ': 'd',
      'èéêëēĕėęě': 'e',
      'ĝğġģ': 'g',
      'ĥħ': 'h',
      'ìíîïĩīĭįı': 'i',
      'ĵ': 'j',
      'ķ': 'k',
      'ĺļľŀł': 'l',
      'ñńņňŉ': 'n',
      'òóôõöøōŏő': 'o',
      'ŕŗř': 'r',
      'śŝşš': 's',
      'ţťŧ': 't',
      'ùúûüũūŭůűų': 'u',
      'ŵ': 'w',
      'ýÿŷ': 'y',
      'źżž': 'z',
    };
    return {
      for (final MapEntry(key: letters, value: plain) in groups.entries)
        for (final letter in letters.split('')) letter: plain,
    };
  }();

  /// A key whose plain order is natural order: case and width folded, and every run of digits
  /// padded to 12, so "Part 2" sorts before "Part 10" without a locale-aware compare per step.
  static String naturalKey(String text) => _naturalCache.lookup(text, () {
    final key = StringBuffer();
    final digits = StringBuffer();
    void flush() {
      if (digits.isEmpty) return;
      final run = digits.toString();
      var start = 0;
      while (start < run.length && run.codeUnitAt(start) == 0x30) {
        start++;
      }
      final trimmed = run.substring(start);
      key.write('0' * (12 - trimmed.length).clamp(0, 12));
      key.write(trimmed);
      digits.clear();
    }

    // Folding has turned full-width digits into these.
    for (final rune in fold(text).runes) {
      if (rune >= 0x30 && rune <= 0x39) {
        digits.writeCharCode(rune);
      } else {
        flush();
        key.writeCharCode(rune);
      }
    }
    flush();
    return key.toString();
  });

  // MARK: Story titles

  /// A title without what tells one part of a story from another: notes in brackets, such as a
  /// circle, an event or a translator, an English title after " | ", and a part number or part
  /// word at the end. "Summer Days 2", "Summer Days Vol.3" and "Summer Days 後編" all read
  /// "Summer Days". Remembered, since a folder asks for the same titles again and again.
  static String storyTitle(String title) => _storyCache.lookup(title, () {
    var text = title;
    final bar = text.indexOf(' | ');
    if (bar >= 0) text = text.substring(0, bar);
    // Innermost first, so "[Circle (Artist)]" goes whole.
    while (text.runes.any(_openers.contains)) {
      final bare = text.replaceAll(_brackets, ' ');
      if (bare == text) break;
      text = bare;
    }
    text = _trimmed(text);
    // Most titles end in a plain word; only one that could end in a part marker is matched.
    while (text.isNotEmpty && _isPartFinal(text.runes.last)) {
      var shorter = text;
      for (final pattern in _partEndings) {
        shorter = _trimmed(shorter.replaceAll(pattern, ''));
      }
      if (shorter == text || shorter.isEmpty) break;
      text = shorter;
    }
    return text;
  });

  static final _openers = '[({【（〔'.runes.toSet();

  /// The last characters a part marker can end with.
  static final _partFinalSet = 'ivxIVX一二三四五六七八九十百話巻章部編弾幕篇上中下편화권부전nN'.runes.toSet();
  static final _decimalDigit = RegExp(r'^\p{Nd}$', unicode: true);
  static bool _isPartFinal(int rune) => _partFinalSet.contains(rune) || _decimalDigit.hasMatch(String.fromCharCode(rune));

  static RegExp _expression(String pattern) => RegExp(pattern, caseSensitive: false, unicode: true);

  static final _brackets = _expression(r'[\[\(\{【（〔][^\[\(\{【（〔\]\)\}】）〕]*[\]\)\}】）〕]');
  static const _separators = r'[\s\-~～:：・,_#]';
  static final _partEndings = [
    // 2, Vol. 3, Part 4, 第5話, 3권, #6
    '$_separators*(?:(?:vol(?:ume)?|part|chapter|ch|episode|ep|act|no|book|season|第)\\.?\\s*)?[0-9０-９]+(?:\\.[0-9]+)?\\s*(?:話|巻|章|部|編|弾|幕|편|화|권|부)?\$',
    // Roman numerals stand apart from the word before them: "Days II", never "Sex".
    '$_separators+(?:i{1,3}|iv|vi{0,3}|ix|x)\$',
    // 第三話, その二, " 三"
    '(?:第[一二三四五六七八九十百]+[話巻章部編幕]?|(?:其の|その|其ノ)[一二三四五六七八九十]+|$_separators+[一二三四五六七八九十]+)\$',
    '$_separators*(?:前編|中編|後編|前篇|中篇|後篇|上巻|中巻|下巻|完結編|最終話|総集編|番外編|전편|중편|후편|완결편|외전|zenpen|chuuhen|kouhen|kanketsuhen)\$',
    // 上 / 中 / 下 only after a gap, so a title ending in the character is kept.
    '$_separators+[上中下]\$',
  ].map(_expression).toList();

  static final _edges = RegExp(r'^[\s\-~～:：・,_#]+|[\s\-~～:：・,_#]+$', unicode: true);
  static final _spaces = RegExp(r'\s+', unicode: true);
  static String _trimmed(String text) => text.replaceAll(_edges, '').split(_spaces).where((word) => word.isNotEmpty).join(' ');

  static final _foldCache = _Memo(50000);
  static final _naturalCache = _Memo(50000);
  static final _storyCache = _Memo(50000);
}

/// `FolderArrangement.Sort`; the raw values are the synced JSON's, as on iOS.
enum FolderSort {
  /// The newest saves first, as before this choice existed.
  saved('saved'),
  savedOldest('savedOldest'),
  artist('artist'),
  title('title'),
  recentlyRead('recentlyRead');

  const FolderSort(this.raw);
  final String raw;

  static FolderSort parse(Object? raw) => values.where((sort) => sort.raw == raw).firstOrNull ?? saved;
}

/// `FolderArrangement.Grouping`; the raw values are the synced JSON's, as on iOS.
enum FolderGrouping {
  /// The default: one artist's works together, or one circle's when a work names no artist
  /// (`folderArtistNames`); a work with neither stays loose.
  auto('auto'),
  none('none'),

  /// The artist alone, never the circle (`artistOnlyNames`); works by nobody named make one
  /// Unknown Artist group.
  artist('artist'),

  /// Works whose titles differ only by a number or a part word, by one artist.
  story('story'),

  /// The series tag.
  series('series');

  const FolderGrouping(this.raw);
  final String raw;

  static FolderGrouping parse(Object? raw) => values.where((grouping) => grouping.raw == raw).firstOrNull ?? auto;
}

/// A run of loose works, or one group's works.
@immutable
class ArrangementLine {
  const ArrangementLine.loose(this.id, this.works) : group = null;
  ArrangementLine.group(WorkGroup this.group) : id = group.id, works = group.works;

  final String id;
  final List<Work> works;
  final WorkGroup? group;

  @override
  String toString() => group == null ? 'loose(${works.map((work) => work.galleryId).toList()})' : 'group(${group!.title})';
}

@immutable
class WorkGroup {
  const WorkGroup({required this.id, required this.grouping, required this.key, required this.title, required this.works});
  final String id;
  final FolderGrouping grouping;
  final String key;
  final String title;
  final List<Work> works;

  /// When the newest of its works was saved.
  String get lastSaved => works.fold('', (latest, work) => work.bookmarkedAt.compareTo(latest) > 0 ? work.bookmarkedAt : latest);
  GroupPage get page => GroupPage(grouping: grouping, key: key, title: title);
}

/// One group's own page, opened from its strip: every work of the group in the folder.
@immutable
class GroupPage {
  const GroupPage({required this.grouping, required this.key, required this.title});
  final FolderGrouping grouping;
  final String key;
  final String title;
  String get id => '${grouping.raw}.$key';

  @override
  bool operator ==(Object other) => other is GroupPage && other.grouping == grouping && other.key == key && other.title == title;
  @override
  int get hashCode => Object.hash(grouping, key, title);
}

extension WorkArrangementNames on Work {
  /// The names the comics feed's runs read: the work's artists, or its groups (circles) when its
  /// artist field is empty.
  List<String> get artistNames {
    final found = _names(artists);
    return found.isEmpty ? _names(groups) : found;
  }

  /// The names a Saved folder groups By Artist: the work's artists alone, never its circle.
  List<String> get artistOnlyNames => _names(artists);

  /// The names a Saved folder groups automatically and sorts by artist with: the work's
  /// artists, or its groups (circles) when it names no artist, or only names that say nobody
  /// in particular. A circle and an artist whose names fold alike are one name, so they share
  /// a group.
  List<String> get folderArtistNames {
    final found = _names(artists);
    final named = found.any((name) {
      final key = FolderArrangement.fold(name);
      return key.isNotEmpty && !FolderArrangement.anonymous.contains(key);
    });
    return named ? found : _names(groups);
  }

  List<String> get seriesNames => _names(series);

  static List<String> _names(String? value) {
    if (value == null || value.isEmpty) return const [];
    return [
      for (final part in value.split(','))
        if (part.trim() case final name when name.isNotEmpty) name,
    ];
  }
}

/// A bounded memo, the stand-in for `NSCache`: when full it starts over.
class _Memo {
  _Memo(this.limit);
  final int limit;
  final _values = HashMap<String, String>();

  String lookup(String key, String Function() make) {
    final known = _values[key];
    if (known != null) return known;
    if (_values.length >= limit) _values.clear();
    return _values[key] = make();
  }
}

// MARK: - What a works screen shows

/// Everything the works grid shows, worked out from the works read: the categories, the works in
/// the order shown (the viewer pages through them in that order) and, when grouped, the lines.
@immutable
class WorksLayout {
  const WorksLayout({this.categories = const [], this.works = const [], this.lines = const []});
  final List<({String key, int count})> categories;
  final List<Work> works;
  final List<ArrangementLine> lines;

  /// Pure, and slow for a large folder, so the screen runs it off the UI isolate ([compute]).
  static WorksLayout make({required List<Work> scope, String category = '', FolderArrangement? arrangement, GroupPage? page}) {
    final counts = <String, int>{};
    for (final work in scope) {
      final key = GalleryCategory.key(work.type ?? '');
      if (key.isNotEmpty) counts[key] = (counts[key] ?? 0) + 1;
    }
    final categories = [for (final entry in counts.entries) (key: entry.key, count: entry.value)]
      ..sort((a, b) => a.count != b.count ? b.count.compareTo(a.count) : a.key.compareTo(b.key));
    // A group's page takes its works from the whole folder, as the strip that opened it did.
    var shown = scope;
    if (page != null) shown = FolderArrangement.members(page, scope, arrangement?.sort ?? FolderSort.saved);
    if (category.isNotEmpty) shown = shown.where((work) => GalleryCategory.key(work.type ?? '') == category).toList();
    if (page != null || arrangement == null || arrangement.isPlain) return WorksLayout(categories: categories, works: shown);
    final lines = arrangement.lines(shown);
    return WorksLayout(
      categories: categories,
      works: [for (final line in lines) ...line.works],
      lines: arrangement.grouping == FolderGrouping.none ? const [] : lines,
    );
  }

  /// [make] on another isolate. Only positions come back, so the screen keeps its own works
  /// rather than a copy of thousands of them.
  static Future<WorksLayout> compute({required List<Work> scope, String category = '', FolderArrangement? arrangement, GroupPage? page}) async {
    final plan = await Isolate.run(() => _IndexedLayout.of(scope, make(scope: scope, category: category, arrangement: arrangement, page: page)));
    return plan.resolve(scope);
  }
}

/// A layout as positions in the works it was made from, which is all an isolate sends back.
class _IndexedLayout {
  _IndexedLayout(this.categories, this.works, this.lines);
  final List<({String key, int count})> categories;
  final List<int> works;
  final List<({String id, List<int> works, FolderGrouping? grouping, String key, String title})> lines;

  static _IndexedLayout of(List<Work> scope, WorksLayout layout) {
    final positions = HashMap<Work, int>.identity();
    for (var index = 0; index < scope.length; index++) {
      positions[scope[index]] = index;
    }
    List<int> indices(List<Work> works) => [for (final work in works) positions[work]!];
    return _IndexedLayout(layout.categories, indices(layout.works), [
      for (final line in layout.lines)
        (id: line.id, works: indices(line.works), grouping: line.group?.grouping, key: line.group?.key ?? '', title: line.group?.title ?? ''),
    ]);
  }

  WorksLayout resolve(List<Work> scope) {
    List<Work> picked(List<int> indices) => [for (final index in indices) scope[index]];
    return WorksLayout(
      categories: categories,
      works: picked(works),
      lines: [
        for (final line in lines)
          if (line.grouping case final grouping?)
            ArrangementLine.group(
              WorkGroup(
                id: line.id,
                grouping: grouping,
                key: line.key,
                // Another isolate has no wording loaded, so the unknown artist is named here.
                title: grouping == FolderGrouping.artist && line.key == FolderArrangement.unknownArtistKey ? FolderArrangement.unknownArtistName : line.title,
                works: picked(line.works),
              ),
            )
          else
            ArrangementLine.loose(line.id, picked(line.works)),
      ],
    );
  }
}

/// A grouped folder's grid, row by row: loose works cut into rows of the grid's columns, each its
/// own row so a long folder stays lazy, and each group one strip. A row is named by its first work.
@immutable
class WorkRow {
  const WorkRow.cards(this.id, List<Work> this.cards) : group = null;
  const WorkRow.group(this.id, WorkGroup this.group) : cards = null;
  final int id;
  final List<Work>? cards;
  final WorkGroup? group;

  bool contains(int galleryID) => (cards ?? group!.works).any((work) => work.galleryId == galleryID);

  static List<WorkRow> rows(List<ArrangementLine> lines, int columns) {
    final perRow = columns < 1 ? 1 : columns;
    final rows = <WorkRow>[];
    for (final line in lines) {
      final group = line.group;
      if (group != null) {
        if (group.works.isNotEmpty) rows.add(WorkRow.group(group.works.first.galleryId, group));
        continue;
      }
      for (var start = 0; start < line.works.length; start += perRow) {
        final cards = line.works.sublist(start, (start + perRow).clamp(0, line.works.length));
        rows.add(WorkRow.cards(cards.first.galleryId, cards));
      }
    }
    return rows;
  }
}

/// The last works each library screen showed, so going back into a folder shows them at once
/// while they are read again.
abstract final class WorksScreenCache {
  static final _entries = <String, ({List<Work> scope, List<Folder> folders, FolderArrangement arrangement, WorksLayout layout})>{};
  static final _recent = <String>[];
  static const limit = 6;

  static ({List<Work> scope, List<Folder> folders, FolderArrangement arrangement, WorksLayout layout})? entry(String key) => _entries[key];

  static void store(String key, ({List<Work> scope, List<Folder> folders, FolderArrangement arrangement, WorksLayout layout}) entry) {
    _entries[key] = entry;
    _recent
      ..remove(key)
      ..add(key);
    while (_recent.length > limit) {
      _entries.remove(_recent.removeAt(0));
    }
  }

  @visibleForTesting
  static void clear() {
    _entries.clear();
    _recent.clear();
  }
}

// MARK: - Storage

extension AppDatabaseFolderArrangement on AppDatabase {
  static String? arrangementKey(SqlDatabase db, int? folderId) {
    if (folderId == null) return FolderArrangement.keyPrefix + FolderArrangement.allKey;
    final identity = db.value<String>('SELECT sync_id FROM folders WHERE id = ?', [folderId]);
    return identity == null ? null : FolderArrangement.keyPrefix + identity;
  }

  /// Read with the folder's works, so a choice made on another device shows when it syncs.
  static FolderArrangement fetchArrangement(SqlDatabase db, int? folderId) {
    final key = arrangementKey(db, folderId);
    if (key == null) return const FolderArrangement();
    return FolderArrangement.decode(db.value<Uint8List>('SELECT value FROM library_order WHERE key = ?', [key]));
  }

  FolderArrangement arrangement(int? folderId) => dbWriter.read((db) => fetchArrangement(db, folderId));

  /// The default keeps no row, so a folder nobody arranged syncs nothing.
  void setArrangement(FolderArrangement arrangement, int? folderId) => dbWriter.write((db) {
    // A folder that has not synced yet gets its identity now, as a smart folder's rule does.
    final key = FolderArrangement.keyPrefix + (folderId == null ? FolderArrangement.allKey : AppDatabaseFolderRules.folderIdentity(folderId, db));
    if (arrangement.isDefault) {
      db.execute('DELETE FROM library_order WHERE key = ?', [key]);
    } else {
      db.execute('INSERT OR REPLACE INTO library_order VALUES (?, ?)', [key, encodeSwiftJson(arrangement.toJson())]);
    }
  });
}
