import 'dart:io';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/content/reading_queue.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/presentation/content/reading_queue_views.dart';
import 'package:tegnal/presentation/design/glass.dart';
import 'package:tegnal/presentation/navigation/app_state.dart';
import 'package:tegnal/presentation/navigation/root_tab_view.dart';

void main() {
  late Directory covers;
  setUp(() => covers = Directory.systemTemp.createTempSync('root-tabs'));
  tearDown(() {
    if (covers.existsSync()) covers.deleteSync(recursive: true);
  });

  testWidgets('Up Next steps aside in Settings and leaves its rows their room', (tester) async {
    final queue = ReadingQueue(MemoryPreferences(), covers: covers)..add(const ReadingQueueItem(id: 1, title: 'Work 1', artists: '', details: ''));
    final state = AppState();
    final insets = <AppTab, double>{};
    Widget page(AppTab tab) => Builder(
      builder: (context) {
        insets[tab] = ReadingQueueInset.of(context);
        return const SizedBox.expand();
      },
    );
    await tester.pumpWidget(
      CupertinoApp(
        home: RootTabView(state: state, queue: queue, pages: {for (final tab in AppTab.values) tab: page(tab)}),
      ),
    );
    await tester.pumpAndSettle();
    double opacity() => tester.widget<AnimatedOpacity>(find.ancestor(of: find.byType(ReadingQueueBar), matching: find.byType(AnimatedOpacity)).first).opacity;
    expect(opacity(), 1, reason: 'The bar shows in the library');
    expect(insets[AppTab.folders], greaterThan(0));
    expect(insets[AppTab.settings], 0, reason: 'Settings rows are not held clear of a bar that is not there');

    state.tab = AppTab.settings;
    await tester.pumpAndSettle();
    expect(opacity(), 0, reason: 'The bar does not cover Settings');
    expect(tester.widget<IgnorePointer>(find.ancestor(of: find.byType(ReadingQueueBar), matching: find.byType(IgnorePointer)).first).ignoring, isTrue);

    state.tab = AppTab.works;
    await tester.pumpAndSettle();
    expect(opacity(), 1, reason: 'It comes back on the other tabs');
  });

  Future<void> pumpTabs(WidgetTester tester, Size size, {AppTab tab = AppTab.folders}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final state = AppState()..tab = tab;
    await tester.pumpWidget(
      CupertinoApp(
        home: RootTabView(state: state, pages: {for (final tab in AppTab.values) tab: const SizedBox.expand()}),
      ),
    );
    await tester.pumpAndSettle();
  }

  Rect smartCircle(WidgetTester tester) => tester.getRect(find.byWidgetPredicate((widget) => widget is Glass && widget.shape is CircleBorder));

  testWidgets('Upright, the tabs keep their full-width bar with titles under the symbols', (tester) async {
    await pumpTabs(tester, const Size(402, 874));
    expect(find.byKey(const ValueKey('tabBar.compactCapsule')), findsNothing);
    final smart = smartCircle(tester);
    expect(smart.height, tabBarHeight);
    expect(smart.right, 402 - 21);
    final saved = tester.getRect(find.text('Saved'));
    final folder = tester.getRect(find.byType(Icon).first);
    expect(saved.top, greaterThan(folder.bottom - 1), reason: 'The title sits under its symbol');
  });

  for (final (name, size) in [('phone', const Size(874, 402))]) {
    testWidgets('On its side ($name) the bar takes the iPhone landscape form', (tester) async {
      await pumpTabs(tester, size, tab: AppTab.settings);
      final capsule = tester.getRect(find.byKey(const ValueKey('tabBar.compactCapsule')));
      expect(capsule.height, compactTabBarHeight);
      expect(capsule.left, 38, reason: '38 pt in from the leading side');
      expect(capsule.bottom, size.height - 20, reason: '20 pt above the bottom edge');
      // Only as wide as its tabs (each one the widest title's room), not across the screen.
      final widest = [
        for (final title in ['Saved', 'Explore', 'Tags', 'Settings']) tester.getSize(find.text(title)).width,
      ].reduce(math.max);
      expect(capsule.width, closeTo(4 * (8 + 20 + 10 + widest + 13) + 8, 4));

      final smart = smartCircle(tester);
      expect(capsule.right, lessThan(smart.left));
      expect(smart.size, const Size.square(compactTabBarHeight));
      expect(smart.right, size.width - 38, reason: 'Smart sits alone at the trailing side');
      expect(smart.bottom, size.height - 20);

      // Each symbol sits beside its title.
      final saved = tester.getRect(find.text('Saved'));
      final folder = tester.getRect(find.byType(Icon).first);
      expect(saved.left, greaterThan(folder.right));
      expect((saved.center.dy - folder.center.dy).abs(), lessThan(1.5));
      // Both on the capsule's middle line, not at its top.
      expect((saved.center.dy - capsule.center.dy).abs(), lessThan(1.5));
      expect((folder.center.dy - capsule.center.dy).abs(), lessThan(1.5));
    });
  }

  testWidgets('On its side, Up Next and the lists follow the shorter bar', (tester) async {
    tester.view.physicalSize = const Size(874, 402);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    double? clearance;
    double? accessory;
    await tester.pumpWidget(
      CupertinoApp(
        home: Builder(
          builder: (context) {
            clearance = tabBarClearance(context);
            accessory = rootAccessoryBottom(context);
            return const SizedBox.expand();
          },
        ),
      ),
    );
    expect(accessory, 78, reason: 'iOS keeps Up Next 78 pt above the bottom edge sideways');
    expect(clearance, 44 + 20 + 16);
  });

  for (final size in [const Size(1194, 834), const Size(1032, 1376), const Size(744, 1133), const Size(1376, 1032)]) {
    testWidgets('On a tablet (${size.width.toInt()}×${size.height.toInt()}) the tabs sit in a capsule at the top centre', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(top: 24, bottom: 20);
      addTearDown(tester.view.reset);
      final state = AppState();
      double? pageTop;
      double? clearance;
      double? accessory;
      Size? pageSize;
      final page = Builder(
        builder: (context) {
          pageTop = MediaQuery.paddingOf(context).top;
          pageSize = MediaQuery.sizeOf(context);
          clearance = tabBarClearance(context);
          accessory = rootAccessoryBottom(context);
          return const SizedBox.expand();
        },
      );
      await tester.pumpWidget(
        CupertinoApp(
          home: RootTabView(state: state, pages: {for (final tab in AppTab.values) tab: tab == AppTab.folders ? page : const SizedBox.expand()}),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(FloatingTabBar), findsNothing, reason: 'No bar at the bottom');
      final capsule = tester.getRect(find.byKey(const ValueKey('tabBar.topCapsule')));
      expect(capsule.height, topTabBarHeight);
      expect(capsule.top, 24 + 8, reason: '8 pt under the status bar');
      expect(capsule.center.dx, closeTo(size.width / 2, 0.5), reason: 'Centred in the window');
      for (final title in ['Saved', 'Explore', 'Tags', 'Settings', 'Smart']) {
        expect(find.text(title), findsOneWidget);
      }
      expect(tester.getRect(find.byKey(const ValueKey('tabBar.sidebarButton'))).left, lessThan(tester.getRect(find.text('Saved')).left));
      // The screen's header row sits under the bar, and the bottom is free for Up Next.
      expect(pageTop, 24 + topTabBarInset);
      expect(accessory, 20 + 12);
      expect(clearance, 20 + 12 + 16);
      expect(find.byKey(const ValueKey('tabBar.sidebar')), findsNothing, reason: 'The sidebar starts closed');

      await tester.tap(find.text('Explore'));
      await tester.pumpAndSettle();
      expect(state.tab, AppTab.works);

      // The button opens the sidebar, which pushes the screens aside and lists the tabs.
      await tester.tap(find.byKey(const ValueKey('tabBar.sidebarButton')));
      await tester.pumpAndSettle();
      final sidebar = tester.getRect(find.byKey(const ValueKey('tabBar.sidebar')));
      expect(sidebar.left, 8);
      expect(sidebar.width, tabSidebarWidth);
      expect(pageSize!.width, size.width - tabSidebarWidth - 8);
      expect(pageTop, 24, reason: 'With the tabs in the sidebar, the header rises to the top');
      expect(clearance, 20 + 12 + 16, reason: 'A narrower screen still knows the tabs are not at the bottom');
      await tester.tap(find.descendant(of: find.byKey(const ValueKey('tabBar.sidebar')), matching: find.text('Tags')));
      await tester.pumpAndSettle();
      expect(state.tab, AppTab.artists);
      await tester.tap(find.byKey(const ValueKey('tabBar.sidebarClose')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('tabBar.sidebar')), findsNothing);
      expect(pageSize!.width, size.width);
    });
  }

  testWidgets('A phone on its side keeps the bottom bar, not the tablet capsule', (tester) async {
    await pumpTabs(tester, const Size(874, 402));
    expect(find.byKey(const ValueKey('tabBar.topCapsule')), findsNothing);
    expect(find.byType(FloatingTabBar), findsOneWidget);
  });
}
