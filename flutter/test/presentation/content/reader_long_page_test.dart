// Long pages from native-ios/TEGNALTests/ReaderUXTests.swift (`testOnlyFarTallerOrWiderPagesScrollAndSpreadsStayFitted`,
// `testDraggingPastALongPagesEndIsLeftToThePagerAndStepsTurnAtTheEnd`, `testLongPageScrollsWithItsTranslationAndStepsBeforeTheSpreadTurns`)
// and TEGNALUITests (`testLongPageScrollsWithSideTapsAndSwipesBeforeThePageTurns`).

import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/presentation/content/reader_long_page.dart';
import 'package:tegnal/presentation/content/reader_models.dart';
import 'package:tegnal/presentation/content/reader_pager.dart';

void main() {
  test('only far taller or wider pages scroll, and spreads stay fitted', () {
    const phone = Size(440, 956), phoneSide = Size(956, 440), tablet = Size(1032, 1376), tabletSide = Size(1376, 1032);
    // Automatic shows two pages side by side on a tablet turned on its side: each gets half the width.
    const tabletHalf = Size((1376 - 2) / 2, 1032);
    const page = Size(800, 1200), spread = Size(1600, 1130);
    for (final place in [phone, phoneSide, tablet, tabletSide, tabletHalf]) {
      expect(ReaderLongPage.axis(page, place), isNull, reason: 'An ordinary page stays fitted in $place');
      expect(ReaderLongPage.axis(spread, place), isNull, reason: 'A two-page spread stays fitted in $place');
    }
    const strip = Size(800, 12000);
    expect(ReaderLongPage.axis(strip, phone), ReaderLongPageAxis.vertical);
    final stripShown = ReaderLongPage.size(strip, phone, ReaderLongPageAxis.vertical);
    expect(stripShown.width, closeTo(440, 0.01));
    expect(stripShown.height, closeTo(6600, 0.01));
    expect(ReaderLongPage.size(strip, tabletSide, ReaderLongPage.axis(strip, tabletSide)).width, 1032, reason: 'No wider than square');
    const chunk = Size(720, 2000);
    expect(ReaderLongPage.axis(chunk, phone), isNull);
    expect(ReaderLongPage.axis(chunk, tablet), ReaderLongPageAxis.vertical);
    const panorama = Size(3000, 1000);
    expect(ReaderLongPage.axis(panorama, phone), ReaderLongPageAxis.horizontal);
    final shown = ReaderLongPage.size(panorama, phone, ReaderLongPageAxis.horizontal);
    expect(shown.width, closeTo(1980, 0.01));
    expect(shown.height, closeTo(660, 0.01));
    expect(ReaderLongPage.axis(panorama, phoneSide), isNull);
    expect(ReaderLongPage.axis(Size.zero, phone), isNull);
  });

  test('dragging past a long page’s end is left to the pager, and steps turn at the end', () {
    const v = ReaderLongPageAxis.vertical, h = ReaderLongPageAxis.horizontal;
    expect(ReaderLongPage.pansWithin(v, const Offset(0, -20), 0, 1000), isTrue, reason: 'Up at the top reads on');
    expect(ReaderLongPage.pansWithin(v, const Offset(0, 20), 0, 1000), isFalse, reason: 'Down at the top closes the viewer');
    expect(ReaderLongPage.pansWithin(v, const Offset(0, -20), 1000, 1000), isFalse, reason: 'Up at the bottom turns the page');
    expect(ReaderLongPage.pansWithin(v, const Offset(-30, 5), 500, 1000), isFalse, reason: 'Across, the pager has it');
    expect(ReaderLongPage.pansWithin(h, const Offset(-20, 0), 1000, 1000), isFalse);
    expect(ReaderLongPage.pansWithin(h, const Offset(20, 0), 1000, 1000), isTrue);

    expect(ReaderLongPage.step(1, v, rtl: false, offset: 0, extent: 1000, length: 800), 680);
    expect(ReaderLongPage.step(1, v, rtl: false, offset: 680, extent: 1000, length: 800), 1000);
    expect(ReaderLongPage.step(1, v, rtl: false, offset: 1000, extent: 1000, length: 800), isNull);
    expect(ReaderLongPage.step(1, h, rtl: true, offset: 1000, extent: 1000, length: 400), 660);
    expect(ReaderLongPage.step(1, h, rtl: true, offset: 0, extent: 1000, length: 400), isNull);
    expect(ReaderLongPage.start(h, rtl: true, atEnd: false, extent: 1000), 1000);
    expect(ReaderLongPage.start(v, rtl: false, atEnd: true, extent: 1000), 1000);
    expect(ReaderLongPage.start(h, rtl: true, atEnd: true, extent: 1000), 0);
  });

  group('in a pager', () {
    late ui.Image tall;
    late ui.Image wide;
    setUp(() async {
      Future<ui.Image> image(int width, int height) {
        final recorder = ui.PictureRecorder();
        ui.Canvas(recorder).drawRect(ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()), ui.Paint());
        return recorder.endRecording().toImage(width, height);
      }

      tall = await image(40, 400);
      wide = await image(400, 40);
    });

    // The test surface is 800 × 600.
    Widget pager(ui.Image image, ReaderLongPages pages, PageController controller, {bool rtl = false}) => CupertinoApp(
      home: PageView(
        controller: controller,
        reverse: rtl,
        children: [
          ZoomablePageView(image: image, tap: (_) {}, gesture: (_) {}, onZoomChanged: (_) {}, longPages: pages, rtl: rtl),
          const ColoredBox(color: Color(0xFF000000), child: Center(child: Text('next'))),
        ],
      ),
    );

    double top(WidgetTester tester) => tester.getTopLeft(find.byType(RawImage)).dy;
    double left(WidgetTester tester) => tester.getTopLeft(find.byType(RawImage)).dx;

    testWidgets('a tall page scrolls down with drags and steps; a swipe across turns at once', (tester) async {
      final pages = ReaderLongPages(), controller = PageController();
      await tester.pumpWidget(pager(tall, pages, controller));
      // Fills the width up to a square crop: 600 wide, 6000 tall, centred.
      expect(tester.getSize(find.byType(RawImage)), const Size(600, 6000));
      expect(top(tester), 0);
      await tester.drag(find.byType(ZoomablePageView), const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(controller.page, 0);
      expect(top(tester), lessThan(-250), reason: 'The page moved up under the finger');
      expect(pages.holdsSwipe(tester.getCenter(find.byType(ZoomablePageView)), down: true), isTrue, reason: 'A pull down scrolls back up');
      final before = top(tester);
      expect(pages.step(1, start: 0, count: 1), isTrue);
      await tester.pumpAndSettle();
      expect(top(tester), closeTo(before - 600 * ReaderLongPage.stepFraction, 1));
      // A sideways swipe turns the page whatever the page's place.
      await tester.drag(find.byType(ZoomablePageView), const Offset(-500, 0));
      await tester.pumpAndSettle();
      expect(controller.page, 1);
    });

    testWidgets('a wide page pans sideways and turns only past its end', (tester) async {
      final pages = ReaderLongPages(), controller = PageController();
      await tester.pumpWidget(pager(wide, pages, controller));
      expect(tester.getSize(find.byType(RawImage)), const Size(6000, 600), reason: 'Fills the height');
      await tester.drag(find.byType(ZoomablePageView), const Offset(-300, 0));
      await tester.pumpAndSettle();
      expect(controller.page, 0, reason: 'The page pans instead of turning');
      expect(left(tester), lessThan(-250));
      while (pages.step(1, start: 0, count: 1)) {
        await tester.pumpAndSettle();
      }
      expect(left(tester), closeTo(800 - 6000, 1), reason: 'At its right end');
      expect(pages.holdsSwipe(tester.getCenter(find.byType(ZoomablePageView)), down: true), isFalse, reason: 'Only tall pages hold vertical swipes');
      await tester.drag(find.byType(ZoomablePageView), const Offset(-500, 0));
      await tester.pumpAndSettle();
      expect(controller.page, 1, reason: 'A swipe past the end turns the page');
    });

    testWidgets('read right to left, a wide page opens at its right end', (tester) async {
      final pages = ReaderLongPages(), controller = PageController();
      await tester.pumpWidget(pager(wide, pages, controller, rtl: true));
      expect(left(tester), closeTo(800 - 6000, 1));
      expect(pages.step(-1, start: 0, count: 1), isFalse, reason: 'Nothing before the start');
      expect(pages.step(1, start: 0, count: 1), isTrue);
      await tester.pumpAndSettle();
      expect(left(tester), closeTo(800 - 6000 + 800 * ReaderLongPage.stepFraction, 1), reason: 'Reading leftwards');
    });

    testWidgets('reached going back, a long page opens at its end', (tester) async {
      final pages = ReaderLongPages()..arrivesAtEnd = (_) => true;
      await tester.pumpWidget(pager(tall, pages, PageController()));
      expect(top(tester), closeTo(600 - 6000, 1));
    });
  });

  testWidgets('what is drawn on a long page moves with it', (tester) async {
    const mark = Key('balloon');
    await tester.pumpWidget(
      const CupertinoApp(
        home: Align(
          alignment: Alignment.topLeft,
          child: ReaderLongPageScroller(
            axis: ReaderLongPageAxis.vertical,
            content: Size(400, 4000),
            viewport: Size(400, 800),
            child: Stack(
              children: [
                Positioned(left: 40, top: 3720, width: 200, height: 80, child: ColoredBox(key: mark, color: Color(0xFFFFFFFF))),
              ],
            ),
          ),
        ),
      ),
    );
    expect(tester.getTopLeft(find.byKey(mark)).dy, 3720);
    await tester.drag(find.byType(ReaderLongPageScroller), const Offset(0, -400));
    await tester.pumpAndSettle();
    final moved = tester.getTopLeft(find.byKey(mark)).dy;
    expect(moved, lessThan(3720 - 350));
    expect(tester.getTopLeft(find.byKey(mark)).dx, 40, reason: 'Only along the page');
  });
}
