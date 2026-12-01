import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';

import 'censor_models.dart';
import 'censor_settings.dart';

/// One found part, in the coordinates of the image that was checked (top-left origin, pixels) (`CensorDetection`).
class CensorDetection {
  const CensorDetection({required this.className, required this.score, required this.box});
  final String className;
  final double score;
  final Rect box;

  @override
  bool operator ==(Object other) => other is CensorDetection && other.className == className && other.score == score && other.box == box;

  @override
  int get hashCode => Object.hash(className, score, box);
}

/// Places an image in the model's square input without stretching it, as the model was trained (`CensorLetterbox`).
class CensorLetterbox {
  CensorLetterbox({required Size imageSize, required this.inputSize}) {
    final side = inputSize.toDouble();
    scale = math.min(side / math.max(imageSize.width, 1), side / math.max(imageSize.height, 1));
    final width = (imageSize.width * scale).roundToDouble(), height = (imageSize.height * scale).roundToDouble();
    offset = Offset(((side - width) / 2).floorToDouble(), ((side - height) / 2).floorToDouble());
  }
  final int inputSize;
  late final double scale;
  late final Offset offset;

  /// An input-space rectangle in image coordinates.
  Rect toImage(Rect rect) => Rect.fromLTWH((rect.left - offset.dx) / scale, (rect.top - offset.dy) / scale, rect.width / scale, rect.height / scale);
}

/// Reads YOLO outputs (`CensorDecoder`): a per-anchor grid [4 + classes + coefficients, anchors] with center boxes (YOLOv8 and
/// YOLO11), or end-to-end rows [x0, y0, x1, y1, score, class, coefficients…] (YOLO26). Outlines are not read here: the models
/// TEGNAL publishes draw none, and a find without one is covered by its box.
abstract final class CensorDecoder {
  /// The best allowed class per anchor above the threshold, then per-class overlap removal.
  static List<({int classIndex, double score, Rect box})> grid(Float32List predictions,
      {required int anchors, required int classes, required int coefficients, required Set<int> allowed, required double threshold, required double overlap, int limit = 100}) {
    if (anchors <= 0 || predictions.length < (4 + classes + coefficients) * anchors) return const [];
    final found = <({int classIndex, double score, Rect box})>[];
    final indices = [for (final index in allowed) if (index < classes) index];
    for (var anchor = 0; anchor < anchors; anchor++) {
      var best = -1;
      var bestScore = threshold;
      for (final index in indices) {
        final score = predictions[(4 + index) * anchors + anchor];
        if (score >= bestScore) {
          best = index;
          bestScore = score;
        }
      }
      if (best < 0) continue;
      final cx = predictions[anchor], cy = predictions[anchors + anchor];
      final w = predictions[2 * anchors + anchor], h = predictions[3 * anchors + anchor];
      if (w <= 0 || h <= 0) continue;
      found.add((classIndex: best, score: bestScore, box: Rect.fromLTWH(cx - w / 2, cy - h / 2, w, h)));
    }
    return _suppress(found, overlap, limit);
  }

  /// End-to-end rows: each is one find already; only the threshold and allowed classes apply.
  static List<({int classIndex, double score, Rect box})> rows(Float32List predictions,
      {required int count, required int width, required int classes, required Set<int> allowed, required double threshold, required double overlap, int limit = 100}) {
    if (width < 6 || predictions.length < count * width) return const [];
    final found = <({int classIndex, double score, Rect box})>[];
    for (var row = 0; row < count; row++) {
      final base = row * width;
      final score = predictions[base + 4], index = predictions[base + 5].round();
      if (score < threshold || index < 0 || index >= classes || !allowed.contains(index)) continue;
      final x0 = predictions[base], y0 = predictions[base + 1], x1 = predictions[base + 2], y1 = predictions[base + 3];
      if (x1 <= x0 || y1 <= y0) continue;
      found.add((classIndex: index, score: score, box: Rect.fromLTRB(x0, y0, x1, y1)));
    }
    return _suppress(found, overlap, limit);
  }

  static List<({int classIndex, double score, Rect box})> _suppress(List<({int classIndex, double score, Rect box})> found, double overlap, int limit) {
    found.sort((a, b) => b.score.compareTo(a.score));
    final kept = <({int classIndex, double score, Rect box})>[];
    for (final candidate in found) {
      if (kept.length >= limit) break;
      if (!kept.any((other) => other.classIndex == candidate.classIndex && intersectionOverUnion(other.box, candidate.box) > overlap)) kept.add(candidate);
    }
    return kept;
  }

  static double intersectionOverUnion(Rect a, Rect b) {
    final shared = a.intersect(b);
    if (shared.width <= 0 || shared.height <= 0) return 0;
    final area = shared.width * shared.height;
    return area / (a.width * a.height + b.width * b.height - area);
  }

  /// The finds in a model's raw output, mapped back to the image. The layout is told apart by the output's shape.
  static List<CensorDetection> read(CensorModelListing listing, Float32List output, List<int> shape, Size imageSize, {Set<String> excluding = const {}}) {
    final classes = listing.classes.length;
    final allowed = {
      for (final (index, name) in listing.classes.indexed)
        if (!excluding.contains(name)) index,
    };
    final threshold = listing.threshold ?? CensorSettings.threshold;
    if (shape.length != 3) return const [];
    final first = shape[1], second = shape[2];
    final List<({int classIndex, double score, Rect box})> found;
    // A grid has 4 + classes channels (more with outline coefficients) and many anchors; rows have 6 values (more with
    // coefficients) each.
    if (first == 4 + classes || (first > 4 + classes && second > first && second != 6)) {
      found = grid(output, anchors: second, classes: classes, coefficients: first - 4 - classes, allowed: allowed, threshold: threshold, overlap: CensorSettings.overlap);
    } else if (second >= 6) {
      found = rows(output, count: first, width: second, classes: classes, allowed: allowed, threshold: threshold, overlap: CensorSettings.overlap);
    } else {
      return const [];
    }
    final letterbox = CensorLetterbox(imageSize: imageSize, inputSize: listing.inputSize);
    final bounds = Offset.zero & imageSize;
    return [
      for (final find in found)
        if (letterbox.toImage(find.box).intersect(bounds) case final box when box.width > 0 && box.height > 0)
          CensorDetection(className: listing.classes[find.classIndex], score: find.score, box: box),
    ];
  }
}

/// Runs an installed model on Android (`CensorDetector.kt`): the image goes to the native side, the raw output comes back.
abstract final class CensorDetector {
  static const _channel = MethodChannel('work.nextline.tegnal/censor');

  static Future<List<CensorDetection>> detect(CensorModelListing listing, String modelPath, Uint8List image, {Set<String> excluding = const {}}) async {
    final Map<Object?, Object?>? answer;
    try {
      answer = await _channel.invokeMapMethod<Object?, Object?>('detect', {'model': modelPath, 'image': image, 'size': listing.inputSize});
    } on PlatformException catch (error) {
      throw error.code == 'image' ? CensorError.unreadableImage : CensorError.modelFailed;
    } on MissingPluginException {
      throw CensorError.modelFailed;
    }
    final output = answer?['output'], shape = answer?['shape'], width = answer?['width'], height = answer?['height'];
    if (output is! Float32List || shape is! Int32List || width is! int || height is! int) throw CensorError.modelFailed;
    return CensorDecoder.read(listing, output, shape.toList(), Size(width.toDouble(), height.toDouble()), excluding: excluding);
  }

  /// Sessions for models that were replaced or removed go.
  static Future<void> forget() async {
    try {
      await _channel.invokeMethod<void>('forget');
    } on Object {
      // Nothing was open.
    }
  }
}
