// Ported from the shop-goods tests in native-ios/TEGNALTests/LabTests.swift and AddonTests.swift: where goods work, the app
// icons sold in the shop, the unboxing ceremony's timing, and since when someone has used TEGNAL.

import 'dart:convert';
import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/addons/addon_market.dart';
import 'package:tegnal/core/addons/addon_models.dart';
import 'package:tegnal/core/lab/lab_app_icon.dart';
import 'package:tegnal/core/lab/lab_course.dart';
import 'package:tegnal/core/lab/lab_goods.dart';
import 'package:tegnal/core/lab/lab_records.dart';
import 'package:tegnal/core/lab/lab_shop.dart';
import 'package:tegnal/core/lab/lab_store.dart';
import 'package:tegnal/core/lab/member_since.dart';
import 'package:tegnal/core/support/l10n.dart';
import 'package:tegnal/presentation/lab/lab_obtain_ceremony.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late LabCourse course;

  setUpAll(() async {
    course = await LabCourse.loadBundled();
    L10n.language = 'ko';
    L10n.table = (jsonDecode(File('assets/l10n/ko.json').readAsStringSync()) as Map).cast<String, String>();
  });

  LabShop decode(String items) =>
      LabShop.decode(utf8.encode('{"format": "tegnal-lab-shop", "schemaVersion": 1, "currency": "보석", "sections": [{"title": "x", "items": [$items]}]}'));

  test('goods say where they work, from their scope or their kind', () {
    expect(LabShop.builtIn.item(LabFeature.promptAnalyzer.item)?.goodsScope, LabGoodsScope.images, reason: 'The prompt analyzer is for image mode only');
    expect(LabShop.builtIn.item(LabStore.tagCourse)?.goodsScope, LabGoodsScope.learning);
    final list = decode('''
      {"id": "addon.a", "kind": "addon", "name": "A", "price": 400, "soon": true},
      {"id": "addon.b", "kind": "addon", "name": "B", "price": 400, "scope": "comics", "soon": true},
      {"id": "home.a", "kind": "home", "name": "H", "price": 800, "soon": true},
      {"id": "tickets.a", "kind": "ticket", "name": "T", "price": 100, "count": 10},
      {"id": "bot.a", "kind": "chatbot", "name": "C", "price": 100, "bot": "coach"},
      {"id": "later.a", "kind": "hologram", "name": "L", "price": 100},
      {"id": "later.b", "kind": "hologram", "name": "L", "price": 100, "scope": "video"}
    ''');
    expect(list.item('addon.a')?.goodsScope, LabGoodsScope.viewing);
    expect(list.item('addon.b')?.goodsScope, LabGoodsScope.comics);
    expect(list.item('home.a')?.goodsScope, LabGoodsScope.app);
    expect(list.item('tickets.a')?.goodsScope, LabGoodsScope.learning);
    expect(list.item('bot.a')?.goodsScope, LabGoodsScope.images, reason: "The chatbots live in image mode's settings");
    expect(list.item('later.a')?.goodsScope, isNull);
    expect(list.item('later.b')?.goodsScope, LabGoodsScope.video);
    for (final scope in LabGoodsScope.values) {
      expect(scope.title, isNot('lab.scope.${scope.name}'));
      expect(scope.note, isNot('lab.scope.${scope.name}.note'));
      expect(L10n.text('addon.scope.${scope.name}'), isNot('addon.scope.${scope.name}'));
    }
  });

  test('official add-ons say which mode they work in, falling back to their mode', () {
    Map<String, Object?> entry([Map<String, Object?> extra = const {}]) => {
      'id': 'tegnal.pack',
      'version': '1.0',
      'mode': 'images',
      'name': {'en': 'Pack'},
      'author': 'TEGNAL',
      'kinds': ['translations'],
      'size': 10,
      'sha256': 'a' * 64,
      ...extra,
    };
    expect(AddonListing.fromJson(entry())!.goodsScope, LabGoodsScope.images);
    expect(AddonListing.fromJson(entry({'mode': 'comics'}))!.goodsScope, LabGoodsScope.comics);
    expect(AddonListing.fromJson(entry({'scope': 'both'}))!.goodsScope, LabGoodsScope.viewing);
    expect(AddonListing.fromJson(entry({'mode': 'comics', 'scope': 'later'}))!.goodsScope, LabGoodsScope.comics);
    expect(LabGoodsScope.ofMode(AddonMode.images), LabGoodsScope.images);
  });

  test('the app icons are sold whatever list is read, and owning one is a purchase record', () {
    final offline = LabStore(course: course, records: LabMemoryRecords());
    for (final icon in LabAppIcon.values) {
      final item = offline.shop.item(icon.item)!;
      expect(item.supported, isTrue);
      expect(item.price, LabAppIcon.price);
      expect(item.goodsScope, LabGoodsScope.app);
      expect(item.appIcon, icon);
    }
    final named = decode('''
      {"id": "icon.gold", "kind": "icon", "icon": "gold", "name": "Gold", "price": 300},
      {"id": "icon.aurora", "kind": "icon", "icon": "aurora", "name": "Aurora", "price": 100}
    ''').withAppIcons();
    expect(named.item('icon.gold')?.price, 300, reason: "The list's own item wins");
    expect(named.items.where((item) => item.id == 'icon.gold'), hasLength(1));
    expect(named.item('icon.midnight'), isNotNull);
    expect(named.item('icon.aurora')?.supported, isFalse, reason: 'An icon this app does not carry asks for an update');
    expect(named.withAppIcons().items, hasLength(named.items.length));
    final records = LabMemoryRecords();
    final store = LabStore(course: course, records: records);
    store.engrave(course.episodes.first, failsHung: 0);
    final midnight = store.shop.item(LabAppIcon.midnight.item)!;
    expect(store.buy(midnight), LabBuyResult.bought);
    expect(store.buy(midnight), LabBuyResult.owned);
    expect(LabStore(course: course, records: records).owns(midnight.id), isTrue, reason: 'It syncs and is backed up like other purchases');
  });

  test('obtaining takes its time, and spends 보석 only once the work is done', () async {
    final store = LabStore(course: course, records: LabMemoryRecords());
    for (final episode in course.episodes.take(4)) {
      store.engrave(episode, failsHung: 0);
    }
    final violet = store.shop.item(LabAppIcon.violet.item)!;
    var watch = Stopwatch()..start();
    expect(await store.obtain(violet, (_) async {}, minimum: const Duration(milliseconds: 300)), LabBuyResult.bought);
    expect(watch.elapsed, greaterThanOrEqualTo(const Duration(milliseconds: 300)), reason: 'Nothing to fetch still takes the minimum');
    watch = Stopwatch()..start();
    final value = await LabObtain.run(() async {
      await Future<void>.delayed(const Duration(milliseconds: 400));
      return 7;
    }, minimum: const Duration(milliseconds: 50));
    expect(value, 7);
    expect(watch.elapsed, greaterThanOrEqualTo(const Duration(milliseconds: 400)), reason: 'Longer work is waited for');
    final balance = store.balance;
    final gold = store.shop.item(LabAppIcon.gold.item)!;
    watch = Stopwatch()..start();
    await expectLater(store.obtain(gold, (_) async => throw const AddonMarketError.offline(), minimum: const Duration(seconds: 5)), throwsA(isA<AddonMarketError>()));
    expect(watch.elapsed, lessThan(const Duration(seconds: 2)), reason: 'A failure is shown as soon as it happens');
    expect(store.balance, balance, reason: 'No 보석 were spent');
    expect(store.owns(gold.id), isFalse);
    var fetched = false;
    expect(await store.obtain(violet, (_) async => fetched = true, minimum: Duration.zero), LabBuyResult.owned);
    expect(fetched, isFalse, reason: 'Something that cannot be bought fetches nothing');
  });

  test('member since keeps the earliest believable date, only earlier, through records and starting over', () {
    final now = MemberSince.day(2027, 3, 1);
    final found = MemberSince.resolve([
      MemberEvidence(MemberSince.day(2019, 1, 1), MemberSource.install), // an imported date from before TEGNAL: ignored
      MemberEvidence(MemberSince.day(2099, 1, 1), MemberSource.learning), // a clock set ahead: ignored
      MemberEvidence(MemberSince.day(2026, 12, 2), MemberSource.saved),
      MemberEvidence(MemberSince.day(2026, 10, 20), MemberSource.backups),
    ], now);
    expect(found.date, MemberSince.day(2026, 10, 20));
    expect(found.source, MemberSource.backups);
    expect(MemberSince.resolve(const [], now), MemberEvidence(now, MemberSource.firstLaunch));
    expect(
      MemberSince.resolve([MemberEvidence(MemberSince.day(2026, 12, 2), MemberSource.install), MemberEvidence(MemberSince.day(2026, 12, 2), MemberSource.saved)], now).source,
      MemberSource.saved,
      reason: 'On a tie the stronger source names it',
    );
    expect(MemberTier.of(MemberSince.day(2026, 10, 20)), MemberTier.founder);
    expect(MemberTier.of(MemberSince.day(2026, 11, 9)), MemberTier.early);
    expect(MemberTier.of(MemberSince.day(2027, 11, 9)), MemberTier.member);
    final noon = 12 * 3600.0;
    expect(MemberSince.years(MemberSince.day(2026, 10, 20) + noon, MemberSince.day(2028, 10, 21) + noon), 2);
    expect(MemberSince.days(MemberSince.day(2026, 10, 20) + noon, MemberSince.day(2026, 10, 20) + noon), 1);
    expect(MemberSince.days(MemberSince.day(2026, 10, 20) + noon, MemberSince.day(2026, 10, 30) + noon), 11);
    final records = LabMemoryRecords();
    final store = LabStore(course: course, records: records);
    expect(store.noteMemberSince(MemberSince.day(2026, 11, 20)), isTrue);
    expect(store.noteMemberSince(MemberSince.day(2026, 12, 20)), isFalse, reason: 'A later date changes nothing');
    expect(store.noteMemberSince(MemberSince.day(2026, 10, 20)), isTrue);
    final row = records.all().firstWhere((record) => record.key == 'state:memberSince');
    expect(row.at, MemberSince.day(2026, 10, 20), reason: "The record's time is the date, which a sync merges to the earlier");
    expect(LabStore(course: course, records: records).progress.memberSince, MemberSince.day(2026, 10, 20));
    store.reset();
    expect(store.progress.memberSince, MemberSince.day(2026, 10, 20), reason: 'Starting learning mode over keeps it');
  });

  testWidgets('the ceremony waits, then opens on the item; a failure says no gems were spent', (tester) async {
    final item = LabAppIcon.gold.shopItem;
    var fail = true;
    await tester.pumpWidget(
      CupertinoApp(
        home: LabObtainCeremony(
          item: item,
          kind: LabObtainKind.purchase,
          perform: () async {
            await Future<void>.delayed(const Duration(milliseconds: 500));
            if (fail) throw const AddonMarketError.offline();
          },
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text(L10n.text('lab.obtain.wrapping')), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(const Key('lab.obtain.notCharged')), findsOneWidget);
    fail = false;
    await tester.tap(find.byKey(const Key('lab.obtain.retry')));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(seconds: 2));
    expect(find.byKey(const Key('lab.obtain.done')), findsOneWidget);
    expect(find.byKey(const Key('lab.obtain.continue')), findsOneWidget);
    expect(find.byKey(const Key('lab.scope.app')), findsOneWidget);
    // The rays keep turning; end the run.
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
