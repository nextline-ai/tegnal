import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/presentation/design/on_screen_spinner.dart';

void main() {
  testWidgets('a spinner under the end of a list rests until it is scrolled to, and rests again once passed', (tester) async {
    final controller = ScrollController();
    await tester.pumpWidget(
      CupertinoApp(
        home: CustomScrollView(
          controller: controller,
          slivers: [
            const SliverToBoxAdapter(child: SizedBox(height: 3000)),
            const SliverToBoxAdapter(child: SizedBox(height: 60, child: Center(child: OnScreenSpinner()))),
            const SliverToBoxAdapter(child: SizedBox(height: 3000)),
          ],
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(SchedulerBinding.instance.transientCallbackCount, 0, reason: 'Out of sight, nothing asks for frames');
    expect(tester.binding.hasScheduledFrame, isFalse);

    controller.jumpTo(2700);
    await tester.pump();
    await tester.pump();
    expect(SchedulerBinding.instance.transientCallbackCount, 1, reason: 'On screen, it turns');
    for (var frame = 0; frame < 20; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(SchedulerBinding.instance.transientCallbackCount, 1, reason: 'And keeps turning while it shows');

    controller.jumpTo(0);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(SchedulerBinding.instance.transientCallbackCount, 0, reason: 'Scrolled away, it rests');
    await tester.pumpWidget(const SizedBox());
  });
}
