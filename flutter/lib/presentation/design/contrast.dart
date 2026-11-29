import 'dart:math' as math;
import 'dart:ui' show Color;

/// WCAG 2 contrast, as the store's Sufficient Contrast check measures it.
abstract final class Contrast {
  /// The minimum for body text.
  static const text = 4.5;

  /// The relative luminance of an sRGB colour, ignoring its alpha.
  static double luminance(Color color) {
    double linear(double channel) => channel <= 0.04045 ? channel / 12.92 : math.pow((channel + 0.055) / 1.055, 2.4).toDouble();
    return 0.2126 * linear(color.r) + 0.7152 * linear(color.g) + 0.0722 * linear(color.b);
  }

  /// The contrast ratio of two colours, from 1 to 21.
  static double ratio(Color a, Color b) {
    final la = luminance(a), lb = luminance(b);
    return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
  }

  /// [color] itself when it already reaches [minimum] against [background]; else the first shade of it, moved toward black
  /// (on a light background) or white (on a dark one) in 5% steps, that does.
  static Color readable(Color color, {required Color background, double minimum = text}) {
    if (ratio(color, background) >= minimum) return color;
    final target = luminance(background) > 0.18 ? 0.0 : 1.0;
    for (var step = 1; step <= 20; step++) {
      final t = step * 0.05;
      double mix(double channel) => channel + (target - channel) * t;
      final shade = Color.from(alpha: 1, red: mix(color.r), green: mix(color.g), blue: mix(color.b));
      if (ratio(shade, background) >= minimum) return shade;
    }
    return target == 0 ? const Color(0xFF000000) : const Color(0xFFFFFFFF);
  }
}
