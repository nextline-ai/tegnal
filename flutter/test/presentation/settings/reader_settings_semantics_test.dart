// The viewer's settings page with TalkBack on: it once threw a semantics assertion.

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/presentation/content/reader_view.dart';
import 'package:tegnal/presentation/design/ios_controls.dart';

void main() {
  for (final booru in [false, true]) {
    testWidgets('the viewer settings page builds its semantics without an assertion (booru: $booru)', (tester) async {
      final handle = tester.ensureSemantics();
      tester.view.physicalSize = const Size(1206, 2622);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        CupertinoApp(
          home: ReaderSettingsView(preferences: MemoryPreferences(), booru: booru, page: true),
        ),
      );
      await tester.pumpAndSettle();
      for (var i = 0; i < 6; i++) {
        await tester.drag(find.byType(Scrollable).first, const Offset(0, -500));
        await tester.pumpAndSettle();
      }
      expect(tester.takeException(), isNull);
      handle.dispose();
    });

    testWidgets('the translation settings page builds its semantics without an assertion (booru: $booru)', (tester) async {
      final handle = tester.ensureSemantics();
      tester.view.physicalSize = const Size(1206, 2622);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(CupertinoApp(home: TranslationSettingsPage(preferences: MemoryPreferences(), booru: booru)));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      handle.dispose();
    });
  }

  testWidgets('a slider says what TalkBack’s increase and decrease lead to', (tester) async {
    final handle = tester.ensureSemantics();
    double? changed;
    await tester.pumpWidget(
      CupertinoApp(
        home: Center(
          child: SizedBox(
            width: 300,
            child: TegnalSlider(value: 0.5, label: 'Dim', onChanged: (value) => changed = value),
          ),
        ),
      ),
    );
    final data = tester.getSemantics(find.byType(TegnalSlider)).getSemanticsData();
    expect(data.value, '50%');
    expect(data.increasedValue, '60%');
    expect(data.decreasedValue, '40%');
    tester.semantics.increase(find.semantics.byLabel('Dim'));
    expect(changed, closeTo(0.6, 1e-9));
    handle.dispose();
  });
}
