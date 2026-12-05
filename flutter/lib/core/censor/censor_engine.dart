import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:ui' show Rect;

import 'censor_detector.dart';
import 'censor_models.dart';
import 'censor_renderer.dart';
import 'censor_settings.dart';

/// Checks Image Mode's originals with the installed models and covers what the recipe asks for (`CensorEngine`). One image is checked
/// at a time, which bounds memory on large originals; the last few results are kept for going back and forth.
class CensorEngine {
  CensorEngine._();
  static final shared = CensorEngine._();

  /// Originals are covered no larger than this on the longer side: enough for the viewer's zoom, quick to encode.
  static const workingLongSide = 2560;

  final _results = <String, Uint8List>{};

  /// Whether a window showed something, kept far longer than the pictures: the viewer's skip asks it for every neighbour.
  final _kept = <String, bool>{};
  final _flights = <String, Future<Uint8List>>{};
  Future<void> _queue = Future.value();

  /// Models were replaced or removed: their sessions and every result made with them go.
  static Future<void> forgetSessions() async {
    shared._results.clear();
    shared._kept.clear();
    await CensorDetector.forget();
  }

  /// The cache key: the installed models, the drawing settings and the image.
  static String key(String imageKey, CensorSettings settings, List<CensorModelListing> installed) {
    final models = installed.isEmpty ? 'none' : [for (final listing in installed) '${listing.id}-${listing.version}'].join('+');
    return '$models|${settings.signature}|$imageKey';
  }

  /// The image as Censor shows it: covered where parts were found, or the original bytes when nothing was. Throws when a
  /// model is missing or fails: then the viewer keeps the image strongly blurred.
  Future<Uint8List> censored(Uint8List original, {required String imageKey, required CensorSettings settings}) {
    final store = CensorModelStore.shared;
    final installed = store?.installed ?? const <CensorModelListing>[];
    final cacheKey = key(imageKey, settings, installed);
    final done = _results[cacheKey];
    if (done != null) return Future.value(done);
    final flight = _flights[cacheKey];
    if (flight != null) return flight;
    final made = _serial(() => _check(original, settings, store, installed)).then((checked) {
      final (bytes, kept) = checked;
      _results[cacheKey] = bytes;
      while (_results.length > 8) {
        _results.remove(_results.keys.first);
      }
      if (kept != null) {
        _kept[cacheKey] = kept;
        while (_kept.length > 2000) {
          _kept.remove(_kept.keys.first);
        }
      }
      return bytes;
    });
    _flights[cacheKey] = made;
    made.whenComplete(() => _flights.remove(cacheKey)).ignore();
    return made;
  }

  /// Whether the window showed something of an image already checked with these settings; null when not checked yet or
  /// when no layer keeps parts.
  bool? kept({required String imageKey, required CensorSettings settings}) {
    final installed = CensorModelStore.shared?.installed ?? const <CensorModelListing>[];
    return _kept[key(imageKey, settings, installed)];
  }

  /// With layers that keep parts (a window): whether any of them found its part, else the whole picture is covered; null
  /// without one.
  static bool? keptFound(List<(CensorLayer, List<CensorDetection>)> layers) {
    final keeping = [
      for (final entry in layers)
        if (entry.$1.mode == CensorMode.keep) entry,
    ];
    return keeping.isEmpty ? null : keeping.any((entry) => entry.$2.isNotEmpty);
  }

  /// Everything every installed model finds, nothing left out: for the Settings preview, which applies each layer's blocks
  /// itself as they change.
  Future<List<CensorDetection>> previewFinds(Uint8List image) => _serial(() async {
    final store = CensorModelStore.shared;
    if (store == null || store.installed.isEmpty) throw CensorError.modelMissing;
    return [for (final listing in store.installed) ...await CensorDetector.detect(listing, store.files.modelFile(listing).path, image)];
  });

  /// Each enabled layer with blocks, top first, with the finds of its own blocks.
  static List<(CensorLayer, List<CensorDetection>)> assign(List<CensorDetection> finds, List<CensorLayer> layers) => [
    for (final layer in layers)
      if (layer.enabled && layer.blocks.isNotEmpty)
        (
          layer,
          [
            for (final find in finds)
              if (layer.classNames.contains(find.className)) find,
          ],
        ),
  ];

  Future<T> _serial<T>(Future<T> Function() work) {
    final next = _queue.then((_) => work());
    _queue = next.then<void>((_) {}, onError: (_) {});
    return next;
  }

  Future<(Uint8List, bool?)> _check(Uint8List original, CensorSettings settings, CensorModelStore? store, List<CensorModelListing> installed) async {
    if (store == null || installed.isEmpty) throw CensorError.modelMissing;
    // Each model runs once, looking only for the classes some enabled layer uses; a model none of the blocks needs does not run.
    // A model that fails stops the whole check: a partial check could show a part the failed model would have found.
    final used = [
      for (final layer in settings.layers)
        if (layer.enabled && layer.blocks.isNotEmpty) layer,
    ];
    final needed = {for (final layer in used) ...layer.classNames};
    final finds = <CensorDetection>[];
    for (final listing in installed) {
      final classes = listing.classes.toSet();
      if (!classes.any(needed.contains)) continue;
      finds.addAll(await CensorDetector.detect(listing, store.files.modelFile(listing).path, original, excluding: classes.difference(needed)));
    }
    final layers = assign(finds, used);
    final kept = keptFound(layers);
    if (layers.every((entry) => entry.$2.isEmpty && entry.$1.mode == CensorMode.cover)) return (original, kept);
    final image = await _decode(original);
    try {
      final scale = image.scale;
      final scaled = [
        for (final (layer, finds) in layers)
          (
            layer,
            [
              for (final find in finds)
                CensorDetection(
                  className: find.className,
                  score: find.score,
                  box: Rect.fromLTRB(find.box.left * scale, find.box.top * scale, find.box.right * scale, find.box.bottom * scale),
                ),
            ],
          ),
      ];
      final covered = await CensorRenderer.compose(image.image, scaled);
      if (covered == null) return (original, kept);
      final data = await covered.toByteData(format: ui.ImageByteFormat.png);
      covered.dispose();
      if (data == null) throw CensorError.modelFailed;
      return (data.buffer.asUint8List(), kept);
    } finally {
      image.image.dispose();
    }
  }

  /// The first frame, no larger than [workingLongSide]; `scale` maps the original's pixels to it.
  static Future<({ui.Image image, double scale})> _decode(Uint8List data) async {
    final ui.ImmutableBuffer buffer;
    final ui.ImageDescriptor descriptor;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(data);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
    } on Object {
      throw CensorError.unreadableImage;
    }
    final long = descriptor.width > descriptor.height ? descriptor.width : descriptor.height;
    final scale = long > workingLongSide ? workingLongSide / long : 1.0;
    final codec = await descriptor.instantiateCodec(
      targetWidth: (descriptor.width * scale).round().clamp(1, workingLongSide),
      targetHeight: (descriptor.height * scale).round().clamp(1, workingLongSide),
    );
    final frame = await codec.getNextFrame();
    codec.dispose();
    descriptor.dispose();
    buffer.dispose();
    return (image: frame.image, scale: frame.image.width / descriptor.width);
  }
}
