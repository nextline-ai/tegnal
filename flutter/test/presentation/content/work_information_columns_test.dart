// Work information splits into a cover column and a details column when its own width is 760 or more
// (iOS GalleryWorkInformation.splits); under that it stays the single column.

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/content/content_environment.dart';
import 'package:tegnal/core/content/fixture_content_source.dart';
import 'package:tegnal/core/storage/app_database.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/presentation/content/gallery_detail_view.dart';
import 'package:tegnal/presentation/content/gallery_preview_models.dart';
import 'package:tegnal/presentation/content/page_image_store.dart';
import 'package:tegnal/presentation/design/layout_metrics.dart';

void main() {
  group('geometry', () {
    test('splits from 760 wide, and only with a cover', () {
      expect(WorkInformationColumns.splits(759, showsCover: true), isFalse);
      expect(WorkInformationColumns.splits(760, showsCover: true), isTrue);
      expect(WorkInformationColumns.splits(1194, showsCover: false), isFalse);
    });

    test('the cover column is 360 wide, 420 from 1100', () {
      expect(WorkInformationColumns.leadWidth(1032), 360);
      expect(WorkInformationColumns.leadWidth(1099), 360);
      expect(WorkInformationColumns.leadWidth(1100), 420);
      expect(WorkInformationColumns.leadWidth(1194), 420);
    });

    test('the cover is 60% of the height, at most as tall as its column is wide at 0.72', () {
      expect(WorkInformationColumns.coverHeight(width: 1032, viewportHeight: 744), closeTo(320 / 0.72, 0.01));
      expect(WorkInformationColumns.coverHeight(width: 1032, viewportHeight: 1200), closeTo(320 / 0.72, 0.01));
      expect(WorkInformationColumns.coverHeight(width: 1032, viewportHeight: 600), closeTo(360, 0.01));
      expect(WorkInformationColumns.coverHeight(width: 1194, viewportHeight: 834), closeTo(500.4, 0.01));
      expect(WorkInformationColumns.coverHeight(width: 1194, viewportHeight: 1600), closeTo(380 / 0.72, 0.01));
    });
  });

  group('layout', () {
    late AppDatabase database;
    late ContentEnvironment content;
    late FixtureContentSource source;

    setUp(() {
      database = AppDatabase.inMemory();
      content = ContentEnvironment(browserPreferences: MemoryPreferences());
      source = FixtureContentSource();
    });

    Future<void> pumpAt(WidgetTester tester, Size size) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final gallery = await source.gallery(1);
      await tester.pumpWidget(
        CupertinoApp(
          home: Builder(
            builder: (context) => GalleryWorkInformation(
              gallery: gallery,
              images: PageImageStore(source: source, diskCapacity: 0),
              content: content,
              database: database,
              actions: GalleryDetailActions(read: (page, {required resume}) {}, save: (_) async {}),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    for (final (size, lead, coverHeight) in [(const Size(1032, 744), 360.0, 320 / 0.72), (const Size(1194, 834), 420.0, 500.4)]) {
      testWidgets('two columns at ${size.width.toInt()} wide', (tester) async {
        await pumpAt(tester, size);
        final cover = find.byType(WorkDetailCover);
        expect(cover, findsOneWidget);
        expect(tester.getSize(cover).height, closeTo(coverHeight, 0.01));
        expect(tester.getTopLeft(cover).dx, 20);
        expect(tester.getSize(cover).width, lead - 40);
        // The details start right of the cover column.
        expect(tester.getTopLeft(find.byType(GalleryDetailPreviews)).dx, greaterThanOrEqualTo(lead + 8));
        expect(find.byType(ListView), findsNWidgets(2));
      });
    }

    testWidgets('one column at 402 wide, cover 300 tall', (tester) async {
      await pumpAt(tester, const Size(402, 874));
      expect(find.byType(ListView), findsOneWidget);
      expect(tester.getSize(find.byType(WorkDetailCover)).height, 300);
      expect(tester.getSize(find.byType(WorkDetailCover)).width, 402 - 40);
    });

    testWidgets('its own width decides, not the window', (tester) async {
      tester.view.physicalSize = const Size(1194, 834);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final gallery = await source.gallery(1);
      await tester.pumpWidget(
        CupertinoApp(
          home: Center(
            child: SizedBox(
              width: 600,
              child: MeasuresLayoutClass(
                child: GalleryWorkInformation(
                  gallery: gallery,
                  images: PageImageStore(source: source, diskCapacity: 0),
                  content: content,
                  database: database,
                  actions: GalleryDetailActions(read: (page, {required resume}) {}, save: (_) async {}),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(ListView), findsOneWidget);
    });
  });
}
