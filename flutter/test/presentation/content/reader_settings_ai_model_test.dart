// The viewer settings' Translation section says whether Gemini Nano runs on this device, and the
// AI-only switch is off and greyed where it cannot.

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/presentation/content/image_translation.dart';
import 'package:tegnal/presentation/content/reader_models.dart';
import 'package:tegnal/presentation/content/reader_view.dart';
import 'package:tegnal/presentation/design/grouped_form.dart' show FormRow;
import 'package:tegnal/presentation/design/ios_controls.dart';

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
        home: CupertinoPageScaffold(child: ReaderSettingsView(preferences: MemoryPreferences({ReaderPreferences.continuousTranslationKey: true}))),
      ),
    );
    await tester.pumpAndSettle();
  }

  TegnalSwitch aiSwitch(WidgetTester tester) => tester.widget<TegnalSwitch>(
    find.descendant(of: find.ancestor(of: find.text('AI Translation (Beta)'), matching: find.byType(FormRow)).first, matching: find.byType(TegnalSwitch)),
  );

  testWidgets('an unsupported device shows Not Supported and the AI switch off and disabled', semanticsEnabled: false, (tester) async {
    await pump(tester, AITranslationModel.unavailable);
    expect(find.byKey(const ValueKey('reader.settings.aiModelStatus')), findsOneWidget);
    expect(find.text('Not Supported'), findsOneWidget);
    expect(find.textContaining('doesn’t support Gemini Nano'), findsOneWidget);
    final toggle = aiSwitch(tester);
    expect(toggle.value, isFalse);
    expect(toggle.onChanged, isNull);
    // The background still styles the standard translation, so it stays.
    expect(find.text('AI Translation Background'), findsOneWidget);
  });

  testWidgets('a device with the model shows Available and the AI switch on', semanticsEnabled: false, (tester) async {
    await pump(tester, AITranslationModel.available);
    expect(find.text('Available'), findsOneWidget);
    expect(find.textContaining('Gemini Nano'), findsNothing);
    final toggle = aiSwitch(tester);
    expect(toggle.value, isTrue);
    expect(toggle.onChanged, isNotNull);
  });

  testWidgets('a device that can download the model says so and keeps the switch', semanticsEnabled: false, (tester) async {
    await pump(tester, AITranslationModel.downloadable);
    expect(find.text('Not Downloaded'), findsOneWidget);
    expect(find.textContaining('first time you translate'), findsOneWidget);
    expect(aiSwitch(tester).onChanged, isNotNull);
  });
}
