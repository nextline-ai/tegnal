import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/content/content_environment.dart';
import 'package:tegnal/core/content/fixture_content_source.dart';
import 'package:tegnal/core/content/gallery_content.dart';
import 'package:tegnal/core/storage/folder_arrangement.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/domain/models.dart';
import 'package:tegnal/presentation/content/author_runs.dart';
import 'package:tegnal/presentation/content/gallery_feed_loader.dart';
import 'package:tegnal/presentation/content/page_image_store.dart';

/// The long fixture feed, counting each work's details and how many load at once.
class _CountingFeed extends ContentProviding {
  final _feed = FixtureContentSource(options: {FixtureOption.longFeed});
  final _covers = FixtureContentSource();
  final requested = <int>[];
  int _open = 0;
  int mostAtOnce = 0;

  @override
  Future<NativeGallery> gallery(int id) async {
    requested.add(id);
    _open += 1;
    if (_open > mostAtOnce) mostAtOnce = _open;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    _open -= 1;
    return _feed.gallery(id);
  }

  @override
  Future<GalleryBatch> list(GalleryQuery query, {required int offset, required int count}) => _feed.list(query, offset: offset, count: count);
  @override
  Future<Uint8List> image(GalleryPage page, {required int galleryID, required bool thumbnail}) =>
      _covers.image(page, galleryID: galleryID, thumbnail: thumbnail);
}

void main() {
  test('three works by one artist within five works of each other make a run', () {
    // A at 0, 3 and 9: five other works between 3 and 9 still joins.
    final artists = <List<String>?>[
      ['A'], ['B'], ['C'], ['a '], ['D'], ['E'], ['F'], ['G'], ['H'], ['A'], ['I'], //
    ];
    expect(AuthorRuns.runs(artists), [
      const AuthorRun('A', [0, 3, 9]),
    ]);
    // Six works between two breaks the run, and two works alone are not one.
    final apart = <List<String>?>[
      ['A'], ['A'], ['B'], ['C'], ['D'], ['E'], ['F'], ['G'], ['A'], //
    ];
    expect(AuthorRuns.runs(apart), isEmpty);
    expect(
      AuthorRuns.runs([
        ['A'],
        ['A'],
        ['B'],
      ]),
      isEmpty,
    );
  });

  // testWorksWithoutAnArtistRunTogether.
  test('a search for one artist never runs', () {
    final artists = <List<String>?>[['Some Artist'], ['Some Artist', 'Other'], null, ['some_tag_artist']];
    expect(AuthorRuns.searchesOneArtist('artist:some_artist', const []), isTrue);
    expect(AuthorRuns.searchesOneArtist('artist:some_artist language:korean', const []), isTrue);
    expect(AuthorRuns.searchesOneArtist('some artist', artists), isTrue);
    expect(AuthorRuns.searchesOneArtist('Some_Artist language:korean', artists), isTrue);
    expect(AuthorRuns.searchesOneArtist('some_tag_artist', artists), isTrue);
    expect(AuthorRuns.searchesOneArtist('', artists), isFalse);
    expect(AuthorRuns.searchesOneArtist('female:glasses', artists), isFalse);
    expect(AuthorRuns.searchesOneArtist('artist:a artist:b', artists), isFalse);
    expect(AuthorRuns.searchesOneArtist('summer', artists), isFalse);
  });

  // NativeContentTests.testGroupWorksByArtistOffLaysOutCardsOnly
  test('Group Works by Artist is on by default; off, a feed never forms a run', () {
    final content = ContentEnvironment(browserPreferences: MemoryPreferences());
    expect(content.groupsArtists, isTrue);
    expect(ContentEnvironment.groupsArtistsKey, AuthorRuns.preferenceKey);
    content.groupsArtists = false;
    expect(content.browserPreferences.boolean(AuthorRuns.preferenceKey), isFalse);
    expect(ContentEnvironment(browserPreferences: content.browserPreferences).groupsArtists, isFalse, reason: 'kept across launches');
    expect(AuthorRuns.booruPreferenceKey, isNot(AuthorRuns.preferenceKey), reason: 'image mode keeps its own switch');
    expect(content.groupsUnknownArtists, isFalse, reason: 'Group Unknown Artists Together is off by default');
    expect(ContentEnvironment.groupsUnknownArtistsKey, AuthorRuns.unknownPreferenceKey);
    content.groupsUnknownArtists = true;
    expect(ContentEnvironment(browserPreferences: content.browserPreferences).groupsUnknownArtists, isTrue);

    final artists = <List<String>?>[['A'], ['A'], ['A'], ['A'], ['B']];
    expect(AuthorRuns.groups(enabled: true, query: '', artists: artists), isTrue);
    expect(AuthorRuns.groups(enabled: false, query: '', artists: artists), isFalse);
    expect(AuthorRuns.groups(enabled: true, oneArtist: true, query: '', artists: artists), isFalse, reason: "an artist's own feed never runs");
    expect(AuthorRuns.groups(enabled: true, query: 'artist:a', artists: artists), isFalse);
    List<AuthorRunLine> lines(bool groups) => AuthorRuns.lines(artists.length, groups ? AuthorRuns.runs(artists, columns: 2) : const [], 2);
    expect(lines(AuthorRuns.groups(enabled: true, query: '', artists: artists)).where((line) => line.run != null), hasLength(1));
    expect(lines(AuthorRuns.groups(enabled: false, query: '', artists: artists)), [
      const AuthorRunLine.works([0, 1]),
      const AuthorRunLine.works([2, 3]),
      const AuthorRunLine.works([4]),
    ]);
    // Group Unknown Artists Together counts only while Group Works by Artist is on.
    final unknown = <List<String>?>[[], [], [], [], ['B']];
    List<AuthorRunLine> unknownLines(bool enabled) => AuthorRuns.lines(
      unknown.length,
      AuthorRuns.groups(enabled: enabled, query: '', artists: unknown) ? AuthorRuns.runs(unknown, columns: 2, unknown: true) : const [],
      2,
    );
    expect([for (final line in unknownLines(true)) ?line.run?.unknown], [true]);
    expect(unknownLines(false), [
      const AuthorRunLine.works([0, 1]),
      const AuthorRunLine.works([2, 3]),
      const AuthorRunLine.works([4]),
    ]);
  });

  // testWorksWithoutAnArtistRunTogetherOnlyWhenAskedTo
  test('works without an artist stay cards unless Group Unknown Artists Together is on; works not loaded yet never run', () {
    final artists = <List<String>?>[
      [], ['A'], [' '], null, ['Anonymous'], null, ['n/a', ''], //
    ];
    expect(AuthorRuns.runs(artists), isEmpty, reason: 'off by default');
    final runs = AuthorRuns.runs(artists, unknown: true);
    expect(runs, [
      AuthorRun(FolderArrangement.unknownArtistName, const [0, 2, 4, 6], unknown: true),
    ]);
    expect(AuthorRuns.lines(7, runs, 2).first, AuthorRunLine.run(runs[0]));
    // Named artists run as before, with or without the switch.
    final named = <List<String>?>[
      ['A'], [], ['A'], [], ['A'], //
    ];
    expect(AuthorRuns.runs(named), [
      const AuthorRun('A', [0, 2, 4]),
    ]);
    expect(AuthorRuns.runs(named, unknown: true), [
      const AuthorRun('A', [0, 2, 4]),
    ]);
    // A placeholder beside a real name: the work is that artist's.
    expect(AuthorRuns.runs([
      ['original', 'B'], ['B'], ['B'], //
    ]), [
      const AuthorRun('B', [0, 1, 2]),
    ]);
    expect(AuthorRuns.cut(AuthorRuns.lines(7, runs, 2), artists, columns: 2, groups: true, unknown: true, atLeast: 0), isNotNull);
  });

  // testExploreRunsKeepAPlaceholderArtistOfAWorkWithACircle.
  test("a placeholder artist runs only as Unknown Artist, circle or not (Saved's circle fallback stays in Saved)", () {
    NativeGallery gallery(int id) =>
        NativeGallery(id: id, title: 'W$id', artists: const ['original'], language: '', type: '', tags: const [], pages: const []);
    final artists = <List<String>?>[for (var id = 1; id <= 3; id++) GalleryDisplay(gallery(id)).artistNames];
    expect(artists, [
      ['original'], ['original'], ['original'], //
    ]);
    // "original" says nobody in particular: such works run only as Unknown Artist, when asked to.
    expect(AuthorRuns.runs(artists), isEmpty);
    expect(AuthorRuns.runs(artists, unknown: true), [
      AuthorRun(FolderArrangement.unknownArtistName, const [0, 1, 2], unknown: true),
    ]);
    // The saved work's own names are as before; only Saved's grouping reads its circle.
    final saved = Work(galleryId: 1, title: 'W', artists: 'original', groups: 'Circle');
    expect(saved.artistNames, ['original']);
    expect(saved.folderArtistNames, ['Circle']);
  });

  test('works not loaded yet count as works between, and each work joins one run', () {
    final unknown = <List<String>?>[
      ['A'], null, null, null, null, null, ['A'], ['A'], [], //
    ];
    expect(AuthorRuns.runs(unknown), [
      const AuthorRun('A', [0, 6, 7]),
    ]);
    // A shared work goes to the longer run; the shorter keeps its run only while it still has three.
    final shared = <List<String>?>[
      ['A'], ['A', 'B'], ['A'], ['B'], ['B'], ['A'], ['B'], //
    ];
    expect(AuthorRuns.runs(shared), [
      const AuthorRun('A', [0, 1, 2, 5]),
      const AuthorRun('B', [3, 4, 6]),
    ]);
  });

  // testWorksKeptAsCardsNeverJoinALaterRun.
  test('works whose rows were scrolled with stay cards when their artist turns out to have a run', () {
    // Works 0–3 were on screen as cards before anyone knew works 4, 6 and 7 are by A as well.
    final artists = <List<String>?>[
      ['X'], ['A'], ['Y'], ['A'], ['A'], ['Z'], ['A'], ['A'], //
    ];
    final kept = AuthorRuns.keepingCards(artists, (index) => index < 4);
    expect(kept.take(4), everyElement(isNull));
    expect(kept.skip(4), artists.skip(4));
    // Without the rows kept, A's run takes works 1 and 3 out of the first two rows.
    expect(AuthorRuns.runs(artists, columns: 2), [
      const AuthorRun('A', [1, 3, 4, 6, 7]),
    ]);
    final before = AuthorRuns.lines(4, const [], 2);
    final after = AuthorRuns.lines(8, AuthorRuns.runs(kept, columns: 2), 2);
    expect(after.take(before.length), before, reason: 'the rows already shown stay as they were');
    expect(after[2].run, const AuthorRun('A', [4, 6, 7]));
    expect(after.last.positions, [5]);
  });

  test("a run takes its first work's place after the row it starts in", () {
    const run = AuthorRun('A', [1, 2, 4]);
    expect(AuthorRuns.lines(7, [run], 2), [
      const AuthorRunLine.works([0, 3]),
      AuthorRunLine.run(run),
      const AuthorRunLine.works([5, 6]),
    ]);
    const atStart = AuthorRun('A', [0, 1, 2]);
    expect(AuthorRuns.lines(5, [atStart], 2), [
      AuthorRunLine.run(atStart),
      const AuthorRunLine.works([3, 4]),
    ]);
    expect(AuthorRuns.lines(5, const [], 3), [
      const AuthorRunLine.works([0, 1, 2]),
      const AuthorRunLine.works([3, 4]),
    ]);
    // A run waiting for a row the list never fills comes after the short last row.
    expect(AuthorRuns.lines(4, [run], 3), [
      const AuthorRunLine.works([0, 3]),
      AuthorRunLine.run(run),
    ]);
  });

  test('a run holds more works than a row: four in three columns', () {
    final artists = <List<String>?>[
      ['A'], ['B'], ['A'], ['A'], ['C'], ['D'], ['A'], //
    ];
    expect(AuthorRuns.minimum(1), 3);
    expect(AuthorRuns.minimum(2), 3);
    expect(AuthorRuns.minimum(3), 4);
    expect(AuthorRuns.runs(artists.sublist(0, 4), columns: 3), isEmpty);
    expect(AuthorRuns.runs(artists, columns: 3), [
      const AuthorRun('A', [0, 2, 3, 6]),
    ]);
    expect(AuthorRuns.runs(artists, columns: 4), isEmpty);
  });

  // testALongListIsCutOnlyWhereTheLinesAfterStayAsTheyAre.
  test('a long list lets go of its first works only where every line after stays as it is', () {
    final plain = List<List<String>?>.filled(10, null);
    final rows = AuthorRuns.lines(10, const [], 3);
    expect(AuthorRuns.cut(rows, plain, columns: 3, groups: true, atLeast: 2), 3, reason: "cut at a row's start, never inside one");
    // Works 1, 2 and 4 make a run that comes after the row [0, 3]: cutting at the run's first work would
    // leave work 3 behind, and cutting at 3 would break the run, so the cut waits for the row after.
    final artists = <List<String>?>[
      ['X'],
      ['A'],
      ['A'],
      ['Y'],
      ['A'],
      ['Z'],
      ['W'],
      ['V'],
    ];
    final laid = AuthorRuns.lines(8, AuthorRuns.runs(artists, columns: 2), 2);
    expect(laid, [
      const AuthorRunLine.works([0, 3]),
      AuthorRunLine.run(const AuthorRun('A', [1, 2, 4])),
      const AuthorRunLine.works([5, 6]),
      const AuthorRunLine.works([7]),
    ]);
    expect(AuthorRuns.cut(laid, artists, columns: 2, groups: true, atLeast: 1), 5);
    expect(AuthorRuns.cut(laid, artists, columns: 2, groups: true, atLeast: 6), 7);
  });

  // testArrivingArtistsLayTheLinesOutAgainOnlyWhenTheyChange.
  test("a work's artists arriving asks the feed to check its lines instead of rebuilding it", () async {
    final source = _CountingFeed();
    final loader = GalleryFeedLoader(source: source, images: PageImageStore(source: source));
    await loader.load(const GalleryQuery(), reset: true, site: 'fixture');
    var notified = 0, arrived = 0;
    loader.addListener(() => notified++);
    loader.artistsArrived = () => arrived++;
    await Future.wait([for (final item in loader.items.take(3)) loader.previews[item]!.load()]);
    await Future<void>.delayed(Duration.zero);
    expect(arrived, greaterThan(0));
    expect(notified, 0, reason: 'the feed builds again only when the check finds its lines changed');
    // Without the check, the loader tells its listeners as before.
    loader.artistsArrived = null;
    await loader.previews[loader.items[5]]!.load();
    await Future<void>.delayed(Duration.zero);
    expect(notified, 1);
  });

  // testAPageComingInChangesOnlyWhatItChanges: the feed builds again only when its works change.
  test('a page starting keeps the list of works; a page coming in replaces it', () async {
    final source = _CountingFeed();
    final loader = GalleryFeedLoader(source: source, images: PageImageStore(source: source));
    await loader.load(const GalleryQuery(), reset: true, site: 'fixture');
    final before = loader.items;
    final next = loader.load(const GalleryQuery(), reset: false);
    expect(loader.loading, isTrue);
    expect(identical(loader.items, before), isTrue, reason: 'only the footer follows a page starting');
    await next;
    expect(loader.loading, isFalse);
    expect(identical(loader.items, before), isFalse);
    expect(loader.items, hasLength(48));
  });

  test('details load ahead for the rows near the viewport, two at a time', () async {
    final source = _CountingFeed();
    final loader = GalleryFeedLoader(
      source: source,
      images: PageImageStore(source: source),
    )..allowsBackfill = () => true;
    await loader.load(const GalleryQuery(), reset: true, site: 'fixture');
    expect(loader.items, hasLength(24));
    loader.prioritizeCovers(0, count: 12, columns: 2);
    final ahead = loader.items.take(12).map((item) => loader.previews[item]!).toList();
    for (var wait = 0; wait < 200 && ahead.any((preview) => preview.display == null || preview.image == null); wait++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(ahead.every((preview) => preview.display != null), isTrue);
    expect(source.requested.toSet(), loader.items.take(12).map((item) => item.id).toSet());
    expect(source.mostAtOnce, lessThanOrEqualTo(2));
    expect(loader.previews[loader.items[12]]!.display, isNull);
  });
}
