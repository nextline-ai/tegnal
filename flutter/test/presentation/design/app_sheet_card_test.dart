import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/presentation/design/app_sheet.dart';
import 'package:tegnal/presentation/design/layout_metrics.dart';

void main() {
  Future<(Rect, LayoutClass)> open(WidgetTester tester, Size size, {bool page = false, bool medium = false}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 20);
    addTearDown(tester.view.reset);
    late LayoutClass measured;
    await tester.pumpWidget(
      CupertinoApp(
        home: Builder(
          builder: (context) => CupertinoButton(
            onPressed: () => showAppSheet<void>(
              context,
              page: page,
              medium: medium,
              builder: (context, controller) => Builder(
                builder: (context) {
                  measured = LayoutClass.of(context);
                  return const SizedBox.expand(key: ValueKey('sheet.content'));
                },
              ),
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    return (tester.getRect(find.byKey(const ValueKey('sheet.content'))), measured);
  }

  testWidgets('On a phone the large sheet still spans the width below the status bar', (tester) async {
    final (rect, layout) = await open(tester, const Size(402, 874));
    expect(rect, const Rect.fromLTRB(0, 24, 402, 874));
    expect(layout, LayoutClass.compact);
  });

  testWidgets('A phone on its side keeps the phone sheet', (tester) async {
    final (rect, _) = await open(tester, const Size(874, 402));
    expect(rect.width, 874);
  });

  for (final size in [const Size(1194, 834), const Size(1032, 1376), const Size(744, 1133)]) {
    testWidgets('On a tablet (${size.width.toInt()}×${size.height.toInt()}) a sheet is a centred form card', (tester) async {
      final (rect, layout) = await open(tester, size);
      expect(rect.width, AppSheetCard.formWidth);
      expect(rect.height, lessThanOrEqualTo(AppSheetCard.formHeight));
      expect(rect.center.dx, size.width / 2);
      expect(rect.top, greaterThanOrEqualTo(32));
      expect(rect.bottom, lessThanOrEqualTo(size.height - 32));
      expect(layout, LayoutClass.ofWidth(AppSheetCard.formWidth), reason: 'The content lays out for the card, not the window');
    });

    testWidgets('On a tablet (${size.width.toInt()}×${size.height.toInt()}) a page sheet is wide and nearly full height', (tester) async {
      final (rect, layout) = await open(tester, size, page: true);
      expect(rect.width, (size.width - 64).clamp(0, AppSheetCard.pageWidth));
      expect(rect.top, 32);
      expect(rect.bottom, size.height - 32);
      expect(layout, LayoutClass.ofWidth(rect.width));
    });
  }

  test('Card sizes', () {
    const padding = EdgeInsets.only(top: 24, bottom: 20);
    expect(AppSheetCard.of(const Size(1194, 834), padding), const Size(580, 760));
    expect(AppSheetCard.of(const Size(1194, 834), padding, page: true), const Size(960, 770));
    expect(AppSheetCard.of(const Size(744, 1133), padding, page: true), const Size(680, 1069));
    expect(AppSheetCard.of(const Size(1194, 834), padding, medium: true), const Size(580, 480));
    // A keyboard shortens the card instead of covering it.
    expect(AppSheetCard.of(const Size(1194, 834), padding, page: true, keyboard: 300).height, 470);
  });
}
