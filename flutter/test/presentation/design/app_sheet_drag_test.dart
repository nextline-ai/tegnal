import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/presentation/design/app_sheet.dart';

Widget _list(ScrollController controller) => ListView(
  controller: controller,
  children: [for (var i = 0; i < 40; i++) SizedBox(height: 50, child: Text('row $i'))],
);

void main() {
  // Image Mode's details hold their list in a page stack of their own; work information holds it directly.
  for (final nested in [false, true]) {
    testWidgets('a pull down anywhere on a sheet resting at its top closes it, and a scrolled sheet scrolls back first (nested: $nested)', (tester) async {
      late BuildContext root;
      await tester.pumpWidget(
        CupertinoApp(
          home: Builder(
            builder: (context) {
              root = context;
              return const SizedBox();
            },
          ),
        ),
      );
      showAppSheet<void>(
        root,
        grabber: true,
        builder: (context, controller) =>
            nested ? Navigator(onGenerateRoute: (_) => CupertinoPageRoute<void>(builder: (_) => _list(controller))) : _list(controller),
      );
      await tester.pumpAndSettle();

      // Scrolled down, a pull down scrolls the list back; the sheet stays.
      await tester.timedDragFrom(const Offset(200, 450), const Offset(0, -300), const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text('row 0'), findsNothing);
      await tester.timedDragFrom(const Offset(200, 300), const Offset(0, 330), const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text('row 0'), findsOneWidget, reason: 'Back at the top');
      expect(find.text('row 3'), findsOneWidget, reason: 'The sheet is still up');

      // At the top, a pull from the middle of the content moves the sheet away.
      await tester.dragFrom(const Offset(200, 450), const Offset(0, 400));
      await tester.pumpAndSettle();
      expect(find.text('row 3'), findsNothing);
    });
  }
}
