// WCAG contrast and the readable shade the shop's kind labels and the learning colours use.

import 'dart:ui' show Color;

import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/presentation/design/contrast.dart';
import 'package:tegnal/presentation/lab/lab_kit.dart';
import 'package:tegnal/presentation/lab/lab_shop_views.dart';
import 'package:tegnal/presentation/study_mode/study_kit.dart';

void main() {
  const white = Color(0xFFFFFFFF), black = Color(0xFF000000);
  Color hex(String value) => Color(0xFF000000 | int.parse(value, radix: 16));

  test('the ratio follows WCAG 2', () {
    expect(Contrast.ratio(white, black), closeTo(21, 0.01));
    expect(Contrast.ratio(white, white), closeTo(1, 0.001));
    expect(Contrast.ratio(hex('767676'), white), closeTo(4.54, 0.02));
  });

  test('a colour that already reads stays; one that does not is shaded until it does', () {
    expect(Contrast.readable(hex('17703F'), background: white), hex('17703F'));
    final lightCard = hex('F2F2F2'), darkCard = hex('1C1C1C');
    for (final kind in LabShopStyle.kindColors.values) {
      for (final background in [lightCard, darkCard]) {
        final shade = Contrast.readable(hex(kind), background: background);
        expect(Contrast.ratio(shade, background), greaterThanOrEqualTo(Contrast.text), reason: '$kind on $background');
      }
    }
    // On a light card the shade goes darker, on a dark card lighter.
    expect(Contrast.luminance(Contrast.readable(hex('C9971C'), background: lightCard)), lessThan(Contrast.luminance(hex('C9971C'))));
    expect(Contrast.luminance(Contrast.readable(hex('3A3A3C'), background: darkCard)), greaterThan(Contrast.luminance(hex('3A3A3C'))));
  });

  test('the learning colours reach 4.5:1 where they are text', () {
    expect(Contrast.ratio(StudyTheme.light.muted, StudyTheme.light.background), greaterThanOrEqualTo(4.5));
    expect(Contrast.ratio(StudyTheme.light.muted, StudyTheme.light.surface), greaterThanOrEqualTo(4.5));
    expect(Contrast.ratio(white, StudyTheme.light.primary), greaterThanOrEqualTo(4.5));
    final theme = StudyTheme.light;
    for (final fill in [theme.gold, theme.good, theme.bad, theme.flame]) {
      expect(studyInkOn(fill), theme.ink);
      expect(Contrast.ratio(studyInkOn(fill), fill), greaterThanOrEqualTo(4.5), reason: '$fill');
    }
    expect(studyInkOn(theme.primary), white);
    for (final color in [LabPalette.pass.color, LabPalette.fail.color]) {
      expect(Contrast.ratio(color, LabPalette.paper), greaterThanOrEqualTo(4.5), reason: '$color on paper');
    }
    expect(Contrast.ratio(LabPalette.gauge.color, hex('F2F2F2')), greaterThanOrEqualTo(4.5));
  });
}
