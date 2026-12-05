// The tag list's rows, from GridLayoutTests.testTagListRowsAndTagFit.
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/content/content_environment.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/presentation/works/artwork_grid.dart';
import 'package:tegnal/presentation/works/comics_tag_row.dart';

void main() {
  test('tag list rows and tag fit', () {
    expect(ArtworkGridGeometry.rows(width: 390, accessibility: false).count, 1);
    expect(ArtworkGridGeometry.rows(width: 390, accessibility: false).cellWidth, 358);
    expect(ArtworkGridGeometry.rows(width: 834, accessibility: false).count, 2);
    expect(ArtworkGridGeometry.rows(width: 834, accessibility: true).count, 1);
    expect(ComicsTagRow.shown(widths: [40, 40, 40], available: 100, spacing: 4, more: 30, lines: 2), 3);
    // The "+N" takes a place of its own.
    expect(ComicsTagRow.shown(widths: [60, 60, 60, 60], available: 100, spacing: 4, more: 30, lines: 2), 2);
    expect(ComicsTagRow.shown(widths: [300], available: 100, spacing: 4, more: 30, lines: 1), 1);
    final saved = {ComicsTagRow.key(2, 'full color')};
    final chips = ComicsTagRow.chips(['female:long_hair', 'tag:full_color', 'artist:someone', 'language:korean', 'series:story'], saved);
    expect([for (final chip in chips) chip.name], ['full color', 'story', 'long hair']);
    expect([for (final chip in chips) chip.saved], [true, false, false]);
    expect(chips[0].text, '★ full color');
    expect(chips[2].text, 'long hair');
  });

  test('one comics column is the tag list unless the legacy column is on', () {
    final preferences = MemoryPreferences();
    final content = ContentEnvironment.fixture(preferences: preferences);
    for (final columns in [0, 2, 5]) {
      content.mangaColumns = columns;
      expect(content.mangaListsTags, isFalse);
      expect(content.mangaThumbnailColumns, columns);
    }
    content.mangaColumns = 1;
    expect(content.mangaListsTags, isTrue);
    expect(content.mangaThumbnailColumns, 0);
    content.mangaUsesLegacySingleColumn = true;
    expect(content.mangaListsTags, isFalse);
    expect(content.mangaThumbnailColumns, 1);
    expect(ContentEnvironment.fixture(preferences: preferences).mangaUsesLegacySingleColumn, isTrue);
  });

  // testCardsKeepTheirHeightWhenTheirDetailsArrive.
  for (final listsTags in [false, true]) {
    testWidgets('a ${listsTags ? 'tag list row' : 'card'} is as tall before its details arrive as after', (tester) async {
      expect(ComicsTagRow.chipsHeight(15.6, lines: 3), 3 * 20 + 2 * 4);
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      Future<double> height(GalleryCardLayout Function(ArtworkCellStyle style) card) async {
        await tester.pumpWidget(
          CupertinoApp(
            home: MediaQuery(
              data: const MediaQueryData(size: Size(390, 844)),
              child: CustomScrollView(
                slivers: [
                  ArtworkGridSliver(
                    itemCount: 1,
                    preferences: ArtworkGridPreferences(listsTags: listsTags, showsCategories: true),
                    itemBuilder: (context, index, style) => card(style),
                  ),
                ],
              ),
            ),
          ),
        );
        return tester.getSize(find.byType(GalleryCardLayout)).height;
      }

      const cover = ColoredBox(color: Color(0xFF808080));
      final waiting = await height((style) => GalleryCardLayout(style: style, title: 'Work 900000001', artists: '', language: '', cover: cover));
      final loaded = await height(
        (style) => GalleryCardLayout(
          style: style,
          title: 'A long work title that needs two lines to be read in full on a phone screen',
          artists: 'Some Artist',
          language: 'japanese',
          pages: 24,
          category: 'Doujinshi',
          categoryColor: galleryCategoryColor('doujinshi'),
          tags: ['series:sample series', 'female:long hair', for (var tag = 0; tag < 30; tag++) 'tag:sample $tag'],
          cover: cover,
        ),
      );
      expect(tester.takeException(), isNull);
      expect(waiting, closeTo(loaded, 0.5));
    });
  }

  for (final (name, scale) in [('standard', 1.0), ('accessibility', 2.0)]) {
    testWidgets('a row lays out at phone width without overflow, $name text', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        CupertinoApp(
          home: MediaQuery(
            data: MediaQueryData(size: const Size(390, 844), textScaler: TextScaler.linear(scale)),
            child: CustomScrollView(
              slivers: [
                ArtworkGridSliver(
                  itemCount: 1,
                  preferences: const ArtworkGridPreferences(listsTags: true, showsCategories: true),
                  itemBuilder: (context, index, style) => GalleryCardLayout(
                    style: style,
                    title: 'A long work title that needs two lines to be read in full on a phone screen',
                    artists: 'first artist, second artist, third artist',
                    language: 'japanese',
                    pages: 1234,
                    category: 'Doujinshi',
                    categoryColor: galleryCategoryColor('doujinshi'),
                    tags: ['female:a rather long sample tag name that cannot fit on one line at all', for (var tag = 0; tag < 40; tag++) 'tag:sample $tag'],
                    cover: const ColoredBox(color: Color(0xFF808080)),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      final row = tester.getSize(find.byType(GalleryCardLayout));
      expect(row.width, 358);
      expect(tester.getSize(find.byType(ClipRect).first).width, scale > 1 ? 88 : 116);
      expect(find.textContaining(RegExp(r'^\+\d+$')), findsOneWidget);
    });
  }
}
