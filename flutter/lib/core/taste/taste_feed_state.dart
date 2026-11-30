import 'dart:async';

import 'package:flutter/foundation.dart';

import '../content/manga_urls.dart';
import '../support/l10n.dart';
import '../support/swift_json.dart';
import 'recommendation_service.dart';
import 'taste_analyzer.dart';
import 'taste_controller.dart';
import 'taste_learning.dart';
import 'taste_models.dart';
import 'taste_store.dart';

class TasteShelf {
  TasteShelf({required this.plan, required this.items});
  final TasteShelfPlan plan;
  List<TasteRecommendation> items;
  String get id => plan.id;
}

/// `TasteFeedState`: owned by the app, independently of screen lifetimes. Only an explicit
/// refresh replaces an existing feed; pagination appends without changing its order.
class TasteFeedState extends ChangeNotifier {
  TasteFeedState({required this.controller, this.source, List<String>? sources}) : sourceAddresses = sources ?? (source == null ? null : [source]);

  final TasteController controller;
  final String? source;
  final List<String>? sourceAddresses;

  String discoverySession = uuidString();
  bool initialized = false;
  bool loading = false;
  bool loadingMore = false;
  TasteSnapshot? snapshot;
  TasteReport? report;
  TasteRecommendations results = TasteRecommendations();
  String? error;
  String? sortMessage;
  int pageVersion = 0;
  TasteLearning? learning;
  List<TasteShelf> shelves = [];
  TasteFocus? focus;
  bool starter = false;
  TasteRecommendation? lastDismissed;
  ({int? deck, String? shelf, int index})? _dismissedPosition;
  TasteFocus? _appliedFocus;
  Map<String, List<TasteTag>>? _activeSeeds;
  Map<String, RecommendationPreferences>? _activePreferences;
  int _generation = 0;
  List<String> _shown = [];
  int _seedOffset = -1;
  Map<String, RecommendationPreferences>? _appliedPreferences;
  Map<String, RecommendationSort> _previousSorts = {};
  Future<void>? _work;
  Future<void>? _shelfWork;

  TasteEnvironment get _env => controller.environment;

  void _remember(List<TasteRecommendation> items) {
    final ids = items.map((item) => item.id).toSet();
    _shown
      ..removeWhere(ids.contains)
      ..addAll(items.map((item) => item.id));
    if (_shown.length > 2000) _shown = _shown.sublist(_shown.length - 2000);
  }

  /// Works put on screen, persisted a moment after scrolling settles.
  TasteImpressions? _impressions;
  Timer? _impressionSave;

  TasteImpressions _currentImpressions(TasteMode mode) {
    final kept = _impressions;
    return kept != null && kept.epoch == controller.control.epoch ? kept : controller.localImpressions(mode);
  }

  /// Works shown in the last week on this device or any other synced with it.
  Set<String> _shownRecently(TasteMode mode) {
    final now = TasteLearning.unixSecondsOf(DateTime.now());
    final local = _currentImpressions(mode);
    _impressions = local;
    final others = [for (final file in controller.remoteFeeds().values) ?file.impressions[mode.name]];
    return TasteImpressions.merged(local, others, at: now).recentlyShown(now);
  }

  /// A card reached the screen. Each work counts once a week; its artists gain a showing,
  /// which tires an artist the person keeps scrolling past.
  void noteShown(TasteRecommendation item, TasteMode mode, {DateTime? now}) {
    if (!controller.control.enabled) return;
    final value = _currentImpressions(mode);
    final names = (item.rankingTags ?? item.item.eligibleTags.toSet()).toList()..sort();
    final authors = (learning?.facets(item.item, names) ?? TasteFacets(key: item.id, item: item.item, tags: names)).keys(item.item.source).$1;
    _impressions = value;
    if (!value.note(item.id, authors: authors, at: TasteLearning.unixSecondsOf(now ?? DateTime.now()))) return;
    _impressionSave?.cancel();
    _impressionSave = Timer(const Duration(seconds: 2), () {
      _impressionSave = null;
      final pending = _impressions;
      if (pending != null) controller.saveImpressions(pending, mode);
    });
  }

  void flushImpressions(TasteMode mode) {
    _impressionSave?.cancel();
    _impressionSave = null;
    final pending = _impressions;
    if (pending != null) controller.saveImpressions(pending, mode);
  }

  // Today's picks, shared across devices

  /// Picks another device chose today that this feed did not load, fetched by number.
  final fetchedPicks = <String, TasteRecommendation>{};

  /// Every pick chosen so far, so a refresh that replaces the feed keeps today's picks.
  final _pickCache = <String, TasteRecommendation>{};
  String? _pickFetchDay;
  int _pickFetch = 0;
  bool _pickFetching = false;

  /// The day's three picks from [items]. The device that chose first today decides; a pick
  /// missing here is fetched once (at most three requests a day) before the gap is filled.
  List<TasteRecommendation> todayPicks(List<TasteRecommendation> items, TasteMode mode, {DateTime? now}) {
    final clock = now ?? DateTime.now();
    final today = TodayPicks.day(clock);
    final local = controller.localPicks(mode);
    final stored = TodayPicks.adopted(local: local, remote: controller.remotePicks(mode), today: today);
    final pool = <TasteRecommendation>[...items];
    for (final extra in [...fetchedPicks.values, ..._pickCache.values]) {
      if (!pool.any((item) => item.id == extra.id)) pool.add(extra);
    }
    final wanted = stored?.day == today ? stored?.ids ?? const <String>[] : const <String>[];
    final missing = wanted.where((id) => !pool.any((item) => item.id == id)).toList();
    if (missing.isNotEmpty && _pickFetchDay != today) {
      _pickFetchDay = today;
      _fetchPicks(missing, reasons: stored?.reasons ?? const {}, mode: mode);
    }
    if (missing.isNotEmpty && _pickFetching) {
      // Wait for the fetch rather than filling the slot with something else.
      return [for (final id in wanted) ?pool.where((item) => item.id == id).firstOrNull];
    }
    final chosen = TodayPicks.choose(pool, stored: stored, today: today, now: TasteLearning.unixSecondsOf(clock));
    if (chosen.stored != local) controller.savePicks(chosen.stored, mode);
    for (final item in chosen.picks) {
      _pickCache[item.id] = item;
    }
    return chosen.picks;
  }

  Future<void> _fetchPicks(List<String> ids, {required Map<String, String> reasons, required TasteMode mode}) async {
    final token = ++_pickFetch;
    _pickFetching = true;
    final model = learning;
    final found = <TasteRecommendation>[];
    Future<T> deadline<T>(Future<T> Function() operation) => operation().timeout(const Duration(seconds: 15), onTimeout: () => throw TimeoutException('pick'));
    for (final key in ids.take(3)) {
      if (token != _pickFetch) return;
      final hash = key.lastIndexOf('#');
      final number = hash < 0 ? null : int.tryParse(key.substring(hash + 1));
      if (number == null) continue;
      final source = key.substring(0, hash);
      final reason = TasteTag(source: source, name: reasons[key] ?? '');
      try {
        if (mode == TasteMode.comics) {
          final gallery = await deadline(() => _env.comicSource.gallery(number));
          final item = TasteItem(
            source: source,
            id: gallery.id,
            tags: gallery.tags,
            credits: TasteItem.creditsOf(artists: gallery.artists),
          );
          found.add(TasteRecommendation(item: item, gallery: gallery, reason: reason, score: 0, rankingTags: item.eligibleTags.toSet()));
        } else {
          final server = _env.booru.servers.where((server) => server.canonicalAddress == source).firstOrNull;
          if (server == null) continue;
          final batch = await deadline(() => _env.booruSource.posts(server, 'id:$number', 0));
          final post = batch.posts.where((post) => post.postID == number).firstOrNull;
          if (post == null || !_env.booru.isVisible(post)) continue;
          final item = TasteItem(
            source: source,
            id: post.postID,
            tags: post.tags,
            metadata: post.metadataTags ?? const [],
            credits: TasteItem.creditsOf(artists: post.artists, categories: post.tagCategories),
          );
          found.add(TasteRecommendation(item: item, post: post, reason: reason, score: 0, rankingTags: item.eligibleTags.toSet()));
        }
      } on Object {
        continue;
      }
    }
    if (token != _pickFetch) return;
    for (final item in found) {
      fetchedPicks[item.id] = model?.personalize(item) ?? item;
    }
    _pickFetching = false;
    pageVersion += 1;
    notifyListeners();
  }

  /// The New artists lens keeps only works by artists never met, when there are any.
  static List<TasteRecommendation> narrowed(List<TasteRecommendation> items, TasteFocus? focus) {
    if (focus?.why is! WhyNovel) return items;
    final fresh = items.where((item) => item.freshAuthor).toList();
    return fresh.isEmpty ? items : fresh;
  }

  /// Session access changes without replacing the deck, cursor or saved evidence.
  List<TasteRecommendation> visibleItems() {
    final hidden = controller.images.confirmedGoldRestrictedIDs;
    return hidden.isEmpty ? results.items : results.items.where((item) => item.post == null || !hidden.contains(item.post!.id)).toList();
  }

  List<TasteShelf> visibleShelves() {
    final hidden = controller.images.confirmedGoldRestrictedIDs;
    if (hidden.isEmpty) return shelves;
    return [
      for (final shelf in shelves)
        TasteShelf(plan: shelf.plan, items: shelf.items.where((item) => item.post == null || !hidden.contains(item.post!.id)).toList()),
    ];
  }

  List<TasteRecommendation> picks({int count = 3}) => TasteRecommendation.picks(visibleItems(), count: count);

  /// "Not interested" leaves at once and teaches the next refresh; undo is exact.
  void dismiss(TasteRecommendation item, TasteMode mode) {
    try {
      controller.store(mode).recordSignal(TasteSignal.dismissed, item.item);
    } on Object {
      // The card still leaves; the signal is best effort.
    }
    lastDismissed = item;
    final deck = results.items.indexWhere((candidate) => candidate.id == item.id);
    String? shelfID;
    var position = 0;
    results.items.removeWhere((candidate) => candidate.id == item.id);
    for (final shelf in shelves) {
      final index = shelf.items.indexWhere((candidate) => candidate.id == item.id);
      if (index >= 0) {
        shelfID = shelf.id;
        position = index;
        shelf.items.removeAt(index);
      }
    }
    _dismissedPosition = (deck: deck < 0 ? null : deck, shelf: shelfID, index: position);
    pageVersion += 1;
    notifyListeners();
  }

  void undoDismiss(TasteMode mode) {
    final item = lastDismissed;
    if (item == null) return;
    try {
      controller.store(mode).recordSignal(TasteSignal.restored, item.item);
    } on Object {
      // Restoring the card does not depend on the signal.
    }
    final position = _dismissedPosition;
    if (position?.deck case final deck?) results.items.insert(deck.clamp(0, results.items.length), item);
    if (position?.shelf case final shelfID?) {
      final shelf = shelves.where((shelf) => shelf.id == shelfID).firstOrNull;
      shelf?.items.insert(position!.index.clamp(0, shelf.items.length), item);
    }
    lastDismissed = null;
    _dismissedPosition = null;
    pageVersion += 1;
    notifyListeners();
  }

  void clearUndo() {
    lastDismissed = null;
    _dismissedPosition = null;
    notifyListeners();
  }

  void setFocus(TasteFocus? value, TasteMode mode) {
    if (value == focus) return;
    focus = value;
    refresh(mode);
  }

  void ensureLoaded(TasteMode mode) {
    if (initialized || !controller.control.enabled) return;
    refresh(mode);
  }

  void clear() {
    cancelLoading();
    snapshot = null;
    report = null;
    results = TasteRecommendations();
    error = null;
    sortMessage = null;
    _appliedPreferences = null;
    _previousSorts = {};
    learning = null;
    shelves = [];
    focus = null;
    _appliedFocus = null;
    _activeSeeds = null;
    _activePreferences = null;
    starter = false;
    lastDismissed = null;
    loading = false;
    loadingMore = false;
    initialized = false;
    _shown = [];
    _seedOffset = -1;
    _impressionSave?.cancel();
    _impressionSave = null;
    _impressions = null;
    _pickFetch += 1;
    _pickFetching = false;
    _pickFetchDay = null;
    fetchedPicks.clear();
    _pickCache.clear();
    notifyListeners();
  }

  void cancelLoading() {
    _generation += 1;
    loading = false;
    loadingMore = false;
    if (snapshot == null) initialized = false;
  }

  void applyExclusions(TasteControl control, TasteMode mode) {
    cancelLoading();
    final filtered = snapshot?.copy();
    if (filtered != null) {
      filtered.tags.removeWhere((tag) => !control.allows(tag.name, source: tag.source, mode: mode));
      filtered.previousTagCounts.removeWhere((key, _) {
        final parts = key.split('\n');
        return parts.length != 2 || !control.allows(parts[1], source: parts[0], mode: mode);
      });
      snapshot = filtered;
    }
    final allowed = {...?snapshot?.tags.map((tag) => tag.id)};
    report?.insights.removeWhere((insight) => !allowed.contains(insight.tagKey));
    notifyListeners();
  }

  List<String> _addresses(TasteMode mode) =>
      mode == TasteMode.comics ? [MangaUrls.source] : sourceAddresses ?? _env.booru.selectedServers.map((server) => server.canonicalAddress).toList();

  void refresh(TasteMode mode) {
    if (!controller.control.enabled || (mode == TasteMode.booru && _addresses(mode).isEmpty)) return;
    final token = ++_generation;
    discoverySession = uuidString();
    _seedOffset += 1;
    final selection = _seedOffset;
    initialized = true;
    loading = true;
    loadingMore = false;
    error = null;
    notifyListeners();
    _work = _refresh(mode, token, selection);
  }

  Future<void> _refresh(TasteMode mode, int token, int selection) async {
    try {
      final value = controller.snapshot(mode, period: TastePeriod.recommendations, offset: 0).copy();
      if (_generation != token) return;
      final addresses = _addresses(mode);
      value.tags.removeWhere((tag) => !addresses.contains(tag.source));
      final control = controller.control;
      final preferences = {for (final address in addresses) address: control.preferences(address)};
      final wanted = focus;
      final preferencesChanged = !mapEquals(_appliedPreferences, preferences) || _appliedFocus != wanted;
      TasteLearning? model;
      try {
        model = controller.learning(mode);
      } on Object {
        model = null;
      }
      if (_generation != token) return;
      // Nothing learned yet: open with what is popular rather than an empty page.
      final cold = value.tags.isEmpty && wanted == null;
      final seeds = wanted != null
          ? {
              wanted.seed.source: [wanted.seed],
            }
          : (cold
                ? {
                    for (final address in addresses) address: [TasteTag(source: address, name: '')],
                  }
                : null);
      final effective = cold
          ? preferences.map((key, value) => MapEntry(key, value.copy()..sort = RecommendationSort.week))
          : (wanted == null ? preferences : preferences.map((key, value) => MapEntry(key, value.copy()..sort = RecommendationSort.recommended)));
      final whyOverride = wanted?.why ?? (cold ? const WhyPopular() : null);
      final explanation = StatisticalInsightService.report(snapshot: value, control: control, language: L10n.language, selectionOffset: selection);
      var batch = TasteRecommendations(cursor: preferencesChanged ? RecommendationCursor() : results.cursor.copy());
      // Works opened, and works already shown on screen this week, stay out.
      final viewed = {...?model?.seen, if (wanted == null && !cold) ..._shownRecently(mode)};
      var excluded = {...(preferencesChanged ? const <String>{} : _shown.toSet()), ...viewed};
      // Continue the deck before starting another cycle. On wrap, prefer
      // works outside the currently visible page; only a depleted deck repeats.
      for (var cycle = 0; cycle < 3; cycle++) {
        for (var attempt = 0; attempt < 3; attempt++) {
          batch = await RecommendationService.load(
            mode: mode,
            snapshot: value,
            report: explanation,
            env: _env,
            sourceAddress: source,
            sourceAddresses: sourceAddresses,
            preferencesOverride: effective,
            cursor: batch.cursor,
            excluding: excluded,
            shuffled: true,
            seedOffset: selection,
            learning: model,
            seedOverride: seeds,
            whyOverride: whyOverride,
            cancelled: () => _generation != token,
          );
          if (_generation != token) return;
          if (batch.unsupportedSort || batch.items.isNotEmpty || !batch.cursor.hasMore || batch.failures.isNotEmpty) break;
        }
        if (batch.unsupportedSort || batch.items.isNotEmpty || batch.cursor.hasMore || batch.failures.isNotEmpty || cycle == 2) break;
        batch.cursor = RecommendationCursor();
        excluded = cycle == 0 ? {...results.items.map((item) => item.id), ...viewed} : {};
      }
      if (_generation != token || !controller.control.enabled) return;
      if (batch.unsupportedSort) {
        controller.change((control) {
          for (final address in batch.unsupportedSources) {
            final reverted = (preferences[address] ?? RecommendationPreferences()).copy()
              ..sort = _appliedPreferences?[address]?.sort ?? RecommendationSort.recommended;
            control.setPreferences(reverted, address);
          }
        });
        sortMessage = L10n.text('This server does not support that sort. Your previous sort has been restored.');
        loading = false;
        notifyListeners();
        if (snapshot == null) refresh(mode);
        return;
      }
      for (final entry in preferences.entries) {
        if (entry.value.sort != _appliedPreferences?[entry.key]?.sort) {
          _previousSorts[entry.key] = _appliedPreferences?[entry.key]?.sort ?? RecommendationSort.recommended;
        }
      }
      _appliedPreferences = preferences;
      _appliedFocus = wanted;
      _activeSeeds = seeds;
      _activePreferences = effective;
      learning = model;
      starter = cold;
      lastDismissed = null;
      if (cold) batch.failures = [];
      batch.items = narrowed(batch.items, wanted);
      if (preferencesChanged) _shown = [];
      final recommended = preferences.values.every((value) => value.sort == RecommendationSort.recommended);
      if (recommended && batch.items.length > 1 && listEquals(batch.items.map((item) => item.id).toList(), results.items.map((item) => item.id).toList())) {
        batch.items.add(batch.items.removeAt(0));
      }
      snapshot = value;
      report = explanation;
      results = batch;
      _remember(batch.items);
      pageVersion += 1;
      loading = false;
      if (model != null && wanted == null && !cold && recommended) {
        _shelfWork = _loadShelves(model, mode, addresses, value, preferences, selection, token);
      } else {
        shelves = [];
      }
      notifyListeners();
    } on Object {
      if (_generation == token) {
        error = L10n.text('Unable to update taste analysis.');
        loading = false;
        notifyListeners();
      }
    }
  }

  Future<void> waitForRefresh() async => _work;
  Future<void> waitForShelves() async => _shelfWork;

  /// Filled after the main deck so a slow shelf can never hold the page. Requests
  /// stay bounded, and a shelf that finds too little simply does not appear.
  Future<void> _loadShelves(
    TasteLearning model,
    TasteMode mode,
    List<String> addresses,
    TasteSnapshot snapshot,
    Map<String, RecommendationPreferences> preferences,
    int selection,
    int token,
  ) async {
    final slow = mode == TasteMode.booru && _env.booru.servers.any((server) => addresses.contains(server.canonicalAddress) && server.engine.usesGelbooruPages);
    final plans = model.shelves(sources: addresses, tags: snapshot.tags, offset: selection, limit: slow ? 2 : 4);
    final keepsCurrent = setEquals(plans.map((plan) => plan.id).toSet(), shelves.map((shelf) => shelf.id).toSet());
    if (!keepsCurrent) shelves = [];
    final used = {...results.items.take(16).map((item) => item.id), ...model.seen};
    final built = <TasteShelf>[];
    for (final plan in plans) {
      if (_generation != token) return;
      final scoped = {
        for (final entry in preferences.entries)
          entry.key: entry.key == plan.source ? (entry.value.copy()..sort = RecommendationSort.recommended) : entry.value,
      };
      TasteRecommendations batch;
      try {
        batch = await RecommendationService.load(
          mode: mode,
          snapshot: snapshot,
          env: _env,
          sourceAddresses: [plan.source],
          preferencesOverride: scoped,
          excluding: used,
          shuffled: true,
          seedOffset: selection,
          requestTimeout: 15,
          learning: model,
          seedOverride: {
            plan.source: [plan.seed],
          },
          whyOverride: plan.why,
          cancelled: () => _generation != token,
        );
      } on Object {
        continue;
      }
      if (_generation != token) return;
      final items = batch.items.take(12).toList();
      if (items.length < 3) continue;
      used.addAll(items.map((item) => item.id));
      _remember(items);
      built.add(TasteShelf(plan: plan, items: items));
      shelves = [...built];
      notifyListeners();
    }
    if (built.isEmpty) {
      shelves = [];
      notifyListeners();
    }
  }

  Future<void> loadMore(TasteMode mode) async {
    final snapshot = this.snapshot;
    if (loading || loadingMore || !results.cursor.hasMore || snapshot == null || !controller.control.enabled) return;
    loadingMore = true;
    notifyListeners();
    final token = _generation, selection = _seedOffset;
    try {
      var next = results.cursor;
      var added = <TasteRecommendation>[];
      var failures = <String>[];
      // Skip a bounded number of pages containing only saved or filtered works.
      for (var attempt = 0; attempt < 3; attempt++) {
        final batch = await RecommendationService.load(
          mode: mode,
          snapshot: snapshot,
          report: report,
          env: _env,
          sourceAddress: source,
          sourceAddresses: sourceAddresses,
          preferencesOverride: _activePreferences ?? _appliedPreferences,
          cursor: next,
          excluding: {..._shown, ...results.items.map((item) => item.id), ...?learning?.seen, if (focus == null && !starter) ..._shownRecently(mode)},
          shuffled: true,
          seedOffset: selection,
          learning: learning,
          seedOverride: _activeSeeds,
          whyOverride: focus?.why ?? (starter ? const WhyPopular() : null),
          cancelled: () => _generation != token,
        );
        if (token != _generation || !controller.control.enabled) return;
        if (batch.unsupportedSort) {
          controller.change((control) {
            for (final address in batch.unsupportedSources) {
              control.setPreferences(control.preferences(address)..sort = _previousSorts[address] ?? RecommendationSort.recommended, address);
            }
          });
          sortMessage = L10n.text('This server does not support that sort. Your previous sort has been restored.');
          results.cursor.hasMore = false;
          return;
        }
        next = batch.cursor;
        added = narrowed(batch.items, focus);
        failures = batch.failures;
        if (added.isNotEmpty || !next.hasMore || failures.isNotEmpty) break;
      }
      _remember(added);
      results.items.addAll(added);
      results.cursor = next;
      results.failures = failures;
      if (added.isNotEmpty) pageVersion += 1;
    } on Object {
      if (_generation == token) error = L10n.text('Unable to update taste analysis.');
    } finally {
      if (token == _generation) loadingMore = false;
      notifyListeners();
    }
  }
}
