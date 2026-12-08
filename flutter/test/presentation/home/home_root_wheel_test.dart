import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/presentation/home/home_root_view.dart';
import 'package:tegnal/presentation/home/home_stage.dart';

/// On a desktop the home scene is left with a mouse wheel or a touchpad, the way a finger pulls it on a phone.
void main() {
  Future<(HomeStage, List<HomeRealm>)> pumpScene(WidgetTester tester, {bool introFinished = true}) async {
    final stage = HomeStage(defaults: MemoryPreferences(), booruDefaults: MemoryPreferences());
    addTearDown(stage.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: HomeRoot(stage: stage, library: (_) => const SizedBox.expand(), study: (_) => const SizedBox.expand(), freeze: 'blur'),
      ),
    );
    final travels = <HomeRealm>[];
    // The scene's own journey is not under test here: only where the wheel sends it.
    stage.travel = travels.add;
    if (introFinished) stage.introFinished = true;
    return (stage, travels);
  }

  Future<void> wheel(WidgetTester tester, double dy) async {
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(const Offset(400, 300)));
    await tester.sendEventToBinding(pointer.scroll(Offset(0, dy)));
  }

  /// The scene's opening and the wheel's rest leave timers behind; the tree goes and they run out.
  Future<void> settle(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  }

  testWidgets('the wheel down goes to the library, the wheel up to learning mode', (tester) async {
    final (_, travels) = await pumpScene(tester);
    await wheel(tester, 120);
    expect(travels, [HomeRealm.library]);
    await tester.pump(const Duration(milliseconds: 400));
    await wheel(tester, -120);
    expect(travels, [HomeRealm.library, HomeRealm.study]);
    await settle(tester);
  });

  testWidgets('a touchpad swipe up goes to the library; its drift does not', (tester) async {
    final (_, travels) = await pumpScene(tester);
    final pad = TestPointer(2, PointerDeviceKind.trackpad);
    await tester.sendEventToBinding(pad.panZoomStart(const Offset(400, 300)));
    await tester.sendEventToBinding(pad.panZoomUpdate(const Offset(400, 300), pan: const Offset(0, -10)));
    expect(travels, isEmpty, reason: 'A small drift stays at the scene');
    await tester.sendEventToBinding(pad.panZoomUpdate(const Offset(400, 300), pan: const Offset(0, -60)));
    await tester.sendEventToBinding(pad.panZoomEnd());
    expect(travels, [HomeRealm.library]);
    await settle(tester);
  });

  testWidgets('nothing leaves before the opening, or while a journey is under way', (tester) async {
    final (stage, travels) = await pumpScene(tester, introFinished: false);
    await wheel(tester, 120);
    expect(travels, isEmpty);
    stage.introFinished = true;
    stage.moving = true;
    await tester.pump(const Duration(milliseconds: 400));
    await wheel(tester, 120);
    expect(travels, isEmpty);
    stage.moving = false;
    await settle(tester);
  });
}
