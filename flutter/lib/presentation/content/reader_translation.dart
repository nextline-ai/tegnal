import '../../core/chat/cloud_translation.dart';

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:cupertino_ui/cupertino_ui.dart';

import '../../core/content/comic_text_models.dart';
import '../../core/content/content_errors.dart';
import '../../core/content/gallery_content.dart';
import '../../core/support/l10n.dart';
import '../../core/support/preferences.dart';
import 'image_translation.dart';
import 'page_image_store.dart';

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
  ReaderTranslationSession(this.preferences, {ReaderTranslationCache? cache, CloudTranslator? cloud})
    : _cache = cache ?? ReaderTranslationCache.shared,
      _cloud = cloud ?? (AITranslationModel.cloud ? CloudTranslator.shared : null);
  final ReaderTranslationCache _cache;

  /// AI translation goes through the chat server's Claude translation (cloud-translation.md); the on-device model only
  /// stands in when that cannot translate a page.
  final CloudTranslator? _cloud;

  /// The server said something that holds for the rest of this work (pages used up, the month's limit, a work it keeps
  /// away from the model): the on-device path translates the following pages. After pages used up or the month's
  /// limit the server is still asked, once the page is read and translated on the device, for shared translations
  /// (free); after a blocked work or translation turned off it is not asked again.
  CloudTranslationFailure? _cloudDown;

  /// Pages read ahead of the screen with Claude translation (the on-device model reads one spread ahead).
  static const cloudPagesAhead = 3;

  /// Turned on by itself because others already translated this work: only shared translations are shown (free), and a
  /// page no one translated stays as it is until the reader asks for the rest ([translateRest]).
  bool _sharedOnly = false;
  bool get sharedOnly => _sharedOnly;

  /// Pages that had no shared translation while [sharedOnly] (by index while translating, then by image key).
  final _missedIndexes = <int>{};
  final _missed = <String>{};

  /// Each page's shared translation id (by index while translating, then by image key): the reader reports a page by it.
  final _idsByIndex = <int, String>{};
  final _reportIds = <String, String>{};
  final _reported = <String>{};
  String? reportId(String hash) => _reportIds[hash];
  bool isReported(String hash) => _reported.contains(hash);

  /// Whether a page already has a translation on it: it is not translated again, only reported.
  bool hasTranslation(String hash) => _on && (_pages[hash]?.isNotEmpty ?? false);

  /// The reader asked for the rest of a work that showed only shared translations: pages no one translated are read
  /// again and go to the model (counted as usual).
  void translateRest() {
    if (!_sharedOnly) return;
    _sharedOnly = false;
    _clearMissed();
    notifyListeners();
  }

  void _clearMissed() {
    for (final key in _missed) {
      _completed.remove(key);
      _pages.remove(key);
    }
    _missed.clear();
    _missedIndexes.clear();
  }

  /// Reports the page's shared translation once; true when the server took it.
  Future<bool> report(String hash, CloudTranslationReport kind) async {
    final id = _reportIds[hash];
    final cloud = _cloud;
    if (id == null || cloud == null || _reported.contains(hash)) return false;
    try {
      await cloud.report(id, kind);
      _reported.add(hash);
      notifyListeners();
      return true;
    } on Object {
      return false;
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
  bool isWorking(String hash) => _on && _working.contains(hash);

  /// Whether pages are still being translated.
  bool get isWorkingAny => _running;

  /// `sharedOnly`: turned on by itself for a work others translated (only their translations are shown).
  void toggle({bool ai = true, bool sharedOnly = false}) {
    if (_on) {
      stop();
      return;
    }
    _on = true;
    message = null;
    if (_sharedOnly != sharedOnly) _clearMissed();
    _sharedOnly = sharedOnly;
    // Loading the model takes seconds; start while the first page is read.
    if (ai) unawaited(AITranslationModel.check(prepare: true));
    final target = TranslationLanguage.resolved(TranslationLanguage.preference(preferences));
    final keepsEffects = TranslationStyle.keepsEffects(preferences);
    if (_target != target || _keepsEffects != keepsEffects || _ai != ai) _clearResults();
    _target = target;
    _keepsEffects = keepsEffects;
    _ai = ai;
    notifyListeners();
  }

  void stop() {
    _on = false;
    _requestedRetry = null;
    _queue = [];
    _working.clear();
    _inFlight = null;
    _generation++;
    notifyListeners();
  }

  @override
  void dispose() {
    _on = false;
    _generation++;
    super.dispose();
  }

  void _clearResults() {
    _missed.clear();
    _missedIndexes.clear();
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
    final aheadPages = _ai && _cloud != null ? math.max(cloudPagesAhead, spread) : spread;
    final first = forward ? edge + count : edge - 1;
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
    if (retryCurrent && jobs.isNotEmpty) {
      final page = jobs.first;
      _requestedRetry = page.key;
      _retryArea = retryArea;
      _generation++;
      _working.clear();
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
      final manual = _requestedRetry == job.key;
      final area = manual ? _retryArea : null;
      if (manual) {
        _requestedRetry = null;
        _retryArea = null;
      }
      _working.add(job.key);
      _inFlight = job;
      notifyListeners();
      try {
        final regions = await _translate(job, generation, area);
        if (generation == _generation) {
          _completed.add(job.key);
          if (_idsByIndex[job.index] case final id?) _reportIds[job.key] = id;
          final missed = _missedIndexes.contains(job.index);
          if (missed) _missed.add(job.key);
          _storeRegions(job.key, regions, area);
          // A page no one translated (shared only) is read again when the reader asks for the rest.
          if (area == null && !missed) _cache.store(regions, _cacheKey(job.key));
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
      }
      if (generation == _generation) {
        _working.remove(job.key);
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
  Future<List<TranslatedRegion>> _translate(ReaderTranslationJob job, int generation, Rect? area) async {
    final target = _target, language = _language, rtl = _rtl;
    final bytes = await job.load();
    final index = job.index;
    bool current() => generation == _generation && _on;
    if (!current()) return [];
    // AI translation of a Japanese work reads it with the comic text models only (the reader asks to download them first).
    if (_ai && ComicTextPreferences.neededForAI(language, target) && ComicTextModelStore.shared?.installed == null) {
      throw TranslationError(
        L10n.text('AI translation of Japanese works needs the comic text models. Download them in Translation settings.'),
        code: 'comicTextMissing',
      );
    }
    final input = area == null ? bytes : await ImageTranslation.crop(bytes, area);
    if (!current()) return [];
    final down = _cloudDown;
    final cloud = _ai && down != CloudTranslationFailure.blocked && down != CloudTranslationFailure.off ? _cloud : null;
    Future<List<TranslatedRegion>> read({required bool machine}) async {
      final quick = await ImageTranslation.translate(input, target, language: language, improved: true, rtl: rtl, keepEffects: _keepsEffects, machine: machine);
      // Sound effects are left as drawn and kept from the model, which mistakes their misread
      // letters for words.
      // Readings close enough to touch are one balloon, so their labels never overlap.
      return [
        for (final region in TranslatedRegion.mergingNearby(quick))
          if (!region.leaveEffectOriginal && !(_keepsEffects && TranslatedRegion.isShortLettering(region.source ?? region.text))) region,
      ];
    }

    var regions = await read(machine: cloud == null || (down != null && !_sharedOnly));
    if (cloud != null && _sharedOnly && regions.isNotEmpty && current()) {
      // Only shared translations (turned on by itself): a page no one translated stays as drawn, free.
      try {
        final lines = await _cloudLines(cloud, regions, index, target, cacheOnly: true);
        if (!current()) return [];
        _missedIndexes.remove(index);
        return _visible([for (final (position, region) in regions.indexed) region.withText(lines[position])]);
      } on CloudTranslationError {
        _missedIndexes.add(index);
        return [];
      }
    } else if (cloud != null && down != null && regions.isNotEmpty && current()) {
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
        // The server cannot translate this page: the on-device translation does, and says why once.
        if (error.lasts) {
          _cloudDown = error.kind;
          message ??= error.message;
        }
        if (!current()) return [];
        regions = await read(machine: true);
      }
    }
    if (regions.isNotEmpty && generation == _generation && _on) {
      if (_ai && AITranslationModel.status == AITranslationModel.available) {
        final lines = await _refine(regions, index, target, current);
        if (lines != null) regions = [for (final (position, region) in regions.indexed) region.withText(lines[position])];
      }
    }
    return _visible(regions);
  }

  List<TranslatedRegion> _visible(List<TranslatedRegion> regions) =>
      regions.where((region) => !region.leaveEffectOriginal && region.text.trim().isNotEmpty && region.text != region.source).toList();

  /// One page through the chat server, with the two pages before it as context.
  Future<List<String>> _cloudLines(CloudTranslator cloud, List<TranslatedRegion> regions, int index, String target, {bool cacheOnly = false}) async {
    final sources = [for (final region in regions) region.source ?? region.text];
    final (:lines, :id) = await cloud.translated(
      CloudTranslationRequest(
        lines: sources,
        target: target,
        source: _language,
        work: _continues ? _workId : null,
        page: _continues ? index : null,
        tags: _tags,
        context: _continues ? [...?_history[index - 2], ...?_history[index - 1]] : const [],
        effects: !_keepsEffects,
        cacheOnly: cacheOnly,
      ),
    );
    if (id != null) {
      _idsByIndex[index] = id;
    } else {
      _idsByIndex.remove(index);
    }
    if (lines.length != sources.length) throw const CloudTranslationError(CloudTranslationFailure.server);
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
