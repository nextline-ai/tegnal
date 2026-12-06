import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/storage/folder_arrangement.dart';
import 'package:tegnal/core/storage/media_arrangement.dart';
import 'package:tegnal/core/support/l10n.dart';
import 'package:tegnal/domain/models.dart';
import 'package:tegnal/presentation/works/saved_fast_scroll.dart';

Work _work(int id, String title, String artist, String saved) =>
    Work(galleryId: id, title: title, artists: artist, language: 'korean', type: 'manga', bookmarkedAt: saved);

void main() {
  test('a place along the list maps to a line and back', () {
    expect(FastScrollMap.index(0, 100), 0);
    expect(FastScrollMap.index(1, 100), 99);
    expect(FastScrollMap.index(0.5, 101), 50);
    expect(FastScrollMap.index(-3, 10), 0);
    expect(FastScrollMap.index(7, 10), 9);
    expect(FastScrollMap.index(double.nan, 10), 0);
    expect(FastScrollMap.index(0.7, 1), 0);
    expect(FastScrollMap.index(0.7, 0), 0);
    for (final count in [2, 7, 907, 6000]) {
      for (final index in [0, count ~/ 3, count ~/ 2, count - 1]) {
        expect(FastScrollMap.index(FastScrollMap.fractionOf(index, count), count), index);
      }
    }
  });

  test('the thumb follows the finger within its track', () {
    expect(FastScrollMap.thumbTop(0, track: 600, thumb: 46), 0);
    expect(FastScrollMap.thumbTop(1, track: 600, thumb: 46), 554);
    expect(FastScrollMap.thumbTop(2, track: 600, thumb: 46), 554);
    expect(FastScrollMap.fractionAt(23, track: 600, thumb: 46), 0);
    expect(FastScrollMap.fractionAt(577, track: 600, thumb: 46), 1);
    expect(FastScrollMap.fractionAt(300, track: 600, thumb: 46), closeTo(0.5, 0.001));
    expect(FastScrollMap.fractionAt(30, track: 40, thumb: 46), 0);
    final top = FastScrollMap.thumbTop(0.3, track: 600, thumb: 46);
    expect(FastScrollMap.fractionAt(top + 23, track: 600, thumb: 46), closeTo(0.3, 0.0001));
    expect(FastScrollMap.scrolled(offset: 2000, content: 4800, viewport: 800), 0.5);
    expect(FastScrollMap.scrolled(offset: 100, content: 500, viewport: 800), 0);
    expect(FastScrollMap.scrolled(offset: 9000, content: 4800, viewport: 800), 1);
    expect(FastScrollMap.isLong(content: 3000, viewport: 800), isFalse);
    expect(FastScrollMap.isLong(content: 3200, viewport: 800), isTrue);
    expect(FastScrollMap.isLong(content: 3200, viewport: 0), isFalse);
  });

  test('a screen reader steps by label, or by a twentieth', () {
    const labels = ['A', 'A', 'A', 'B', 'B', 'C', 'C', 'C', 'C', 'D'];
    String? heading(int index) => labels[index];
    expect(FastScrollMap.step(0, forward: true, count: 10, heading: heading), 3);
    expect(FastScrollMap.step(4, forward: true, count: 10, heading: heading), 5);
    expect(FastScrollMap.step(9, forward: true, count: 10, heading: heading), 9);
    expect(FastScrollMap.step(6, forward: false, count: 10, heading: heading), 3);
    expect(FastScrollMap.step(3, forward: false, count: 10, heading: heading), 0);
    expect(FastScrollMap.step(1, forward: false, count: 10, heading: heading), 0);
    String? counted(int index) => null;
    expect(FastScrollMap.step(0, forward: true, count: 400, heading: counted), 20);
    expect(FastScrollMap.step(10, forward: false, count: 400, heading: counted), 0);
    expect(FastScrollMap.step(395, forward: true, count: 400, heading: counted), 399);
    expect(FastScrollMap.step(0, forward: true, count: 5, heading: counted), 1);
  });

  test('initials as Contacts shows them, and months by language', () {
    expect(SavedScrollHeading.initial('apple'), 'A');
    expect(SavedScrollHeading.initial('  Émile'), 'E');
    expect(SavedScrollHeading.initial('이야기 3'), 'ㅇ');
    expect(SavedScrollHeading.initial('까치'), 'ㄱ');
    expect(SavedScrollHeading.initial('하늘'), 'ㅎ');
    expect(SavedScrollHeading.initial('123'), '#');
    expect(SavedScrollHeading.initial('[Circle] Title'), '#');
    expect(SavedScrollHeading.initial(''), '#');
    expect(SavedScrollHeading.initial('ねこ'), 'ね');
    addTearDown(() => L10n.language = 'en');
    L10n.language = 'en';
    expect(SavedScrollHeading.monthOfIso('2026-03-05T12:00:00Z'), 'Mar 2026');
    L10n.language = 'ko';
    expect(SavedScrollHeading.monthOfIso('2026-03-05T12:00:00Z'), '2026년 3월');
    L10n.language = 'ja';
    expect(SavedScrollHeading.monthOfIso('2026-03-05T12:00:00Z'), '2026年3月');
    expect(SavedScrollHeading.monthOfIso(null), isNull);
    expect(SavedScrollHeading.monthOfIso('2026'), isNull);
    expect(SavedScrollHeading.monthOfIso('2026-13-01'), isNull);
  });

  test('grouped rows are labelled by group, loose rows by the sort', () {
    final works = [
      _work(1, 'Summer 2', 'A', '2026-05-02T00:00:00Z'),
      _work(2, 'Lonely', '', '2026-04-02T00:00:00Z'),
      _work(3, 'Summer', 'A', '2026-03-02T00:00:00Z'),
      _work(4, 'Other', '', '2026-02-02T00:00:00Z'),
      _work(5, 'Third', '', '2026-01-02T00:00:00Z'),
    ];
    final lines = const FolderArrangement(sort: FolderSort.saved, grouping: FolderGrouping.auto).lines(works);
    final rows = WorkRow.rows(lines, 2);
    final entries = FastScrollEntries.workRows(rows, FolderSort.saved);
    expect(entries.count, rows.length);
    expect(entries.total, 5);
    expect(entries.before, [0, 2, 4]);
    expect(entries.title(0), 'A');
    expect(entries.title(1), SavedScrollHeading.monthOfIso('2026-04-02'));
    expect(entries.semanticsValue(0), 'A, ${entries.position(0)}');
    expect(entries.title(9), '');
    final destinations = SavedGroupDestination.workRows(rows);
    expect([for (final group in destinations) group.title], ['A']);
    expect(destinations.single.count, 2);
    expect(destinations.single.line, 0);
  });

  test('cards are labelled by what they are sorted by, a row at a time', () {
    final works = [
      _work(10, 'banana', 'Kim', '2026-05-02T00:00:00Z'),
      _work(11, 'apple', 'Lee', '2026-05-01T00:00:00Z'),
      _work(12, 'cherry', 'Park', '2026-04-01T00:00:00Z'),
    ];
    expect(FastScrollEntries.works(works, FolderSort.title).title(0), 'B');
    expect(FastScrollEntries.works(works, FolderSort.artist).title(1), 'Lee');
    final rows = FastScrollEntries.works(works, FolderSort.saved, columns: 2);
    expect(rows.count, 2);
    expect(rows.before, [0, 2]);
    expect(rows.title(1), SavedScrollHeading.monthOfIso('2026-04-01'));
    final read = FastScrollEntries.works(works, FolderSort.recentlyRead);
    expect(read.title(1), read.position(1));
    expect(read.position(1), L10n.text('fastScroll.count', ['2', '3']));
  });

  test('image and video rows use the folder sort', () {
    final items = [for (var index = 0; index < 7; index++) (id: 'i$index', artist: index < 3 ? 'maker' : 'solo$index', title: 'Title $index')];
    MediaFacts facts(({String id, String artist, String title}) item) => MediaFacts(artists: [item.artist], title: item.title);
    final arranged = const MediaArrangement(sort: MediaSort.saved, grouping: MediaGrouping.auto).arrange(items, facts: facts, id: (item) => item.id);
    final heading = FastScrollEntries.mediaHeading(arranged.items, MediaSort.title, facts: facts, id: (item) => item.id);
    final rows = MediaRow.rows(arranged.lines, 2, id: (item) => item.id);
    final entries = FastScrollEntries.mediaRows(rows, heading);
    expect(entries.title(0), 'maker');
    expect(entries.title(1), 'T');
    expect(entries.total, 7);
    expect([for (final group in SavedGroupDestination.mediaRows(rows)) group.count], [3]);
    final byArtist = FastScrollEntries.mediaItems(items, FastScrollEntries.mediaHeading(items, MediaSort.artist, facts: facts, id: (item) => item.id));
    expect(byArtist.title(4), 'solo4');
    final counted = FastScrollEntries.mediaItems(items, FastScrollEntries.mediaHeading(items, null, facts: facts, id: (item) => item.id));
    expect(counted.title(0), counted.position(0));
  });

  testWidgets('dragging the handle crosses a long list and says where it is', (tester) async {
    tester.view.physicalSize = const Size(1206, 2622);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final table = L10n.table;
    L10n.table = {...table, 'fastScroll.count': '%@ / %@'};
    addTearDown(() => L10n.table = table);
    final controller = ScrollController();
    addTearDown(controller.dispose);
    var built = 0;
    final source = FastScrollSource(
      key: () => 1,
      entries: () => FastScrollEntries(before: [for (var index = 0; index < 1000; index++) index], total: 1000, heading: (index) => 'Group ${index ~/ 100}'),
    );
    await tester.pumpWidget(
      CupertinoApp(
        home: Stack(
          children: [
            Positioned.fill(
              child: ListView.builder(
                controller: controller,
                itemCount: 1000,
                itemExtent: 100,
                itemBuilder: (context, index) {
                  built++;
                  return Text('Row $index');
                },
              ),
            ),
            Positioned.fill(child: FastScroller(controller: controller, source: source)),
          ],
        ),
      ),
    );
    await tester.pump();
    final handle = find.bySemanticsIdentifier('fastScroll');
    expect(handle, findsOneWidget);
    // Hidden until the list moves, as the system's indicator is.
    controller.jumpTo(300);
    await tester.pump();
    final strip = tester.getRect(handle);
    built = 0;
    final gesture = await tester.startGesture(Offset(strip.center.dx, strip.top + 23 + 300 / (100000 - 874) * (strip.height - 46)));
    await tester.pump();
    for (var step = 1; step <= 20; step++) {
      await gesture.moveTo(Offset(strip.center.dx, strip.top + strip.height * step / 20));
      await tester.pump();
    }
    expect(find.text('Group 9'), findsOneWidget, reason: 'the label beside the thumb names the place');
    await gesture.up();
    await tester.pump();
    expect(controller.offset, controller.position.maxScrollExtent);
    expect(find.text('Row 999'), findsOneWidget);
    // Only the rows on screen at each step are built, not the thousand in between.
    expect(built, lessThan(400));
    expect(tester.getSemantics(handle).value, contains('1,000 / 1,000'));
    await tester.pump(const Duration(seconds: 2));
  });
}
