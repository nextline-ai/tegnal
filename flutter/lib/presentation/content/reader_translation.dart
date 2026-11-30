import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:cupertino_ui/cupertino_ui.dart';

import '../../core/content/content_errors.dart';
import '../../core/content/gallery_content.dart';
import '../../core/support/l10n.dart';
import '../../core/support/preferences.dart';
import 'image_translation.dart';
import 'page_image_store.dart';

/// One image to translate: where it sits in the reading order, the key its balloons are kept
/// under, and how its bytes are read (`ReaderTranslationJob`).
typedef ReaderTranslationJob = ({int index, String key, Future<Uint8List> Function() load});

/// `ReaderTranslationSession`: translation mode. Once on, every page shows its translation over
/// the original as it comes into view and the next spread is prepared ahead.
class ReaderTranslationSession extends ChangeNotifier {
  ReaderTranslationSession(this.preferences);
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

  /// The last failure worth telling the reader about.
  String? message;

  /// How balloons look, as this mode's viewer settings say.
  TranslationStyle get style => TranslationStyle.stored(preferences);

  bool get isOn => _on;

  List<TranslatedRegion>? balloons(String hash) => _on ? _pages[hash] : null;
  bool isWorking(String hash) => _on && _working.contains(hash);

  /// Whether pages are still being translated.
  bool get isWorkingAny => _running;

  void toggle() {
    if (_on) {
      stop();
      return;
    }
    _on = true;
    message = null;
    // Loading the model takes seconds; start while the first page is read.
    unawaited(AITranslationModel.check(prepare: true));
    final target = TranslationLanguage.resolved(TranslationLanguage.preference(preferences));
    if (_target != target) _clearResults();
    _target = target;
    notifyListeners();
  }

  void stop() {
    _on = false;
    _requestedRetry = null;
    _queue = [];
    _working.clear();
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
    _pages.clear();
    _completed.clear();
    _terms.clear();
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
    final edge = !continuous && direction < 0 ? visible.reduce(math.min) : visible.reduce(math.max);
    final adjacent = edge + (continuous || direction > 0 ? count : -count);
    final indexes = [
      for (final start in visible)
        for (var position = start; position < math.min(total, start + count); position++) position,
      if (adjacent >= 0 && adjacent < total)
        for (var position = adjacent; position < math.min(total, adjacent + (continuous ? 1 : count)); position++) position,
    ];
    followJobs(
      [
        for (final position in indexes)
          (index: position, key: gallery.pages[position].hash, load: () => images.data(gallery.pages[position], galleryID: gallery.id)),
      ],
      language: gallery.language,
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
    bool rtl = false,
    bool retryCurrent = false,
    int visibleCount = 1,
    bool prioritizeVisible = false,
    Rect? retryArea,
  }) {
    if (!_on) return;
    if (prioritizeVisible && _working.isNotEmpty) {
      final visible = jobs.take(visibleCount).map((job) => job.key).toSet();
      final obsolete = !jobs.any((job) => _working.contains(job.key));
      final visibleIsWaiting = !_working.any(visible.contains) && visible.any((key) => !_completed.contains(key));
      if (obsolete || visibleIsWaiting) {
        _generation++;
        _working.clear();
      }
    }
    if (retryCurrent && jobs.isNotEmpty) {
      final page = jobs.first;
      _requestedRetry = page.key;
      _retryArea = retryArea;
      _generation++;
      _working.clear();
      _completed.remove(page.key);
      if (retryArea == null) _pages.remove(page.key);
      _terms.remove(page.index);
      message = null;
    }
    _continues = continues;
    _language = language;
    _rtl = rtl;
    _queue = [
      for (final job in jobs)
        if (!_completed.contains(job.key)) job,
    ];
    if (!_running) _run();
    if (retryCurrent) notifyListeners();
  }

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
      notifyListeners();
      try {
        final regions = await _translate(job, generation, area);
        if (generation == _generation) {
          _completed.add(job.key);
          _storeRegions(job.key, regions, area);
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
    final input = area == null ? bytes : await ImageTranslation.crop(bytes, area);
    if (!current()) return [];
    final quick = await ImageTranslation.translate(input, target, language: language, improved: true, rtl: rtl);
    var regions = quick;
    if (quick.isNotEmpty && generation == _generation && _on) {
      if (AITranslationModel.status == AITranslationModel.available) {
        final lines = await _refine(quick, index, target, current);
        if (lines != null) regions = [for (final (position, region) in quick.indexed) region.withText(lines[position])];
      }
    }
    return _visible(regions);
  }

  List<TranslatedRegion> _visible(List<TranslatedRegion> regions) =>
      regions.where((region) => !region.leaveEffectOriginal && region.text.trim().isNotEmpty && region.text != region.source).toList();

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
          for (final option in ReaderTranslationMode.values)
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
