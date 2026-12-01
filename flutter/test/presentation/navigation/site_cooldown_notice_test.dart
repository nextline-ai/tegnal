import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/support/l10n.dart';
import 'package:tegnal/core/support/network_bypass.dart';
import 'package:tegnal/presentation/navigation/site_cooldown_notice.dart';

void main() {
  testWidgets('a paused site shows above the tabs with Try Again, and the notice leaves when it ends', (tester) async {
    final cooldown = SiteCooldown();
    await tester.pumpWidget(
      CupertinoApp(
        home: Align(
          alignment: Alignment.bottomCenter,
          child: SiteCooldownNotice(cooldown: cooldown),
        ),
      ),
    );
    expect(find.text(L10n.text('network.cooldown.retry')), findsNothing);

    cooldown.refused('cdn.example.test');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text(L10n.text('network.cooldown.title', ['example.test'])), findsOneWidget);
    expect(find.text(L10n.text('network.cooldown.detail', ['15'])), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text(L10n.text('network.cooldown.detail', ['14'])), findsOneWidget, reason: 'The seconds count down');

    await tester.tap(find.text(L10n.text('network.cooldown.retry')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(cooldown.cooling('cdn.example.test'), isNull);
    expect(find.text(L10n.text('network.cooldown.retry')), findsNothing);
    // The pause's own end still tells its listeners.
    await tester.pump(const Duration(seconds: 16));
  });
}
