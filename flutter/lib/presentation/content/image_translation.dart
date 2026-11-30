import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/content/content_errors.dart';
import '../../core/support/l10n.dart';
import '../../core/support/preferences.dart';
import '../design/grouped_form.dart';
import '../design/tegnal_theme.dart';
import '../settings/settings_page.dart';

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
  });
  final String text;
  final Rect? placement;
  final Rect? erase;
  final Color? background;
  final bool leaveEffectOriginal;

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
    bool touches(Rect a, Rect b) {
      // A gap of about a third of the smaller box's short side, never more than 2% of the page.
      final gap = math.min(0.02, 0.35 * math.min(a.shortestSide, b.shortestSide));
      return a.inflate(gap).overlaps(b);
    }

    final groups = <List<TranslatedRegion>>[];
    for (final region in regions) {
      final joined = [for (final (index, group) in groups.indexed) if (group.any((member) => touches(box(member), box(region)))) index];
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
  }) async {
    final folder = Directory('${(await getApplicationCacheDirectory()).path}/translation');
    await folder.create(recursive: true);
    // Each request its own file, so two pages read at once never trade images.
    final file = File('${folder.path}/page-${DateTime.now().microsecondsSinceEpoch}-${_files++}');
    await file.writeAsBytes(image, flush: true);
    try {
      final result = await _channel.invokeMapMethod<Object?, Object?>('translate', {
        'path': file.path,
        'target': target,
        if (language != null && language.isNotEmpty) 'language': language,
        if (improved) 'improved': true,
        if (rtl) 'rtl': true,
        'keepEffects': keepEffects,
      });
      return [
        for (final item in (result?['regions'] as List?) ?? const [])
          if (item is Map && item['text'] is String)
            TranslatedRegion(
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
            ),
      ];
    } on PlatformException catch (error) {
      throw TranslationError(code: error.code, switch (error.code) {
        'noText' => L10n.text('No text was found in this image.'),
        'alreadyTarget' => L10n.text('This image is already in the translation language.'),
        'download' => L10n.text('The translation model could not be downloaded. Check your connection and try again.'),
        'recognition' => L10n.text('This device does not support on-device text recognition.'),
        'unsupportedLanguage' => L10n.text('This translation language is not available.'),
        _ => L10n.text('Unable to translate this image.'),
      });
    } on MissingPluginException {
      throw TranslationError(L10n.text('This device does not support on-device text recognition.'));
    } finally {
      if (await file.exists()) await file.delete();
    }
  }

  static Rect? _placement(Object? value) {
    if (value is! List || value.length != 4 || value.any((item) => item is! num)) return null;
    final bounds = value.cast<num>().map((item) => item.toDouble()).toList();
    return Rect.fromLTWH(bounds[0], bounds[1], bounds[2], bounds[3]);
  }

  static final _replyMetadata = RegExp(r'(?:[/|／｜]\s*)?\bTERM\s*[:：]|[/|／｜]\s*[0-9０-９]+(?:[)）：:]|[.．](?=\s|$))', caseSensitive: false);
  static final _nestedReplyId = RegExp(r'^[0-9０-９]+(?:[)）：:]|[.．]\s)');
  static const _replyErrors = {'[오류]', '[error]', '[エラー]', '[실패]'};

  /// Notes the model adds around a line instead of translating it: [[윙크]], [웃음], 【한숨】, *윙크*,
  /// (웃음). Each kind is removed unless the original line uses that bracket itself.
  static final _annotations = <(String, RegExp)>[
    ('[', RegExp(r'\[\s*\[[^\]]*\]\s*\]|\[[^\]]*\]')),
    ('［', RegExp(r'［\s*［[^］]*］\s*］|［[^］]*］')),
    ('【', RegExp(r'【[^】]*】')),
    ('〔', RegExp(r'〔[^〕]*〕')),
    ('<', RegExp(r'<[^>]*>')),
    ('*', RegExp(r'\*+[^*]+\*+')),
    ('(', RegExp(r'\([^)]*\)')),
    ('（', RegExp(r'（[^）]*）')),
  ];
  static final _skipWord = RegExp(r'''^[\s\[\]［］()（）*「」"'.。:：-]*SKIP[\s\[\]［］()（）*「」"'.。:：-]*$''', caseSensitive: false);
  static final _letter = RegExp(r'\p{L}', unicode: true);

  /// The translation itself, or "" when the model skipped the line or wrote only a note about it
  /// (`ReaderImprovedTranslation.cleaned`); null when the reply is not a translation at all.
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
    final hadLetters = _letter.hasMatch(text);
    for (final (open, pattern) in _annotations) {
      if (!source.contains(open)) text = text.replaceAll(pattern, ' ');
    }
    text = text.replaceAll(RegExp(r'\s{2,}'), ' ').trim();
    // Only a note was left, such as [[윙크]]: nothing to show over the art.
    if (hadLetters && !_letter.hasMatch(text)) return '';
    return text;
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

  /// The model is installed, or the device is getting it.
  static bool get usable => status != unavailable;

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
  const TranslationLanguagePage({super.key, required this.preferences});
  final Preferences preferences;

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

  String get _selected => TranslationLanguage.preference(widget.preferences);

  Widget _option(String value, String title, {Widget? help}) => FormRow(
    onTap: () => setState(() => widget.preferences.set(TranslationLanguage.key, value)),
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
                  message: L10n.text('Uses your device’s language unless you choose another language below. Comics and Image modes remember separate choices.'),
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

/// `ReaderTranslationView`: the page with its translated text laid over the original in white
/// labels that zoom and pan with it, and a retry button.
class ImageTranslationView extends StatefulWidget {
  const ImageTranslationView({super.key, required this.loadImage, required this.preferences, required this.failed});
  final Future<Uint8List> Function() loadImage;
  final Preferences preferences;
  final void Function(String message) failed;

  @override
  State<ImageTranslationView> createState() => _ImageTranslationViewState();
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

class _ImageTranslationViewState extends State<ImageTranslationView> {
  Uint8List? _image;
  Size? _size;
  List<TranslatedRegion> _regions = [];
  bool _analyzing = true;
  final _viewport = TranslationViewport();

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start({Rect? area}) async {
    try {
      final image = _image ?? await widget.loadImage();
      final buffer = await ui.ImmutableBuffer.fromUint8List(image);
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      final size = Size(descriptor.width.toDouble(), descriptor.height.toDouble());
      descriptor.dispose();
      buffer.dispose();
      if (!mounted) return;
      setState(() {
        _image = image;
        _size = size;
      });
      final target = TranslationLanguage.resolved(TranslationLanguage.preference(widget.preferences));
      final regions = await ImageTranslation.translate(area == null ? image : await ImageTranslation.crop(image, area), target);
      if (!mounted) return;
      setState(() {
        _regions = area == null ? regions : TranslatedRegion.replacing(_regions, regions, area);
        _analyzing = false;
      });
    } on TranslationError catch (error) {
      if (mounted) widget.failed(error.message);
    } on Object catch (error) {
      if (mounted) widget.failed(ContentError.message(error));
    }
  }

  @override
  Widget build(BuildContext context) {
    final image = _image, size = _size;
    final padding = MediaQuery.paddingOf(context);
    return ColoredBox(
      color: const Color(0xFF000000),
      child: Stack(
        children: [
          if (image != null && size != null)
            Positioned.fill(
              child: TranslationViewportScope(
                viewport: _viewport,
                child: InteractiveViewer(
                  maxScale: 5,
                  child: Center(
                    child: AspectRatio(
                      aspectRatio: size.width / size.height,
                      child: LayoutBuilder(
                        builder: (context, box) => Stack(
                          children: [
                            Positioned.fill(
                              child: TranslationViewportProbe(
                                imageKey: 'standard',
                                child: Image.memory(image, fit: BoxFit.fill, gaplessPlayback: true),
                              ),
                            ),
                            Positioned.fill(
                              child: TranslatedRegionsLayer(regions: _regions, style: TranslationStyle.stored(widget.preferences)),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          Positioned(
            top: padding.top + 8,
            left: 0,
            right: 0,
            child: Center(
              child: ReaderTranslationRetry(
                working: _analyzing,
                retry: () {
                  setState(() => _analyzing = true);
                  _start(area: _viewport.area('standard'));
                },
              ),
            ),
          ),
        ],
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
  const TranslatedRegionsLayer({super.key, required this.regions, this.style = const TranslationStyle()});
  final List<TranslatedRegion> regions;
  final TranslationStyle style;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        return Stack(children: [for (final region in regions) _label(region, size)]);
      },
    ),
  );

  Widget _label(TranslatedRegion region, Size box) {
    final original = Rect.fromLTWH(region.left * box.width, region.top * box.height, region.width * box.width, region.height * box.height);
    final placement = region.placement;
    final frame = placement == null
        ? original.inflate(3)
        : Rect.fromLTWH(placement.left * box.width, placement.top * box.height, placement.width * box.width, placement.height * box.height);
    final bounded = frame.intersect(Offset.zero & box);
    if (bounded.width <= 0 || bounded.height <= 0) return const SizedBox.shrink();
    final basis = (region.vertical ? bounded.width * 0.6 : bounded.height * 0.78) / region.lines;
    final fontSize = placement != null ? math.max(3.0, math.min(25.0, bounded.height * 0.77)) : math.max(8.0, math.min(22.0, basis));
    final background = region.background;
    final fill = background?.withValues(alpha: style.opacity) ?? style.fill;
    final textColor = background == null
        ? style.text
        : background.computeLuminance() > 0.25
        ? const Color(0xFF000000)
        : const Color(0xFFFFFFFF);
    final text = placement != null && RegExp(r'[가-힣]').hasMatch(region.text)
        ? region.text.replaceAllMapped(RegExp(r'[^\s]+'), (word) => word[0]!.runes.map(String.fromCharCode).join('\u2060'))
        : region.text;
    final textStyle = TegnalType.style(fontSize, weight: FontWeight.w500, color: textColor).copyWith(height: 1.1);
    final horizontalPadding = math.max(6.0, fontSize * 0.55);
    final verticalPadding = math.max(4.0, fontSize * 0.35);
    return Positioned.fromRect(
      rect: Rect.fromLTRB(bounded.left - horizontalPadding, bounded.top - verticalPadding, bounded.right + horizontalPadding, bounded.bottom + verticalPadding),
      child: Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: bounded.width + horizontalPadding * 2),
            child: DecoratedBox(
              decoration: BoxDecoration(color: fill, borderRadius: BorderRadius.circular(math.min(10.0, verticalPadding + 2))),
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: horizontalPadding, vertical: verticalPadding),
                child: Text(text, semanticsLabel: region.text, textAlign: TextAlign.center, style: textStyle),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
