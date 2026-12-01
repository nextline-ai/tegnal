import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import 'censor_detector.dart';
import 'censor_settings.dart';

/// One black bar of the band effect (`CensorBand`): over one find, or over finds that sit side by side (a pair of eyes),
/// turned along them. Image coordinates (top-left origin); `angle` in radians, clockwise on screen.
class CensorBand {
  const CensorBand({required this.center, required this.angle, required this.length, required this.thickness});
  final Offset center;
  final double angle;
  final double length;
  final double thickness;

  /// Finds closer than about three of their widths, at much the same size and not steeply above one another, join one bar.
  /// `widen` grows each bar on every side.
  static List<CensorBand> bands(List<Rect> input, {required double widen}) {
    final boxes = [for (final box in input) if (box.width > 0 && box.height > 0) box];
    final parent = [for (var i = 0; i < boxes.length; i++) i];
    int root(int i) {
      while (parent[i] != i) {
        parent[i] = parent[parent[i]];
        i = parent[i];
      }
      return i;
    }

    for (var i = 0; i < boxes.length; i++) {
      for (var j = i + 1; j < boxes.length; j++) {
        final a = boxes[i], b = boxes[j];
        final dx = b.center.dx - a.center.dx, dy = b.center.dy - a.center.dy;
        final distance = math.sqrt(dx * dx + dy * dy);
        final size = math.max(a.width, b.width);
        final areaA = a.width * a.height, areaB = b.width * b.height;
        final ratio = math.max(areaA, areaB) / math.min(areaA, areaB);
        if (distance <= size * 3.2 && dy.abs() <= dx.abs() * 0.75 + math.max(a.height, b.height) * 0.3 && ratio < 5) parent[root(i)] = root(j);
      }
    }
    final groups = <int, List<Rect>>{};
    for (var i = 0; i < boxes.length; i++) {
      groups.putIfAbsent(root(i), () => []).add(boxes[i]);
    }
    final result = [
      for (final group in groups.values)
        () {
          final sorted = [...group]..sort((a, b) => a.center.dx.compareTo(b.center.dx));
          final first = sorted.first, last = sorted.last;
          final width = group.fold(0.0, (sum, box) => sum + box.width) / group.length;
          final height = group.map((box) => box.height).reduce(math.max);
          final dx = last.center.dx - first.center.dx, dy = last.center.dy - first.center.dy;
          final span = math.sqrt(dx * dx + dy * dy);
          final center = span > 0
              ? Offset((first.center.dx + last.center.dx) / 2, (first.center.dy + last.center.dy) / 2)
              : Offset(group.fold(0.0, (s, b) => s + b.center.dx) / group.length, group.fold(0.0, (s, b) => s + b.center.dy) / group.length);
          return CensorBand(center: center, angle: span > 0 ? math.atan2(dy, dx) : 0, length: span + width * 1.3 + widen * 2, thickness: height + widen * 2);
        }(),
    ];
    result.sort((a, b) => a.center.dy != b.center.dy ? a.center.dy.compareTo(b.center.dy) : a.center.dx.compareTo(b.center.dx));
    return result;
  }

  /// The bar as a path in image coordinates.
  Path get path {
    final half = Offset(length / 2, thickness / 2);
    final corners = [Offset(-half.dx, -half.dy), Offset(half.dx, -half.dy), Offset(half.dx, half.dy), Offset(-half.dx, half.dy)];
    final cosine = math.cos(angle), sine = math.sin(angle);
    final turned = [for (final c in corners) Offset(center.dx + c.dx * cosine - c.dy * sine, center.dy + c.dx * sine + c.dy * cosine)];
    return Path()..addPolygon(turned, true);
  }
}

/// Covers found parts (`CensorRenderer`), drawing with the engine's own canvas.
abstract final class CensorRenderer {
  /// Where a layer covers, or null when it covers nothing: every find (box, circle or band, widened by the margin), the whole
  /// image, or — keeping — everything but the finds, and everything when nothing was found.
  static Path? region(List<CensorDetection> finds, Size size, CensorLayer layer) {
    final full = Offset.zero & size;
    final keep = layer.mode == CensorMode.keep;
    if (finds.isEmpty) return keep ? (Path()..addRect(full)) : null;
    final widen = layer.margin * math.max(size.width, size.height);
    final shape = layer.effectiveShape;
    if (layer.effect != CensorEffect.band && shape == CensorShape.whole && !keep) return Path()..addRect(full);
    var found = Path();
    if (layer.effect == CensorEffect.band) {
      for (final band in CensorBand.bands([for (final find in finds) find.box], widen: widen)) {
        found = Path.combine(PathOperation.union, found, band.path);
      }
    } else {
      for (final find in finds) {
        final box = find.box.inflate(widen);
        found = Path.combine(PathOperation.union, found, shape == CensorShape.circle ? (Path()..addOval(box)) : (Path()..addRect(box)));
      }
    }
    return keep ? Path.combine(PathOperation.difference, Path()..addRect(full), found) : found;
  }

  /// Draws the layers from the bottom up, each over what the ones below left; null when none covered anything. `layers` is
  /// top first, as Settings lists them.
  static Future<ui.Image?> compose(ui.Image image, List<(CensorLayer, List<CensorDetection>)> layers) async {
    final size = Size(image.width.toDouble(), image.height.toDouble());
    var picture = image;
    var drew = false;
    for (final (layer, finds) in layers.reversed) {
      if (!layer.enabled) continue;
      final area = region(finds, size, layer);
      if (area == null) continue;
      final next = await _cover(picture, area, layer, finds);
      if (!identical(picture, image)) picture.dispose();
      picture = next;
      drew = true;
    }
    return drew ? picture : null;
  }

  static Future<ui.Image> _cover(ui.Image current, Path area, CensorLayer layer, List<CensorDetection> finds) async {
    final width = current.width, height = current.height;
    final size = Size(width.toDouble(), height.toDouble());
    final long = math.max(size.width, size.height);
    final unit = math.max(4.0, long * layer.strength);
    ui.Image? small;
    if (layer.effect == CensorEffect.mosaic) {
      // A copy with one pixel per block, drawn back up without smoothing.
      final columns = math.max(1, (size.width / unit).ceil()), rows = math.max(1, (size.height / unit).ceil());
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawImageRect(current, Offset.zero & size, Rect.fromLTWH(0, 0, columns.toDouble(), rows.toDouble()), Paint()..filterQuality = FilterQuality.medium);
      small = await recorder.endRecording().toImage(columns, rows);
    }
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawImage(current, Offset.zero, Paint());
    canvas.save();
    canvas.clipPath(area, doAntiAlias: false);
    switch (layer.effect) {
      case CensorEffect.mosaic:
        final columns = small!.width, rows = small.height;
        canvas.drawImageRect(small, Rect.fromLTWH(0, 0, columns.toDouble(), rows.toDouble()), Rect.fromLTWH(0, 0, columns * unit, rows * unit), Paint()..filterQuality = FilterQuality.none);
      case CensorEffect.blur:
        canvas.drawImage(current, Offset.zero, Paint()..imageFilter = ui.ImageFilter.blur(sigmaX: unit, sigmaY: unit, tileMode: TileMode.clamp));
      case CensorEffect.black:
      case CensorEffect.band:
        canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFF000000));
    }
    _words(canvas, layer, finds, size);
    canvas.restore();
    final made = await recorder.endRecording().toImage(width, height);
    small?.dispose();
    return made;
  }

  /// The layer's words in white with a dark edge: along each bar with the band, in offset rows over the whole image otherwise
  /// (the clip keeps them to the covered area).
  static void _words(Canvas canvas, CensorLayer layer, List<CensorDetection> finds, Size size) {
    final text = layer.overlayText;
    if (text.isEmpty) return;
    final long = math.max(size.width, size.height);
    (TextPainter, TextPainter) painters(double height) {
      final points = math.max(4.0, height);
      TextPainter make(Paint paint) => TextPainter(
        text: TextSpan(text: text, style: TextStyle(fontSize: points, fontWeight: FontWeight.w700, foreground: paint, height: 1)),
        textDirection: TextDirection.ltr,
      )..layout();
      return (
        make(Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = points * 0.12
          ..color = const Color(0xD9000000)),
        make(Paint()..color = const Color(0xFFFFFFFF)),
      );
    }

    void along((TextPainter, TextPainter) pair, double from, double to) {
      final (edge, fill) = pair;
      final step = fill.width + fill.height * 0.6;
      if (step <= 1) return;
      for (var x = from; x < to; x += step) {
        final at = Offset(x, -fill.height / 2);
        edge.paint(canvas, at);
        fill.paint(canvas, at);
      }
    }

    if (layer.effect == CensorEffect.band) {
      for (final band in CensorBand.bands([for (final find in finds) find.box], widen: layer.margin * long)) {
        final pair = painters(band.thickness * 0.6);
        final step = pair.$2.width + pair.$2.height * 0.6;
        final count = math.max(1, (band.length / math.max(step, 1)).ceil());
        canvas.save();
        canvas.translate(band.center.dx, band.center.dy);
        canvas.rotate(band.angle);
        canvas.clipRect(Rect.fromCenter(center: Offset.zero, width: band.length, height: band.thickness));
        along(pair, -count * step / 2 + pair.$2.height * 0.3, band.length / 2);
        canvas.restore();
      }
    } else {
      final pair = painters(layer.textSize * long);
      final rowHeight = pair.$2.height * 1.9;
      final step = pair.$2.width + pair.$2.height * 0.6;
      if (rowHeight <= 1) return;
      var row = 0;
      for (var y = rowHeight / 2; y < size.height + rowHeight; y += rowHeight, row++) {
        canvas.save();
        canvas.translate(0, y);
        along(pair, row.isEven ? 0 : -step / 2, size.width);
        canvas.restore();
      }
    }
  }
}
