import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/presentation/design/layout_metrics.dart';

void main() {
  test('layout class follows the window width, as on iOS', () {
    expect(LayoutClass.ofWidth(402), LayoutClass.compact);
    expect(LayoutClass.ofWidth(599), LayoutClass.compact);
    expect(LayoutClass.ofWidth(744), LayoutClass.medium);
    expect(LayoutClass.ofWidth(1032), LayoutClass.regular);
    expect(LayoutClass.ofWidth(1194), LayoutClass.regular);
    expect(LayoutClass.ofWidth(1376), LayoutClass.wide);
    expect(LayoutClass.regular.splits, isTrue);
    expect(LayoutClass.medium.splits, isFalse);
  });

  test('every readable width is at least the widest phone', () {
    for (final width in ReadableWidth.values) {
      expect(width.value, greaterThanOrEqualTo(440));
    }
  });

  test('tablet chrome: tablets and computer windows, never a phone on its side', () {
    expect(tabletChromeFor(const Size(402, 874), desktop: false), isFalse);
    expect(tabletChromeFor(const Size(874, 402), desktop: false), isFalse);
    expect(tabletChromeFor(const Size(744, 1133), desktop: false), isTrue);
    expect(tabletChromeFor(const Size(1194, 834), desktop: false), isTrue);
    expect(tabletChromeFor(const Size(1032, 1376), desktop: false), isTrue);
    // A tablet's narrow split-screen pane keeps the phone's bars.
    expect(tabletChromeFor(const Size(400, 834), desktop: false), isFalse);
    expect(tabletChromeFor(const Size(900, 500), desktop: true), isTrue);
    expect(tabletChromeFor(const Size(500, 900), desktop: true), isFalse);
  });
}
