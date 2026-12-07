import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../core/content/manga_urls.dart' show ContentPreferences;
import '../../core/support/app_platform.dart';
import '../../core/support/preferences.dart';
import 'image_translation.dart' show TranslationLanguage;
import 'reader_models.dart';

/// `FeedTitleTranslation`: titles in the comics and video lists, translated on the device. Light
/// rather than exact: only cards on screen ask, their titles go in one batch a moment later,
/// finished translations are kept, and a language whose model is not downloaded is skipped instead
/// of downloading in the middle of a list (ML Kit Translate, `TitleTranslator.kt`).
abstract final class FeedTitleTranslation {
  static const comicsKey = 'feed.translatesTitles';
  static const videoKey = 'video.translatesTitles';

  static String key({required bool video}) => video ? videoKey : comicsKey;

  /// Each library keeps its own switch and language: comics with the comics reader's settings,
  /// video with video mode's own `video.*` settings, apart from image mode.
  static Preferences store({required bool video}) => video ? ContentPreferences.defaults : ReaderPreferences.defaults;
  static const videoLanguageKey = 'video.translationLanguage';
  static String languageKey({required bool video}) => video ? videoLanguageKey : TranslationLanguage.key;

  /// Video titles are translated unless turned off; comics titles only once turned on.
  static bool isOnByDefault({required bool video}) => video;

  /// Changes when a switch or a translation language changes, so cards on screen ask again.
  static final changes = ValueNotifier<int>(0);
  static void changed() => changes.value++;

  /// The language a library's titles are translated into, or null while its switch is off.
  static String? target({required bool video, Preferences? defaults}) {
    // ML Kit translates on the phone only: a computer's lists keep their titles as the website gives them.
    if (!AppPlatform.hasImageTranslation) return null;
    final store = defaults ?? FeedTitleTranslation.store(video: video);
    if ((store.boolean(key(video: video)) ?? isOnByDefault(video: video)) != true) return null;
    return TranslationLanguage.resolved(store.string(languageKey(video: video)) ?? 'system');
  }

  static FeedTitleTranslator translator = FeedTitleTranslator();

  static bool isOn({required bool video}) => store(video: video).boolean(key(video: video)) ?? isOnByDefault(video: video);

  /// The switch on a library's Language & Translation page. Turning it on downloads the languages
  /// most titles are in, so lists never wait for a download.
  static void setOn(bool on, {required bool video}) {
    store(video: video).set(key(video: video), on);
    changed();
    final language = target(video: video);
    if (on && language != null) {
      FeedTitleTranslator.prepare(language).then((ok) {
        if (ok) changed();
      });
    }
  }
}

/// Batches titles to the platform and keeps what came back.
class FeedTitleTranslator {
  FeedTitleTranslator({Future<List<String?>> Function(List<String> texts, String target)? platform}) : _platform = platform ?? _channelTranslate;

  static const _channel = MethodChannel('work.nextline.tegnal/titles');
  static const batchSize = 40;
  static const delay = Duration(milliseconds: 120);
  static const cacheLimit = 4000;

  final Future<List<String?>> Function(List<String> texts, String target) _platform;

  /// Translations by target and title, oldest first, so the oldest go when there are too many.
  final _cache = <String, String>{};
  final _waiting = <String, _Pending>{};
  Timer? _timer;
  bool _running = false;

  static String _key(String text, String target) => '$target\u0001$text';

  static Future<List<String?>> _channelTranslate(List<String> texts, String target) async {
    try {
      final result = await _channel.invokeListMethod<Object?>('translate', {'texts': texts, 'target': target});
      return [for (final item in result ?? const []) item is String ? item : null];
    } on Object {
      return [for (final _ in texts) null];
    }
  }

  /// Downloads the language models most titles need; true once they are in.
  static Future<bool> prepare(String target) async {
    try {
      return await _channel.invokeMethod<bool>('prepare', {'target': target}) ?? false;
    } on Object {
      return false;
    }
  }

  /// A translation already made, read without waiting.
  String? cached(String text, String target) => _cache[_key(text.trim(), target)];

  /// The title in [target], or null when it stays as it is.
  Future<String?> translate(String text, String target) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return Future.value();
    final key = _key(trimmed, target);
    final hit = _cache[key];
    if (hit != null) return Future.value(hit);
    final pending = _waiting.putIfAbsent(key, () => _Pending(trimmed, target));
    pending.waiters++;
    _schedule();
    return pending.completer.future;
  }

  /// A card that scrolled away before its batch started is dropped from it.
  void cancel(String text, String target) {
    final key = _key(text.trim(), target);
    final pending = _waiting[key];
    if (pending == null || pending.started) return;
    if (--pending.waiters <= 0) {
      _waiting.remove(key);
      pending.completer.complete(null);
    }
    // Nothing left to ask: no batch waits to start.
    if (_waiting.isEmpty) {
      _timer?.cancel();
      _timer = null;
    }
  }

  void _schedule() {
    if (_timer != null || _running || _waiting.isEmpty) return;
    _timer = Timer(delay, () {
      _timer = null;
      _next();
    });
  }

  Future<void> _next() async {
    if (_running) return;
    final first = _waiting.values.where((pending) => !pending.started).firstOrNull;
    if (first == null) return;
    final batch = _waiting.values.where((pending) => !pending.started && pending.target == first.target).take(batchSize).toList();
    for (final pending in batch) {
      pending.started = true;
    }
    _running = true;
    List<String?> results;
    try {
      results = await _platform([for (final pending in batch) pending.text], first.target);
    } on Object {
      results = const [];
    }
    for (final (index, pending) in batch.indexed) {
      final text = index < results.length ? results[index]?.trim() : null;
      final shown = text == null || text.isEmpty || text == pending.text ? null : text;
      if (shown != null) _remember(_key(pending.text, pending.target), shown);
      _waiting.remove(_key(pending.text, pending.target));
      pending.completer.complete(shown);
    }
    _running = false;
    _schedule();
  }

  void _remember(String key, String text) {
    _cache.remove(key);
    _cache[key] = text;
    while (_cache.length > cacheLimit) {
      _cache.remove(_cache.keys.first);
    }
  }

  @visibleForTesting
  int get waiting => _waiting.length;
}

class _Pending {
  _Pending(this.text, this.target);
  final String text;
  final String target;
  final completer = Completer<String?>();
  int waiters = 0;
  bool started = false;
}

/// Builds a card with its title translated once the translation is there, the original until then.
class FeedTitleBuilder extends StatefulWidget {
  const FeedTitleBuilder({super.key, required this.title, required this.video, required this.builder, this.enabled = true});
  final String title;
  final bool video;

  /// False where the card shows no title.
  final bool enabled;
  final Widget Function(BuildContext context, String title) builder;

  @override
  State<FeedTitleBuilder> createState() => _FeedTitleBuilderState();
}

class _FeedTitleBuilderState extends State<FeedTitleBuilder> {
  String? _target;
  String? _translated;
  String? _asked;

  FeedTitleTranslator get _translator => FeedTitleTranslation.translator;

  @override
  void initState() {
    super.initState();
    FeedTitleTranslation.changes.addListener(_refresh);
    _load();
  }

  @override
  void didUpdateWidget(FeedTitleBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.title != widget.title || oldWidget.enabled != widget.enabled || oldWidget.video != widget.video) _load();
  }

  @override
  void dispose() {
    FeedTitleTranslation.changes.removeListener(_refresh);
    _drop();
    super.dispose();
  }

  void _refresh() => setState(_load);

  void _drop() {
    final asked = _asked, target = _target;
    if (asked != null && target != null) _translator.cancel(asked, target);
    _asked = null;
  }

  void _load() {
    _drop();
    final target = widget.enabled ? FeedTitleTranslation.target(video: widget.video) : null;
    _target = target;
    _translated = target == null ? null : _translator.cached(widget.title, target);
    if (target == null || _translated != null) return;
    final title = widget.title;
    _asked = title;
    _translator.translate(title, target).then((text) {
      if (!mounted || _asked != title || _target != target) return;
      _asked = null;
      if (text != null) setState(() => _translated = text);
    });
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _translated ?? widget.title);
}
