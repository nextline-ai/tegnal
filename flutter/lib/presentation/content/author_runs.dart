import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';

import '../../core/storage/folder_arrangement.dart' show FolderArrangement;
import '../../core/support/l10n.dart';
import '../design/tegnal_theme.dart';
import '../works/artwork_grid.dart';

/// `AuthorRuns`: a comics feed sometimes lists many works by one artist at once, which pushes
/// everything else down. Three or more works by one artist, each within a few works of the one
/// before, are shown as one row with the artist's name instead of a card each.
abstract final class AuthorRuns {
  /// Works by one artist that make a run: three, and always more than a row holds, so a run
  /// never replaces what would fit in a single row anyway (four in three columns).
  static int minimum(int columns) => math.max(3, columns + 1);

  /// Other works allowed between two of the artist's works in one run.
  static const allowedGap = 5;

  /// Runs among works whose artists are known; null is a work not loaded yet, which never joins
  /// a run but counts as a work between two of one. A loaded work that names no artist, or only a
  /// name that says nobody in particular ("anonymous", "original", "n/a":
  /// [FolderArrangement.anonymous]), stays a card, counting as a work between, unless [unknown]
  /// lets it run with the others like it (Group Unknown Artists Together): such works are mostly by
  /// different people. A work by several artists can join a run for any of them, and joins one run
  /// at most: the longer one wins, then the earlier.
  static List<AuthorRun> runs(List<List<String>?> artists, {int columns = 2, bool unknown = false}) {
    final least = minimum(columns);
    final positions = <String, List<int>>{};
    final names = <String, String>{};
    const unknownKey = FolderArrangement.unknownArtistKey;
    for (var index = 0; index < artists.length; index++) {
      final list = artists[index];
      if (list == null) continue;
      final seen = <String>{};
      var named = false;
      for (final name in list) {
        final trimmed = name.trim();
        final key = trimmed.toLowerCase();
        if (key.isEmpty || FolderArrangement.anonymous.contains(key)) continue;
        named = true;
        if (!seen.add(key)) continue;
        positions.putIfAbsent(key, () => []).add(index);
        names.putIfAbsent(key, () => trimmed);
      }
      if (!named && unknown) positions.putIfAbsent(unknownKey, () => []).add(index);
    }
    final candidates = <(String, List<int>)>[
      for (final entry in positions.entries)
        for (final chain in _chains(entry.value, least)) (entry.key, chain),
    ];
    candidates.sort((first, second) {
      if (first.$2.length != second.$2.length) return second.$2.length.compareTo(first.$2.length);
      if (first.$2.first != second.$2.first) return first.$2.first.compareTo(second.$2.first);
      return first.$1.compareTo(second.$1);
    });
    final taken = <int>{};
    final accepted = <AuthorRun>[];
    for (final (key, members) in candidates) {
      for (final chain in _chains([
        for (final member in members)
          if (!taken.contains(member)) member,
      ], least)) {
        taken.addAll(chain);
        final unknown = key == unknownKey;
        accepted.add(AuthorRun(unknown ? FolderArrangement.unknownArtistName : names[key] ?? key, chain, unknown: unknown));
      }
    }
    accepted.sort((first, second) => first.members.first.compareTo(second.members.first));
    return accepted;
  }

  /// `AuthorRuns.artists(_:keptAsCards:)`: the artists runs are made from, with each work kept as
  /// a card standing as one not loaded yet: it counts as a work between two of a run but joins
  /// none. A work stays a card once its row has been scrolled with; a run taking it later moved
  /// the rows on screen, and every row above the screen, while the list was scrolled.
  static List<List<String>?> keepingCards(List<List<String>?> artists, bool Function(int index) keptAsCard) => [
    for (var index = 0; index < artists.length; index++) keptAsCard(index) ? null : artists[index],
  ];

  /// Settings › Explore & Search › Group Works by Artist, on unless a person turned it off. Comics
  /// mode keeps it in `ReaderPreferences.defaults` ([ContentEnvironment.groupsArtists]), image mode
  /// in `ReaderPreferences.booruDefaults` (`BooruContext.groupsArtists`), as iOS does.
  static const preferenceKey = 'explore.groupsArtists';
  static const booruPreferenceKey = 'booru.groupsArtists';

  /// Settings › Explore & Search › Group Unknown Artists Together, off unless a person turned it
  /// on: works that name no artist are mostly by different people, so they stay cards. Kept per
  /// mode beside Group Works by Artist ([ContentEnvironment.groupsUnknownArtists],
  /// `BooruContext.groupsUnknownArtists`), and only read while that is on.
  static const unknownPreferenceKey = 'explore.groupsUnknownArtists';
  static const booruUnknownPreferenceKey = 'booru.groupsUnknownArtists';

  /// Whether a feed folds one artist's works into runs: only with the switch on, and never in a
  /// feed that is one artist's own (their page, or a search for them), whose works are all theirs.
  static bool groups({required bool enabled, bool oneArtist = false, required String query, required List<List<String>?> artists}) {
    if (!enabled || oneArtist) return false;
    return !searchesOneArtist(query, artists);
  }

  /// A search for one artist lists that artist's works, which are never folded into a run of
  /// theirs: an `artist:` term, or words that are the name of an artist of the first works found
  /// ("Some Artist", "some_artist" and "artist:some_artist" all count).
  static bool searchesOneArtist(String text, List<List<String>?> artists) {
    final terms = text.split(RegExp(r'\s+')).where((term) => term.isNotEmpty).toList();
    if (terms.isEmpty) return false;
    if (terms.where((term) => term.toLowerCase().startsWith('artist:')).length == 1) return true;
    // Other namespaced terms (a language, a tag) narrow the search; the free words must name the artist.
    final words = terms.where((term) => !term.contains(':')).toList();
    if (words.isEmpty) return false;
    final wanted = _name(words.join(' '));
    return artists.take(24).any((list) => list?.any((artist) => _name(artist) == wanted) ?? false);
  }

  static String _name(String text) => text
      .replaceAll('_', ' ')
      .replaceAll(RegExp('^["\' ]+|["\' ]+\$'), '')
      .toLowerCase()
      .split(RegExp(r'\s+'))
      .where((part) => part.isNotEmpty)
      .join(' ');

  /// Ascending positions split where too many works lie between two, keeping long enough parts.
  static List<List<int>> _chains(List<int> list, int minimum) {
    final result = <List<int>>[];
    var current = <int>[];
    for (final position in list) {
      if (current.isNotEmpty && position - current.last > allowedGap + 1) {
        if (current.length >= minimum) result.add(current);
        current = [];
      }
      current.add(position);
    }
    if (current.length >= minimum) result.add(current);
    return result;
  }

  /// Lines for [count] works in [columns] columns. A run takes the place of its first work; one
  /// that starts partway through a row comes after that row, so no row is left short.
  static List<AuthorRunLine> lines(int count, List<AuthorRun> runs, int columns) {
    final perRow = math.max(1, columns);
    final starts = {for (final run in runs) run.members.first: run};
    final grouped = {for (final run in runs) ...run.members};
    final lines = <AuthorRunLine>[];
    var row = <int>[];
    final waiting = <AuthorRun>[];
    for (var index = 0; index < count; index++) {
      final run = starts[index];
      if (run != null) {
        if (row.isEmpty) {
          lines.add(AuthorRunLine.run(run));
        } else {
          waiting.add(run);
        }
        continue;
      }
      if (grouped.contains(index)) continue;
      row.add(index);
      if (row.length == perRow) {
        lines.add(AuthorRunLine.works(row));
        row = [];
        lines.addAll(waiting.map(AuthorRunLine.run));
        waiting.clear();
      }
    }
    if (row.isNotEmpty) lines.add(AuthorRunLine.works(row));
    lines.addAll(waiting.map(AuthorRunLine.run));
    return lines;
  }

  /// `AuthorRuns.cut`: where a long list can drop the works before it without moving a single
  /// line after it: the first position of a line at or after [atLeast] from which the rest lays
  /// out exactly as it does now. Null when no such line is found among the next few.
  static int? cut(List<AuthorRunLine> lines, List<List<String>?> artists, {required int columns, required bool groups, bool unknown = false, required int atLeast}) {
    var tries = 0;
    for (var index = 0; index < lines.length; index++) {
      final start = lines[index].first;
      if (start < atLeast) continue;
      final rest = artists.sublist(start);
      final laid = AuthorRuns.lines(rest.length, groups ? runs(rest, columns: columns, unknown: unknown) : const [], columns);
      if (listEquals(laid, [for (final line in lines.skip(index)) line.shifted(-start)])) return start;
      if (++tries == 8) return null;
    }
    return null;
  }
}

/// One artist's works close together, as positions in the list.
@immutable
class AuthorRun {
  const AuthorRun(this.artist, this.members, {this.unknown = false});
  final String artist;
  final List<int> members;

  /// Works whose artist nobody named: their run has no artist page to open.
  final bool unknown;

  @override
  bool operator ==(Object other) => other is AuthorRun && other.artist == artist && listEquals(other.members, members) && other.unknown == unknown;
  @override
  int get hashCode => Object.hash(artist, Object.hashAll(members), unknown);
  @override
  String toString() => 'AuthorRun($artist, $members${unknown ? ', unknown' : ''})';
}

/// A line of the feed: a row of cards, or one artist's run.
@immutable
class AuthorRunLine {
  const AuthorRunLine.works(this.positions) : run = null;
  AuthorRunLine.run(AuthorRun this.run) : positions = run.members;

  /// Every position the line shows.
  final List<int> positions;
  final AuthorRun? run;

  /// The first position the line shows, which names it in the list.
  int get first => positions.first;

  AuthorRunLine shifted(int amount) {
    final run = this.run;
    return run == null
        ? AuthorRunLine.works([for (final position in positions) position + amount])
        : AuthorRunLine.run(AuthorRun(run.artist, [for (final member in run.members) member + amount], unknown: run.unknown));
  }

  @override
  bool operator ==(Object other) => other is AuthorRunLine && other.run == run && listEquals(other.positions, positions);
  @override
  int get hashCode => Object.hash(run, Object.hashAll(positions));
  @override
  String toString() => run == null ? 'works($positions)' : 'run($run)';
}

/// `AuthorRunCard`: one artist's run, their name (which opens their works) over a strip of the
/// works' cards.
class AuthorRunCard extends StatelessWidget {
  const AuthorRunCard({
    super.key,
    required this.artist,
    required this.count,
    required this.style,
    required this.openArtist,
    required this.card,
    this.icon = CupertinoIcons.rectangle_stack_person_crop,
    this.caption,
    this.hint,
    this.showsArtists = false,
    this.cardCount,
    this.trailing,
    this.cardWidth,
  });

  final String artist;
  final int count;
  final ArtworkCellStyle style;

  /// Null for a run of works without an artist: there is no page of theirs to open.
  final VoidCallback? openArtist;

  /// A folder's groups use the same card for a story or a series, with their own icon and words.
  final IconData icon;
  final String? caption;
  final String? hint;
  final bool showsArtists;

  /// Each card's width in the strip; the grid's strip width when null.
  final double? cardWidth;

  /// How many of the [count] works the strip lays out; all of them when null.
  final int? cardCount;

  /// Laid out after the cards, such as a More tile, in the strip style.
  final Widget Function(ArtworkCellStyle style)? trailing;

  /// The card of the run's [index]th work, laid out with the given strip style.
  final Widget Function(int index, ArtworkCellStyle style) card;

  @override
  Widget build(BuildContext context) {
    // Strip cards are the grid's cards, sized and lettered alike; the header names the artist,
    // so each card repeating it is noise.
    final strip = style.copyWith(width: cardWidth ?? style.stripWidth, showsArtists: showsArtists, listsTags: false);
    final shown = cardCount ?? count;
    final gap = style.spacing;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: ShapeDecoration(
        color: TegnalColors.secondaryBackground.resolveFrom(context),
        shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(math.max(12, style.radius(14)))),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            button: openArtist != null,
            hint: openArtist == null ? null : hint ?? L10n.text('Shows all works by this artist'),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: openArtist,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    Icon(icon, size: 20, color: TegnalColors.tint.resolveFrom(context)),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TegnalType.style(15, weight: FontWeight.w600, color: TegnalColors.label.resolveFrom(context)),
                          ),
                          const SizedBox(height: 1),
                          Text(
                            caption ?? L10n.text('%@ works in a row', ['$count']),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TegnalType.style(12, color: TegnalColors.secondaryLabel.resolveFrom(context)),
                          ),
                        ],
                      ),
                    ),
                    if (openArtist != null) ...[
                      const SizedBox(width: 4),
                      Icon(CupertinoIcons.chevron_right, size: 13, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
                    ],
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var index = 0; index < shown; index++) ...[if (index > 0) SizedBox(width: gap), SizedBox(width: strip.width, child: card(index, strip))],
                if (trailing case final trailing?) ...[if (shown > 0) SizedBox(width: gap), SizedBox(width: strip.width, child: trailing(strip))],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
