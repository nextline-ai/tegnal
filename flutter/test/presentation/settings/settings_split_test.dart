// Settings in two columns from regular width (iOS `SettingsSplit.swift`, docs/plans/large-screen.md phase 4): the list
// on the left, the page it opens on the right with its own pushes, a large title over the page, the mode switch kept at
// the window's middle. Phones and small tablets upright keep the single stack.
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/support/l10n.dart';
import 'package:tegnal/presentation/design/grouped_form.dart';
import 'package:tegnal/presentation/design/tegnal_theme.dart';
import 'package:tegnal/presentation/navigation/app_header.dart';
import 'package:tegnal/presentation/navigation/app_state.dart';
import 'package:tegnal/presentation/navigation/root_tab_view.dart';
import 'package:tegnal/presentation/navigation/tab_navigator.dart';
import 'package:tegnal/presentation/settings/settings_home.dart';
import 'package:tegnal/presentation/settings/settings_page.dart';
import 'package:tegnal/presentation/settings/settings_rows.dart';
import 'package:tegnal/presentation/settings/settings_split.dart';

void main() {
  /// A window of [width] × [height] points, at the scale the devices have.
  void window(WidgetTester tester, double width, double height, {double scale = 2}) {
    tester.view.physicalSize = Size(width * scale, height * scale);
    tester.view.devicePixelRatio = scale;
    tester.view.padding = FakeViewPadding(top: 24 * scale, bottom: 20 * scale);
    addTearDown(tester.view.reset);
  }

  /// A page as each mode's pages are: a [SettingsPage] whose row pushes a page of its own.
  Widget page(BuildContext context, String title) => SettingsPage(
    title: title,
    children: [
      FormSection(
        children: [
          SettingsLinkRow(
            key: Key('push.$title'),
            title: 'More of $title',
            onTap: () => Navigator.of(context).push(
              CupertinoPageRoute<void>(
                builder: (_) => SettingsPage(title: 'Inside $title', children: const []),
              ),
            ),
          ),
        ],
      ),
    ],
  );

  /// A mode's Settings list as `SettingsView` lays it out: its own rows on top, the pages, the root header.
  Widget list(BuildContext context, AppState state, List<SettingsCategory> opened) => ColoredBox(
    color: FormColors.listBackground.resolveFrom(context),
    child: Stack(
      children: [
        Positioned.fill(
          child: ListView(
            padding: EdgeInsets.only(top: rootContentTop(context) + 20, bottom: tabBarClearance(context)),
            children: [
              SettingsHome(
                booru: false,
                open: (category) {
                  opened.add(category);
                  Navigator.of(context).push(CupertinoPageRoute<void>(builder: (context) => page(context, category.title)));
                },
                top: [
                  SettingsLinkRow(
                    title: 'Website Connection',
                    value: 'catalog.example',
                    onTap: () => Navigator.of(context).push(CupertinoPageRoute<void>(builder: (context) => page(context, 'Sites'))),
                  ),
                  // Something over everything, as the chatbots open.
                  SettingsLinkRow(
                    title: 'Cover',
                    chevron: false,
                    onTap: () => Navigator.of(context).push(
                      CupertinoPageRoute<void>(
                        fullscreenDialog: true,
                        builder: (_) => const ColoredBox(key: Key('cover'), color: Color(0xFF000000)),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          child: RootHeader(title: 'Settings', state: state, showsModeSwitch: SettingsSplit.showsModeSwitch(context)),
        ),
      ],
    ),
  );

  Future<(AppState, List<SettingsCategory>)> pump(WidgetTester tester) async {
    final state = AppState(mode: AppMode.manga), opened = <SettingsCategory>[];
    await tester.pumpWidget(
      CupertinoApp(
        theme: tegnalTheme(Brightness.dark),
        home: SettingsSplitHost(state: state, active: true, builder: (context) => list(context, state, opened)),
      ),
    );
    await tester.pumpAndSettle();
    return (state, opened);
  }

  Finder row(SettingsCategory category) => find.byKey(Key('settings.category.${category.name}'));
  bool marked(WidgetTester tester, Finder row) => find.descendant(of: row, matching: find.byType(SettingsSplitSelection)).evaluate().isNotEmpty;

  testWidgets('a phone keeps the single stack: rows push, pages have their bar titles, the switch is in the bar', (tester) async {
    window(tester, 402, 874, scale: 3);
    final (_, opened) = await pump(tester);
    expect(find.byType(TabNavigator), findsOneWidget);
    expect(find.byType(AppModeSwitch), findsOneWidget);
    expect(find.byType(SettingsSplitSelection), findsNothing);
    expect(opened, isEmpty, reason: 'nothing opens until a row is tapped');
    expect(find.descendant(of: row(SettingsCategory.browsing), matching: find.byIcon(CupertinoIcons.chevron_right)), findsOneWidget);
    await tester.tap(row(SettingsCategory.appearance));
    await tester.pumpAndSettle();
    expect(find.byType(InlineTitleHeader), findsOneWidget, reason: 'a pushed page keeps its inline title');
    expect(row(SettingsCategory.appearance), findsNothing, reason: 'the page covers the list');
  });

  testWidgets('a small tablet upright (medium) keeps the single stack too', (tester) async {
    window(tester, 744, 1133);
    await pump(tester);
    expect(find.byType(TabNavigator), findsOneWidget);
    expect(find.byType(SettingsSplitSelection), findsNothing);
  });

  for (final (width, height, listWidth) in [(1194.0, 834.0, 360.0), (1376.0, 1032.0, 400.0)]) {
    testWidgets('${width.toInt()} × ${height.toInt()}: the list beside the page it opens', (tester) async {
      window(tester, width, height);
      final (_, opened) = await pump(tester);
      expect(find.byType(TabNavigator), findsNothing);

      // The first page of the first group shows until one is chosen, its row marked.
      expect(opened, [SettingsCategory.browsing]);
      expect(marked(tester, row(SettingsCategory.browsing)), isTrue);
      expect(find.descendant(of: row(SettingsCategory.browsing), matching: find.byIcon(CupertinoIcons.chevron_right)), findsNothing);
      final title = SettingsCategory.browsing.title;
      // The list's row and the page's large title.
      expect(find.text(title), findsNWidgets(2));
      final large = find.text(title).last;
      expect(tester.widget<Text>(large).style!.fontSize, 34);
      expect(find.byType(InlineTitleHeader), findsNothing, reason: 'the page beside the list has no centred bar title');

      // The list column, and the page column at most a reading width wide, centred in its room, its title over its rows.
      final listRect = tester.getRect(find.byType(ListView).first);
      expect(listRect.width, listWidth);
      final pageRect = tester.getRect(find.byType(SettingsPage));
      expect(pageRect.width, lessThanOrEqualTo(760));
      expect(pageRect.center.dx, closeTo((listWidth + 0.5 + width) / 2, 0.5));
      expect(tester.getTopLeft(large).dx, closeTo(pageRect.left + 20, 0.5));
      expect(tester.getTopLeft(large).dy, lessThan(tester.getTopLeft(find.byKey(Key('push.$title'))).dy));

      // One mode switch, at the window's middle in the bar's row.
      expect(find.byType(AppModeSwitch), findsOneWidget);
      expect(tester.getCenter(find.byType(AppModeSwitch)).dx, closeTo(width / 2, 0.5));
      expect(find.byType(TitleCapsule), findsOneWidget, reason: 'the list keeps its Settings title');

      // A page's own push stays in the page column, with the bar title of a push and a way back.
      await tester.tap(find.byKey(Key('push.$title')));
      await tester.pumpAndSettle();
      expect(find.byType(InlineTitleHeader), findsOneWidget);
      expect(find.text('Inside $title'), findsOneWidget);
      expect(tester.getRect(find.byType(InlineTitleHeader)).left, greaterThan(listWidth));
      expect(row(SettingsCategory.appearance), findsOneWidget, reason: 'the list stays');

      // A new row starts the page column over and moves the mark.
      await tester.tap(row(SettingsCategory.appearance));
      await tester.pumpAndSettle();
      expect(find.text('Inside $title'), findsNothing);
      expect(marked(tester, row(SettingsCategory.appearance)), isTrue);
      expect(marked(tester, row(SettingsCategory.browsing)), isFalse);
      expect(
        tester.widget<Text>(find.descendant(of: row(SettingsCategory.appearance), matching: find.text(SettingsCategory.appearance.title))).style!.color,
        const Color(0xFFFFFFFF),
        reason: 'white on the accent colour',
      );
      expect(
        tester.widget<ColoredBox>(find.descendant(of: row(SettingsCategory.appearance), matching: find.byType(ColoredBox)).first).color,
        TegnalColors.tint.resolveFrom(tester.element(row(SettingsCategory.appearance))),
      );

      // A mode's own row shows its page the same way.
      await tester.tap(find.text('Website Connection'));
      await tester.pumpAndSettle();
      expect(find.text('Sites'), findsOneWidget);
      expect(marked(tester, find.ancestor(of: find.text('Website Connection'), matching: find.byType(SettingsLinkRow))), isTrue);
      expect(marked(tester, row(SettingsCategory.appearance)), isFalse);

      // Something that opens over everything still does, and the page beside the list stays.
      await tester.tap(find.text('Cover'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('cover')), findsOneWidget);
      expect(tester.getRect(find.byKey(const Key('cover'))).width, width);
      Navigator.of(tester.element(find.byKey(const Key('cover')))).pop();
      await tester.pumpAndSettle();
      expect(find.text('Sites'), findsOneWidget);

      // Search results open beside the list too.
      await tester.enterText(find.byKey(const Key('settings.search')), 'theme');
      await tester.pumpAndSettle();
      final result = find.byWidgetPredicate((widget) => widget is SettingsTileRow && widget.splitID == 'category.appearance');
      expect(result, findsWidgets);
      await tester.tap(result.first);
      await tester.pumpAndSettle();
      expect(opened.last, SettingsCategory.appearance);
      expect(find.text('Sites'), findsNothing);
      expect(marked(tester, result.first), isTrue);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a page that closes itself beside the list stays, and a window that narrows goes back to one stack', (tester) async {
    window(tester, 1194, 834);
    await pump(tester);
    final title = SettingsCategory.browsing.title;
    final pageContext = tester.element(find.byKey(Key('push.$title')));
    Navigator.of(pageContext).pop();
    await tester.pumpAndSettle();
    expect(find.byKey(Key('push.$title')), findsOneWidget, reason: 'the page column is never left empty');

    window(tester, 744, 1133);
    await tester.pumpAndSettle();
    expect(find.byType(TabNavigator), findsOneWidget);
    expect(find.byType(SettingsSplitSelection), findsNothing);
    window(tester, 1194, 834);
    await tester.pumpAndSettle();
    expect(marked(tester, row(SettingsCategory.browsing)), isTrue, reason: 'split again, it opens on the first page');
    expect(tester.takeException(), isNull);
  });

  test('the columns follow the plan', () {
    expect(SettingsSplitHost.pageWidth, 760);
    expect(L10n.text('Settings'), 'Settings');
  });
}
