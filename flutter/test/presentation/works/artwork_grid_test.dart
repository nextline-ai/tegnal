// Grid geometry and card sizing, from native-ios/TEGNALTests/GridLayoutTests.swift.
// The preview pagination and mode-container tests arrive with the work detail and mode switch screens;
// testAutomaticAndManualColumnsFollowContainerWidth measures WorkGridLayout, which arrives with the saved works.
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/presentation/library/folders_view.dart' show FolderBentoFrame;
import 'package:tegnal/presentation/video/video_library_view.dart' show VideoFolderCard;
import 'package:tegnal/presentation/works/artwork_grid.dart';

void main() {
  test('artwork grows gently on larger screens and chosen columns follow it', () {
    int automatic(double width) =>
        ArtworkGridGeometry(width: width, columns: 0, minimum: ArtworkGridGeometry.artworkMinimum(width), removesPadding: false).count;
    // Phones and foldables either way up keep their two or three phone-sized columns.
    expect(automatic(382), 2);
    expect(automatic(402), 2);
    expect(automatic(440), 2);
    expect(automatic(600), 3);
    // A tablet shows three larger cards upright, three beside a side panel and four on its side.
    expect(automatic(744), 3);
    expect(automatic(1032), 3);
    expect(automatic(1056), 3);
    expect(automatic(1376), 4);
    final tablet = ArtworkGridGeometry(width: 1032, columns: 0, minimum: ArtworkGridGeometry.artworkMinimum(1032), removesPadding: false);
    final phone = ArtworkGridGeometry(width: 402, columns: 0, removesPadding: false);
    expect(tablet.cellWidth, greaterThan(phone.cellWidth * 1.5));
    // A chosen number stays as chosen up to a foldable on its side.
    for (final width in [320.0, 390.0, 440.0, 466.0, 600.0]) {
      for (var chosen = 1; chosen <= 5; chosen++) {
        expect(ArtworkGridGeometry.columnsFor(chosen: chosen, width: width), chosen);
      }
    }
    expect(ArtworkGridGeometry.columnsFor(chosen: 0, width: 1376), 0);
    // Wider, it keeps its balance against Automatic, which shows two on a phone.
    expect(ArtworkGridGeometry.columnsFor(chosen: 2, width: 1032), 3);
    expect(ArtworkGridGeometry.columnsFor(chosen: 3, width: 1032), 5);
    expect(ArtworkGridGeometry.columnsFor(chosen: 1, width: 1376), 2);
    expect(ArtworkGridGeometry.columnsFor(chosen: 4, width: 1376), 8);
    expect(ArtworkGridGeometry.columnsFor(chosen: 5, width: 2400), 12);
    // Folders keep their own, larger minimum.
    expect(ArtworkGridGeometry.folderMinimum(402), 160);
    expect(ArtworkGridGeometry.columnsFor(chosen: 2, width: 1032, minimum: ArtworkGridGeometry.folderMinimum(1032)), 3);
  });

  test('dense preview uses the same proportional spacing and corners as artwork', () {
    final regular = ArtworkGridGeometry(width: 390, columns: 2, removesPadding: false);
    final preview = ArtworkGridGeometry(width: 390, columns: 6, removesPadding: false, maximumColumns: 10);
    expect(preview.count, 6);
    expect(preview.spacing, greaterThan(0));
    expect(preview.spacing, lessThan(regular.spacing));
    expect(preview.margin, greaterThan(0));
    expect(preview.margin, lessThan(regular.margin));
    final style = ArtworkCellStyle(width: preview.cellWidth);
    expect(preview.spacing, closeTo(style.inset(14), 0.001));
    expect(preview.margin, closeTo(style.inset(16), 0.001));
    expect(style.radius(12), closeTo(preview.cellWidth / 160 * 12, 0.001));
    final noPadding = ArtworkGridGeometry(width: 390, columns: 6, removesPadding: true, maximumColumns: 10);
    expect(noPadding.spacing, 0);
    expect(noPadding.margin, 0);
    expect(ArtworkCellStyle(width: noPadding.cellWidth, removesPadding: true).radius(12), 0);
  });

  testWidgets('real grid shrinks margins and becomes edge to edge', (tester) async {
    double? baselineMargin;
    for (final (columns, dense) in [(2, false), (5, false), (5, true)]) {
      final frames = <int, Rect>{};
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              width: 390,
              height: 900,
              child: CustomScrollView(
                slivers: [
                  ArtworkGridSliver(
                    itemCount: 10,
                    preferences: ArtworkGridPreferences(columns: columns, removesPadding: dense),
                    itemBuilder: (context, index, style) => AspectRatio(aspectRatio: 0.72, child: SizedBox(key: ValueKey(index))),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      final origin = tester.getTopLeft(find.byType(CustomScrollView));
      for (var index = 0; index < columns + 1; index++) {
        frames[index] = tester.getRect(find.byKey(ValueKey(index))).shift(-origin);
      }
      final first = frames[0]!, next = frames[1]!;
      final row = frames.values.where((frame) => (frame.top - first.top).abs() < 1).toList();
      expect(row.length, columns);
      if (columns == 2) {
        baselineMargin = first.left;
      } else if (!dense) {
        expect(first.left, greaterThan(0));
        expect(first.left, lessThan(baselineMargin!));
        expect(next.left - first.right, lessThan(14));
      } else {
        expect(first.left, closeTo(0, 0.6));
        expect(next.left, closeTo(first.right, 0.6));
        expect(row.map((frame) => frame.right).reduce((a, b) => a > b ? a : b), closeTo(390, 0.6));
      }
    }
  });

  testWidgets('rendered gallery metadata shrinks and can be removed without empty space', (tester) async {
    Future<Size> size(double width, {bool titles = true, bool artists = true}) async {
      await tester.pumpWidget(
        CupertinoApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              child: GalleryCardLayout(
                style: ArtworkCellStyle(width: width, showsTitle: titles, showsArtists: artists),
                title: 'A sample title that wraps across two lines',
                artists: 'Example artist',
                language: '',
                cover: const ColoredBox(color: Color(0xFF0000FF)),
              ),
            ),
          ),
        ),
      );
      return tester.getSize(find.byType(GalleryCardLayout));
    }

    final normal = (await size(170)).height - 170 / 0.72;
    final small = (await size(65)).height - 65 / 0.72;
    expect(small, lessThan(normal));
    expect((await size(65, titles: false, artists: false)).height, closeTo(65 / 0.72, 0.6));
    expect((await size(65, titles: false)).height, greaterThan(65 / 0.72));
    expect((await size(65, artists: false)).height, greaterThan(65 / 0.72));
  });

  testWidgets('card titles are one line, so cards side by side share one height', (tester) async {
    Future<double> height(String title) async {
      await tester.pumpWidget(
        CupertinoApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 120,
              child: GalleryCardLayout(
                style: const ArtworkCellStyle(width: 120),
                title: title,
                artists: 'Example artist',
                language: '',
                cover: const ColoredBox(color: Color(0xFF0000FF)),
              ),
            ),
          ),
        ),
      );
      return tester.getSize(find.byType(GalleryCardLayout)).height;
    }

    expect(await height('A very long sample title that would wrap across two or three lines'), closeTo(await height('Short'), 0.5));
  });

  // testFolderTilesAreSquareAtEveryWidth: Saved's folder tiles are squares in every mode, their
  // names inside the square.
  testWidgets('folder tiles are square at every width', (tester) async {
    Future<Size> size(double width, Widget Function(ArtworkCellStyle style) tile) async {
      await tester.pumpWidget(
        CupertinoApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              child: tile(ArtworkCellStyle(width: width)),
            ),
          ),
        ),
      );
      return tester.getSize(find.byType(AspectRatio).first);
    }

    for (final width in [120.0, 180.0, 240.0, 360.0]) {
      final comics = await size(
        width,
        (style) => FolderBentoFrame(color: 0xFF0A84FF, title: 'Folder', count: 3, style: style, cell: (index, text) => FolderBentoFrame.emptyCell(style, text)),
      );
      expect(comics.height, closeTo(width, 1), reason: 'width $width');
    }
    // Image and video folders are drawn by the same frame.
    final video = await size(200, (style) => VideoFolderCard(title: 'Travel', color: 0xFF34C759, items: const [], count: 0, style: style));
    expect(video.height, closeTo(200, 1));
    final server = await size(
      200,
      (style) => FolderBentoFrame(
        color: 0xFFFFCC00,
        title: 'Folder',
        count: 3,
        detail: 'Server',
        style: style,
        cell: (index, text) => FolderBentoFrame.emptyCell(style, text),
      ),
    );
    expect(server.height, closeTo(200, 1));
    expect(find.text('Server'), findsOneWidget, reason: 'the server takes the count’s place');
  });

  // testSavedGridGeometrySetsTheTileForEverythingOnTheTab: the folder grid sets the size of
  // everything else on Saved, and keeps the tablet rule: wider tiles, not more phone-sized ones.
  test('Saved grid geometry sets the tile for everything on the tab', () {
    final phone = ArtworkGridGeometry.folders(width: 402, chosen: 0, accessibility: false, removesPadding: false);
    expect(phone.count, 2);
    expect(phone.folderTile.width, phone.folderTile.height);
    expect(phone.folderTile.width, phone.cellWidth);
    final pad = ArtworkGridGeometry.folders(width: 1032, chosen: 0, accessibility: false, removesPadding: false);
    expect(pad.cellWidth, greaterThanOrEqualTo(240), reason: 'tablet folders keep their 240 pt minimum');
    expect(pad.count, 3);
    expect(pad.folderTile.width, pad.folderTile.height);
    expect(ArtworkGridGeometry.folders(width: 1032, chosen: 0, regular: false, accessibility: false, removesPadding: false).count, 5);
    final large = ArtworkGridGeometry.folders(width: 402, chosen: 3, accessibility: true, removesPadding: false);
    expect(large.count, 1, reason: 'accessibility sizes show one tile a row');
  });

  // A long Explore list lets go of its first lines and gains its page header without moving what is on screen.
  testWidgets('lines on screen stay put when lines before them go and a header comes', (tester) async {
    Finder row(int line) => find.byWidgetPredicate((widget) => widget is SizedBox && widget.key == ValueKey(line));
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final anchor = LinesInPlace();
    Widget grid(int first, {Widget? leading}) => Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: SizedBox(
          width: 390,
          height: 800,
          child: CustomScrollView(
            controller: controller,
            slivers: [
              const SliverToBoxAdapter(child: SizedBox(height: 60)),
              ArtworkGridSliver.lines(
                leading: leading,
                anchor: anchor,
                lineCount: (style) => 200 - first,
                findLine: (key, style) => key is ValueKey<int> && key.value >= first ? key.value - first : null,
                lineBuilder: (context, line, style) => SizedBox(key: ValueKey(first + line), height: 100 + (first + line) % 3 * 20),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 300)),
            ],
          ),
        ),
      ),
    );
    await tester.pumpWidget(grid(0));
    controller.jumpTo(9000);
    await tester.pump();
    final shown = [
      for (var line = 0; line < 200; line++)
        if (row(line).evaluate().isNotEmpty && tester.getRect(row(line)).overlaps(tester.getRect(find.byType(CustomScrollView)))) line,
    ];
    final before = {for (final line in shown) line: tester.getRect(row(line))};
    anchor.hold();
    await tester.pumpWidget(grid(40, leading: const SizedBox(height: 48, child: Text('Page 3'))));
    for (final line in shown) {
      expect(tester.getRect(row(line)), before[line], reason: 'line $line');
    }
    // Scrolling back up a little at a time reaches the header, then nothing above it.
    var lastTop = tester.getRect(row(shown.first)).top;
    for (var step = 0; step < 60 && find.text('Page 3').evaluate().isEmpty; step++) {
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 300));
      await tester.pump();
      if (row(shown.first).evaluate().isNotEmpty) {
        final top = tester.getRect(row(shown.first)).top;
        expect(top - lastTop, inInclusiveRange(0, 320), reason: 'a drag moves the lines by about its length');
        lastTop = top;
      }
    }
    await tester.pumpAndSettle();
    expect(find.text('Page 3'), findsOneWidget);
    expect(row(39), findsNothing);
    expect(tester.getTopLeft(row(40)).dy, greaterThan(tester.getTopLeft(find.text('Page 3')).dy));
  });
}
