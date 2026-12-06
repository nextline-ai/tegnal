import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/chat/cloud_translation.dart';
import '../../core/content/comic_text_models.dart';
import '../../core/support/l10n.dart';
import '../../core/support/preferences.dart';
import '../design/grouped_form.dart';
import '../design/tegnal_theme.dart';
import '../settings/settings_page.dart';
import 'feed_title_translation.dart';
import 'reader_translation_skeleton.dart';

/// The page with the original lettering painted out (`ReaderTranslationPatch`): a PNG over
/// [area], a fraction of the image, transparent outside the lettering.
class TranslationPatch {
  const TranslationPatch({required this.area, required this.png});
  final Rect area;
  final Uint8List png;
}

/// One piece of translated text and where it sits, as fractions of the image.
class TranslatedRegion {
  const TranslatedRegion({
    required this.text,
    required this.left,
    required this.top,
    required this.width,
    required this.height,
    this.vertical = false,
    this.lines = 1,
    this.source,
    this.placement,
    this.erase,
    this.background,
    this.leaveEffectOriginal = false,
    this.ink,
    this.patches = const [],
    this.outlined = false,
    this.characterHeight,
  });
  final String text;
  final Rect? placement;
  final Rect? erase;
  final Color? background;
  final bool leaveEffectOriginal;

  /// The original lettering's colour, used for the translation when it reads well on the paper.
  final Color? ink;

  /// The original lettering painted out (comic text models): the translation is set straight on
  /// the page, without a backing box.
  final List<TranslationPatch> patches;

  /// Lettering on the art rather than in a balloon: the translation is outlined in the paper
  /// colour so it reads on the drawing.
  final bool outlined;

  /// The original characters' height as a fraction of the image's height: the translation is set
  /// no larger than it.
  final double? characterHeight;

  /// Set from the comic text models' mask, over its painted-out lettering.
  bool get typeset => patches.isNotEmpty;

  /// The text and backing colours for [style] (`ReaderTranslationPlacement.colors`): the page's
  /// own paper, and its ink when that stands out from the paper (red lettering, white on black),
  /// otherwise black or white.
  ({Color fill, Color text}) colors(TranslationStyle style) {
    final paper = background;
    if (paper == null) return (fill: style.fill, text: style.text);
    double luminance(Color color) => color.r * 0.213 + color.g * 0.715 + color.b * 0.072;
    final fill = paper.withValues(alpha: style.opacity);
    final ink = this.ink;
    if (ink != null && (luminance(ink) - luminance(paper)).abs() >= 0.4) return (fill: fill, text: ink);
    return (fill: fill, text: luminance(paper) >= 0.53 ? const Color(0xFF000000) : const Color(0xFFFFFFFF));
  }

  /// The same balloon with another translation in it.
  TranslatedRegion withText(String text) => TranslatedRegion(
    text: text,
    left: left,
    top: top,
    width: width,
    height: height,
    vertical: vertical,
    lines: lines,
    source: source,
    placement: placement,
    erase: erase,
    background: background,
    leaveEffectOriginal: leaveEffectOriginal,
    ink: ink,
    patches: patches,
    outlined: outlined,
    characterHeight: characterHeight,
  );

  /// Lettering of one to three letters (`ImprovedReaderOCR.isShortLettering`).
  static bool isShortLettering(String text) {
    final letters = RegExp(r'\p{L}', unicode: true).allMatches(text).length;
    return letters >= 1 && letters <= 3;
  }

  /// Readings close enough to touch are one balloon (`ImprovedReaderOCR.mergingNearby`): their
  /// text is translated as one line and drawn under one label, so two labels never overlap. The
  /// regions are in reading order.
  static List<TranslatedRegion> mergingNearby(List<TranslatedRegion> regions) {
    Rect box(TranslatedRegion region) => region.placement ?? Rect.fromLTWH(region.left, region.top, region.width, region.height);
    bool touches(TranslatedRegion first, TranslatedRegion second) {
      final a = box(first), b = box(second);
      if (first.typeset && second.typeset) {
        // The comic text models read each block of lettering whole and set its label inside its own
        // balloon: two labels are one balloon only when they share much of their area. Two balloons
        // that touch, or are drawn into one shape, keep a label each where their lettering was.
        if (!a.overlaps(b)) return false;
        final shared = a.intersect(b);
        return shared.width * shared.height >= 0.3 * math.min(a.width * a.height, b.width * b.height);
      }
      // A gap of about a third of the smaller box's short side, never more than 2% of the page.
      final gap = math.min(0.02, 0.35 * math.min(a.shortestSide, b.shortestSide));
      return a.inflate(gap).overlaps(b);
    }

    final groups = <List<TranslatedRegion>>[];
    for (final region in regions) {
      final joined = [
        for (final (index, group) in groups.indexed)
          if (group.any((member) => touches(member, region))) index,
      ];
      if (joined.isEmpty) {
        groups.add([region]);
        continue;
      }
      for (final index in joined.skip(1).toList().reversed) {
        groups[joined.first].addAll(groups.removeAt(index));
      }
      groups[joined.first].add(region);
    }
    final cjk = RegExp(r'[\u3040-\u30FF\u4E00-\u9FFF]');
    final hangul = RegExp(r'[\uAC00-\uD7A3]');
    return [
      for (final members in groups)
        if (members.length == 1)
          members.single
        else
          () {
            final sources = [for (final member in members) member.source ?? member.text];
            final separator = sources.every((text) => cjk.hasMatch(text) && !hangul.hasMatch(text)) ? '' : ' ';
            final bounds = members.map((member) => Rect.fromLTWH(member.left, member.top, member.width, member.height)).reduce((a, b) => a.expandToInclude(b));
            final erases = [for (final member in members) ?member.erase];
            return TranslatedRegion(
              // Each side joined the way its own script writes: Japanese and Chinese without spaces.
              text: members.map((member) => member.text).join(members.every((m) => cjk.hasMatch(m.text) && !hangul.hasMatch(m.text)) ? '' : ' '),
              source: sources.join(separator),
              left: bounds.left,
              top: bounds.top,
              width: bounds.width,
              height: bounds.height,
              vertical: members.any((member) => member.vertical),
              lines: members.fold(0, (sum, member) => sum + member.lines),
              placement: members.map(box).reduce((a, b) => a.expandToInclude(b)),
              erase: erases.isEmpty ? null : erases.reduce((a, b) => a.expandToInclude(b)),
              background: members.map((member) => member.background).nonNulls.firstOrNull,
              leaveEffectOriginal: members.every((member) => member.leaveEffectOriginal),
              ink: members.map((member) => member.ink).nonNulls.firstOrNull,
              patches: [for (final member in members) ...member.patches],
              outlined: members.every((member) => member.outlined),
              characterHeight: members.map((member) => member.characterHeight).nonNulls.fold<double?>(null, (a, b) => a == null ? b : math.max(a, b)),
            );
          }(),
    ];
  }

  static List<TranslatedRegion> replacing(List<TranslatedRegion> previous, List<TranslatedRegion> regions, Rect area) {
    final cropped = [
      for (final r in regions)
        if (!(r.left < .01 && area.left > .001 ||
            r.top < .01 && area.top > .001 ||
            r.left + r.width > .99 && area.right < .999 ||
            r.top + r.height > .99 && area.bottom < .999))
          r.inArea(area),
    ];
    return [
      for (final r in previous)
        if (!area.contains(Offset(r.left + r.width / 2, r.top + r.height / 2)) &&
            !cropped.any((c) => Rect.fromLTWH(c.left, c.top, c.width, c.height).overlaps(Rect.fromLTWH(r.left, r.top, r.width, r.height))))
          r,
      ...cropped,
    ];
  }

  TranslatedRegion inArea(Rect area) {
    Rect project(Rect box) =>
        Rect.fromLTWH(area.left + box.left * area.width, area.top + box.top * area.height, box.width * area.width, box.height * area.height);
    final rect = project(Rect.fromLTWH(left, top, width, height));
    return TranslatedRegion(
      text: text,
      left: rect.left,
      top: rect.top,
      width: rect.width,
      height: rect.height,
      vertical: vertical,
      lines: lines,
      source: source,
      placement: placement == null ? null : project(placement!),
      erase: erase == null ? null : project(erase!),
      background: background,
      leaveEffectOriginal: leaveEffectOriginal,
      ink: ink,
      patches: [for (final patch in patches) TranslationPatch(area: project(patch.area), png: patch.png)],
      outlined: outlined,
      characterHeight: characterHeight == null ? null : characterHeight! * area.height,
    );
  }

  /// The original text, remembered so the next page can read on from it.
  final String? source;
  final double left, top, width, height;

  /// How many lines or columns the original ran over; the label's text matches one of them.
  final int lines;

  /// The original ran in vertical columns, so the label sizes its text by width.
  final bool vertical;
}

/// Captures the fitted original image in the viewer’s coordinates when Retry is pressed.
class TranslationViewport {
  final _viewport = GlobalKey();
  final _images = <String, GlobalKey>{};

  Rect? area(String imageKey) {
    final viewport = _viewport.currentContext?.findRenderObject() as RenderBox?;
    final image = _images[imageKey]?.currentContext?.findRenderObject() as RenderBox?;
    if (viewport == null || image == null || !viewport.hasSize || !image.hasSize) return null;
    final imageRect = Rect.fromPoints(image.localToGlobal(Offset.zero), image.localToGlobal(image.size.bottomRight(Offset.zero)));
    final visible = imageRect.intersect(viewport.localToGlobal(Offset.zero) & viewport.size);
    if (visible.isEmpty || imageRect.isEmpty) return null;
    final area = Rect.fromLTWH(
      (visible.left - imageRect.left) / imageRect.width,
      (visible.top - imageRect.top) / imageRect.height,
      visible.width / imageRect.width,
      visible.height / imageRect.height,
    );
    return area.width > 0.01 && area.height > 0.01 && (area.width < 0.995 || area.height < 0.995) ? area : null;
  }
}

class TranslationViewportScope extends InheritedWidget {
  TranslationViewportScope({super.key, required this.viewport, required Widget child})
    : super(
        child: SizedBox.expand(key: viewport._viewport, child: child),
      );
  final TranslationViewport viewport;

  @override
  bool updateShouldNotify(TranslationViewportScope oldWidget) => viewport != oldWidget.viewport;
}

class TranslationViewportProbe extends StatelessWidget {
  const TranslationViewportProbe({super.key, required this.imageKey, required this.child});
  final String? imageKey;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final viewport = context.dependOnInheritedWidgetOfExactType<TranslationViewportScope>()?.viewport;
    final id = imageKey;
    return viewport != null && id != null ? SizedBox.expand(key: viewport._images.putIfAbsent(id, GlobalKey.new), child: child) : child;
  }
}

/// On-device image translation (ML Kit): text recognition, language identification and
/// translation run on the phone. Translation models download from Google once per language pair.
abstract final class ImageTranslation {
  static const _channel = MethodChannel('work.nextline.tegnal/translation');
  static var _files = 0;

  /// Who hears each page's reading steps, by the id sent with its `translate` call (translation skeleton): the Kotlin
  /// side sends the detected blocks once, then each block's regions as soon as the block is read.
  static final _steps = <int, ValueChanged<TranslationStep>>{};
  static var _stepIds = 0;
  static var _listening = false;

  static void _listen() {
    if (_listening) return;
    _listening = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'translationStep' || call.arguments is! Map) return null;
      final message = call.arguments as Map<Object?, Object?>;
      final hears = _steps[message['id']];
      if (hears == null) return null;
      switch (message['kind']) {
        case 'blocks':
          hears(TranslationStep.blocks([for (final value in (message['blocks'] as List?) ?? const []) ?_placement(value)], light: message['light'] == true));
        case 'read':
          hears(TranslationStep.read([for (final item in (message['regions'] as List?) ?? const []) ?_region(item)]));
      }
      return null;
    });
  }

  /// Longest one page waits for the device, model downloads included.
  static const translateLimit = Duration(minutes: 3);

  static Future<Uint8List> crop(Uint8List bytes, Rect area) async {
    final codec = await ui.instantiateImageCodec(bytes);
    try {
      final frame = await codec.getNextFrame();
      final image = frame.image;
      try {
        final source = Rect.fromLTWH(area.left * image.width, area.top * image.height, area.width * image.width, area.height * image.height);
        final scale = math.min(1.0, 4096 / math.max(source.width, source.height));
        final width = math.max(1, (source.width * scale).round()), height = math.max(1, (source.height * scale).round());
        final recorder = ui.PictureRecorder();
        Canvas(recorder).drawImageRect(image, source, Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()), Paint());
        final picture = recorder.endRecording();
        try {
          final cropped = await picture.toImage(width, height);
          try {
            final data = await cropped.toByteData(format: ui.ImageByteFormat.png);
            if (data == null) throw StateError('Image crop could not be encoded');
            return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
          } finally {
            cropped.dispose();
          }
        } finally {
          picture.dispose();
        }
      } finally {
        image.dispose();
      }
    } finally {
      codec.dispose();
    }
  }

  /// Supported target languages with names in the app's language, sorted by name.
  static Future<List<(String, String)>> languages() async {
    try {
      final list = await _channel.invokeListMethod<Object?>('languages', {'display': L10n.language});
      final languages = [
        for (final item in list ?? const [])
          if (item is Map && item['code'] is String) (item['code'] as String, '${item['name'] ?? item['code']}'),
      ]..sort((a, b) => a.$2.toLowerCase().compareTo(b.$2.toLowerCase()));
      return languages;
    } on Object {
      return [];
    }
  }

  /// The quick translation: the page is read and translated on the device at once. [language] is
  /// the work's language tag when known, such as `japanese`: only its recognizer reads the page,
  /// and a work already in the target language is left as drawn.
  static Future<List<TranslatedRegion>> translate(
    Uint8List image,
    String target, {
    String? language,
    bool improved = false,
    bool rtl = false,
    bool keepEffects = true,
    bool machine = true,
    ValueChanged<TranslationStep>? onStep,
  }) async {
    final folder = Directory('${(await getApplicationCacheDirectory()).path}/translation');
    await folder.create(recursive: true);
    // Each request its own file, so two pages read at once never trade images.
    final file = File('${folder.path}/page-${DateTime.now().microsecondsSinceEpoch}-${_files++}');
    // Pages are read by the comic text models when they are downloaded: a Japanese work's with Manga OCR, other
    // languages' and images of no known language (image mode) block by block, long strips in tiles
    // (`ComicTextReader.recognizer` and `ComicTextDecoding.tiles` decide).
    final comicText = ComicTextModelStore.shared?.usable;
    await file.writeAsBytes(image, flush: true);
    final steps = onStep == null ? null : ++_stepIds;
    if (steps != null) {
      _listen();
      _steps[steps] = onStep!;
    }
    try {
      final result = await _channel
          .invokeMapMethod<Object?, Object?>('translate', {
            'path': file.path,
            'target': target,
            if (language != null && language.isNotEmpty) 'language': language,
            if (improved) 'improved': true,
            if (rtl) 'rtl': true,
            'keepEffects': keepEffects,
            // AI translation translates the lines through the chat server: ML Kit only reads them.
            if (!machine) 'machine': false,
            if (comicText != null) ...{'comicText': comicText.folder, 'comicTextVersion': comicText.version},
            'steps': ?steps,
          })
          // A model download or recognizer that never answers shows an error, not endless loading.
          .timeout(translateLimit, onTimeout: () => throw PlatformException(code: 'timeout'));
      return [for (final item in (result?['regions'] as List?) ?? const []) ?_region(item)];
    } on PlatformException catch (error) {
      throw TranslationError(code: error.code, switch (error.code) {
        'noText' => L10n.text('No text was found in this image.'),
        'alreadyTarget' => L10n.text('This image is already in the translation language.'),
        'download' => L10n.text('The translation model could not be downloaded. Check your connection and try again.'),
        'recognition' => L10n.text('This device does not support on-device text recognition.'),
        'unsupportedLanguage' => L10n.text('This translation language is not available.'),
        'timeout' => L10n.text('Translation took too long. Check your connection and try again.'),
        _ => L10n.text('Unable to translate this image.'),
      });
    } on MissingPluginException {
      throw TranslationError(L10n.text('This device does not support on-device text recognition.'));
    } finally {
      if (steps != null) _steps.remove(steps);
      if (await file.exists()) await file.delete();
    }
  }

  /// One region as the Kotlin side sends it, in the page's result or in a block's reading step.
  static TranslatedRegion? _region(Object? item) {
    if (item is! Map || item['text'] is! String) return null;
    return TranslatedRegion(
      text: item['text'] as String,
      left: (item['left'] as num).toDouble(),
      top: (item['top'] as num).toDouble(),
      width: (item['width'] as num).toDouble(),
      height: (item['height'] as num).toDouble(),
      vertical: item['vertical'] == true,
      lines: math.max(1, (item['lines'] as num?)?.toInt() ?? 1),
      source: item['source'] as String?,
      placement: _placement(item['placement']),
      erase: _placement(item['erase']),
      leaveEffectOriginal: item['leaveEffectOriginal'] == true,
      background: item['background'] is int ? Color((item['background'] as int) & 0xffffffff) : null,
      ink: item['ink'] is int ? Color((item['ink'] as int) & 0xffffffff) : null,
      patches: [
        if (item['patch'] is Uint8List && _placement(item['patchArea']) != null)
          TranslationPatch(area: _placement(item['patchArea'])!, png: item['patch'] as Uint8List),
      ],
      outlined: item['outlined'] == true,
      characterHeight: (item['characterHeight'] as num?)?.toDouble(),
    );
  }

  static Rect? _placement(Object? value) {
    if (value is! List || value.length != 4 || value.any((item) => item is! num)) return null;
    final bounds = value.cast<num>().map((item) => item.toDouble()).toList();
    return Rect.fromLTWH(bounds[0], bounds[1], bounds[2], bounds[3]);
  }

  static final _replyMetadata = RegExp(r'(?:[/|／｜]\s*)?\bTERM\s*[:：]|[/|／｜]\s*[0-9０-９]+(?:[)）：:]|[.．](?=\s|$))', caseSensitive: false);
  static final _nestedReplyId = RegExp(r'^[0-9０-９]+(?:[)）：:]|[.．]\s)');
  static const _replyErrors = {'[오류]', '[error]', '[エラー]', '[실패]'};

  /// A SKIP the model wrote beside a translation, such as "고마워요 [[SKIP]]". Brackets and other
  /// symbols are otherwise left as the model wrote them (user's rule, 2026-12-02): removing
  /// bracketed text deleted inner thoughts written in （…）.
  static final _skipToken = RegExp(r'[\[［(（*]*\s*\bSKIP\b\s*[\]］)）*]*');
  static final _skipWord = RegExp(r'''^[\s\[\]［］()（）*「」"'.。:：-]*SKIP[\s\[\]［］()（）*「」"'.。:：-]*$''', caseSensitive: false);

  /// The translation itself, or "" when the model skipped the line (`ReaderImprovedTranslation.cleaned`);
  /// null when the reply is not a translation at all.
  static String? cleanReply(String raw, {String source = ''}) {
    var text = raw.trim();
    final marker = _replyMetadata.firstMatch(text);
    if (marker != null) {
      text = text.substring(0, marker.start).trimRight();
      if (text.isEmpty) return null;
    }
    if (text.startsWith('**') && text.endsWith('**') && text.length >= 4) text = text.substring(2, text.length - 2).trim();
    if (_replyErrors.contains(text.toLowerCase()) || _nestedReplyId.hasMatch(text)) return null;
    if (_skipWord.hasMatch(text)) return '';
    return text.replaceAll(_skipToken, ' ').replaceAll(RegExp(r'\s{2,}'), ' ').trim();
  }

  static Future<({Map<int, String> balloons, List<(String, String)> terms})?> improve(
    List<String> lines,
    String target, {
    required List<(String, String)> terms,
  }) async {
    try {
      final result = await _channel.invokeMapMethod<Object?, Object?>('refine', {
        'lines': lines,
        'target': target,
        'terms': [
          for (final (source, translation) in terms) {'source': source, 'translation': translation},
        ],
      });
      if (result == null) return null;
      final balloons = <int, String>{};
      final seen = <int>{};
      final letters = RegExp(r'[^\p{L}]', unicode: true);
      final kana = RegExp(r'[぀-ヿ]');
      for (final item in result['balloons'] as List? ?? const []) {
        if (item is! Map || item['id'] is! int || item['text'] is! String) continue;
        final id = (item['id'] as int) - 1;
        if (id < 0 || id >= lines.length) continue;
        if (!seen.add(id)) {
          balloons.remove(id);
          continue;
        }
        final text = cleanReply(item['text'] as String, source: lines[id]);
        if (text == null) continue;
        if (text.isEmpty) {
          balloons[id] = '';
          continue;
        }
        final original = lines[id].replaceAll(letters, '');
        final translated = text.replaceAll(letters, '');
        if (original.isNotEmpty && (translated.isEmpty || translated == original)) continue;
        if (target.split('-').first == 'ko' && (kana.hasMatch(text) || RegExp(r'[一-龯]{2,}').allMatches(text).any((match) => lines[id].contains(match[0]!)))) {
          continue;
        }
        balloons[id] = text;
      }
      final verified = <(String, String)>[];
      for (final item in result['terms'] as List? ?? const []) {
        if (item is! Map || item['source'] is! String || item['translation'] is! String) continue;
        final source = item['source'] as String, text = item['translation'] as String;
        if (source.length < 2 || source.length > 40 || text.isEmpty || text.length > 40) continue;
        if (balloons.entries.any((pair) => lines[pair.key].contains(source) && pair.value.contains(text))) {
          verified.add((source, text));
        }
      }
      return (balloons: balloons, terms: verified);
    } on Object {
      return null;
    }
  }
}

/// `AITranslationModel`: whether this device has the on-device AI model AI translation needs.
/// Without it AI translation cannot be turned on, and Translate uses the standard translation.
abstract final class AITranslationModel {
  static const available = 'available', downloadable = 'downloadable', downloading = 'downloading', unavailable = 'unavailable';
  static const _channel = MethodChannel('work.nextline.tegnal/translation');

  /// The last answer; unavailable until the device has been asked.
  static String status = unavailable;

  /// Whether the device has answered at least once, so [status] is its answer, not the default.
  static bool checked = false;

  /// AI translation can run: through the chat server's Claude translation (`CloudTranslator`, everywhere but in tests),
  /// or with the on-device model installed or on its way.
  static bool get usable => cloud || status != unavailable;

  /// The app may use the chat server's translation at all (cloud-translation.md). Off in widget tests, which have no
  /// server.
  static bool server = !Platform.environment.containsKey('FLUTTER_TEST');

  /// AI translation goes through `CloudTranslator`: the chat server while Claude AI Translation is on (Settings →
  /// Language & Translation), or the reader's own API key when it is off. Neither, and the device translates.
  static bool get cloud => server && CloudTranslator.shared.isAvailable;

  /// Asks the device; [prepare] starts a download it offers and loads an installed model.
  static Future<String> check({bool prepare = false}) async {
    try {
      status = await _channel.invokeMethod<String>('aiStatus', {'prepare': prepare}) ?? unavailable;
    } on Object {
      status = unavailable;
    }
    checked = true;
    return status;
  }

  /// The status row's value in viewer settings, from [status] (`checked` false: still asking).
  static String label(String status, {bool checked = true}) {
    if (!checked) return 'Checking…';
    return switch (status) {
      available => 'Available',
      downloadable => 'Not Downloaded',
      downloading => 'Downloading',
      _ => 'Not Supported',
    };
  }

  /// What the Translation section's footer says about the model, or null when it is ready.
  static String? note(String status, {bool checked = true}) {
    if (!checked) return null;
    return switch (status) {
      available => null,
      downloadable => 'Gemini Nano downloads the first time you translate. Until it is ready, AI translation shows the standard translation.',
      downloading => 'The on-device AI model is downloading. Until it is ready, AI translation shows the standard translation.',
      _ => 'This device doesn’t support Gemini Nano, the on-device AI model that AI translation needs, or hasn’t received it yet. Translate uses the standard on-device translation, and the background settings apply to it.',
    };
  }
}

class TranslationError implements Exception {
  const TranslationError(this.message, {this.code});
  final String message;

  /// The platform's reason, such as `noText` or `alreadyTarget`.
  final String? code;

  /// A page without text to translate is not a failure in translation mode.
  bool get isQuiet => code == 'noText' || code == 'alreadyTarget';
  @override
  String toString() => message;
}

/// `ReaderTranslationLanguage`: the device language unless one is chosen; comics and image modes
/// keep separate choices.
abstract final class TranslationLanguage {
  static const key = 'reader.translationLanguage';
  static String preference(Preferences preferences) => preferences.string(key) ?? 'system';
  static String resolved(String value) {
    if (value != 'system') return value;
    final locale = WidgetsBinding.instance.platformDispatcher.locale;
    return locale.languageCode;
  }
}

/// `TranslationLanguageSettings`.
class TranslationLanguagePage extends StatefulWidget {
  const TranslationLanguagePage({super.key, required this.preferences, this.languageKey = TranslationLanguage.key});
  final Preferences preferences;

  /// Video mode keeps its own language under its own key.
  final String languageKey;

  @override
  State<TranslationLanguagePage> createState() => _TranslationLanguagePageState();
}

class _TranslationLanguagePageState extends State<TranslationLanguagePage> {
  List<(String, String)> _languages = [];

  @override
  void initState() {
    super.initState();
    ImageTranslation.languages().then((value) {
      if (mounted) setState(() => _languages = value);
    });
  }

  String get _selected => widget.preferences.string(widget.languageKey) ?? 'system';

  Widget _option(String value, String title, {Widget? help}) => FormRow(
    onTap: () => setState(() {
      widget.preferences.set(widget.languageKey, value);
      // Titles in lists follow the new language.
      FeedTitleTranslation.changed();
    }),
    child: Row(
      children: [
        Text(title, style: TegnalType.style(17, color: TegnalColors.label.resolveFrom(context))),
        ?help,
        const Spacer(),
        if (_selected == value) Icon(CupertinoIcons.checkmark_alt, size: 20, color: TegnalColors.tint.resolveFrom(context)),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final row = FormColors.listRow.resolveFrom(context);
    return SettingsPage(
      title: L10n.text('Translation Language'),
      children: [
        FormSection(
          rowColor: row,
          children: [
            _option(
              'system',
              L10n.text('System Language'),
              help: Padding(
                padding: const EdgeInsets.only(left: 4),
                child: FormHelpButton(
                  title: L10n.text('Translation Language'),
                  message: L10n.text('Uses your device’s language unless you choose another language below. Each mode remembers its own choice.'),
                ),
              ),
            ),
          ],
        ),
        if (_languages.isNotEmpty) ...[
          settingsSectionGap,
          FormSection(rowColor: row, header: Text(L10n.text('Choose a Language')), children: [for (final (code, name) in _languages) _option(code, name)]),
        ],
      ],
    );
  }
}

class ReaderTranslationRetry extends StatelessWidget {
  const ReaderTranslationRetry({super.key, required this.working, required this.retry});
  final bool working;
  final VoidCallback retry;

  @override
  Widget build(BuildContext context) {
    const white = Color(0xFFFFFFFF);
    return CupertinoButton(
      key: const ValueKey('reader.translation.retry'),
      padding: EdgeInsets.zero,
      onPressed: working ? null : retry,
      child: DecoratedBox(
        decoration: const ShapeDecoration(color: Color(0xBF000000), shape: StadiumBorder()),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (working) const CupertinoActivityIndicator(color: white, radius: 7) else const Icon(CupertinoIcons.arrow_clockwise, size: 14, color: white),
              const SizedBox(width: 6),
              Text(
                L10n.text('Retry Translation'),
                style: TegnalType.style(13, weight: FontWeight.w600, color: white),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// White labels over each balloon, three points larger than it, as the native labels are. Lay it
/// over the image's own rectangle so the labels zoom and pan with the page.
/// `ReaderTranslationStyle`: how translated balloons look, set in each mode's viewer settings:
/// the background behind the text and how see-through it is. The text takes whichever of black
/// or white reads on that background.
class TranslationStyle {
  const TranslationStyle({this.background = TranslationBackground.white, double opacity = 1}) : opacity = opacity < 0.3 ? 0.3 : (opacity > 1 ? 1 : opacity);

  static const backgroundKey = 'reader.translationBackground';
  static const opacityKey = 'reader.translationOpacity';

  /// Sound effects stay as drawn instead of being translated (on by default).
  static const effectsKey = 'reader.translationKeepsEffects';
  static bool keepsEffects(Preferences preferences) => preferences.boolean(effectsKey) ?? true;
  static const minimumOpacity = 0.3;

  factory TranslationStyle.stored(Preferences preferences) => TranslationStyle(
    background: TranslationBackground.values.where((value) => value.name == preferences.string(backgroundKey)).firstOrNull ?? TranslationBackground.white,
    opacity: (preferences.object(opacityKey) as num?)?.toDouble() ?? 1,
  );

  final TranslationBackground background;
  final double opacity;

  Color get fill => background.color.withValues(alpha: opacity);
  Color get text => background == TranslationBackground.black ? const Color(0xFFFFFFFF) : const Color(0xFF000000);

  @override
  bool operator ==(Object other) => other is TranslationStyle && other.background == background && other.opacity == opacity;
  @override
  int get hashCode => Object.hash(background, opacity);
}

enum TranslationBackground {
  white(Color(0xFFFFFFFF), 'White'),
  black(Color(0xFF1C1C1E), 'Black'),
  yellow(Color(0xFFFFEC99), 'Yellow');

  const TranslationBackground(this.color, this.title);
  final Color color;
  final String title;
}

class TranslatedRegionsLayer extends StatelessWidget {
  const TranslatedRegionsLayer({super.key, required this.regions, this.style = const TranslationStyle(), this.reveal});
  final List<TranslatedRegion> regions;
  final TranslationStyle style;

  /// The translation fading in over its skeleton, balloon by balloon (reader_translation_skeleton.dart); null shows it at once.
  final TranslationReveal? reveal;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        return Stack(
          children: [
            // The painted-out lettering first, so no label sits under another balloon's patch.
            for (final region in regions)
              for (final patch in region.patches) _patch(patch, size),
            for (final (index, region) in regions.indexed) _label(region, size, index),
          ],
        );
      },
    ),
  );

  Widget _patch(TranslationPatch patch, Size box) => Positioned(
    left: patch.area.left * box.width,
    top: patch.area.top * box.height,
    width: patch.area.width * box.width,
    height: patch.area.height * box.height,
    child: Opacity(
      opacity: style.opacity,
      child: Image.memory(patch.png, fit: BoxFit.fill, gaplessPlayback: true, filterQuality: FilterQuality.medium, excludeFromSemantics: true),
    ),
  );

  /// A translation set where the comic text models found the lettering: no backing box, the
  /// page's own colours, no larger than the original characters, outlined on the art.
  /// A label as it comes in: faded in with [reveal], as it is otherwise.
  Widget _revealed(int index, double height, Widget child) => reveal?.wrap(index, height, child) ?? child;

  Widget _typeset(TranslatedRegion region, Rect bounded, Size box, int index) {
    final colors = region.colors(style);
    final base = TegnalType.style(14, weight: FontWeight.w600, color: colors.text).copyWith(height: 1.1);
    final largest = region.characterHeight == null ? null : math.max(9.0, region.characterHeight! * box.height * 1.1);
    final label = TranslationLabelFit.place(region.text, bounded, page: box, style: base, largest: largest);
    final fontSize = label.fontSize;
    final center = label.frame.center;
    final width = label.size.width + 2, height = label.size.height + 2;
    Widget text(TextStyle style) => Text(
      label.text,
      textAlign: TextAlign.center,
      textScaler: TextScaler.noScaling,
      textWidthBasis: TextWidthBasis.longestLine,
      overflow: TextOverflow.visible,
      style: style,
    );
    final sized = base.copyWith(fontSize: fontSize);
    return Positioned(
      left: center.dx - width / 2,
      top: center.dy - height / 2,
      width: width,
      height: height,
      child: _revealed(
        index,
        height,
        Semantics(
          label: region.text,
          excludeSemantics: true,
          child: Stack(
            alignment: Alignment.center,
            clipBehavior: Clip.none,
            children: [
              // A balloon drawn around the wrapped lines in the paper's colour, so the translation stands apart from
              // what the label crosses (a balloon's outline, a second balloon, the art), as on iOS.
              Positioned.fill(child: CustomPaint(painter: _TranslationBubblePainter(label.text, sized, colors.fill))),
              if (region.outlined)
                text(
                  sized.copyWith(
                    color: null,
                    foreground: Paint()
                      ..style = PaintingStyle.stroke
                      ..strokeWidth = math.max(2.0, fontSize * 0.2)
                      ..strokeJoin = StrokeJoin.round
                      ..color = colors.fill.withValues(alpha: 1),
                  ),
                ),
              text(sized),
            ],
          ),
        ),
      ),
    );
  }

  Widget _label(TranslatedRegion region, Size box, int index) {
    final original = Rect.fromLTWH(region.left * box.width, region.top * box.height, region.width * box.width, region.height * box.height);
    final placement = region.placement;
    final frame = placement == null
        ? original.inflate(3)
        : Rect.fromLTWH(placement.left * box.width, placement.top * box.height, placement.width * box.width, placement.height * box.height);
    final bounded = frame.intersect(Offset.zero & box);
    if (bounded.width <= 0 || bounded.height <= 0) return const SizedBox.shrink();
    if (region.typeset) return _typeset(region, bounded, box, index);
    final (:fill, text: textColor) = region.colors(style);
    final base = TegnalType.style(14, weight: FontWeight.w500, color: textColor).copyWith(height: 1.1);
    final label = TranslationLabelFit.place(region.text, bounded, page: box, style: base, placed: placement != null);
    final fontSize = label.fontSize;
    final horizontalPadding = math.max(6.0, fontSize * 0.55);
    final verticalPadding = math.max(4.0, fontSize * 0.35);
    // The OCR box only constrains layout; the backing follows the wrapped text and its padding.
    final center = label.frame.center;
    final width = label.size.width + horizontalPadding * 2, height = label.size.height + verticalPadding * 2;
    return Positioned(
      left: center.dx - width / 2,
      top: center.dy - height / 2,
      width: width,
      height: height,
      child: _revealed(
        index,
        height,
        DecoratedBox(
          decoration: BoxDecoration(color: fill, borderRadius: BorderRadius.circular(math.min(10.0, verticalPadding + 2))),
          child: Center(
            // As wide as the measured lines, so the text wraps where it was measured.
            child: SizedBox(
              width: label.size.width + 0.5,
              child: Text(
                label.text,
                semanticsLabel: region.text,
                textAlign: TextAlign.center,
                textScaler: TextScaler.noScaling,
                textWidthBasis: TextWidthBasis.longestLine,
                overflow: TextOverflow.visible,
                style: base.copyWith(fontSize: fontSize),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// `ReaderTranslationLabel.fitted`: the largest text that fits a balloon's label area, found by
/// trying sizes, as iOS does, instead of one size shrunk as a picture. Text with spaces (Korean,
/// English…) breaks only between words, so a word is never split across lines; Japanese and
/// Chinese wrap anywhere.
abstract final class TranslationLabelFit {
  /// Below this, a label in a tall, narrow area is laid out across instead.
  static const readable = 9.0;

  /// The smallest size tried; text that needs less is shown at this size beyond its area.
  static const minimum = 6.0;

  /// The text as laid out (lines joined by newlines), its size, and the area it was fitted to.
  static ({double fontSize, String text, Size size, Rect frame}) place(
    String text,
    Rect frame, {
    required Size page,
    required TextStyle style,
    bool placed = true,
    double? largest,
  }) {
    // [largest] (the original characters' size) replaces the usual 25 point cap.
    final cap = largest ?? 25.0;
    final maximum = placed ? math.max(minimum, math.min(cap, frame.height * 0.77)) : 22.0;
    var best = fitted(text, frame.deflate(1).size, style: style, maximum: maximum);
    // A tall, narrow area (a vertical column) gets a wider one around its centre when the text
    // would otherwise be too small to read: translations read across, not down.
    if ((best == null || best.fontSize < readable) && frame.height > frame.width * 1.3) {
      final width = math.min(page.width, math.max(frame.width, math.min(frame.height * 0.8, page.width * 0.45)));
      final left = (frame.center.dx - width / 2).clamp(0.0, page.width - width);
      final wide = Rect.fromLTWH(left, frame.top, width, frame.height);
      final across = fitted(text, wide.deflate(1).size, style: style, maximum: math.min(cap, wide.height * 0.77));
      if (across != null && (best == null || across.fontSize > best.fontSize)) {
        return (fontSize: across.fontSize, text: across.text, size: across.size, frame: wide);
      }
    }
    if (best != null) return (fontSize: best.fontSize, text: best.text, size: best.size, frame: frame);
    // Nothing fits even at the smallest size: show it all at that size, a little over the art
    // around the balloon, rather than hiding most of it. The block is about three times as
    // wide as tall.
    final sized = style.copyWith(fontSize: minimum);
    final line = _painter(text, sized, double.infinity);
    final width = math.sqrt(line.width * line.height * 3).clamp(math.min(frame.width, page.width), math.max(frame.width, page.width * 0.6)).toDouble();
    line.dispose();
    final laidOut = _wrapped(text, sized, width) ?? text;
    final painter = _painter(laidOut, sized, width);
    final size = Size(painter.width, painter.height);
    painter.dispose();
    return (fontSize: minimum, text: laidOut, size: size, frame: frame);
  }

  static TextPainter _painter(String text, TextStyle style, double maxWidth) => TextPainter(
    text: TextSpan(text: text, style: style),
    textAlign: TextAlign.center,
    textDirection: TextDirection.ltr,
    textScaler: TextScaler.noScaling,
    textWidthBasis: TextWidthBasis.longestLine,
  )..layout(maxWidth: maxWidth);

  /// [text] broken into lines of whole words no wider than [width]; null when a word alone is
  /// wider. Text without spaces (Japanese, Chinese) is returned as it is, to wrap anywhere.
  static String? _wrapped(String text, TextStyle style, double width) {
    final words = text.trim().split(RegExp(r'\s+'));
    if (words.length < 2) {
      if (!RegExp(r'^[\p{Script=Hangul}\p{Script=Latin}\p{Script=Cyrillic}0-9]', unicode: true).hasMatch(text.trim())) return text;
    }
    double measure(String line) {
      final painter = _painter(line, style, double.infinity);
      final result = painter.width;
      painter.dispose();
      return result;
    }

    final lines = <String>[];
    var current = '';
    for (final word in words) {
      final combined = current.isEmpty ? word : '$current $word';
      if (measure(combined) <= width) {
        current = combined;
      } else {
        if (measure(word) > width) return null;
        lines.add(current);
        current = word;
      }
    }
    lines.add(current);
    return lines.where((line) => line.isNotEmpty).join('\n');
  }

  /// The largest size from [minimum] up to [maximum] at which [text] fits [frame], or null when even [minimum] does not.
  static ({double fontSize, String text, Size size})? fitted(String text, Size frame, {required TextStyle style, required double maximum}) {
    final width = math.max(1.0, frame.width);

    ({double fontSize, String text, Size size})? fit(double size) {
      final sized = style.copyWith(fontSize: size);
      final laidOut = _wrapped(text, sized, width);
      if (laidOut == null) return null;
      final painter = _painter(laidOut, sized, width);
      final measured = Size(painter.width, painter.height);
      painter.dispose();
      return measured.height <= frame.height && measured.width <= width + 0.5 ? (fontSize: size, text: laidOut, size: measured) : null;
    }

    var lower = minimum, upper = math.max(lower, maximum);
    var best = fit(upper);
    if (best != null) return best;
    best = fit(lower);
    if (best == null) return null;
    for (var i = 0; i < 8; i++) {
      final size = (lower + upper) / 2;
      final candidate = fit(size);
      if (candidate != null) {
        lower = size;
        best = candidate;
      } else {
        upper = size;
      }
    }
    return best;
  }
}

/// Rounded boxes around each line of a centred label, joined into one filled shape.
class _TranslationBubblePainter extends CustomPainter {
  _TranslationBubblePainter(this.text, this.style, this.color);
  final String text;
  final TextStyle style;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (text.isEmpty || color.a == 0) return;
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.noScaling,
      textWidthBasis: TextWidthBasis.longestLine,
    )..layout(maxWidth: size.width);
    final origin = Offset((size.width - painter.width) / 2, (size.height - painter.height) / 2);
    final fontSize = style.fontSize ?? 14;
    final padX = fontSize * 0.45, padY = fontSize * 0.35;
    Path? shape;
    for (final line in painter.computeLineMetrics()) {
      if (line.width <= 0) continue;
      final top = line.baseline - line.ascent;
      final box = Rect.fromLTRB(
        origin.dx + line.left - padX,
        origin.dy + top - padY,
        origin.dx + line.left + line.width + padX,
        origin.dy + line.baseline + line.descent + padY,
      );
      final radius = math.min(box.height / 2, fontSize * 0.7);
      final path = Path()..addRRect(RRect.fromRectAndRadius(box, Radius.circular(radius)));
      shape = shape == null ? path : Path.combine(PathOperation.union, shape, path);
    }
    painter.dispose();
    if (shape != null) canvas.drawPath(shape, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_TranslationBubblePainter old) => old.text != text || old.style != style || old.color != color;
}
