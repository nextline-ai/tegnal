// The search overlay's Clear History confirmation, as testExploreSearchHistoryClearConfirmationStaysOpen
// checks it natively: the dialog takes focus from the search field, which closes the panel, and the
// dialog must stay until it is answered.
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/content/gallery_content.dart' show PageJump;
import 'package:tegnal/presentation/works/search_controls.dart';

void main() {
  testWidgets('clear confirmation outlives the panel that opened it', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    var history = ['female:sample'];
    var cleared = 0;
    await tester.pumpWidget(
      CupertinoApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            focus.addListener(() => setState(() {}));
            return CupertinoPageScaffold(
              child: Column(
                children: [
                  CupertinoTextField(focusNode: focus),
                  if (focus.hasFocus)
                    SizedBox(
                      height: 400,
                      child: SearchHistoryPanel(
                        history: history,
                        saved: const [],
                        open: (_) {},
                        star: (_) {},
                        remove: (_) {},
                        clear: () => setState(() {
                          cleared += 1;
                          history = [];
                        }),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
    await tester.tap(find.byType(CupertinoTextField));
    await tester.pumpAndSettle();
    expect(find.text('female:sample'), findsOneWidget);
    await tester.tap(find.byWidgetPredicate((widget) => widget is Semantics && widget.properties.label == 'Clear History'));
    await tester.pumpAndSettle();
    expect(find.text('Clear History?'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Clear History?'), findsOneWidget, reason: 'The confirmation must not close by itself');
    await tester.tap(find.text('Clear History'));
    await tester.pumpAndSettle();
    expect(find.text('Clear History?'), findsNothing);
    expect(cleared, 1);
  });

  // `SearchScrollView`, as testSearchHeaderStaysWithinItsOwnHeight describes it on screen: the field and
  // the choices under it show at the top, hide as the list goes down and come back as it goes up.
  group('search field above the list', () {
    Future<(ScrollController, FocusNode)> pump(WidgetTester tester, {int rows = 40, Widget? panel}) async {
      final scroll = ScrollController(), focus = FocusNode(), text = TextEditingController();
      addTearDown(scroll.dispose);
      addTearDown(focus.dispose);
      addTearDown(text.dispose);
      await tester.pumpWidget(
        CupertinoApp(
          home: CupertinoPageScaffold(
            child: SearchScrollView(
              controller: scroll,
              top: 0,
              text: text,
              focusNode: focus,
              prompt: 'Search works',
              panel: panel,
              controls: const SizedBox(height: 40, child: Text('Sort')),
              physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
              slivers: [
                SliverList.builder(
                  itemCount: rows,
                  itemBuilder: (context, index) => SizedBox(height: 80, child: Text('Row $index')),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return (scroll, focus);
    }

    testWidgets('the field and its controls hide on the way down and come back on the way up', (tester) async {
      final (scroll, _) = await pump(tester);
      double headerTop() => tester.getTopLeft(find.byType(ScrollSearchBar)).dy;
      expect(scroll.offset, 0);
      expect(headerTop(), 0);
      expect(tester.getTopLeft(find.text('Row 0')).dy, SearchFieldPlacement.height + 40, reason: 'the list starts under the header');
      await tester.timedDrag(find.text('Row 3'), const Offset(0, -300), const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(headerTop(), lessThan(-SearchFieldPlacement.height), reason: 'scrolled down, the header slides away');
      expect(tester.getTopLeft(find.text('Sort')).dy, lessThan(0), reason: 'the controls go with it');
      await tester.timedDrag(find.text('Row 6'), const Offset(0, 60), const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(headerTop(), 0, reason: 'scrolled up, it comes back mid-list');
      expect(scroll.offset, greaterThan(100));
    });

    testWidgets('focus shows the field and the panel under it', (tester) async {
      final (scroll, focus) = await pump(tester, panel: const SizedBox(height: 100, child: Text('History')));
      expect(find.text('History'), findsOneWidget);
      expect(tester.getTopLeft(find.text('History')).dy, SearchFieldPlacement.height);
      scroll.jumpTo(600);
      await tester.pump();
      scroll.jumpTo(700);
      await tester.pumpAndSettle();
      focus.requestFocus();
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.byType(ScrollSearchBar)).dy, 0, reason: 'focus brings the hidden field back');
      expect(find.text('Search works'), findsOneWidget);
    });

    testWidgets('the page prompt opens on the page after the last one shown, within the list', (tester) async {
      int? chosen = -1;
      await tester.pumpWidget(
        CupertinoApp(
          home: Builder(
            builder: (context) => CupertinoButton(
              onPressed: () async => chosen = await showPageJumpPrompt(context, jump: const PageJump.numbered(lastPage: 40), suggested: 8),
              child: const Text('Open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(tester.widget<CupertinoTextField>(find.byType(CupertinoTextField)).controller?.text, '8');
      await tester.enterText(find.byType(CupertinoTextField), '99');
      await tester.tap(find.text('Go'));
      await tester.pumpAndSettle();
      expect(chosen, 40, reason: 'a page past the end goes to the last one');
    });

    testWidgets('a short list keeps its header and is not padded out', (tester) async {
      final (scroll, _) = await pump(tester, rows: 1);
      expect(scroll.offset, 0);
      expect(scroll.position.maxScrollExtent, 0);
    });
  });

  // `TuckedSearchScrollView`, Saved's folder lists, as testSearchFieldSettlesWholeAndTucksAwayOnlyBeforeUse
  // describes it on screen: out of sight when the list appears, shown whole by a pull past half of it,
  // scrolled into view by focus, and still tucked away on a list too short to scroll.
  group('search field tucked above the folders', () {
    Future<(ScrollController, FocusNode)> pump(WidgetTester tester, {int rows = 40, Widget? panel}) async {
      final scroll = ScrollController(), focus = FocusNode(), text = TextEditingController();
      addTearDown(scroll.dispose);
      addTearDown(focus.dispose);
      addTearDown(text.dispose);
      await tester.pumpWidget(
        CupertinoApp(
          home: CupertinoPageScaffold(
            child: TuckedSearchScrollView(
              controller: scroll,
              top: 0,
              text: text,
              focusNode: focus,
              prompt: 'Search works',
              panel: panel,
              physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
              slivers: [
                SliverList.builder(
                  itemCount: rows,
                  itemBuilder: (_, index) => SizedBox(height: 60, child: Text('Row $index')),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return (scroll, focus);
    }

    testWidgets('starts tucked away above the content and comes back whole when pulled past half', (tester) async {
      final (scroll, _) = await pump(tester);
      expect(scroll.offset, SearchFieldPlacement.height, reason: 'the list opens with its first row at the top');
      double fieldOpacity() => tester
          .widget<Opacity>(find.ancestor(of: find.byType(ScrollSearchBar, skipOffstage: false), matching: find.byType(Opacity, skipOffstage: false)).first)
          .opacity;
      expect(fieldOpacity(), 0, reason: 'a tucked-away field does not show through the bar');
      await tester.timedDrag(find.text('Row 0'), const Offset(0, 36), const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(scroll.offset, 0, reason: 'more than half of the field showed, so it shows whole');
      expect(fieldOpacity(), 1);
      await tester.timedDrag(find.text('Row 0'), const Offset(0, -40), const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(scroll.offset, SearchFieldPlacement.height, reason: 'less than half showed, so it tucks away again');
    });

    testWidgets('focus scrolls the field into view and shows the panel under it', (tester) async {
      final (scroll, focus) = await pump(tester, panel: const SizedBox(height: 100, child: Text('History')));
      focus.requestFocus();
      await tester.pumpAndSettle();
      expect(scroll.offset, 0);
      expect(find.text('History'), findsOneWidget);
    });

    testWidgets('a list too short to fill the screen still tucks its field away', (tester) async {
      final (scroll, _) = await pump(tester, rows: 1);
      expect(scroll.offset, SearchFieldPlacement.height);
      expect(scroll.position.maxScrollExtent, SearchFieldPlacement.height, reason: 'padded just enough to scroll the field away');
    });
  });
}
