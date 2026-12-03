// `CensorVeiled`, from native-ios CensorSettingsView.swift: grids, cards and covers in every mode show only a strong blur
// while Censor is on, and the picture again once it is off.
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/censor/censor_settings.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/presentation/booru/censor_settings_view.dart';

void main() {
  CensorState? previous;
  setUp(() => previous = CensorState.shared);
  tearDown(() => CensorState.shared = previous);

  testWidgets('a picture is blurred while Censor is on, at once when it turns on, and keeps its state', (tester) async {
    final state = CensorState.shared = CensorState(MemoryPreferences());
    final picture = GlobalKey();
    await tester.pumpWidget(CensorVeiled(SizedBox(key: picture, width: 40, height: 40)));
    ImageFiltered filter() => tester.widget<ImageFiltered>(find.byType(ImageFiltered));
    expect(filter().enabled, isFalse);
    final element = picture.currentContext;

    state.settings = CensorSettings(enabled: true);
    await tester.pump();
    expect(CensorVeiled.on, isTrue);
    expect(filter().enabled, isTrue);
    expect(picture.currentContext, same(element), reason: 'the picture is not loaded again');

    state.settings = CensorSettings();
    await tester.pump();
    expect(filter().enabled, isFalse);
  });
}
