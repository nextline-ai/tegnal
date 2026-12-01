import 'dart:convert';
import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/storage/folder_arrangement.dart';
import 'package:tegnal/core/support/l10n.dart';
import 'package:tegnal/domain/models.dart';
import 'package:tegnal/presentation/library/folder_arrangement_views.dart';
import 'package:tegnal/presentation/works/artwork_grid.dart';

void main() {
  setUp(() {
    L10n.language = 'ko';
    L10n.table = (jsonDecode(File('assets/l10n/ko.json').readAsStringSync()) as Map).cast<String, String>();
  });
  tearDown(() {
    L10n.language = 'en';
    L10n.table = const {};
  });

  WorkGroup group(int count) => WorkGroup(
    id: 'artist.a',
    grouping: FolderGrouping.artist,
    key: 'a',
    title: 'A',
    works: [for (var id = 1; id <= count; id++) Work(id: id, galleryId: id, title: 'Work $id', artists: 'A', bookmarkedAt: '2026-11-0${id % 9 + 1}T00:00:00Z')],
  );

  Future<void> pump(WidgetTester tester, WorkGroup group, {List<WorkGroup>? opened}) => tester.pumpWidget(
    CupertinoApp(
      home: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 390,
          child: WorkGroupStrip(
            group: group,
            style: const ArtworkCellStyle(width: 120),
            open: () => opened?.add(group),
            card: (work, style) => SizedBox(height: 160, child: Text('card ${work.galleryId}')),
          ),
        ),
      ),
    ),
  );

  testWidgets('a strip lays out its first 20 works and a More tile for the rest', (tester) async {
    final opened = <WorkGroup>[];
    await pump(tester, group(25), opened: opened);
    expect(find.text('card 20', skipOffstage: false), findsOneWidget);
    expect(find.text('card 21', skipOffstage: false), findsNothing);
    expect(find.text(L10n.text('folder.group.more'), skipOffstage: false), findsOneWidget);
    expect(find.text(L10n.text('folder.group.moreCount', ['5']), skipOffstage: false), findsOneWidget);
    await tester.tap(find.text('A'));
    expect(opened, hasLength(1), reason: 'the heading opens the group page');
  });

  testWidgets('a short group has no More tile', (tester) async {
    await pump(tester, group(3));
    expect(find.text('card 3'), findsOneWidget);
    expect(find.text(L10n.text('folder.group.more'), skipOffstage: false), findsNothing);
  });

  test('the caption counts the works and says when the newest was saved', () {
    final caption = WorkGroupStrip.caption(group(1200), now: DateTime.utc(2026, 11, 12));
    expect(caption, startsWith('1,200'));
    expect(caption, endsWith(L10n.text('folder.group.lastSaved', ['3일 전'])));
  });

  testWidgets('the skeleton pulses in place of the works and says it is loading', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      const CupertinoApp(
        home: CustomScrollView(slivers: [WorksSkeletonSliver(preferences: ArtworkGridPreferences())]),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.bySemanticsLabel(L10n.text('Loading')), findsOneWidget);
    expect(find.byType(AspectRatio), findsWidgets, reason: 'grey cards, built lazily like the grid');
    semantics.dispose();
  });
}
