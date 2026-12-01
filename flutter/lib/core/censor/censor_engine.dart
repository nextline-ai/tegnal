import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:ui' show Rect;

import 'censor_detector.dart';
import 'censor_models.dart';
import 'censor_renderer.dart';
import 'censor_settings.dart';

/// Checks Image Mode's originals with the installed models and covers what they find (`CensorEngine`). One image is checked
/// at a time, which bounds memory on large originals; the last few results are kept for going back and forth.
class CensorEngine {
  CensorEngine._();
  static final shared = CensorEngine._();

  /// Originals are covered no larger than this on the longer side: enough for the viewer's zoom, quick to encode.
  static const workingLongSide = 2560;

  final _results = <String, Uint8List>{};
  final _flights = <String, Future<Uint8List>>{};
  Future<void> _queue = Future.value();

  /// Models were replaced or removed: their sessions and every result made with them go.
  static Future<void> forgetSessions() async {
    shared._results.clear();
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
    final made = _serial(() => _check(original, settings, store, installed)).then((bytes) {
      _results[cacheKey] = bytes;
      while (_results.length > 8) {
        _results.remove(_results.keys.first);
      }
      return bytes;
    });
    _flights[cacheKey] = made;
    made.whenComplete(() => _flights.remove(cacheKey)).ignore();
    return made;
  }

  /// Everything every installed model finds, by model id, nothing left out: for the Settings preview, which applies each
  /// layer's parts itself as they change.
  Future<Map<String, List<CensorDetection>>> previewFinds(Uint8List image) => _serial(() async {
    final store = CensorModelStore.shared;
    if (store == null || store.installed.isEmpty) throw CensorError.modelMissing;
    return {
      for (final listing in store.installed) listing.id: await CensorDetector.detect(listing, store.files.modelFile(listing).path, image),
    };
  });

  Future<T> _serial<T>(Future<T> Function() work) {
    final next = _queue.then((_) => work());
    _queue = next.then<void>((_) {}, onError: (_) {});
    return next;
  }

  Future<Uint8List> _check(Uint8List original, CensorSettings settings, CensorModelStore? store, List<CensorModelListing> installed) async {
    if (store == null || installed.isEmpty) throw CensorError.modelMissing;
    // Each enabled layer with an installed model, top first, with what its model finds. A model that fails stops the
    // whole check: a partial check could show a part the failed model would have found.
    final layers = <(CensorLayer, List<CensorDetection>)>[];
    for (final layer in settings.layersFor([for (final listing in installed) listing.id])) {
      if (!layer.enabled) continue;
      final listing = installed.firstWhere((listing) => listing.id == layer.modelID);
      layers.add((layer, await CensorDetector.detect(listing, store.files.modelFile(listing).path, original, excluding: layer.excludedClassNames)));
    }
    if (layers.every((entry) => entry.$2.isEmpty && entry.$1.mode == CensorMode.cover)) return original;
    final image = await _decode(original);
    try {
      final scale = image.scale;
      final scaled = [
        for (final (layer, finds) in layers)
          (layer, [for (final find in finds) CensorDetection(className: find.className, score: find.score, box: Rect.fromLTRB(find.box.left * scale, find.box.top * scale, find.box.right * scale, find.box.bottom * scale))]),
      ];
      final covered = await CensorRenderer.compose(image.image, scaled);
      if (covered == null) return original;
      final data = await covered.toByteData(format: ui.ImageByteFormat.png);
      covered.dispose();
      if (data == null) throw CensorError.modelFailed;
      return data.buffer.asUint8List();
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
