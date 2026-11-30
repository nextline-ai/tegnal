import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/booru/booru_client.dart';
import 'package:tegnal/core/booru/booru_fixture_source.dart';
import 'package:tegnal/core/booru/booru_models.dart';
import 'package:tegnal/core/booru/booru_store.dart';
import 'package:tegnal/core/content/content_environment.dart';
import 'package:tegnal/core/content/fixture_content_source.dart';
import 'package:tegnal/core/content/manga_urls.dart';
import 'package:tegnal/core/storage/app_database.dart';
import 'package:tegnal/core/support/swift_json.dart';
import 'package:tegnal/core/taste/recommendation_service.dart';
import 'package:tegnal/core/taste/taste_controller.dart';
import 'package:tegnal/core/taste/taste_feed_state.dart';
import 'package:tegnal/core/taste/taste_learning.dart';
import 'package:tegnal/core/taste/taste_library.dart';
import 'package:tegnal/core/taste/taste_models.dart';
import 'package:tegnal/core/taste/taste_recap.dart';
import 'package:tegnal/core/taste/taste_store.dart';
import 'package:tegnal/core/taste/taste_viewing.dart';

const _source = 'https://a.example';
final _now = DateTime.fromMillisecondsSinceEpoch(1792033200 * 1000, isUtc: true);
var _counter = 0;

TasteEvent _event(
  TasteEventKind kind,
  int id, {
  List<String> tags = const [],
  double days = 1,
  DiscoveryContext? context,
  TasteDwell? dwell,
  TasteSignal? signal,
  String source = _source,
}) => TasteEvent(
  id: 'event-${++_counter}',
  kind: kind,
  item: TasteItem(source: source, id: id, tags: tags),
  context: context ?? DiscoveryContext(origin: DiscoveryOrigin.feed, session: 's'),
  dwell: dwell,
  signal: signal?.name,
  at: unixSeconds(_now) - days * 86400,
);

TasteLearning _learning(List<TasteEvent> events, {Map<String, RecapWorkInfo> library = const {}, TasteControl? control, TasteMode mode = TasteMode.booru}) {
  final value = control ?? TasteControl();
  return TasteLearning(
    index: RecapIndex(events: events, control: value, mode: mode, library: library),
    control: value,
    now: _now,
  );
}

double _weight(TasteLearning model, String tag) => model.tags[TasteControl.tagKey(source: _source, tag: tag)]?.weight ?? 0;

TasteRecommendation _candidate(int id, List<String> tags, {double score = 0.2}) => TasteRecommendation(
  item: TasteItem(source: _source, id: id, tags: tags),
  reason: TasteTag(source: _source, name: tags.first),
  score: score,
  rankingTags: tags.toSet(),
);

/// A server whose first page always holds the same rainy posts.
class _PairSource with BooruTagStudyUnsupported implements BooruProviding {
  final queries = <String>[];
  @override
  Future<BooruBatch> posts(BooruServer server, String query, int page) async {
    queries.add(query);
    if (page != 0) return const BooruBatch(posts: [], hasMore: false);
    return BooruBatch(
      posts: [
        BooruFixtureSource.post(201, server, tags: const ['rain', 'umbrella']),
        BooruFixtureSource.post(202, server, tags: const ['rain']),
        BooruFixtureSource.post(203, server, tags: const ['rain', 'umbrella']),
        BooruFixtureSource.post(204, server, tags: const ['rain', 'lake']),
        BooruFixtureSource.post(205, server, tags: const ['rain', 'street']),
      ],
      hasMore: false,
    );
  }

  @override
  Future<List<BooruTag>> suggestions(BooruServer server, String token) async => [];
  @override
  Future<List<BooruPool>> pools(BooruServer server, String query, int page) async => [];
  @override
  Future<BooruBatch> poolPosts(BooruServer server, int poolID, int page) async => const BooruBatch(posts: [], hasMore: false);
  @override
  Future<List<BooruNote>> notes(BooruServer server, int postID) async => [];
  @override
  Future<BooruPost> details(BooruServer server, BooruPost post) async => post;
}

(TasteController, BooruServer, _PairSource) _environment() {
  final booru = BooruStore.inMemory();
  BooruFixtureEnvironment.seed(booru);
  final source = _PairSource();
  final controller = TasteController(
    library: AppDatabase.inMemory(),
    images: booru,
    content: ContentEnvironment.fixture(),
    booruSource: source,
    comicSource: FixtureContentSource(),
  );
  return (controller, BooruFixtureEnvironment.servers.first, source);
}

void main() {
  test('a save taken back in the same launch weighs nothing and can be recommended again', () {
    final opened = _event(TasteEventKind.open, 7, tags: ['rain'], days: 2)..launch = 'one';
    final saved = _event(TasteEventKind.save, 7, tags: ['rain'], days: 2)..launch = 'one';
    final removed = _event(TasteEventKind.remove, 7, tags: ['rain'], days: 1.9)..launch = 'one';
    final slip = _learning([opened, saved, removed]);
    expect(_weight(slip, 'rain'), 0);
    expect(slip.seen, isNot(contains(saved.item.key)), reason: 'The work stays eligible for recommendations');

    final kept = _event(TasteEventKind.save, 8, tags: ['sun'], days: 3)..launch = 'one';
    final later = _event(TasteEventKind.remove, 8, tags: ['sun'], days: 1)..launch = 'two';
    final viewed = _event(TasteEventKind.open, 8, tags: ['sun'], days: 3)..launch = 'one';
    final decided = _learning([viewed, kept, later]);
    expect(decided.seen, contains(kept.item.key), reason: 'A save kept past its launch was a real choice');

    final dismissed = _event(TasteEventKind.open, 7, tags: ['rain'], days: 1.8, signal: TasteSignal.dismissed)..launch = 'one';
    expect(_learning([opened, saved, removed, dismissed]).dismissed, contains(saved.item.key), reason: 'Feedback is never erased');
  });

  test("today's picks stay all day, change the next day and favor newer works", () {
    final items = [
      for (var id = 1; id <= 12; id++) _candidate(id, ['tag$id'], score: 1 - id / 20),
    ];
    final first = TodayPicks.choose(items, stored: null, today: '2026-11-05');
    expect(first.picks, hasLength(3));
    final again = TodayPicks.choose(items, stored: first.stored, today: '2026-11-05');
    expect(again.picks.map((item) => item.id), first.picks.map((item) => item.id), reason: 'The same all day');

    final tomorrow = TodayPicks.choose(items, stored: first.stored, today: '2026-11-06');
    expect(tomorrow.picks.map((item) => item.id).toSet().intersection(first.picks.map((item) => item.id).toSet()), isEmpty);
    expect(tomorrow.stored.earlier, containsAll(first.stored.ids));

    final ordered = TodayPicks.ordered(items, day: '2026-11-05');
    final top = ordered.take(4).map((item) => item.item.id);
    expect(top.where((id) => id > 6).length, greaterThanOrEqualTo(2), reason: 'Newer numbers rise even when ranked lower');
    expect(TodayPicks.jitter('2026-11-05\na'), 0.3805, reason: 'The same number as on iOS');
  });

  group('signal model (same numbers as iOS TasteLearningTests)', () {
    TasteEvent by(String artist, TasteEvent event) => event..item.credits = ['artist:$artist'];
    TasteRecommendation credited(int id, List<String> tags, String artist, {double score = 0.2}) => TasteRecommendation(
      item: TasteItem(source: _source, id: id, tags: tags, credits: ['artist:$artist']),
      reason: TasteTag(source: _source, name: tags.first),
      score: score,
      rankingTags: tags.toSet(),
    );

    test('a comic opened for fewer than two pages was not read', () {
      final model = _learning([
        _event(TasteEventKind.open, 1, tags: ['one_page'], days: 0, dwell: const TasteDwell(seconds: 600, pages: 1)),
        _event(TasteEventKind.open, 2, tags: ['two_pages'], days: 0, dwell: const TasteDwell(seconds: 60, pages: 2, total: 20)),
        _event(TasteEventKind.open, 3, tags: ['whole'], days: 0, dwell: const TasteDwell(seconds: 300, pages: 20, finished: true, total: 20)),
      ], mode: TasteMode.comics);
      expect(_weight(model, 'one_page'), 0, reason: 'a long look at the first page is still not a read');
      expect(_weight(model, 'two_pages'), closeTo(0.24, 0.0001));
      expect(_weight(model, 'whole'), closeTo(0.8, 0.0001));
      expect(TasteWeights.read(const TasteDwell(seconds: 20, pages: 12)), closeTo(20 / 45 * 0.4, 0.0001));
    });

    test('leaving a comic on its first page barely marks its artist', () {
      final bounce = by('mira', _event(TasteEventKind.open, 1, tags: ['rain'], days: 0, dwell: const TasteDwell(seconds: 30, pages: 1)));
      final model = _learning([bounce], mode: TasteMode.comics);
      expect(model.artistDislike(source: _source, name: 'mira'), closeTo(0.1 / 1.1, 0.0001));
      expect(model.tagDislike(source: _source, tag: 'rain'), 0);
      final read = by('mira', _event(TasteEventKind.open, 1, tags: ['rain'], days: 0, dwell: const TasteDwell(seconds: 90, pages: 10, total: 10)));
      expect(_learning([bounce, read], mode: TasteMode.comics).artistDislike(source: _source, name: 'mira'), 0);
    });

    test('re-reads add a smaller share at most twice', () {
      final reads = [
        for (var i = 0; i < 4; i++) _event(TasteEventKind.open, 1, tags: ['again'], days: 0, dwell: const TasteDwell(seconds: 60, pages: 2, total: 20)),
      ];
      expect(_weight(_learning(reads, mode: TasteMode.comics), 'again'), closeTo(0.24 * (1 + 0.35 + 0.35), 0.0001));
    });

    test('viewing an image without doing anything teaches nothing', () {
      final model = _learning([
        _event(TasteEventKind.open, 1, tags: ['viewed'], days: 0, dwell: const TasteDwell(seconds: 600)),
        _event(TasteEventKind.open, 2, tags: ['downloaded'], days: 0, dwell: const TasteDwell(seconds: 10, actions: ['download'])),
        _event(TasteEventKind.open, 3, tags: ['everything'], days: 0, dwell: const TasteDwell(seconds: 10, actions: ['zoom', 'download', 'share'])),
      ]);
      expect(_weight(model, 'viewed'), 0, reason: 'a view alone is not liking');
      expect(_weight(model, 'downloaded'), closeTo(0.5, 0.0001));
      expect(_weight(model, 'everything'), closeTo(0.7, 0.0001));
      expect(model.seen, contains('$_source#1'), reason: 'a viewed image is still not shown again');
    });

    test('a quick action still records a viewing', () {
      final session = TasteViewingSession();
      final start = DateTime.fromMillisecondsSinceEpoch(100000);
      session
        ..resume(start)
        ..note(TasteViewingAction.download)
        ..note(TasteViewingAction.download);
      final dwell = session.finish(start.add(const Duration(seconds: 1)), 0);
      expect(dwell?.actions, ['download']);
      expect(dwell?.total, isNull);
      expect(session.finish(start.add(const Duration(seconds: 2))), isNull);
    });

    test('not interested lands on the artist far more than on its tags', () {
      final base = [by('sora', _event(TasteEventKind.save, 9, tags: ['kept'], days: 3))];
      final model = _learning([
        ...base,
        by('mira', _event(TasteEventKind.open, 1, tags: ['rain', 'umbrella'], days: 0, signal: TasteSignal.dismissed)),
      ]);
      expect(model.artistDislike(source: _source, name: 'mira'), closeTo(0.8 / 1.8, 0.0001));
      expect(model.tagDislike(source: _source, tag: 'rain'), 0, reason: "one artist's work says nothing about its tags");
      final plain = _learning(base);
      double scored(TasteLearning model, String artist) => model.personalize(credited(5, ['rain', 'umbrella'], artist)).score;
      expect(scored(model, 'sora'), closeTo(scored(plain, 'sora'), 0.0001), reason: 'the same tags by someone else are untouched');
      expect(scored(plain, 'mira') - scored(model, 'mira'), closeTo(0.8 / 1.8, 0.0001));
    });

    test('a tag is disliked only across different artists', () {
      final same = [
        for (var id = 1; id <= 3; id++) by('mira', _event(TasteEventKind.open, id, tags: ['rain', 'x$id'], days: 0, signal: TasteSignal.dismissed)),
      ];
      expect(_learning(same).tagDislike(source: _source, tag: 'rain'), 0);
      final different = [
        for (var id = 1; id <= 3; id++) by('artist$id', _event(TasteEventKind.open, id, tags: ['rain', 'x$id'], days: 0, signal: TasteSignal.dismissed)),
      ];
      final model = _learning(different);
      expect(model.tagDislike(source: _source, tag: 'rain'), closeTo(0.3 / 1.3, 0.0001));
      expect(model.tagDislike(source: _source, tag: 'x1'), 0);
      expect(model.artistDislike(source: _source, name: 'artist1'), closeTo(0.8 / 1.8, 0.0001));
    });

    test('liking an artist offsets one dismissal and undo is exact', () {
      final library = {for (var id = 1; id <= 2; id++) '$_source#$id': const RecapWorkInfo(artists: ['Mira'])};
      final saves = [for (var id = 1; id <= 2; id++) _event(TasteEventKind.save, id, tags: ['sky'], days: 0)];
      TasteEvent dismissal() => by('mira', _event(TasteEventKind.open, 3, tags: ['sky'], days: 0, signal: TasteSignal.dismissed));
      final model = _learning([...saves, dismissal()], library: library);
      expect(model.artistDislike(source: _source, name: 'Mira'), closeTo(0.8 / 3.8, 0.0001));
      expect(model.isAverse(model.people.first), isTrue);
      final undone = _learning([
        ...saves,
        dismissal(),
        by('mira', _event(TasteEventKind.open, 3, tags: ['sky'], days: 0, signal: TasteSignal.restored)),
      ], library: library);
      expect(undone.artistDislike(source: _source, name: 'mira'), 0);
      expect(undone.isAverse(undone.people.first), isFalse);
    });

    test('image sites find the artist among tags of older dismissals', () {
      final model = _learning([
        _event(TasteEventKind.save, 1, tags: ['mira', 'sky'], days: 0),
        _event(TasteEventKind.open, 2, tags: ['mira', 'rain'], days: 0, signal: TasteSignal.dismissed),
      ], library: {'$_source#1': const RecapWorkInfo(artists: ['mira'])});
      expect(model.artistDislike(source: _source, name: 'mira'), closeTo(0.8 / 2.8, 0.0001));
    });

    test('comics credits come from namespaced tags', () {
      final item = TasteItem(source: _source, id: 1, tags: const [], credits: const ['artist:mira']);
      final facets = TasteFacets(key: item.key, item: item, tags: const ['group:circle', 'series:atlas', 'character:kai', 'female:glasses']);
      expect(facets.artists, ['mira']);
      expect(facets.groups, ['circle']);
      expect(facets.series, ['atlas']);
      expect(facets.characters, ['kai']);
      expect(facets.tags, ['female:glasses']);
      expect(facets.author, 'artist:mira');
      final unknown = TasteItem(source: _source, id: 2, tags: const []);
      expect(TasteFacets(key: unknown.key, item: unknown, tags: const ['rain']).author, 'work:${unknown.key}');
      expect(TasteItem.creditsOf(artists: ['Mira Sato', 'anonymous'], categories: {'sky_atlas': 3, 'kai': 4, 'rain': 0}), [
        'artist:mira_sato',
        'artist:anonymous',
        'character:kai',
        'series:sky_atlas',
      ]);
      expect(TasteItem.creditsOf(), isNull);
    });

    test('credits and actions are optional on the wire', () {
      expect(TasteItem(source: _source, id: 1, tags: const ['a']).toJson().containsKey('credits'), isFalse);
      expect(TasteItem.fromJson({'source': 's', 'id': 1, 'tags': ['a'], 'metadata': []}).credits, isNull);
      expect(TasteDwell.fromJson({'seconds': 5, 'pages': 2, 'finished': false}).actions, isNull);
      final item = TasteItem(source: _source, id: 1, tags: const ['a'], credits: const ['artist:mira']);
      expect(TasteItem.fromJson(item.toJson()), item);
    });

    test('everywhere tags carry less information', () {
      expect(TasteLearning.informativenessOf(1, corpus: 10), 1);
      expect(TasteLearning.informativenessOf(10, corpus: 10), closeTo(1 - 0.8 * 9 / 13, 0.0001));
    });

    test('one artist cannot take over the page', () {
      final deck = [
        for (var id = 1; id <= 5; id++) credited(id, ['t$id'], 'mira', score: 1),
        for (var id = 6; id <= 10; id++) credited(id, ['t$id'], 'sora', score: 0.9),
      ];
      final top = RecommendationService.mix(deck, limit: 4, discoverySlots: 0).map((item) => item.item.credits?.first);
      expect(top.where((artist) => artist == 'artist:sora'), hasLength(2));
    });
  });

  group('learning', () {
    test('recent saves outweigh old ones', () {
      final model = _learning([
        _event(TasteEventKind.save, 1, tags: ['new'], days: 2),
        _event(TasteEventKind.save, 2, tags: ['old'], days: 400),
      ]);
      expect(_weight(model, 'new'), greaterThan(_weight(model, 'old') * 20));
    });

    test('a save loses half its pull every half-life', () {
      final model = _learning([
        _event(TasteEventKind.save, 1, tags: ['a'], days: 0),
        _event(TasteEventKind.save, 2, tags: ['b'], days: TasteLearning.halfLife),
      ]);
      expect(_weight(model, 'b') / _weight(model, 'a'), closeTo(0.5, 0.001));
    });

    test('finished and long views teach, glances do not', () {
      final model = _learning([
        _event(TasteEventKind.open, 1, tags: ['read'], dwell: const TasteDwell(seconds: 240, pages: 30, finished: true)),
        _event(TasteEventKind.open, 2, tags: ['glance'], dwell: const TasteDwell(seconds: 8)),
        _event(TasteEventKind.open, 3, tags: ['opened']),
      ], mode: TasteMode.comics);
      expect(_weight(model, 'read'), greaterThan(0.78));
      expect(_weight(model, 'glance'), 0);
      expect(_weight(model, 'opened'), 0);
    });

    test('imported libraries count less than deliberate saves', () {
      final model = _learning([
        _event(TasteEventKind.imported, 1, tags: ['imported']),
        _event(
          TasteEventKind.save,
          2,
          tags: ['chosen'],
          context: DiscoveryContext(origin: DiscoveryOrigin.search, query: 'chosen', session: 's'),
        ),
      ]);
      expect(_weight(model, 'chosen'), greaterThan(_weight(model, 'imported') * 3));
    });

    test('removing a work takes its evidence back', () {
      final model = _learning([
        _event(TasteEventKind.save, 1, tags: ['a']),
        _event(TasteEventKind.remove, 1, tags: ['a']),
      ]);
      expect(_weight(model, 'a'), lessThan(0.05));
      expect(model.ranked(), isEmpty);
    });

    test('excluded tags are never learned', () {
      final control = TasteControl()..setAnalysisExcluded({'blocked'}, TasteMode.booru);
      expect(
        _weight(
          _learning([
            _event(TasteEventKind.save, 1, tags: ['blocked', 'fine']),
          ], control: control),
          'blocked',
        ),
        0,
      );
    });
  });

  group('seen and dismissed', () {
    test('viewed works are seen, signals are not', () {
      final model = _learning([
        _event(TasteEventKind.open, 1, tags: ['a']),
        _event(TasteEventKind.open, 2, tags: ['a'], signal: TasteSignal.dismissed),
      ]);
      expect(model.seen, {'$_source#1'});
      expect(model.dismissed, {'$_source#2'});
    });

    test('undo restores a work and its tags', () {
      final events = [
        _event(TasteEventKind.save, 9, tags: ['a'], days: 3),
        _event(TasteEventKind.open, 1, tags: ['a'], signal: TasteSignal.dismissed),
        _event(TasteEventKind.open, 1, tags: ['a'], days: 0.5, signal: TasteSignal.restored),
      ];
      final model = _learning(events);
      expect(model.dismissed, isEmpty);
      final plain = _learning([events.first]).personalize(_candidate(5, ['a']));
      expect(model.personalize(_candidate(5, ['a'])).score, closeTo(plain.score, 0.01));
    });

    test('dismissing teaches against its tags', () {
      final base = [
        _event(TasteEventKind.save, 9, tags: ['kept'], days: 3),
      ];
      final dismissed = [
        ...base,
        for (var id = 1; id <= 4; id++) _event(TasteEventKind.open, id, tags: ['unwanted'], signal: TasteSignal.dismissed),
      ];
      expect(_learning(dismissed).personalize(_candidate(5, ['unwanted'])).score, lessThan(_learning(base).personalize(_candidate(5, ['unwanted'])).score));
    });

    test('feedback is not activity in the recap', () {
      final recap = RecapIndex(
        events: [
          _event(TasteEventKind.open, 1, tags: ['a'], signal: TasteSignal.dismissed),
          _event(TasteEventKind.save, 2, tags: ['a']),
        ],
        control: TasteControl(),
        mode: TasteMode.booru,
        library: const {},
      ).recap(period: TastePeriod.month, offset: 0, now: _now)!;
      expect(recap.opens, 0);
      expect(recap.saves, 1);
    });

    test('signals survive the wire, and a pause stops them', () {
      final store = AppDatabase.inMemory().tasteStore;
      store.recordSignal(TasteSignal.dismissed, TasteItem(source: _source, id: 1, tags: const ['a']));
      final saved = store.events().first;
      expect(saved.signal, 'dismissed');
      expect(saved.context.organic, isFalse);
      expect(encodeJsonString(_event(TasteEventKind.open, 1).toJson()).contains('signal'), isFalse);
      store.setControl(store.control()..enabled = false);
      store.recordSignal(TasteSignal.dismissed, TasteItem(source: _source, id: 2, tags: const ['a']));
      expect(store.events(), hasLength(1));
    });
  });

  group('steering', () {
    test('boosts steer the score and survive control coding', () {
      final key = TasteControl.tagKey(source: _source, tag: 'a');
      final control = TasteControl()
        ..setBoost(1, key)
        ..discoveryLevel = 2;
      final decoded = TasteControl.fromJson(decodeJsonObject(encodeSwiftJson(control.toJson())));
      expect(decoded.boost(key), 1);
      expect(decoded.discoveryLevel, 2);
      expect(TasteControl.fromJson(TasteControl().toJson()).tasteBoosts, isNull);
      final events = [
        _event(TasteEventKind.save, 1, tags: ['a']),
      ];
      final plain = _learning(events).personalize(_candidate(5, ['a'])).score;
      expect(_learning(events, control: control).personalize(_candidate(5, ['a'])).score, greaterThan(plain));
      final reduced = TasteControl()..setBoost(-1, key);
      expect(_learning(events, control: reduced).personalize(_candidate(5, ['a'])).score, lessThan(plain));
      control.setBoost(0, key);
      expect(control.tasteBoosts?[key], isNull);
    });

    test('deleting analysis also forgets steering', () {
      final (controller, _, _) = _environment();
      controller.change((control) {
        control
          ..setBoost(1, 's\na')
          ..discoveryLevel = 2;
      });
      controller.reset();
      expect(controller.control.tasteBoosts, isNull);
      expect(controller.control.discoveryLevel, isNull);
    });

    test('adventure favors unknown tags, familiar favors known ones', () {
      final events = [
        _event(TasteEventKind.save, 1, tags: ['known']),
      ];
      double score(int level) => _learning(events, control: TasteControl()..discoveryLevel = level).personalize(_candidate(5, ['strange', 'unseen'])).score;
      expect(score(0), lessThan(score(1)));
      expect(score(1), lessThan(score(2)));
      expect(
        [
          for (final level in [0, 1, 2]) _learning(events, control: TasteControl()..discoveryLevel = level).discoverySlots,
        ],
        [1, 3, 5],
      );
    });

    test('novel works take the discovery slots', () {
      final familiar = [
        for (var id = 1; id <= 12; id++) _candidate(id, ['a'], score: 1),
      ];
      final novel = [
        for (var id = 20; id <= 28; id++) _candidate(id, ['b'], score: 0.1)..novel = true,
      ];
      expect(RecommendationService.mix([...familiar, ...novel], limit: 10, discoverySlots: 5).where((item) => item.novel), hasLength(5));
      expect(RecommendationService.mix([...familiar, ...novel], limit: 10, discoverySlots: 1).where((item) => item.novel), hasLength(1));
    });
  });

  group('explanations', () {
    test('explanations cite what actually happened', () {
      final hidden = TasteTag(source: _source, name: 'quiet', hidden: 5, sessions: {'a', 'b', 'c'});
      final quiet = TasteRecommendation(
        item: TasteItem(source: _source, id: 7, tags: const ['quiet']),
        reason: hidden,
        score: 0.2,
        rankingTags: {'quiet'},
      );
      final model = _learning([
        _event(TasteEventKind.save, 1, tags: ['quiet'], days: 90),
      ]);
      expect(model.personalize(quiet).why, const WhyHidden('quiet'));
      final sky = _candidate(7, ['sky']);
      expect(
        _learning([
          for (var id = 1; id <= 4; id++) _event(TasteEventKind.save, id, tags: ['sky'], days: 3),
        ]).personalize(sky).why,
        const WhyRecent('sky'),
      );
      expect(
        _learning([
          for (var id = 1; id <= 4; id++) _event(TasteEventKind.save, id, tags: ['sky'], days: 200),
        ]).personalize(sky).why,
        const WhyTaste('sky'),
      );
      expect(model.personalize(sky, why: const WhyPopular()).why, const WhyPopular());
    });

    test('artists are credited and not counted as their own tag', () {
      final library = {
        for (var id = 1; id <= 4; id++) '$_source#$id': const RecapWorkInfo(artists: ['mira']),
      };
      final model = _learning([
        for (var id = 1; id <= 4; id++) _event(TasteEventKind.save, id, tags: ['mira', 'sky']),
      ], library: library);
      final result = model.personalize(_candidate(9, ['mira', 'sky']));
      expect(result.why, const WhyPerson('mira', RecapRole.artist, 4));
      expect(result.factors.where((factor) => factor.name == 'mira'), hasLength(1));
      expect(model.people.first.query, 'mira');
      expect(model.ranked().any((tag) => tag.name == 'mira'), isFalse);
    });

    test('no reason is ever invented for a cold start', () {
      expect(_learning([]).personalize(_candidate(1, ['sky'], score: 0), why: const WhyPopular()).why, const WhyPopular());
      expect(_learning([]).shelves(sources: [_source], tags: [], offset: 0), isEmpty);
    });
  });

  group('picks', () {
    TasteRecommendation item(int id, String tag, RecommendationWhy why, {bool novel = false}) => _candidate(id, [tag])
      ..why = why
      ..novel = novel;

    test('picks spread across reasons so one miss cannot sink the page', () {
      final deck = [
        item(1, 'a', const WhyTaste('a')),
        item(2, 'a', const WhyTaste('a')),
        item(3, 'a', const WhyTaste('a')),
        item(4, 'b', const WhyRecent('b')),
        item(5, 'c', const WhyNovel('c'), novel: true),
        item(6, 'd', const WhyTaste('d')),
      ];
      final picks = TasteRecommendation.picks(deck);
      expect(picks, hasLength(3));
      expect(picks.map((pick) => pick.reason.name).toSet(), hasLength(3));
      expect(picks.map((pick) => pick.id).toSet(), {'$_source#4', '$_source#1', '$_source#5'});
    });

    test('picks still fill when every work shares one reason', () {
      final deck = [
        for (var id = 1; id <= 5; id++) _candidate(id, ['a']),
      ];
      expect(TasteRecommendation.picks(deck).map((pick) => pick.id).toSet(), hasLength(3));
      expect(TasteRecommendation.picks(deck.take(2).toList()), hasLength(2));
      expect(TasteRecommendation.picks([]), isEmpty);
    });
  });

  group('shelves', () {
    test('shelves come from different reasons and rotate', () {
      final events = [
        for (var id = 1; id <= 6; id++) _event(TasteEventKind.save, id, tags: ['old_love', 'old_friend'], days: 300),
        for (var id = 10; id <= 14; id++) _event(TasteEventKind.save, id, tags: ['rain', 'umbrella'], days: 3),
        for (var id = 20; id <= 24; id++) _event(TasteEventKind.save, id, tags: ['snow'], days: 4),
      ];
      final library = {
        for (var id = 10; id <= 24; id++) '$_source#$id': const RecapWorkInfo(artists: ['mira']),
      };
      final model = _learning(events, library: library);
      final shelves = model.shelves(sources: [_source], tags: [], offset: 0);
      final kinds = shelves.map((shelf) => shelf.kind).toList();
      expect(kinds.toSet(), hasLength(shelves.length));
      expect(kinds, containsAll([TasteShelfKind.recent, TasteShelfKind.person, TasteShelfKind.comeback, TasteShelfKind.pair]));
      expect(shelves.map((shelf) => shelf.id), isNot(model.shelves(sources: [_source], tags: [], offset: 1).map((shelf) => shelf.id)));
      expect(model.shelves(sources: ['https://other.example'], tags: [], offset: 0), isEmpty);
    });

    test('a tag on everything never becomes a pair or a thread', () {
      final model = _learning([
        for (var id = 1; id <= 10; id++) _event(TasteEventKind.save, id, tags: ['scenery', 'rain', 'umbrella'], days: 3),
        for (var id = 11; id <= 30; id++) _event(TasteEventKind.save, id, tags: ['scenery', 'snow'], days: 3),
      ]);
      expect(model.recentTags.any((tag) => tag.name == 'scenery'), isFalse);
      expect(model.pairs.any((pair) => pair.$1.name == 'scenery' || pair.$2.name == 'scenery'), isFalse);
      expect(model.pairs.any((pair) => {pair.$1.name, pair.$2.name}.containsAll({'rain', 'umbrella'})), isTrue);
    });

    test('muted tags leave seeds, shelves and threads', () {
      final control = TasteControl()..setBoost(-1, TasteControl.tagKey(source: _source, tag: 'rain'));
      final model = _learning([
        for (var id = 1; id <= 5; id++) _event(TasteEventKind.save, id, tags: ['rain'], days: 3),
      ], control: control);
      expect(model.isMuted(TasteTag(source: _source, name: 'rain')), isTrue);
      expect(model.recentTags.any((tag) => tag.name == 'rain'), isFalse);
      expect(model.seedWeight(TasteTag(source: _source, name: 'rain')), lessThan(0));
    });

    test('person queries use each site syntax', () {
      expect(TasteLearnedPerson(source: MangaUrls.source, name: 'mira sato', role: RecapRole.artist, weight: 1).query, 'artist:mira_sato');
      expect(TasteLearnedPerson(source: MangaUrls.source, name: 'sky atlas', role: RecapRole.series, weight: 1).query, 'series:sky_atlas');
      expect(TasteLearnedPerson(source: _source, name: 'mira_sato', role: RecapRole.artist, weight: 1).query, 'mira_sato');
    });
  });

  group('retrieval', () {
    test('pair seeds require both tags and dismissed works stay away', () async {
      final (controller, server, source) = _environment();
      final address = server.canonicalAddress;
      final snapshot = TasteSnapshot(
        tags: [TasteTag(source: address, name: 'rain', general: 5)],
        saves: 5,
        opens: 0,
        searches: 0,
        activity: const {},
        digest: 'x',
      );
      final model = _learning([
        for (var id = 1; id <= 3; id++) _event(TasteEventKind.save, id, tags: ['rain'], source: address),
        _event(TasteEventKind.open, 203, tags: ['rain', 'umbrella'], signal: TasteSignal.dismissed, source: address),
      ]);
      final result = await RecommendationService.load(
        mode: TasteMode.booru,
        snapshot: snapshot,
        env: controller.environment,
        learning: model,
        seedOverride: {
          address: [TasteTag(source: address, name: 'rain umbrella', general: 1)],
        },
        whyOverride: const WhyPair('rain', 'umbrella'),
      );
      expect(result.items.map((item) => item.item.id), [201]);
      expect(result.items.first.why, const WhyPair('rain', 'umbrella'));
      expect(source.queries, hasLength(1));
      expect(source.queries.first, contains('rain umbrella'));
    });

    test('a cold start opens with popular works and says why', () async {
      final (controller, server, _) = _environment();
      final feed = controller.feed(TasteMode.booru, source: server.canonicalAddress);
      feed.refresh(TasteMode.booru);
      await feed.waitForRefresh();
      expect(feed.starter, isTrue);
      expect(feed.results.items, isNotEmpty);
      expect(feed.results.items.every((item) => item.why == const WhyPopular()), isTrue);
    });

    test('dismiss removes at once and undo restores the same place', () async {
      final (controller, server, _) = _environment();
      final feed = controller.feed(TasteMode.booru, source: server.canonicalAddress);
      feed.refresh(TasteMode.booru);
      await feed.waitForRefresh();
      final order = feed.results.items.map((item) => item.id).toList();
      final target = feed.results.items[1];
      feed.dismiss(target, TasteMode.booru);
      expect(feed.results.items.any((item) => item.id == target.id), isFalse);
      expect(feed.lastDismissed?.id, target.id);
      expect(controller.images.tasteStore.events().where((event) => event.signal == 'dismissed'), hasLength(1));
      feed.undoDismiss(TasteMode.booru);
      expect(feed.results.items.map((item) => item.id), order);
      expect(feed.lastDismissed, isNull);
      expect(controller.images.tasteStore.events().where((event) => event.signal == 'restored'), hasLength(1));
    });
  });

  group("ideas from X's recommender (same numbers as iOS TasteLearningTests)", () {
    TasteEvent by(String artist, TasteEvent event) => event..item.credits = ['artist:$artist'];
    TasteRecommendation credited(int id, List<String> tags, String artist, {double score = 0.2}) => TasteRecommendation(
      item: TasteItem(source: _source, id: id, tags: tags, credits: ['artist:$artist']),
      reason: TasteTag(source: _source, name: tags.first),
      score: score,
      rankingTags: tags.toSet(),
    );
    String artist(String name) => TasteFacets.keyOf(source: _source, role: 'artist', name: name);
    final now = unixSeconds(_now);

    test('each author gets save, read and bounce estimates against the mode average', () {
      final events = <TasteEvent>[
        for (var id = 1; id <= 3; id++) ...[
          by('mira', _event(TasteEventKind.open, id, tags: ['rain'], days: 2, dwell: const TasteDwell(seconds: 300, pages: 20, finished: true, total: 20))),
          by('mira', _event(TasteEventKind.save, id, tags: ['rain'], days: 2)),
        ],
        for (var id = 4; id <= 6; id++) by('sora', _event(TasteEventKind.open, id, tags: ['rain'], days: 2, dwell: const TasteDwell(seconds: 5, pages: 1))),
      ];
      final model = _learning(events, mode: TasteMode.comics);
      final mira = [artist('mira')], sora = [artist('sora')];
      final base = model.baselineRates;
      expect(base.save, closeTo(0.5, 0.0001));
      expect(base.read, closeTo(0.5, 0.0001));
      expect(base.bounce, closeTo(0.5, 0.0001));
      final rates = model.actionRates(mira)!;
      final fade = math.pow(0.5, 2.0 / 45.0).toDouble();
      final expected = (3 * fade + 4 * 0.5) / (3 * fade + 4);
      expect(rates.save, closeTo(expected, 0.0001), reason: 'three saved works, shrunk toward the average by four works');
      expect(model.actionLift(mira), greaterThan(0.2));
      expect(model.actionLift(sora), lessThan(-0.2));
      expect(model.actionLift([artist('kai')]), 0, reason: 'an artist never met is expected to do as well as average');
      final first = model.personalize(credited(10, ['rain'], 'mira')).score, second = model.personalize(credited(11, ['rain'], 'sora')).score;
      expect(first - second, greaterThan(0.4));
    });

    test('current interest follows the latest actions', () {
      final old = [
        for (var id = 1; id <= 10; id++) _event(TasteEventKind.save, id, tags: ['sea'], days: 60),
      ];
      List<TasteEvent> recent({double days = 0.5}) => [
        for (var id = 11; id <= 12; id++) _event(TasteEventKind.save, id, tags: ['forest'], days: days),
      ];
      final model = _learning([...old, ...recent()]);
      final forest = TasteTag(source: _source, name: 'forest'), sea = TasteTag(source: _source, name: 'sea');
      expect(model.sessionInterest(forest.id), closeTo(1, 0.0001));
      expect(model.sessionInterest(sea.id), lessThan(0.05));
      expect(_weight(model, 'sea'), greaterThan(_weight(model, 'forest')), reason: 'long-term taste still favors the sea');
      expect(model.seedWeight(forest), greaterThan(model.seedWeight(sea)), reason: "but today's interest leads retrieval");
      final older = _learning([...old, ...recent(days: 20.5)]);
      expect(model.personalize(_candidate(20, ['forest'])).score, greaterThan(older.personalize(_candidate(20, ['forest'])).score));
    });

    test('only the last twenty positive actions make current interest', () {
      final earlier = [
        for (var id = 1; id <= 5; id++) _event(TasteEventKind.save, id, tags: ['sea'], days: 0.2),
      ];
      final later = [
        for (var id = 6; id <= 25; id++) _event(TasteEventKind.save, id, tags: ['forest'], days: 0.1),
      ];
      expect(_learning([...earlier, ...later]).sessionInterest(TasteControl.tagKey(source: _source, tag: 'sea')), 0);
    });

    test('artists shown often and never opened tire', () {
      TasteLearning model(TasteImpressions impressions) => _learning([
        _event(TasteEventKind.save, 1, tags: ['rain']),
      ]).withImpressions(impressions);
      final key = artist('mira');
      final shown = TasteImpressions(epoch: TasteControl().epoch);
      for (var id = 0; id < 2; id++) {
        shown.note('w$id', authors: [key], at: now);
      }
      final item = credited(10, ['rain'], 'mira');
      final fresh = model(TasteImpressions()).personalize(item).score;
      expect(model(shown).personalize(item).score, closeTo(fresh, 0.0001), reason: 'a few showings cost nothing');
      for (var id = 2; id < 15; id++) {
        shown.note('w$id', authors: [key], at: now);
      }
      expect(model(shown).fatigue([key]), closeTo(0.5 * 13 / 17, 0.0001));
      expect(model(shown).personalize(item).score, lessThan(fresh - 0.2));
      final other = shown.copy()..epoch = 'older';
      expect(model(other).personalize(item).score, closeTo(fresh, 0.0001), reason: 'showings from before a reset are forgotten');
      final opened = _learning([
        for (var id = 1; id <= 3; id++)
          by('mira', _event(TasteEventKind.open, 30 + id, tags: ['rain'], dwell: const TasteDwell(seconds: 200, pages: 20, total: 20))),
      ]).withImpressions(shown);
      expect(opened.fatigue([key]), lessThan(model(shown).fatigue([key])), reason: "opening an artist's works forgives their showings");
    });

    test('shown works count once a week and then return', () {
      final shown = TasteImpressions();
      final start = now;
      expect(shown.note('a', authors: ['x'], at: start), isTrue);
      expect(shown.note('a', authors: ['x'], at: start + 3 * 86400), isFalse);
      expect(shown.recentlyShown(start + 3 * 86400), {'a'});
      expect(shown.exposureOf('x', start + 14 * 86400), closeTo(0.5, 0.0001));
      expect(shown.recentlyShown(start + 8 * 86400), isEmpty);
      expect(shown.note('a', authors: ['x'], at: start + 8 * 86400), isTrue);
      for (var id = 0; id < TasteWeights.shownLimit + 5; id++) {
        shown.note('n$id', authors: [], at: start + 9 * 86400 + id);
      }
      expect(shown.shown, hasLength(TasteWeights.shownLimit));
      expect(shown.shown['n0'], isNull, reason: 'the oldest showings go first');
      expect(TasteImpressions.fromJson(jsonObject(decodeJsonValue(encodeJson(shown.toJson())))), shown, reason: 'stored as JSON in the taste database');
    });

    test('one artist fades down to a floor but never disappears', () {
      final deck = [
        for (var id = 1; id <= 10; id++) credited(id, ['t$id'], 'mira', score: 1),
        for (var id = 11; id <= 20; id++) credited(id, ['t$id'], 'sora', score: 0.45),
      ];
      final top = RecommendationService.mix(deck, limit: 10, discoverySlots: 0).map((item) => item.item.credits?.first).toList();
      expect(top.take(2).where((value) => value == 'artist:mira'), hasLength(2), reason: 'a strong favorite still leads');
      expect(top.where((value) => value == 'artist:sora'), isNotEmpty);
      expect(top.where((value) => value == 'artist:mira').length, greaterThan(5), reason: 'the floor keeps a much better match ahead');
      final single = [
        for (var id = 1; id <= 6; id++) credited(id, ['t$id'], 'mira', score: id.toDouble()),
      ];
      expect(RecommendationService.mix(single, limit: 6, discoverySlots: 0).map((item) => item.item.id), [
        6,
        5,
        4,
        3,
        2,
        1,
      ], reason: 'one artist alone keeps its order');
    });

    test('discovery slots lean toward artists never met', () {
      final model = _learning([
        by('mira', _event(TasteEventKind.save, 1, tags: ['rain'])),
      ]);
      final known = model.personalize(credited(10, ['rain'], 'mira', score: 1)), unknown = model.personalize(credited(11, ['rain'], 'kai', score: 0.95));
      expect(known.freshAuthor, isFalse);
      expect(unknown.freshAuthor, isTrue);
      known
        ..score = 1
        ..novel = true;
      unknown
        ..score = 0.95
        ..novel = true;
      expect(RecommendationService.mix([known, unknown], limit: 1, discoverySlots: 10).first.item.id, 11);
      expect(RecommendationService.mix([known, unknown], limit: 1, discoverySlots: 0).first.item.id, 10, reason: 'outside discovery slots relevance decides');
    });

    test('followed artists and tag pairs take turns in retrieval', () async {
      final (_, server, _) = _environment();
      final address = server.canonicalAddress;
      final library = {
        for (var id = 1; id <= 4; id++) '$address#$id': const RecapWorkInfo(artists: ['mira']),
      };
      final events = [
        for (var id = 1; id <= 4; id++) _event(TasteEventKind.save, id, tags: ['rain', 'umbrella'], source: address),
      ];
      final model = _learning(events, library: library);
      expect(model.followedSeeds(address).map((tag) => tag.name), ['mira']);
      final snapshot = TasteSnapshot(
        tags: [
          for (final name in ['rain', 'umbrella', 'lake']) TasteTag(source: address, name: name, general: 4),
        ],
        saves: 4,
        opens: 0,
        searches: 0,
        activity: const {},
        digest: 'x',
      );
      final plain = _learning(events);
      Future<List<String>> queries(TasteLearning learning) async {
        final (controller, _, source) = _environment();
        await RecommendationService.load(mode: TasteMode.booru, snapshot: snapshot, env: controller.environment, learning: learning);
        return source.queries;
      }

      final before = await queries(plain), after = await queries(model);
      expect(after, contains('mira'), reason: 'an artist the person keeps saving is searched');
      expect(before, isNot(contains('mira')));
      expect(after, hasLength(before.length), reason: 'the same number of requests as before');
      expect(after.first, before.first, reason: 'the tag of current interest leads in both');
    });

    test('a card on screen is stored once with its artist, and a reset forgets it', () async {
      final (controller, server, _) = _environment();
      final address = server.canonicalAddress;
      final feed = controller.feed(TasteMode.booru, source: address);
      final card = TasteRecommendation(
        item: TasteItem(source: address, id: 201, tags: const ['rain'], credits: const ['artist:mira']),
        reason: TasteTag(source: address, name: 'rain'),
        score: 1,
      );
      feed
        ..noteShown(card, TasteMode.booru)
        ..noteShown(card, TasteMode.booru)
        ..flushImpressions(TasteMode.booru);
      final stored = controller.impressions(TasteMode.booru), clock = unixSeconds(DateTime.now());
      expect(stored.recentlyShown(clock), {'$address#201'});
      expect(
        stored.exposureOf(TasteFacets.keyOf(source: address, role: 'artist', name: 'mira'), clock),
        closeTo(1, 0.001),
        reason: 'counted once a week',
      );
      controller.reset();
      expect(controller.impressions(TasteMode.booru).shown, isEmpty, reason: 'a reset forgets showings');
    });
  
    test('showings from other devices join without counting twice', () {
      final start = now;
      final phone = TasteImpressions(epoch: 'e'), pad = TasteImpressions(epoch: 'e'), stale = TasteImpressions(epoch: 'old');
      phone.note('a', authors: ['x'], at: start);
      pad.note('b', authors: ['x'], at: start - 14 * 86400);
      stale.note('c', authors: ['x'], at: start);
      final merged = TasteImpressions.merged(phone, [pad, stale], at: start);
      expect(merged.recentlyShown(start), {'a'}, reason: 'older than a week on the other device, and another epoch, stay out');
      expect(merged.exposureOf('x', start), closeTo(1.5, 0.0001));
      expect(phone.exposureOf('x', start), 1, reason: "this device's own record is unchanged, so its upload never carries others' showings");
    });

    test('the device that chose first today decides the picks', () {
      const mine = TodayPicksStored(day: '2026-12-01', ids: ['s#1', 's#2', 's#3'], earlier: ['s#9'], chosenAt: 200);
      const theirs = TodayPicksStored(day: '2026-12-01', ids: ['s#4', 's#5', 's#6'], earlier: ['s#8'], chosenAt: 100);
      const yesterday = TodayPicksStored(day: '2026-11-30', ids: ['s#7'], chosenAt: 50);
      final adopted = TodayPicks.adopted(local: mine, remote: [theirs, yesterday], today: '2026-12-01');
      expect(adopted?.ids, theirs.ids);
      expect(adopted?.earlier, ['s#8', 's#9']);
      expect(TodayPicks.adopted(local: mine, remote: [yesterday], today: '2026-12-01')?.ids, mine.ids);
      final items = [for (var id = 4; id <= 12; id++) _candidate(id, ['t$id'])];
      final keyed = TodayPicksStored(day: '2026-12-01', ids: [for (final item in items.take(3)) item.id], chosenAt: 100);
      final chosen = TodayPicks.choose(items, stored: keyed, today: '2026-12-01', now: 500);
      expect(chosen.picks.map((item) => item.id), keyed.ids);
      expect(chosen.stored.chosenAt, 100, reason: 'following another device keeps its time, so it keeps winning');
      final fresh = TodayPicks.choose(items, stored: null, today: '2026-12-01', now: 500);
      expect(fresh.stored.chosenAt, 500);
      expect(fresh.stored.reasons, hasLength(3));
      expect(TodayPicksStored.fromJson(decodeJsonValue(encodeJson(fresh.stored.toJson()))), fresh.stored);
    });

    test('old stored picks still decode', () {
      final old = TodayPicksStored.fromJson(decodeJsonValue(encodeJson({'day': '2026-11-25', 'ids': ['a'], 'earlier': <String>[]})))!;
      expect(old.chosenAt, isNull);
      expect(old.reasons, isNull);
    });

    test('lenses offer current interest, artists and new artists', () {
      final library = {
        for (var id = 1; id <= 3; id++) '$_source#$id': const RecapWorkInfo(artists: ['mira']),
      };
      final model = _learning([
        for (var id = 1; id <= 3; id++) _event(TasteEventKind.save, id, tags: ['forest'], days: 0.5),
      ], library: library);
      final lenses = model.lenses(_source, discovery: [TasteTag(source: _source, name: 'lake', hidden: 5, sessions: {'a', 'b', 'c'})]);
      expect(lenses.map((lens) => lens.kind), ['recent', 'person', 'novel']);
      expect(lenses[0].focus.why, const WhyRecent('forest'));
      expect(lenses[1].focus.seed.name, 'mira');
      final fresh = _candidate(1, ['a'])..freshAuthor = true;
      final known = _candidate(2, ['a']);
      final novel = TasteFocus(seed: TasteTag(source: _source, name: 'lake'), why: const WhyNovel('lake'));
      expect(TasteFeedState.narrowed([fresh, known], novel).map((item) => item.item.id), [1]);
      expect(TasteFeedState.narrowed([known], novel).map((item) => item.item.id), [2], reason: 'never an empty feed');
      expect(TasteFeedState.narrowed([fresh, known], null), hasLength(2));
    });

    test('current interest takes the first retrieval slot', () {
      final old = [for (var id = 1; id <= 8; id++) _event(TasteEventKind.save, id, tags: ['sea'], days: 50)];
      final model = _learning([...old, _event(TasteEventKind.save, 20, tags: ['forest'], days: 0.2)]);
      expect(model.currentTag(_source)?.name, 'forest');
      expect(_learning(old).currentTag(_source), isNull, reason: 'nothing lately, no current interest');
    });

    test('reading list adds count and later reads or saves count more', () {
      final fade = math.pow(0.5, 1 / 45.0).toDouble();
      final queued = _event(TasteEventKind.open, 1, tags: ['rain'], days: 1, signal: TasteSignal.queued);
      final model = _learning([queued], mode: TasteMode.comics);
      expect(_weight(model, 'rain'), closeTo(TasteWeights.queueAdd * fade, 0.0001));
      expect(model.seen, contains(queued.item.key), reason: 'already in the reading list, so not recommended again');
      const whole = TasteDwell(seconds: 300, pages: 20, finished: true, total: 20);
      final read = _event(TasteEventKind.open, 1, tags: ['rain'], days: 1, dwell: whole);
      final plainRead = _weight(_learning([read], mode: TasteMode.comics), 'rain');
      final afterQueue = _weight(_learning([queued, read], mode: TasteMode.comics), 'rain');
      expect(afterQueue - plainRead, closeTo((TasteWeights.queueAdd + TasteWeights.queueReturn) * fade, 0.0001));
      final saved = _event(TasteEventKind.save, 1, tags: ['rain'], days: 1);
      final again = _event(TasteEventKind.open, 1, tags: ['rain'], days: 1, signal: TasteSignal.queued);
      final both = _weight(_learning([queued, read, saved, again], mode: TasteMode.comics), 'rain');
      final noQueue = _weight(_learning([read, saved], mode: TasteMode.comics), 'rain');
      expect(both - noQueue, closeTo((TasteWeights.queueAdd + 2 * TasteWeights.queueReturn) * fade, 0.0001));
      final earlierRead = _event(TasteEventKind.open, 1, tags: ['rain'], days: 3, dwell: whole);
      expect(
        _weight(_learning([earlierRead, queued], mode: TasteMode.comics), 'rain') - _weight(_learning([earlierRead], mode: TasteMode.comics), 'rain'),
        closeTo(TasteWeights.queueAdd * fade, 0.0001),
        reason: 'a read before the add is no return',
      );
    });

    test('library match counts half now', () {
      final model = _learning([]);
      expect(
        model.personalize(_candidate(1, ['a'], score: 1)).score - model.personalize(_candidate(1, ['a'], score: 0)).score,
        closeTo(TasteWeights.libraryMatch, 0.0001),
      );
    });

    test('a feed file round-trips and only names its own device', () {
      final file = TasteFeedFile(
        epoch: 'e',
        device: 'phone',
        impressions: {'booru': TasteImpressions(epoch: 'e')..note('a', authors: ['x'], at: now)},
        picks: {'comics': const TodayPicksStored(day: '2026-12-01', ids: ['s#1'], chosenAt: 10)},
      );
      expect(TasteFeedFile.fromJson(jsonObject(decodeJsonValue(encodeJson(file.toJson())))), file);
      expect(TasteFeedFile.fileName('phone'), 'taste-feed-phone.json');
      expect(TasteFeedFile.deviceOf('taste-feed-phone.json'), 'phone');
      expect(TasteFeedFile.deviceOf('taste-control-phone.json'), isNull);
    });
  });
}
