// Set USAGE_SHOTS to a folder to also write the page as PNGs, in Korean, with the app's fonts.

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/lab/member_since.dart';
import 'package:tegnal/core/support/l10n.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/core/usage/usage_ledger.dart';
import 'package:tegnal/core/usage/usage_recorder.dart';
import 'package:tegnal/presentation/design/tegnal_theme.dart';
import 'package:tegnal/presentation/usage/usage_dashboard.dart';

final _shots = Platform.environment['USAGE_SHOTS'];
final _frame = GlobalKey();

void main() {
  setUpAll(() async {
    if (_shots == null) return;
    for (final (family, files) in [
      ('Pretendard', ['assets/fonts/PretendardVariable.ttf']),
      ('packages/cupertino_icons/CupertinoIcons', ['packages/cupertino_icons/assets/CupertinoIcons.ttf']),
    ]) {
      final loader = FontLoader(family);
      for (final file in files) {
        loader.addFont(rootBundle.load(file));
      }
      await loader.load();
    }
    Directory(_shots!).createSync(recursive: true);
  });

  Future<void> shot(WidgetTester tester, String name) async {
    final folder = _shots;
    if (folder == null) return;
    await tester.runAsync(() async {
      final boundary = _frame.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$folder/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
    });
  }

  tearDown(() {
    L10n.table = const {};
    L10n.language = 'en';
  });

  void useLanguage(String language) {
    L10n.language = language;
    L10n.table = Map<String, String>.from(jsonDecode(File('assets/l10n/$language.json').readAsStringSync()) as Map);
  }

  UsageRecorder recorder() {
    final clock = DateTime(2026, 12, 6, 21);
    final recorder = UsageRecorder(preferences: MemoryPreferences(), isIncognito: () => false, now: () => clock);
    final today = UsageDay.of(clock);
    recorder.ledger
      // Four days, in the order they happened.
      ..addTime(UsageArea.video, DateTime(2026, 11, 28, 22), DateTime(2026, 11, 28, 23))
      ..addTime(UsageArea.learning, DateTime(2026, 12, 4, 8), DateTime(2026, 12, 4, 8, 15))
      ..addTime(UsageArea.image, DateTime(2026, 12, 5, 9), DateTime(2026, 12, 5, 9, 40))
      ..addTime(UsageArea.comics, DateTime(2026, 12, 6, 20), DateTime(2026, 12, 6, 21, 25))
      ..addKind(UsageKind.pages, UsageArea.comics, 1234, today)
      ..addKind(UsageKind.searches, UsageArea.video, 3, today)
      ..addKind(UsageKind.searches, UsageArea.image, 2, today);
    return recorder;
  }

  Future<void> show(WidgetTester tester, {required UsageRecorder recorder, bool safeMode = false, Brightness brightness = Brightness.light}) async {
    tester.view.physicalSize = const Size(1206, 2622);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final badge = MemberBadge()..since = MemberEvidence(DateTime(2025, 3, 1).millisecondsSinceEpoch / 1000, MemberSource.install);
    await tester.pumpWidget(
      RepaintBoundary(
        key: _frame,
        child: CupertinoApp(
          theme: tegnalTheme(brightness),
          home: UsageDashboard(
            sources: UsageSources(adultModesClosed: () => safeMode),
            recorder: recorder,
            badge: badge,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('the page shows the record, a card for each mode and the privacy line', (tester) async {
    useLanguage('en');
    final record = recorder();
    addTearDown(record.dispose);
    await show(tester, recorder: record);
    expect(find.byKey(const Key('usage.dashboard')), findsOneWidget);
    expect(find.text('Usage'), findsWidgets);
    expect(find.text('3 hr, 20 min'), findsOneWidget, reason: 'total time');
    expect(find.text('1 hr, 25 min'), findsWidgets, reason: 'today, and comics time');
    expect(find.text('1,234'), findsOneWidget, reason: 'pages read, grouped');
    for (final area in UsageArea.values) {
      await tester.scrollUntilVisible(find.byKey(Key('usage.area.${area.name}')), 300, scrollable: find.byType(Scrollable).first);
      expect(find.byKey(Key('usage.area.${area.name}')), findsOneWidget);
    }
    await tester.scrollUntilVisible(find.textContaining('never sent to the developer'), 300, scrollable: find.byType(Scrollable).first);
    expect(find.textContaining('Safe Mode'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('screenshots, when asked for', (tester) async {
    if (_shots == null) return;
    for (final brightness in Brightness.values) {
      useLanguage('ko');
      final record = recorder();
      addTearDown(record.dispose);
      await show(tester, recorder: record, brightness: brightness);
      final scrollable = find.byType(Scrollable).first;
      for (var page = 0; page < 4; page++) {
        await shot(tester, 'usage_${brightness.name}_$page');
        await tester.drag(scrollable, const Offset(0, -700));
        await tester.pumpAndSettle();
      }
    }
  });

  testWidgets('Safe Mode leaves out Comics and Video Mode and says so', (tester) async {
    useLanguage('en');
    final record = recorder();
    addTearDown(record.dispose);
    await show(tester, recorder: record, safeMode: true);
    expect(find.text('55 min'), findsWidgets, reason: 'total time without comics and video: image 40 and learning 15');
    expect(find.text('1,234'), findsNothing);
    await tester.scrollUntilVisible(find.textContaining('closed by Safe Mode'), 300, scrollable: find.byType(Scrollable).first);
    expect(find.byKey(const Key('usage.area.comics')), findsNothing);
    expect(find.byKey(const Key('usage.area.video')), findsNothing);
    expect(find.text('2'), findsWidgets, reason: 'only image mode\'s searches');
    expect(tester.takeException(), isNull);
  });

  testWidgets('an empty record says it starts now, in Korean', (tester) async {
    useLanguage('ko');
    final record = UsageRecorder(preferences: MemoryPreferences(), isIncognito: () => false);
    addTearDown(record.dispose);
    await show(tester, recorder: record);
    expect(find.byWidgetPredicate((widget) => widget is Text && (widget.data ?? '').replaceAll('\u2060', '').contains('기록이 시작됩니다')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('durations read as iOS writes them', () {
    useLanguage('en');
    expect(UsageFormat.duration(0), '0 min');
    expect(UsageFormat.duration(59), '0 min');
    expect(UsageFormat.duration(3600), '1 hr');
    expect(UsageFormat.duration(12000), '3 hr, 20 min');
    expect(UsageFormat.duration(86400 * 3 + 600), '72 hr', reason: 'hours only from two days on');
    expect(UsageFormat.days(1), '1 day');
    expect(UsageFormat.days(1200), '1,200 days');
    useLanguage('ko');
    expect(UsageFormat.duration(12000), '3시간 20분');
    expect(UsageFormat.duration(0), '0분');
    useLanguage('ja');
    expect(UsageFormat.duration(12000), '3 時間 20 分');
  });
}
