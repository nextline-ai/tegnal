// The viewers' translation options (Settings → Language & Translation, which the viewer's settings open) say whether
// Gemini Nano runs on this device, and the translation method reads Standard where it cannot.

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/presentation/content/image_translation.dart';
import 'package:tegnal/presentation/content/reader_models.dart';
import 'package:tegnal/presentation/content/reader_view.dart';

void main() {
  const channel = MethodChannel('work.nextline.tegnal/translation');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    AITranslationModel.status = AITranslationModel.unavailable;
    AITranslationModel.checked = false;
  });

  test('each model state has a label and a footer note', () {
    expect(AITranslationModel.label(AITranslationModel.available, checked: false), 'Checking…');
    expect(AITranslationModel.label(AITranslationModel.available), 'Available');
    expect(AITranslationModel.label(AITranslationModel.downloadable), 'Not Downloaded');
    expect(AITranslationModel.label(AITranslationModel.downloading), 'Downloading');
    expect(AITranslationModel.label(AITranslationModel.unavailable), 'Not Supported');
    expect(AITranslationModel.note(AITranslationModel.unavailable, checked: false), isNull);
    expect(AITranslationModel.note(AITranslationModel.available), isNull);
    expect(AITranslationModel.note(AITranslationModel.downloadable), contains('first time you translate'));
    expect(AITranslationModel.note(AITranslationModel.downloading), contains('downloading'));
    expect(AITranslationModel.note(AITranslationModel.unavailable), contains('doesn’t support Gemini Nano'));
  });

  Future<void> pump(WidgetTester tester, String status) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'aiStatus') return status;
      return null;
    });
    tester.view.physicalSize = const Size(1200, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      CupertinoApp(
        home: TranslationSettingsPage(preferences: MemoryPreferences({ReaderPreferences.continuousTranslationKey: true})),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The choice the Translation Method row shows.
  Finder method(String choice) =>
      find.descendant(of: find.byKey(const ValueKey('reader.settings.continuousTranslation')), matching: find.text(choice));

  testWidgets('an unsupported device shows Not Supported and the AI switch off and disabled', semanticsEnabled: false, (tester) async {
    await pump(tester, AITranslationModel.unavailable);
    expect(find.byKey(const ValueKey('reader.settings.aiModelStatus')), findsOneWidget);
    expect(find.text('Not Supported'), findsOneWidget);
    expect(find.textContaining('doesn’t support Gemini Nano'), findsOneWidget);
    expect(method('Standard Translation'), findsOneWidget);
    // The standard translation is drawn over the page too, so its options stay.
    expect(find.text('Text Background'), findsOneWidget);
    expect(find.byKey(const ValueKey('reader.settings.translationEffects')), findsOneWidget);
    expect(find.byKey(const ValueKey('reader.settings.translationLanguage')), findsOneWidget);
  });

  testWidgets('the viewer settings keep one row for translation, opening Language & Translation', semanticsEnabled: false, (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async => null);
    tester.view.physicalSize = const Size(1200, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      CupertinoApp(
        home: CupertinoPageScaffold(child: ReaderSettingsView(preferences: MemoryPreferences({ReaderPreferences.continuousTranslationKey: true}))),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('reader.settings.continuousTranslation')), findsNothing);
    expect(find.byKey(const ValueKey('reader.settings.translationEffects')), findsNothing);
    final shortcut = find.byKey(const ValueKey('reader.settings.translationSettings'));
    expect(shortcut, findsOneWidget);
    await tester.tap(shortcut);
    await tester.pumpAndSettle();
    expect(find.byType(TranslationSettingsPage), findsOneWidget);
    expect(find.byKey(const ValueKey('settings.cloudTranslationSwitch')), findsOneWidget);
    expect(find.byKey(const ValueKey('reader.settings.continuousTranslation')), findsOneWidget);
  });

  testWidgets('a device with the model shows Available and the AI switch on', semanticsEnabled: false, (tester) async {
    await pump(tester, AITranslationModel.available);
    expect(find.text('Available'), findsOneWidget);
    expect(find.textContaining('Gemini Nano'), findsNothing);
    expect(method('AI Translation'), findsOneWidget);
  });

  testWidgets('a device that can download the model says so and keeps the switch', semanticsEnabled: false, (tester) async {
    await pump(tester, AITranslationModel.downloadable);
    expect(find.text('Not Downloaded'), findsOneWidget);
    expect(find.textContaining('first time you translate'), findsOneWidget);
    expect(method('AI Translation'), findsOneWidget);
  });
}
