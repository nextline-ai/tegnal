import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/presentation/navigation/app_commands.dart';
import 'package:tegnal/presentation/navigation/app_state.dart';

void main() {
  testWidgets('Ctrl keys open the tabs and the viewing modes in the mode switch order', (tester) async {
    final state = AppState();
    await tester.pumpWidget(
      CupertinoApp(
        home: AppCommandKeys(state: state, child: const Focus(autofocus: true, child: SizedBox.expand())),
      ),
    );
    await tester.pump();

    Future<void> press(LogicalKeyboardKey key, {bool alt = false}) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      if (alt) await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(key);
      if (alt) await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
    }

    await press(LogicalKeyboardKey.digit2);
    expect(state.tab, AppTab.works);
    await press(LogicalKeyboardKey.digit3);
    expect(state.tab, AppTab.artists);
    await press(LogicalKeyboardKey.digit4);
    expect(state.tab, AppTab.insights);
    await press(LogicalKeyboardKey.digit1);
    expect(state.tab, AppTab.folders);
    await press(LogicalKeyboardKey.comma);
    expect(state.tab, AppTab.settings);

    await press(LogicalKeyboardKey.digit3, alt: true);
    expect(state.mode, AppMode.video);
    expect(state.tab, AppTab.settings, reason: 'A mode key keeps the tab');
    await press(LogicalKeyboardKey.digit2, alt: true);
    expect(state.mode, AppMode.booru);
    await press(LogicalKeyboardKey.digit1, alt: true);
    expect(state.mode, AppMode.manga);
  });

  testWidgets('Ctrl+F opens Explore and puts the keyboard in the search field on screen', (tester) async {
    final state = AppState();
    await tester.pumpWidget(
      CupertinoApp(
        home: AppCommandKeys(
          state: state,
          child: Focus(
            autofocus: true,
            child: Column(
              children: [
                const _Search(key: ValueKey('shown')),
                // A library kept alive behind another one does not take the keyboard.
                TickerMode(enabled: false, child: const _Search(key: ValueKey('hidden'))),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(state.tab, AppTab.works);
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.state<_SearchState>(find.byKey(const ValueKey('shown'))).focus.hasFocus, isTrue);
    expect(tester.state<_SearchState>(find.byKey(const ValueKey('hidden'))).focus.hasFocus, isFalse);
  });
}

class _Search extends StatefulWidget {
  const _Search({super.key});

  @override
  State<_Search> createState() => _SearchState();
}

class _SearchState extends State<_Search> {
  final focus = FocusNode();
  late final VoidCallback _stop;

  @override
  void initState() {
    super.initState();
    _stop = watchSearchCommand(this, focus);
  }

  @override
  void dispose() {
    _stop();
    focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CupertinoTextField(focusNode: focus);
}
