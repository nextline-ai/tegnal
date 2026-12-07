import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/sync/library_drive_sync.dart';
import 'package:tegnal/presentation/settings/library_sync_hold_alert.dart';

/// `LibrarySyncHoldAlert` (docs/features/library-data-safety.md, rule 4): the same titles, messages and
/// buttons as iOS, each button giving its answer.
void main() {
  /// Opens the alert for [hold], checks its words and taps [button]; returns the answer.
  Future<LibrarySyncAnswer?> ask(WidgetTester tester, LibrarySyncHold hold, {required String title, required String message, required String button}) async {
    LibrarySyncAnswer? answer;
    await tester.pumpWidget(
      CupertinoApp(
        home: Builder(
          builder: (context) => CupertinoButton(onPressed: () async => answer = await LibrarySyncHoldGate.show(context, hold), child: const Text('Open')),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text(title), findsOneWidget);
    expect(find.text(message), findsOneWidget);
    await tester.tap(find.text(button));
    await tester.pumpAndSettle();
    expect(find.text(title), findsNothing);
    return answer;
  }

  testWidgets('items removed on another device: Remove Them or Keep Mine', (tester) async {
    const title = 'Items Removed on Another Device';
    const message =
        'Another device removed 12 saved items that are still on this device. Remove them here too? A backup is made first. Keep Mine brings them back on every device.';
    expect(await ask(tester, const LibrarySyncHold.incoming(12), title: title, message: message, button: 'Remove Them'), LibrarySyncAnswer.removeThem);
    expect(await ask(tester, const LibrarySyncHold.incoming(12), title: title, message: message, button: 'Keep Mine'), LibrarySyncAnswer.keepMine);
  });

  testWidgets('many items missing here: Remove on Other Devices or Bring Them Back', (tester) async {
    const title = 'Many Items Are Missing';
    const message = '15 saved items are missing from this device since the last sync. Remove them on your other devices too, or bring them back here?';
    expect(
      await ask(tester, const LibrarySyncHold.outgoing(15), title: title, message: message, button: 'Remove on Other Devices'),
      LibrarySyncAnswer.removeOnOtherDevices,
    );
    expect(await ask(tester, const LibrarySyncHold.outgoing(15), title: title, message: message, button: 'Bring Them Back'), LibrarySyncAnswer.bringThemBack);
  });
}
