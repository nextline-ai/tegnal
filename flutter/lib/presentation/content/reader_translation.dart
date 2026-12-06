import '../../core/chat/cloud_translation.dart';

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart' show mapEquals;

import '../../core/content/comic_text_models.dart';
import '../../core/content/content_errors.dart';
import '../../core/content/gallery_content.dart';
import '../../core/support/l10n.dart';
import '../../core/support/preferences.dart';
import 'image_translation.dart';
import 'page_image_store.dart';
import 'reader_translation_skeleton.dart';
import '../../core/usage/usage_ledger.dart';
import '../../core/usage/usage_recorder.dart';

/// One image to translate: where it sits in the reading order, the key its balloons are kept
/// under, and how its bytes are read (`ReaderTranslationJob`).
typedef ReaderTranslationJob = ({int index, String key, Future<Uint8List> Function() load});

/// Translated pages outlive one reader (`ReaderTranslationCache`): reopening a work, or turning
/// AI translation off and on, shows them again without reading and translating a second time.
class ReaderTranslationCache {
  ReaderTranslationCache({this.limit = 240});
  static final shared = ReaderTranslationCache();
  final int limit;
  final _entries = <String, List<TranslatedRegion>>{};

  List<TranslatedRegion>? value(String key) => _entries[key];

  void store(List<TranslatedRegion> value, String key) {
    // A map keeps insertion order: a page stored again moves to the end as the most recent.
    _entries
      ..remove(key)
      ..[key] = value;
    while (_entries.length > limit) {
      _entries.remove(_entries.keys.first);
    }
  }

  void remove(String key) => _entries.remove(key);
  void clear() => _entries.clear();
}

/// `ReaderTranslationSession`: translation mode. Once on, every page shows its translation over
/// the original as it comes into view and the next spread is prepared ahead.
class ReaderTranslationSession extends ChangeNotifier {
  ReaderTranslationSession(this.preferences, {ReaderTranslationCache? cache, CloudTranslator? cloud, this.usageArea = UsageArea.comics})
    : _cache = cache ?? ReaderTranslationCache.shared,
      _cloudService = cloud ?? (AITranslationModel.server ? CloudTranslator.shared : null);
  final ReaderTranslationCache _cache;

  /// Where translated pages are counted on the Usage page.
  final UsageArea usageArea;

  /// AI translation goes through the chat server's Claude translation (cloud-translation.md); the on-device model only
  /// stands in when that cannot translate a page.
  final CloudTranslator? _cloudService;

  /// The service while it translates: with Claude AI Translation switched off (Settings → Language & Translation) and no
  /// own key there is none, and the device translates; read each page so the switch counts at once.
  CloudTranslator? get _cloud => _cloudService != null && _cloudService.isAvailable ? _cloudService : null;

  @visibleForTesting
  bool get usesCloudForTesting => _cloud != null;

  /// The server said something that holds for the rest of this work (pages used up, the month's limit, a work it keeps
  /// away from the model): the on-device path translates the following pages. After pages used up or the month's
  /// limit the server is still asked, once the page is read and translated on the device, for shared translations
  /// (free); after a blocked work or translation turned off it is not asked again.
  CloudTranslationFailure? _cloudDown;

  /// Pages read ahead of the screen with Claude translation (the on-device model reads one spread ahead).
  static const cloudPagesAhead = 3;

  /// Fallback steps the reader was already told about in this work (a toast each, once).
  final _toldSteps = <String>{};

  /// A toast once per work for each step that could not translate.
  void _tell(String step, String text) {
    if (_toldSteps.add(step)) message = text;
  }

  /// Each page's shared translation id (by index while translating, then by image key): the reader reports a page by it.
  final _idsByIndex = <int, String>{};
  final _reportIds = <String, String>{};
  final _reported = <String>{};

  /// A page's shared translation id, while pages still go to the server (only they can be reported).
  String? reportId(String hash) => _cloud?.usesServer == true ? _reportIds[hash] : null;
  bool isReported(String hash) => _reported.contains(hash);

  /// Whether a page already has a translation on it: it is not translated again, only reported.
  bool hasTranslation(String hash) => _on && (_pages[hash]?.isNotEmpty ?? false);

  /// Reports the page's shared translation. When the server translates it again, the page is read once more (the new
  /// shared translation answers it) while its old balloons stay until then, and it can be reported again.
  Future<ReaderTranslationReportOutcome> report(String hash, CloudTranslationReport kind) async {
    final id = _reportIds[hash];
    final cloud = _cloud;
    if (id == null || cloud == null || _reported.contains(hash)) return ReaderTranslationReportOutcome.failed;
    try {
      final answer = await cloud.report(id, kind);
      if (answer.translations == null) {
        _reported.add(hash);
        notifyListeners();
        return answer.pagesUsedUp ? ReaderTranslationReportOutcome.pagesUsedUp : ReaderTranslationReportOutcome.sent;
      }
      _completed.remove(hash);
      _cache.remove(_cacheKey(hash));
      notifyListeners();
      return ReaderTranslationReportOutcome.translatedAgain;
    } on Object {
      return ReaderTranslationReportOutcome.failed;
    }
  }

  /// The work's tags: the server keeps some works away from the model.
  List<String> _tags = const [];

  /// Each translated page's lines and translations, so the next page keeps names and tone.
  final _history = <int, List<(String, String)>>{};

  /// The page being read, so a small scroll or zoom does not throw its work away.
  ReaderTranslationJob? _inFlight;
  final _completed = <String>{};
  final _terms = <int, List<(String, String)>>{};
  bool _rtl = false;
  int? _workId;
  String? _requestedRetry;
  Rect? _retryArea;
  final Preferences preferences;

  bool _on = false;
  final _pages = <String, List<TranslatedRegion>>{};

  final _working = <String>{};
  List<ReaderTranslationJob> _queue = [];
  bool _continues = true;

  /// The work's language tag, used as a recognition hint.
  String? _language;
  bool _running = false;
  int _generation = 0;
  String _target = 'en';

  /// Sound effects stay as drawn instead of being translated (the viewer setting, on by default).
  bool _keepsEffects = true;

  /// The last failure worth telling the reader about.
  String? message;

  /// How balloons look, as this mode's viewer settings say.
  TranslationStyle get style => TranslationStyle.stored(preferences);

  bool get isOn => _on;

  /// Whether the on-device AI model rewrites each page's translation; off, the session shows the
  /// standard (ML Kit) translation alone, and it still follows the pages as they turn.
  bool get usesAI => _on && _ai;
  bool _ai = true;

  List<TranslatedRegion>? balloons(String hash) => _on ? _pages[hash] : null;

  /// A page's translation on its way, step by step (reader_translation_skeleton.dart); null once it came or failed.
  ReaderTranslationProgress? progress(String hash) => _on ? _progress[hash] : null;

  /// Each page's steps so far, on screen or not; [_progress] holds only the pages on screen, so pages read ahead cost no
  /// redrawing while the reader looks at another page, and show where they are the moment they turn up.
  final _allProgress = <String, ReaderTranslationProgress>{};
  var _progress = const <String, ReaderTranslationProgress>{};

  /// The pages on screen, as the last [followJobs] said.
  var _visibleKeys = const <String>{};

  /// Sets a page's steps; the pages on screen are told unless [notify] is false (a caller that tells them itself).
  void _setProgress(String key, ReaderTranslationProgress? value, {bool notify = true}) {
    if (_allProgress[key] == value) return;
    if (value == null) {
      _allProgress.remove(key);
    } else {
      _allProgress[key] = value;
    }
    _publishProgress(notify: notify);
  }

  void _publishProgress({bool notify = true}) {
    final shown = {
      for (final MapEntry(:key, :value) in _allProgress.entries)
        if (_visibleKeys.contains(key)) key: value,
    };
    if (mapEquals(shown, _progress)) return;
    _progress = shown;
    if (notify) notifyListeners();
  }

  void _clearProgress() {
    _allProgress.clear();
    _publishProgress();
  }

  /// One step of a page's reading (sent from the reading as it goes): shown unless the page is done or given up. [area]
  /// is the part of the page read, for a retried area.
  void _advance(String key, TranslationStep step, Rect? area, int generation) {
    if (!_on || generation != _generation || !_working.contains(key)) return;
    final value = _allProgress[key] ?? ReaderTranslationProgress(rightToLeft: _rtl);
    if (value.translating) return;
    Rect project(Rect box) => area == null
        ? box
        : Rect.fromLTWH(area.left + box.left * area.width, area.top + box.top * area.height, box.width * area.width, box.height * area.height);
    _setProgress(key, switch (step) {
      TranslationBlocksFound(:final blocks, :final light) => value.copyWith(
        blocks: ReaderTranslationProgress.ordered([for (final block in blocks) project(block)], rightToLeft: _rtl),
        light: light,
      ),
      TranslationBlockRead(:final regions) => value.copyWith(read: [...value.read, for (final region in regions) area == null ? region : region.inArea(area)]),
    });
  }

  bool isWorking(String hash) => _on && _working.contains(hash);

  /// Whether pages are still being translated.
  bool get isWorkingAny => _running;

  void toggle({bool ai = true}) {
    if (_on) {
      stop();
      return;
    }
    _on = true;
    message = null;
    // Loading the model takes seconds; start while the first page is read.
    if (ai) unawaited(AITranslationModel.check(prepare: true));
    final target = TranslationLanguage.resolved(TranslationLanguage.preference(preferences));
    final keepsEffects = TranslationStyle.keepsEffects(preferences);
    if (_target != target || _keepsEffects != keepsEffects || _ai != ai) _clearResults();
    _target = target;
    _keepsEffects = keepsEffects;
    _ai = ai;
    // The server says how many pages read ahead may share a call; until it has, pages go alone.
    if (ai && _cloud?.status == null) unawaited(_cloud?.refresh());
    notifyListeners();
  }

  void stop() {
    _on = false;
    _requestedRetry = null;
    _queue = [];
    _working.clear();
    _inFlight = null;
    _generation++;
    _allProgress.clear();
    _progress = const {};
    notifyListeners();
  }

  @override
  void dispose() {
    _on = false;
    _generation++;
    super.dispose();
  }

  void _clearResults() {
    _toldSteps.clear();
    _idsByIndex.clear();
    _reportIds.clear();
    _reported.clear();
    _pages.clear();
    _completed.clear();
    _terms.clear();
    _history.clear();
    _cloudDown = null;
  }

  /// Translates visible spreads first, then one spread in the browsing direction.
  void follow(
    NativeGallery gallery, {
    required int index,
    required int count,
    required PageImageStore images,
    bool rtl = false,
    bool retryCurrent = false,
    List<int> visibleSpreads = const [],
    int direction = 1,
    Rect? retryArea,
    bool continuous = false,
  }) {
    if (!_on) return;
    if (_workId != null && _workId != gallery.id) {
      _generation++;
      _working.clear();
      _inFlight = null;
      _requestedRetry = null;
      _clearResults();
      _clearProgress();
    }
    _workId = gallery.id;
    final total = gallery.pages.length;
    if (index < 0 || index >= total) return;
    final spreads = visibleSpreads.where((start) => start >= 0 && start < total && start % count == 0).toList();
    final ordered = spreads.any((start) => (start - index).abs() <= count) ? spreads : [index];
    final primary = retryCurrent || ordered.contains(index);
    final visible = [if (primary) index, ...ordered.where((start) => !primary || start != index)];
    final forward = continuous || direction > 0;
    final edge = forward ? visible.reduce(math.max) : visible.reduce(math.min);
    // The next spread (a page in continuous reading) is translated ahead. With Claude translation the device only reads
    // the pages, so it reads three pages ahead (at least a spread) and turning pages waits less.
    final spread = continuous ? 1 : count;
    var aheadPages = _ai && _cloud != null ? math.max(cloudPagesAhead, spread) : spread;
    final first = forward ? edge + count : edge - 1;
    // With batches, pages ahead are asked for in chunks: while two or more pages ahead are translated (or on their way)
    // nothing new is added; then the next batch's worth is, so each call carries several pages instead of the one a page
    // turn uncovers (iOS does the same).
    final size = _batchPages;
    if (size > 1) {
      var ready = 0;
      while (ready < aheadPages + size) {
        final position = forward ? first + ready : first - ready;
        if (position < 0 || position >= total) break;
        final key = gallery.pages[position].hash;
        if (!(_completed.contains(key) || _working.contains(key) || _queue.any((job) => job.key == key))) break;
        ready++;
      }
      aheadPages = math.max(spread, ready >= 2 ? ready : ready + size);
    }
    // A retried page, such as the one at the middle of a scrolled screen, is read first, once.
    final indexes = <int>{
      if (retryCurrent) index,
      for (final start in visible)
        for (var position = start; position < math.min(total, start + count); position++) position,
      for (var step = 0; step < aheadPages; step++)
        if (forward ? first + step : first - step case final position when position >= 0 && position < total) position,
    }.toList();
    followJobs(
      [
        for (final position in indexes)
          (index: position, key: gallery.pages[position].hash, load: () => images.displayedData(gallery.pages[position], galleryID: gallery.id)),
      ],
      language: gallery.language,
      tags: gallery.tags,
      rtl: rtl,
      retryCurrent: retryCurrent,
      visibleCount: visible.fold(0, (sum, start) => sum + math.min(count, total - start)),
      prioritizeVisible: continuous || visibleSpreads.isNotEmpty,
      retryArea: retryArea,
    );
  }

  /// Translates the visible page before prefetching. A comic may reuse its verified glossary.
  void followJobs(
    List<ReaderTranslationJob> jobs, {
    bool continues = true,
    String? language,
    List<String> tags = const [],
    bool rtl = false,
    bool retryCurrent = false,
    int visibleCount = 1,
    bool prioritizeVisible = false,
    Rect? retryArea,
  }) {
    if (!_on) return;
    _continues = continues;
    _language = language;
    _tags = tags;
    _rtl = rtl;
    // Only the pages on screen show their steps; one coming into view shows where it is at once.
    _visibleKeys = {for (final job in jobs.take(visibleCount)) job.key};
    _publishProgress();
    if (retryCurrent && jobs.isNotEmpty) {
      final page = jobs.first;
      _requestedRetry = page.key;
      _retryArea = retryArea;
      _generation++;
      _working.clear();
      _clearProgress();
      _inFlight = null;
      _completed.remove(page.key);
      if (retryArea == null) {
        _pages.remove(page.key);
        _cache.remove(_cacheKey(page.key));
      }
      _terms.remove(page.index);
      message = null;
    } else if (_inFlight case final running? when prioritizeVisible && !jobs.any((job) => job.key == running.key)) {
      // Finishing a page next to the one on screen costs less than reading it again when the
      // reader scrolls back, and the device keeps reading it either way. Only far work is dropped.
      final near = jobs.any((job) => (job.index - running.index).abs() <= 2);
      if (!near) {
        _generation++;
        _working.clear();
        _clearProgress();
        _inFlight = null;
      }
    }
    // Pages already translated in this or an earlier reader show at once.
    var restored = false;
    for (final job in jobs) {
      if (_completed.contains(job.key) || job.key == _requestedRetry) continue;
      final cached = _cache.value(_cacheKey(job.key));
      if (cached == null) continue;
      _pages[job.key] = cached;
      _completed.add(job.key);
      restored = true;
    }
    _queue = [
      for (final job in jobs)
        if (!_completed.contains(job.key) && job.key != _inFlight?.key) job,
    ];
    if (!_running) _run();
    if (retryCurrent || restored) notifyListeners();
  }

  String _cacheKey(String key) => '${_ai ? 'ai' : 'standard'}|$_target|${_language ?? ''}|${_keepsEffects ? 'e' : 'a'}|$key';

  Future<void> _run() async {
    _running = true;
    final generation = _generation;
    while (_on && generation == _generation && _queue.isNotEmpty) {
      final job = _queue.removeAt(0);
      if (_completed.contains(job.key)) continue;
      // Pages read ahead go to the server together (cloud-translation.md, batches): the next pages in reading order, up
      // to the server's batch size, are read at once and their lines sent in one call.
      final group = [job];
      if (_canBatch(job)) {
        while (group.length < _batchPages &&
            _queue.isNotEmpty &&
            _canBatch(_queue.first) &&
            (_queue.first.index - group.last.index).abs() == 1 &&
            (group.length < 2 || _queue.first.index - group.last.index == group[1].index - group[0].index)) {
          group.add(_queue.removeAt(0));
        }
      }
      _inFlight = job;
      final cloud = _cloud;
      if (group.length > 1 && cloud != null) {
        final batch = ReaderCloudBatch([for (final member in group) member.index], cloud);
        _batch = batch;
        await Future.wait([for (final member in group) _process(member, generation, batch)]);
        if (identical(_batch, batch)) _batch = null;
      } else {
        await _process(job, generation, null);
      }
      if (generation == _generation) {
        _inFlight = null;
        notifyListeners();
      }
    }
    _running = false;
    // A newer session may have queued pages while this one finished.
    if (_on && _queue.isNotEmpty && generation != _generation) _run();
  }

  void _storeRegions(String key, List<TranslatedRegion> regions, Rect? area) {
    if (area == null) {
      _pages[key] = regions;
      return;
    }
    _pages[key] = TranslatedRegion.replacing(_pages[key] ?? const [], regions, area);
  }

  /// Uses the model to classify and translate the current page with its verified glossary.
  /// Pages the server translates together at most; 1 when batches are off (an own key, an older server, no AI).
  int get _batchPages => _ai ? math.min(5, _cloud?.batchPages ?? 1) : 1;

  /// The batch the pages being read now belong to, if any.
  ReaderCloudBatch? _batch;

  /// A page read ahead of the screen that may share a call: not a retry, not already done, the server still asked.
  bool _canBatch(ReaderTranslationJob job) =>
      _batchPages > 1 && _cloudDown == null && job.key != _requestedRetry && !_completed.contains(job.key) && job.key != _inFlight?.key;

  Future<void> _process(ReaderTranslationJob job, int generation, ReaderCloudBatch? batch) async {
    final manual = _requestedRetry == job.key;
    final area = manual ? _retryArea : null;
    if (manual) {
      _requestedRetry = null;
      _retryArea = null;
    }
    _working.add(job.key);
    notifyListeners();
    try {
      final regions = await _translate(job, generation, area);
      if (generation == _generation) {
        _completed.add(job.key);
        if (_idsByIndex[job.index] case final id?) _reportIds[job.key] = id;
        _storeRegions(job.key, regions, area);
        if (area == null) {
          _cache.store(regions, _cacheKey(job.key));
          UsageRecorder.shared.add(usesAI ? UsageKind.aiPages : UsageKind.standardPages, usageArea);
        }
        if (manual && regions.isEmpty) message ??= L10n.text('No text to translate was found in this area.');
      }
    } on TranslationError catch (error) {
      if (error.isQuiet) {
        if (generation == _generation) {
          _completed.add(job.key);
          _storeRegions(job.key, const [], area);
          if (manual) message ??= L10n.text('No text to translate was found in this area.');
        }
      } else if (generation == _generation) {
        message ??= error.message;
      }
    } on Object catch (error) {
      if (generation == _generation) message ??= ContentError.message(error);
    } finally {
      // A page that leaves before asking (no text, an error) must not keep the others of its batch waiting.
      batch?.leave(job.index);
    }
    if (generation == _generation) {
      _working.remove(job.key);
      // The translation takes the steps' place; a failure lets the original page show again.
      _setProgress(job.key, null, notify: false);
      notifyListeners();
    }
  }

  Future<List<TranslatedRegion>> _translate(ReaderTranslationJob job, int generation, Rect? area) async {
    final target = _target, language = _language, rtl = _rtl;
    final bytes = await job.load();
    final index = job.index;
    bool current() => generation == _generation && _on;
    if (!current()) return [];
    // AI translation reads every page with the comic text models, in any language and in image mode (the reader asks to
    // download them first).
    if (ComicTextPreferences.waits(ai: _ai, store: ComicTextModelStore.shared)) {
      throw TranslationError(L10n.text('AI translation needs the comic text models. Download them in Translation settings.'), code: 'comicTextMissing');
    }
    final input = area == null ? bytes : await ImageTranslation.crop(bytes, area);
    if (!current()) return [];
    final down = _cloudDown;
    final cloud = _ai && down != CloudTranslationFailure.blocked && down != CloudTranslationFailure.off ? _cloud : null;
    // AI translation shows the page's reading as it goes (the skeleton): the blocks found, then each block read.
    final steps = _ai ? (TranslationStep step) => _advance(job.key, step, area, generation) : null;
    Future<List<TranslatedRegion>> read({required bool machine}) async {
      final quick = await ImageTranslation.translate(
        input,
        target,
        language: language,
        improved: true,
        rtl: rtl,
        keepEffects: _keepsEffects,
        machine: machine,
        onStep: steps,
      );
      // Sound effects are left as drawn and kept from the model, which mistakes their misread
      // letters for words.
      // Readings close enough to touch are one balloon, so their labels never overlap.
      return [
        for (final region in TranslatedRegion.mergingNearby(quick))
          if (!region.leaveEffectOriginal && !(_keepsEffects && TranslatedRegion.isShortLettering(region.source ?? region.text))) region,
      ];
    }

    var regions = await read(machine: cloud == null || down != null);
    if (regions.isNotEmpty && current() && _working.contains(job.key) && steps != null) {
      // The balloons that go to the translator wait for it in place of everything read so far.
      final waiting = _allProgress[job.key] ?? ReaderTranslationProgress(rightToLeft: rtl);
      _setProgress(job.key, waiting.copyWith(read: [for (final region in regions) area == null ? region : region.inArea(area)], translating: true));
    }
    if (cloud != null && down != null && regions.isNotEmpty && current()) {
      // Pages used up or the month's limit: a page someone already translated still comes, free; otherwise the
      // on-device translation just read stays.
      try {
        final lines = await _cloudLines(cloud, regions, index, target);
        if (!current()) return [];
        return _visible([for (final (position, region) in regions.indexed) region.withText(lines[position])]);
      } on CloudTranslationError {
        // Kept on the device.
      }
    } else if (cloud != null && regions.isNotEmpty && current()) {
      try {
        final lines = await _cloudLines(cloud, regions, index, target);
        if (!current()) return [];
        return _visible([for (final (position, region) in regions.indexed) region.withText(lines[position])]);
      } on CloudTranslationError catch (error) {
        if (!error.allowsDeviceFallback) throw TranslationError(error.message, code: 'cloud');
        // The server cannot translate this page: the on-device translation does, and says why once. A work kept from
        // Claude for its tags goes to the standard (machine) translation without the on-device AI, which declines such
        // pages (iOS skips Apple Intelligence the same way).
        if (error.lasts) _cloudDown = error.kind;
        if (error.kind == CloudTranslationFailure.blocked) {
          _tell('blocked', L10n.text('This work isn’t sent to AI translation, so the standard translation is used.'));
        } else {
          _tell('cloud.${error.kind.name}', error.message);
        }
        if (!current()) return [];
        regions = await read(machine: true);
      }
    }
    if (regions.isNotEmpty && generation == _generation && _on) {
      if (_ai && _cloudDown != CloudTranslationFailure.blocked && AITranslationModel.status == AITranslationModel.available) {
        final lines = await _refine(regions, index, target, current);
        if (lines != null) regions = [for (final (position, region) in regions.indexed) region.withText(lines[position])];
      }
    }
    return _visible(regions);
  }

  List<TranslatedRegion> _visible(List<TranslatedRegion> regions) =>
      regions.where((region) => !region.leaveEffectOriginal && region.text.trim().isNotEmpty && region.text != region.source).toList();

  /// One page through the chat server, with the two pages before it as context.
  Future<List<String>> _cloudLines(CloudTranslator cloud, List<TranslatedRegion> regions, int index, String target) async {
    final sources = [for (final region in regions) region.source ?? region.text];
    final request = CloudTranslationRequest(
      lines: sources,
      target: target,
      source: _language,
      work: _continues ? _workId : null,
      page: _continues ? index : null,
      tags: _tags,
      context: _continues ? [...?_history[index - 2], ...?_history[index - 1]] : const [],
      effects: !_keepsEffects,
    );
    // Through its batch when the page is read with others ahead of the screen; alone otherwise, and alone too when the
    // batch call itself fails (an older server, a lost connection).
    final batch = _batch;
    final batched = batch != null && batch.includes(index) ? await batch.answer(index, request) : null;
    if (batched?.error case final error?) throw error;
    final List<String> lines;
    final String? id;
    if (batched?.lines case final list?) {
      lines = list;
      id = batched!.id;
    } else {
      (:lines, :id) = await cloud.translated(request);
    }
    if (id != null) {
      _idsByIndex[index] = id;
    } else {
      _idsByIndex.remove(index);
    }
    if (lines.length != sources.length) throw const CloudTranslationError(CloudTranslationFailure.server);
    // An answer whose every written line came back as it was is treated like a refusal, so the device translates the
    // page instead (iOS does the same).
    final written = [
      for (final (position, line) in lines.indexed)
        if (line.trim().isNotEmpty) (sources[position], line.trim()),
    ];
    if (written.isNotEmpty && written.every((pair) => pair.$1.trim() == pair.$2)) {
      throw const CloudTranslationError(CloudTranslationFailure.refused);
    }
    if (_continues) _history[index] = [for (final (position, source) in sources.indexed) (source, lines[position])].take(40).toList();
    return lines;
  }

  Future<List<String>?> _refine(List<TranslatedRegion> regions, int index, String target, bool Function() current) async {
    final sources = [for (final region in regions) region.source ?? region.text];
    final glossary = <String, String>{};
    final pages = _terms.keys.where((page) => page < index).toList()..sort();
    for (final page in pages.reversed) {
      for (final (source, text) in _terms[page]!) {
        if (sources.any((line) => line.contains(source))) glossary.putIfAbsent(source, () => text);
      }
    }
    final result = await ImageTranslation.improve(sources, target, terms: [for (final entry in glossary.entries.take(24)) (entry.key, entry.value)]);
    if (result == null || !current()) return null;
    if (_continues) _terms[index] = result.terms;
    return [for (final (position, region) in regions.indexed) result.balloons[position] ?? region.text];
  }
}

class ReaderTranslationScope extends InheritedNotifier<ReaderTranslationSession> {
  const ReaderTranslationScope({super.key, required ReaderTranslationSession session, required super.child}) : super(notifier: session);

  static ReaderTranslationSession? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<ReaderTranslationScope>()?.notifier;
}

enum ReaderTranslationMode {
  ai('AI'),
  standard('Standard'),
  off('Off');

  const ReaderTranslationMode(this.title);
  final String title;
}

extension ReaderTranslationModes on ReaderTranslationMode {
  /// The modes this device offers: AI only where the on-device AI model is (`ReaderTranslationMode.available`).
  static List<ReaderTranslationMode> get available =>
      AITranslationModel.usable ? ReaderTranslationMode.values : const [ReaderTranslationMode.standard, ReaderTranslationMode.off];
}

class ReaderTranslationModeBar extends StatelessWidget {
  const ReaderTranslationModeBar({super.key, required this.mode, required this.select});
  final ReaderTranslationMode mode;
  final ValueChanged<ReaderTranslationMode> select;

  @override
  Widget build(BuildContext context) => Center(
    child: CupertinoTheme(
      data: const CupertinoThemeData(brightness: Brightness.dark),
      child: CupertinoSlidingSegmentedControl<ReaderTranslationMode>(
        groupValue: mode,
        children: {
          for (final option in ReaderTranslationModes.available)
            option: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(L10n.text(option.title), maxLines: 1, style: const TextStyle(fontSize: 12)),
            ),
        },
        onValueChanged: (value) {
          if (value != null) select(value);
        },
      ),
    ),
  );
}

/// What became of a report: taken (reported once), translated again at once (read again, reportable again), taken
/// while this week's pages are used up, or not sent.
enum ReaderTranslationReportOutcome { sent, translatedAgain, pagesUsedUp, failed }

/// Pages read ahead that share one server call (cloud-translation.md, batches; iOS `ReaderCloudBatch`). Each page is read
/// on its own and hands its request in; when every page has handed one in or left (no text, an error), the requests go in
/// one call and each page gets its own item back. One request alone, or a failed call, answers null: the page asks alone.
class ReaderCloudBatch {
  ReaderCloudBatch(this.indices, this.cloud);
  final List<int> indices;
  final CloudTranslator cloud;
  final _requests = <int, CloudTranslationRequest>{};
  final _left = <int>{};
  final _waiting = <int, Completer<CloudBatchItem?>>{};
  bool _sent = false;

  bool includes(int index) => indices.contains(index) && !_sent && !_requests.containsKey(index) && !_left.contains(index);

  Future<CloudBatchItem?> answer(int index, CloudTranslationRequest request) {
    final done = Completer<CloudBatchItem?>();
    _requests[index] = request;
    _waiting[index] = done;
    _sendIfReady();
    return done.future;
  }

  void leave(int index) {
    if (!indices.contains(index) || _requests.containsKey(index) || !_left.add(index)) return;
    _sendIfReady();
  }

  void _sendIfReady() {
    if (_sent || _requests.length + _left.length != indices.length) return;
    _sent = true;
    final order = [
      for (final index in indices)
        if (_requests.containsKey(index)) index,
    ];
    if (order.length < 2) return _finish(order, null);
    // The first page's context reaches back before the batch; the later pages' context is the batch itself.
    unawaited(() async {
      List<CloudBatchItem>? items;
      try {
        items = await cloud.translatedBatch([for (final index in order) _requests[index]!]);
      } on Object {
        items = null;
      }
      _finish(order, items);
    }());
  }

  void _finish(List<int> order, List<CloudBatchItem>? items) {
    for (final (n, index) in order.indexed) {
      _waiting.remove(index)?.complete(items != null && n < items.length ? items[n] : null);
    }
  }
}
