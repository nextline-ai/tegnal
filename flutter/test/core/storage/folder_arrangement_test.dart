// Ported from FolderArrangementTests in native-ios/TEGNALTests/FolderRuleTests.swift.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/storage/app_database.dart';
import 'package:tegnal/core/storage/folder_arrangement.dart';
import 'package:tegnal/core/storage/folder_rules.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/domain/models.dart';

Work work(int id, String title, {String? artists, String? groups, String? series, String? saved, String? read}) => Work(
  id: id,
  galleryId: id,
  title: title,
  artists: artists,
  groups: groups,
  series: series,
  bookmarkedAt: saved ?? '2026-11-${(id % 28 + 1).toString().padLeft(2, '0')}T00:00:00Z',
  lastOpenedAt: read,
);

List<int> ids(Iterable<Work> works) => [for (final work in works) work.galleryId];

void main() {
  test('story title drops parts and notes', () {
    const story = FolderArrangement.storyTitle;
    expect(story('[Circle (Artist)] Summer Days 2 [Korean]'), 'Summer Days');
    expect(story('Summer Days Vol.3 | 여름날 3'), 'Summer Days');
    expect(story('Summer Days'), 'Summer Days');
    expect(story('夏の日 後編'), '夏の日');
    expect(story('夏の日 第三話'), '夏の日');
    expect(story('夏の日2'), '夏の日');
    expect(story('Days II'), 'Days');
    expect(story('여름날 3권'), '여름날');
    // A word that ends like a numeral stays whole.
    expect(story('Sex Ed'), 'Sex Ed');
    expect(story('Relax'), 'Relax');
    expect(story('天下'), '天下');
  });

  test("artist group takes its newest work's place", () {
    // Newest save first, as the library reads them: a new work by A brings A's older works up.
    final works = [
      work(5, 'New', artists: 'A'),
      work(4, 'Loose', artists: 'B'),
      work(3, 'Old 1', artists: 'A'),
      work(2, 'Other', artists: 'C'),
      work(1, 'Old 2', artists: 'A, D'),
    ];
    final lines = const FolderArrangement(grouping: FolderGrouping.artist).lines(works);
    expect(lines, hasLength(2));
    expect(lines[0].group?.title, 'A');
    expect(ids(lines[0].works), [5, 3, 1]);
    expect(lines[1].group, isNull);
    expect(ids(lines[1].works), [4, 2]);
    expect(lines.expand((line) => line.works).length, works.length);
  });

  test('story group reads from the first part', () {
    final works = [
      work(9, 'Summer Days 3', artists: 'A'),
      work(8, 'Summer Days 3', artists: 'B'),
      work(7, 'Summer Days', artists: 'A'),
      work(6, 'Summer Days 2', artists: 'A'),
      work(5, 'Winter', artists: 'A'),
    ];
    final lines = const FolderArrangement(grouping: FolderGrouping.story).lines(works);
    expect(lines.first.group, isNotNull);
    expect(ids(lines.first.works), [7, 6, 9]);
    // Another artist's work of the same name is not part of the story.
    expect(ids(lines.skip(1).expand((line) => line.works)), [8, 5]);
  });

  test('series group skips original', () {
    final works = [work(3, 'X', series: 'original'), work(2, 'Y', series: 'original'), work(1, 'Z', series: 'Some Show')];
    final lines = const FolderArrangement(grouping: FolderGrouping.series).lines(works);
    expect(lines, hasLength(1));
    expect(lines[0].group, isNull);
  });

  test('sorts', () {
    final works = [
      work(3, 'Part 10', artists: 'beta', read: '2026-11-20T00:00:00Z'),
      work(2, 'Part 2', artists: 'Alpha'),
      work(1, 'Part 1', read: '2026-11-25T00:00:00Z'),
    ];
    expect(ids(FolderArrangement.sorted(works, FolderSort.title)), [1, 2, 3]);
    expect(ids(FolderArrangement.sorted(works, FolderSort.artist)), [2, 3, 1]);
    expect(ids(FolderArrangement.sorted(works, FolderSort.recentlyRead)), [1, 3, 2]);
    expect(ids(FolderArrangement.sorted(works, FolderSort.savedOldest)), [1, 2, 3]);
  });

  test('rows cut loose works and keep groups whole', () {
    final works = [for (var n = 1; n <= 7; n++) work(10 - n, 'W$n', artists: n <= 3 ? 'A' : 'B$n')];
    final rows = WorkRow.rows(const FolderArrangement(grouping: FolderGrouping.artist).lines(works), 2);
    expect([for (final row in rows) row.id], [9, 6, 4]);
    expect(rows[0].contains(7), isTrue);
    expect(rows[2].contains(3), isTrue);
  });

  test('choice is kept per folder and goes with the folder', () {
    final database = AppDatabase.inMemory(preferences: AppPreferences.memory());
    final folder = database.createFolder(name: 'Arranged');
    expect(database.arrangement(folder.id), const FolderArrangement());
    const chosen = FolderArrangement(sort: FolderSort.artist, grouping: FolderGrouping.story);
    database.setArrangement(chosen, folder.id);
    expect(database.arrangement(folder.id), chosen);
    expect(database.arrangement(null), const FolderArrangement());

    int count() => database.dbWriter.read((db) => db.value<int>("SELECT COUNT(*) FROM library_order WHERE key GLOB 'folder_view.*'") ?? 0);
    final before = count();
    database.setArrangement(const FolderArrangement(), folder.id);
    expect(count(), before - 1, reason: 'the default keeps no row');
    database.setArrangement(chosen, folder.id);
    database.deleteFolder(folder.id!);
    expect(count(), before - 1);
  });

  test("the row is iOS's: folder_view.<sync id> with the raw values", () {
    final database = AppDatabase.inMemory(preferences: AppPreferences.memory());
    final folder = database.createFolder(name: 'Arranged');
    database.setArrangement(const FolderArrangement(sort: FolderSort.recentlyRead, grouping: FolderGrouping.series), folder.id);
    database.setArrangement(const FolderArrangement(sort: FolderSort.savedOldest), null);
    final identity = database.identityOfFolder(folder.id!);
    final rows = database.dbWriter.read(
      (db) => {
        for (final row in db.rows("SELECT key, value FROM library_order WHERE key GLOB 'folder_view.*'"))
          row['key'] as String: jsonDecode(utf8.decode(row['value'] as List<int>)),
      },
    );
    expect(rows, {
      'folder_view.$identity': {'sort': 'recentlyRead', 'grouping': 'series'},
      'folder_view.all': {'sort': 'savedOldest', 'grouping': 'artist'},
    });
  });

  test("group page holds every work of the group", () {
    final works = [for (var n = 1; n <= 30; n++) work(100 - n, 'Story $n', artists: n.isEven ? 'A' : 'B$n')];
    const arrangement = FolderArrangement(grouping: FolderGrouping.artist);
    final layout = WorksLayout.make(scope: works, arrangement: arrangement);
    final groups = layout.lines.map((line) => line.group).nonNulls.toList();
    expect(groups, hasLength(1), reason: 'one group of A');
    final group = groups.single;
    expect(group.works, hasLength(15));
    final page = WorksLayout.make(scope: works, arrangement: arrangement, page: group.page);
    expect(ids(page.works), ids(group.works));
    expect(page.lines, isEmpty, reason: "a group's page is a plain grid");
    // Every work is shown once, in the order the viewer pages through them.
    expect(ids(layout.works).toSet(), hasLength(works.length));
  });

  test('a layout made on another isolate keeps the screen\'s own works', () async {
    final works = [for (var n = 1; n <= 30; n++) work(100 - n, 'Story $n', artists: n.isEven ? 'A' : 'B$n')];
    const arrangement = FolderArrangement(grouping: FolderGrouping.artist);
    final here = WorksLayout.make(scope: works, arrangement: arrangement);
    final there = await WorksLayout.compute(scope: works, arrangement: arrangement);
    expect(ids(there.works), ids(here.works));
    expect([for (final line in there.lines) line.id], [for (final line in here.lines) line.id]);
    expect(identical(there.works.first, works.firstWhere((work) => work.galleryId == there.works.first.galleryId)), isTrue);
  });

  test('natural keys order numbers by value', () {
    final titles = ['Part 10', 'part 2', 'Part 1', 'Ｐａｒｔ ３', 'Part 02b'];
    titles.sort((a, b) => FolderArrangement.naturalKey(a).compareTo(FolderArrangement.naturalKey(b)));
    expect(titles, ['Part 1', 'part 2', 'Part 02b', 'Ｐａｒｔ ３', 'Part 10']);
  });

  test('large folder lays out quickly', () {
    final works = [
      for (var index = 0; index < 6000; index++)
        work(1000000 + index, '이야기 ${index % 1200} ${index ~/ 1200 + 1}', artists: index % 3 == 0 ? '작가 ${index % 7}' : '작가 ${100 + index % 900}'),
    ];
    // Twenty layouts of 6,000 works, each off the UI isolate in the app; well under a second each.
    final watch = Stopwatch()..start();
    for (final sort in FolderSort.values) {
      for (final grouping in FolderGrouping.values) {
        WorksLayout.make(
          scope: works,
          arrangement: FolderArrangement(sort: sort, grouping: grouping),
        );
      }
    }
    expect(watch.elapsed, lessThan(const Duration(seconds: 10)));
  });

  // testFoldersGroupByArtistUnlessTheyChoseOtherwise.
  test('folders group by artist unless they chose otherwise', () {
    expect(const FolderArrangement().grouping, FolderGrouping.artist);
    // A folder whose choice is the default reads, unsorted and ungrouped, only when it says so.
    expect(const FolderArrangement().isPlain, isFalse);
    expect(const FolderArrangement(sort: FolderSort.saved, grouping: FolderGrouping.none).isPlain, isTrue);
    final works = [work(3, 'X', artists: 'A'), work(2, 'Y', artists: 'A'), work(1, 'Z', artists: 'B')];
    expect(WorksLayout.make(scope: works, arrangement: const FolderArrangement()).lines, isNotEmpty);
    // A row with no grouping in it reads as the default, as iOS decodes it.
    expect(FolderArrangement.fromJson({'sort': 'title'}), const FolderArrangement(sort: FolderSort.title));
  });

  // testWorksWithoutArtistOrCircleStayLoose.
  test('works without artist or circle stay loose', () {
    final works = [work(4, 'A1', artists: 'A'), work(3, 'Nobody 1'), work(2, 'Nobody 2', artists: 'anonymous'), work(1, 'A2', artists: 'A')];
    final lines = const FolderArrangement(grouping: FolderGrouping.artist).lines(works);
    expect(lines, hasLength(2));
    expect(ids(lines[0].group!.works), [4, 1]);
    // No group of works by nobody named: they stay where they are, in the order saved.
    expect(lines[1].group, isNull);
    expect(ids(lines[1].works), [3, 2]);
    expect(lines.any((line) => line.id.contains(FolderArrangement.unknownArtistKey)), isFalse);
  });

  // testWorksWithoutAnArtistGroupUnderTheirCircle.
  test('works without an artist group under their circle', () {
    final works = [
      work(5, 'C1', groups: 'Circle'),
      work(4, 'Other', artists: 'B'),
      work(3, 'C2', artists: 'unknown', groups: 'circle'),
      work(2, 'Lone', groups: 'Solo Circle'),
      work(1, 'C3', groups: 'Circle, Second'),
    ];
    final lines = const FolderArrangement(grouping: FolderGrouping.artist).lines(works);
    final group = lines.first.group!;
    expect(group.title, 'Circle');
    expect(ids(group.works), [5, 3, 1]);
    // One work of a circle makes no group, as one work of an artist makes none.
    expect(ids(lines.skip(1).expand((line) => line.works)), [4, 2]);
    expect(ids(FolderArrangement.members(group.page, works, FolderSort.saved)), [5, 3, 1]);
    // A work that names an artist groups under the artist, not its circle.
    expect(work(9, 'X', artists: 'A', groups: 'Circle').folderArtistNames, ['A']);
  });

  // testCircleAndArtistOfTheSameNameShareAGroup.
  test('a circle and an artist of the same name share a group', () {
    final works = [
      work(4, 'By name', artists: 'Same Name'),
      work(3, 'By circle', groups: 'same  name'),
      work(2, 'Else', groups: 'Different'),
      work(1, 'Else 2', artists: 'Another'),
    ];
    final lines = const FolderArrangement(grouping: FolderGrouping.artist).lines(works);
    final group = lines.first.group!;
    expect(ids(group.works), [4, 3]);
    expect(group.title, 'Same Name');
    expect(lines, hasLength(2), reason: 'a circle and an artist of different names stay apart');
  });

  // testArtistSortUsesTheCircleWhenNoArtistIsNamed.
  test('artist sort uses the circle when no artist is named', () {
    final works = [work(4, 'Nobody'), work(3, 'Z work', artists: 'Zed'), work(2, 'Circle work', groups: 'Beta'), work(1, 'A work', artists: 'Alpha')];
    // Alpha, Beta (a circle), Zed, then the work with neither, last as before.
    expect(ids(FolderArrangement.sorted(works, FolderSort.artist)), [1, 2, 3, 4]);
  });

  test('a layout made on another isolate leaves works without an artist loose', () async {
    final works = [for (var n = 1; n <= 6; n++) work(100 - n, 'W$n', artists: n.isEven ? 'A' : null)];
    final there = await WorksLayout.compute(scope: works, arrangement: const FolderArrangement());
    expect([for (final line in there.lines) line.group?.title], [null, 'A', null]);
    expect(ids(there.lines[0].works), [99]);
    expect(ids(there.lines[2].works), [97, 95]);
  });

  test('unknown choice from a newer version reads as default', () {
    final data = utf8.encode('{"sort":"someday","grouping":"artist"}');
    expect(FolderArrangement.decode(data), const FolderArrangement(sort: FolderSort.saved, grouping: FolderGrouping.artist));
  });
}
