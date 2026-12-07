// ignore_for_file: depend_on_referenced_packages
// Ported from native-ios/TEGNALTests/CombinedCatalogTests.swift: site-account favorites never lose
// works to a short read, a large removal, another device's choice or a sync cut short.
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:tegnal/core/content/combined_catalog.dart';
import 'package:tegnal/core/content/content_environment.dart';
import 'package:tegnal/core/content/gallery_content.dart';
import 'package:tegnal/core/content/keyed_catalog_source.dart';
import 'package:tegnal/core/content/keyed_work_extras.dart';
import 'package:tegnal/core/content/site_account.dart';
import 'package:tegnal/core/content/site_favorites_sync.dart';
import 'package:tegnal/core/storage/app_database.dart';
import 'package:tegnal/core/storage/folder_rules.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/core/sync/library_sync_adapter.dart';
import 'package:tegnal/core/sync/library_sync_record.dart';

import 'content_test_support.dart';

/// A website whose favorites the tests hand in; requests sent to it are only counted.
class _Website extends SiteContent {
  _Website(super.site);
  final sent = <FavoriteSiteChange>[];

  @override
  Future<AccountFavorites> accountFavoriteLists() async => throw StateError('The tests hand the website’s reads in');

  @override
  Future<void> changeAccountFavorite(int id, {required int category, required bool adds}) async => sent.add(FavoriteSiteChange(id, category, adds: adds));

  @override
  NativeGallery? cachedPreview(int id) => null;
}

FavoritePlace _category(int id) => FavoritePlace.category(id);
Map<int, Set<int>> _all(Iterable<int> ids, [int category = 0]) => {for (final id in ids) id: {category}};
Iterable<int> _range(int from, int to) => [for (var id = from; id <= to; id++) id];

void main() {
  test('a short read never stands for removals', () {
    final base = _all(_range(1, 6));
    expect(FavoriteSyncSafety.isShort(const AccountFavorites(categories: [], members: {1: {0}}, exclusive: true, complete: false), base), isTrue,
        reason: 'A read stopped at a limit');
    const empty = AccountFavorites(categories: [], members: {}, exclusive: true);
    expect(FavoriteSyncSafety.isShort(empty, base), isTrue, reason: 'Nothing read where the last sync knew six');
    expect(FavoriteSyncSafety.isShort(empty, _all([1, 2])), isFalse, reason: 'A few may really be gone');
    expect(FavoriteSyncSafety.isShort(const AccountFavorites(categories: [], members: {1: {0}}, exclusive: true), base), isFalse);

    expect(
      FavoriteSyncSafety.filled({1: {2}}, _all([1, 2]), exclusive: true),
      {1: {2}, 2: {0}},
      reason: 'A favorite in one category is where the read found it; one not read stays as it was',
    );
    expect(FavoriteSyncSafety.filled({1: {2}}, _all([1, 2]), exclusive: false), {1: {0, 2}, 2: {0}}, reason: 'Lists keep what the read missed');

    // Work 1 is gone from the read, work 2 from the library, work 3 was saved in the app.
    final remote = {2: {0}, 4: {0, 1}};
    final base2 = {1: {0}, 2: {0}, 4: {0, 1}};
    final plan = FavoriteSyncPlan.make(
      local: {1: {_category(0)}, 3: {_category(0)}, 4: {_category(0)}},
      remote: remote,
      base: base2,
      folders: {0, 1},
      unassigned: null,
      localOnly: {},
      exclusive: false,
    );
    expect(plan.local[1], isEmpty);
    expect(plan.site.any((change) => !change.adds), isTrue);
    final safe = FavoriteSyncSafety.withoutRemovals(plan, remote: remote, base: base2);
    expect(safe.local.containsKey(1), isFalse, reason: 'Nothing leaves the library');
    expect(safe.site.any((change) => !change.adds), isFalse, reason: 'Nothing leaves the website');
    expect(safe.site.any((change) => change.id == 4), isFalse, reason: 'A move that takes a work out of a list waits too');
    expect(safe.site, contains(const FavoriteSiteChange(3, 0, adds: true)), reason: 'Additions still go');
    expect(safe.settled[1], {0});
    expect(safe.settled[2], {0});
    expect(safe.settled[4], {0, 1});
    expect(plan.local[1], isEmpty, reason: 'The plan it came from is unchanged');
  });

  test('many removals wait for an answer given once', () {
    FavoriteSyncPlan plan({required int removing, required int of}) {
      final base = _all(_range(1, of));
      final remote = {for (final MapEntry(:key, :value) in base.entries) if (key > removing) key: value};
      return FavoriteSyncPlan.make(
        local: base.map((id, _) => MapEntry(id, {_category(0)})),
        remote: remote,
        base: base,
        folders: {0},
        unassigned: null,
        localOnly: {},
      );
    }

    expect(FavoriteSyncSafety.question(plan(removing: 9, of: 20), synced: 20, approved: null), isNull, reason: 'Fewer than ten go ahead');
    expect(FavoriteSyncSafety.question(plan(removing: 10, of: 41), synced: 41, approved: null), isNull, reason: 'Under a quarter go ahead');
    final question = FavoriteSyncSafety.question(plan(removing: 10, of: 40), synced: 40, approved: null);
    expect(question?.local, _range(1, 10).toSet());
    expect(question?.site, isEmpty);
    expect(FavoriteSyncSafety.question(plan(removing: 10, of: 40), synced: 40, approved: question), isNull, reason: "Agreed to, they aren't asked again");

    // Taken out of the library: the website side is weighed on its own.
    final base = _all(_range(1, 12));
    final gone = FavoriteSyncPlan.make(local: {}, remote: base, base: base, folders: {0}, unassigned: null, localOnly: {});
    expect(FavoriteSyncSafety.question(gone, synced: 12, approved: null)?.site.length, 12);

    // Only so many requests go in one sync: the rest of an approval waits for the next.
    final settled = _all([11, 12]);
    final approved = FavoriteRemovals(local: {99}, site: base.keys.toSet());
    final rest = FavoriteSyncSafety.remaining(approved, plan: gone, settled: settled, readInFull: true);
    expect(rest?.site, {11, 12});
    expect(rest?.local, isEmpty, reason: 'A full read made every removal from the library');
    expect(FavoriteSyncSafety.remaining(approved, plan: gone, settled: settled, readInFull: false)?.local, {99});
    expect(FavoriteSyncSafety.remaining(approved, plan: gone, settled: {}, readInFull: true), isNull);
  });

  test('keeping everything puts back what each side lost', () {
    // 1 is gone from the website, 2 from the library.
    final kept = FavoriteSyncSafety.keepingEverything(FavoriteRemovals(local: {1}, site: {2}), _all([1, 2, 3]));
    expect(kept, {3: {0}});
    final plan = FavoriteSyncPlan.make(
      local: {1: {_category(0)}, 3: {_category(0)}},
      remote: _all([2, 3]),
      base: kept,
      folders: {0},
      unassigned: null,
      localOnly: {},
    );
    expect(plan.site, [const FavoriteSiteChange(1, 0, adds: true)], reason: 'Sent back to the website');
    expect(plan.local, {2: {_category(0)}}, reason: 'Saved again in the library');
  });

  test('the record kept while sending sends again after an interruption', () {
    final remote = _all([1, 2]);
    Map<int, Set<FavoritePlace>> local() => {1: {_category(1)}, 2: {_category(0)}, 3: {_category(0)}};
    final plan = FavoriteSyncPlan.make(local: local(), remote: remote, base: remote, folders: {0, 1}, unassigned: null, localOnly: {});
    expect({for (final change in plan.site) change.id}, {1, 3});
    final before = FavoriteSyncSafety.beforeSending(plan.settled, plan: plan, remote: remote);
    expect(before, _all([1, 2]), reason: 'Works still to send are recorded as the website held them');
    // Cut short there: the next sync finds the library ahead and sends again rather than undoing it.
    final again = FavoriteSyncPlan.make(local: local(), remote: remote, base: before, folders: {0, 1}, unassigned: null, localOnly: {});
    expect(again.site, plan.site);
    expect(again.local, isEmpty);
  });

  test('works left alone travel to other devices and stay taken out', () {
    final a = MemoryPreferences(), b = MemoryPreferences();
    final first = SiteFavoriteFolders(a), second = SiteFavoriteFolders(b);
    const key = SiteFavoriteKeys.mangaKept;
    expect(key, 'manga.favoriteSyncKept');
    expect(SiteFavoriteKeys.booru.kept, 'booru.favoriteSyncKept');
    expect(LibrarySyncAdapter.commonPreferences, contains(key));
    expect(LibrarySyncAdapter.booruPreferences, contains(SiteFavoriteKeys.booruKept));
    const site = 'a.example.org';
    final day = DateTime.fromMillisecondsSinceEpoch(1800000000 * 1000);
    double at(int seconds) => day.add(Duration(seconds: seconds)).millisecondsSinceEpoch / 1000;
    Map<String, Object?>? record(Preferences preferences) => (preferences.object(key) as Map?)?.cast<String, Object?>();
    // Device sync carries the value as a property list, as the native app keeps it.
    void carry(Preferences from, Preferences to) {
      final data = BinaryPropertyList.encode({'value': from.object(key)!});
      to.set(key, (BinaryPropertyList.decode(data) as Map)['value']);
    }

    first.setState(SiteFavoriteState(ignored: {1, 2}), site, now: day);
    carry(a, b);
    final other = SiteFavoriteState(ignored: {3});
    second.mergeKept(other, site, now: day.add(const Duration(seconds: 10)));
    expect(other.ignored, {1, 2, 3}, reason: 'What one device left alone, the other leaves alone too');
    second.setState(other, site, now: day.add(const Duration(seconds: 20)));
    expect((record(b)?[site] as Map?)?['1'], at(0), reason: 'A choice merged in keeps its time');
    expect((record(b)?[site] as Map?)?['3'], at(10), reason: "This device's own is added to the record");

    // Put in a category's folder on the second device: no longer left alone, and the first follows.
    other.ignored.remove(2);
    second.setState(other, site, now: day.add(const Duration(seconds: 30)));
    carry(b, a);
    final back = first.state(site)!;
    first.mergeKept(back, site, now: day.add(const Duration(seconds: 40)));
    expect(back.ignored, {1, 3}, reason: "Taken out on one device, it doesn't come back from another's copy");
    first.setState(back, site, now: day.add(const Duration(seconds: 50)));
    expect((record(a)?[site] as Map?)?['2'], -at(30));
  });

  test('a dictionary preference is kept and read back, as device sync applies one', () async {
    SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty();
    final preferences = await AppPreferences.load();
    final record = {
      'a.example.org': {'1': 1800000000.0, '2': -1800000030.0},
    };
    preferences.defaults.set(SiteFavoriteKeys.mangaKept, record);
    expect(preferences.defaults.object(SiteFavoriteKeys.mangaKept), record);
    final folders = SiteFavoriteFolders(preferences.defaults);
    final state = SiteFavoriteState();
    folders.mergeKept(state, 'a.example.org');
    expect(state.ignored, {1});
  });

  test('sync states keep a question and an approval', () {
    final state = SiteFavoriteState(
      pendingRemovals: FavoriteRemovals(local: {3, 1}, alerted: true),
      approvedRemovals: FavoriteRemovals(site: {7}),
    );
    final read = SiteFavoriteState.fromJson(state.toJson())!;
    expect(read.pendingRemovals, FavoriteRemovals(local: {1, 3}, alerted: true));
    expect(read.approvedRemovals, FavoriteRemovals(site: {7}));
    expect(SiteFavoriteState.fromJson({'folders': <String, Object?>{}})!.pendingRemovals, isNull);
  });

  test("a favorites category whose count isn't shown is still read", () {
    const page = '''
<div class="fp" onclick="document.location='https://keyed.example/favorites.php?favcat=0'"><div class="i" title="Favorites 0"></div><div>Favorites 0</div></div>
<div class="fp" onclick="document.location='https://keyed.example/favorites.php?favcat=1'"><div>0</div><div class="i" title="Later"></div><div>Later</div></div>
''';
    final categories = KeyedCatalogSource.favoriteCategoriesIn(page);
    expect(categories, const [
      FavoriteCategory(id: 0, name: 'Favorites 0', count: FavoriteCategory.unknownCount),
      FavoriteCategory(id: 1, name: 'Later', count: 0),
    ]);
  });

  group('the comics website sync end to end', () {
    const host = 'keyed.example';
    late AppDatabase database;
    late SiteFavoritesSync sync;
    late SiteFavoriteFolders store;
    late _Website website;

    setUp(() {
      final preferences = resetContent(site: host);
      database = AppDatabase.inMemory(preferences: AppPreferences.memory());
      store = SiteFavoriteFolders(MemoryPreferences());
      website = _Website(host);
      sync = SiteFavoritesSync(
        database: database,
        content: ContentEnvironment(browserPreferences: preferences),
        storeOverride: store,
        siteContent: (_) => website,
      );
      expect(SiteAccount.signIn(const [SiteCookie(name: 'ipb_member_id', value: '7'), SiteCookie(name: 'ipb_pass_hash', value: 'x')], host: host), isTrue);
    });

    test('works stay through short reads, large removals and deleted categories', () async {
      final category = database.createFolder(name: 'Favorites 0').id!, mine = database.createFolder(name: 'Mine').id!;
      // 1 is in the category's folder and the person's own; 2 is only in their own (the category
      // kept for other folders, 5); 3–40 only in the category's folder.
      database.upsertWork(galleryId: 2, folderId: mine, site: host);
      for (final id in [1, ..._range(3, 40)]) {
        database.upsertWork(galleryId: id, folderId: category, site: host);
      }
      database.addWork(1, mine);
      store.setState(
        SiteFavoriteState(
          folders: {0: database.identityOfFolder(category)},
          unassigned: 5,
          exclusive: true,
          baseline: {for (final id in _range(1, 40)) id: {id == 2 ? 5 : 0}},
          lastPull: DateTime.now(),
        ),
        host,
      );
      AccountFavorites read(Iterable<int>? ids, {bool complete = true, List<int> categories = const [0]}) => AccountFavorites(
        categories: [for (final id in [...categories, 5]) FavoriteCategory(id: id, name: 'Favorites $id', count: id == 5 ? 0 : 1)],
        members: {for (final id in ids ?? const <int>[]) id: {id == 2 ? 5 : categories.first}},
        exclusive: true,
        complete: complete,
      );
      Set<int> saved() => database.galleryIDsInFolder(category).toSet();

      // A: an empty read where forty were, and a read stopped at its limit, remove nothing.
      await sync.sync(host, remote: read(null));
      expect(saved().length, 39, reason: 'An empty read is not forty removals');
      expect(database.getWork(2), isNotNull);
      await sync.sync(host, remote: read(_range(1, 5), complete: false));
      expect(saved().length, 39, reason: 'A read cut short is not thirty-five removals');
      expect(store.state(host)?.baseline?.length, 40);

      // D: gone from the website, a work in a category's folder and the person's own leaves only the
      // category's; one only in their own folders, and one only in the category's, leave the library.
      await sync.sync(host, remote: read(_range(6, 40)));
      expect(saved(), _range(6, 40).toSet());
      expect(database.getWork(1), isNotNull, reason: "Kept in a folder of the person's own");
      expect(database.folderIDs(1), [mine]);
      expect(store.state(host)?.localOnly.contains(1), isTrue, reason: 'and in the app only from then on');
      expect(database.getWork(2), isNull, reason: "Only in the person's own folders, it follows the website's category for other folders");
      expect(database.getWork(3), isNull, reason: "Only in the category's folder, it follows the website");
      final next = await sync.sync(host, remote: read(_range(6, 40)));
      expect(next?.site, isEmpty, reason: "It isn't sent back to the website");

      // B: twenty of thirty-five gone at once waits for an answer, alerted once.
      final held = await sync.sync(host, remote: read(_range(6, 20)));
      expect(held, isNull);
      expect(saved().length, 35, reason: 'Nothing is removed while the sync waits');
      expect(sync.removalAlert?.removals.local, _range(21, 40).toSet());
      expect(sync.removalQuestion(host)?.removals.local.length, 20);
      sync.removalAlert = null;
      await sync.sync(host, pull: false);
      await sync.sync(host, remote: read(_range(6, 20)));
      expect(sync.removalAlert, isNull, reason: "The same question isn't alerted twice");
      expect(saved().length, 35);
      expect(website.sent, isEmpty, reason: 'Nothing is sent while the sync waits');
      await sync.answerRemovals(host, remove: true, remote: read(_range(6, 20)));
      expect(saved(), _range(6, 20).toSet(), reason: 'Agreed to, the removals are made');
      expect(sync.removalQuestion(host), isNull);
      await sync.sync(host, remote: read(_range(6, 20)));
      expect(store.state(host)?.pendingRemovals, isNull, reason: 'and not asked about again');
      expect(store.state(host)?.approvedRemovals, isNull);

      // Twelve taken out of the library at once: kept, they come back from the website.
      for (final id in _range(6, 17)) {
        database.deleteWork(id);
      }
      final waiting = await sync.sync(host, pull: false);
      expect(waiting, isNull);
      expect(sync.removalQuestion(host)?.removals.site.length, 12);
      expect(website.sent, isEmpty);
      await sync.answerRemovals(host, remove: false, remote: read(_range(6, 20)));
      expect(saved(), _range(6, 20).toSet(), reason: 'Keeping everything saves them again');
      expect(store.state(host)?.pendingRemovals, isNull);
      expect(website.sent, isEmpty);

      // D: a category deleted on the website unlinks its folder, which keeps its works.
      await sync.sync(host, remote: read(_range(18, 20), categories: [1]));
      expect(store.state(host)?.folders.containsKey(0), isFalse);
      expect(database.galleryIDsInFolder(category).toSet().intersection(_range(6, 17).toSet()), _range(6, 17).toSet());
      expect(database.getWork(6), isNotNull);
      expect(website.sent.where((change) => !change.adds), isEmpty, reason: 'Nothing leaves the website either');
    });

    test('removals agreed to on the website side are sent, and the record waits for the requests', () async {
      final category = database.createFolder(name: 'Favorites 0').id!;
      for (final id in _range(1, 12)) {
        database.upsertWork(galleryId: id, folderId: category, site: host);
      }
      store.setState(
        SiteFavoriteState(
          folders: {0: database.identityOfFolder(category)},
          exclusive: true,
          baseline: _all(_range(1, 12)),
          lastPull: DateTime.now(),
        ),
        host,
      );
      for (final id in _range(1, 11)) {
        database.deleteWork(id);
      }
      expect(await sync.sync(host, pull: false), isNull);
      expect(sync.removalAlert?.removals.site.length, 11);
      expect(sync.removalAlert?.name, host);
      await sync.answerRemovals(
        host,
        remove: true,
        remote: AccountFavorites(categories: const [FavoriteCategory(id: 0, name: 'Favorites 0', count: 12)], members: _all(_range(1, 12)), exclusive: true),
      );
      expect({for (final change in website.sent) change.id}, _range(1, 11).toSet(), reason: 'Agreed to, they leave the website');
      expect(website.sent.every((change) => !change.adds), isTrue);
      expect(store.state(host)?.baseline, {12: {0}});
      expect(store.state(host)?.approvedRemovals, isNull);
      expect(sync.removalAlert, isNull);
    });
  });
}
