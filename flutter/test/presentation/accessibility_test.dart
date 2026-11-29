// TalkBack and reduced-motion behaviour from the accessibility audit (docs/store/accessibility-audit.md §4):
// the way back to the home scene, page semantics in the reader, announcements and judged quiz choices.

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction, SemanticsAction, SemanticsNode;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/presentation/content/reader_pager.dart';
import 'package:tegnal/presentation/design/announce.dart';
import 'package:tegnal/presentation/home/home_stage.dart';
import 'package:tegnal/presentation/lab/lab_kit.dart';
import 'package:tegnal/presentation/library/library_routes.dart';
import 'package:tegnal/presentation/settings/settings_home.dart';
import 'package:tegnal/presentation/settings/settings_view.dart';
import 'package:tegnal/presentation/study_mode/study_kit.dart';
import 'package:tegnal/presentation/study_mode/study_lesson_parts.dart';

Widget host(Widget child, {bool reduceMotion = false}) => CupertinoApp(
  builder: (context, home) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
    child: home!,
  ),
  home: CupertinoPageScaffold(child: child),
);

List<String?> actionLabels(SemanticsNode node) =>
    node.getSemanticsData().customSemanticsActionIds?.map((id) => CustomSemanticsAction.getAction(id)?.label).toList() ?? const [];

/// What the app asked TalkBack to say.
List<String> captureAnnouncements(WidgetTester tester) {
  final said = <String>[];
  tester.binding.defaultBinaryMessenger.setMockDecodedMessageHandler<Object?>(SystemChannels.accessibility, (message) async {
    final event = message as Map?;
    final data = event?['data'] as Map?;
    if (event?['type'] == 'announce' && data?['message'] is String) said.add(data!['message'] as String);
    return null;
  });
  addTearDown(() => tester.binding.defaultBinaryMessenger.setMockDecodedMessageHandler<Object?>(SystemChannels.accessibility, null));
  return said;
}

void main() {
  final shared = HomeStage.shared;
  tearDown(() => HomeStage.shared = shared);

  HomeStage stage({required bool enabled, VoidCallback? goHome}) =>
      HomeStage(defaults: MemoryPreferences(), booruDefaults: MemoryPreferences(), enabled: enabled)..goHome = goHome;

  group('the way back to the home scene', () {
    Future<void> pumpSettings(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1206, 4000);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        host(
          ListView(
            children: [SettingsHome(booru: false, open: (_) {}, top: const [])],
          ),
        ),
      );
    }

    testWidgets('Settings offers Back to the Start only where the home scene is in use', (tester) async {
      HomeStage.shared = stage(enabled: false);
      await pumpSettings(tester);
      expect(find.byKey(const Key('settings.home')), findsNothing);

      var went = 0;
      HomeStage.shared = stage(enabled: true, goHome: () => went++);
      await pumpSettings(tester);
      final row = find.byKey(const Key('settings.home'));
      expect(row, findsOneWidget);
      expect(
        tester.getTopLeft(row).dy,
        greaterThan(tester.getTopLeft(find.byKey(Key('settings.category.${SettingsCategory.start.name}'))).dy),
        reason: 'under Start & Safe Mode',
      );
      await tester.tap(row);
      expect(went, 1);
    });

    testWidgets('every lab header ends with a house button that goes home, or to the library without the scene', (tester) async {
      final handle = tester.ensureSemantics();
      var went = 0;
      HomeStage.shared = stage(enabled: true, goHome: () => went++);
      await tester.pumpWidget(
        host(
          const LabHeader(
            kicker: TextSpan(text: 'Season 1'),
            title: 'Deck',
          ),
        ),
      );
      expect(find.bySemanticsLabel('Back to the Start'), findsOneWidget);
      await tester.tap(find.byKey(const Key('lab.exit')));
      expect(went, 1);

      HomeStage.shared = stage(enabled: false);
      final mode = StudyMode.forTesting();
      await tester.pumpWidget(host(LabHomeButton(mode: mode)));
      expect(find.bySemanticsLabel('Back to the Library'), findsOneWidget);
      handle.dispose();
    });
  });

  group('reader pages', () {
    Future<SemanticsNode> pumpPage(WidgetTester tester, {required int index, required bool rtl, required List<int> moves, bool horizontal = true}) async {
      await tester.pumpWidget(
        host(ReaderPageSemantics(index: index, total: 20, rtl: rtl, horizontal: horizontal, move: moves.add, child: const SizedBox(width: 300, height: 400))),
      );
      return tester.getSemantics(find.byType(ReaderPageSemantics));
    }

    testWidgets('a page says where it is and offers the pages either side', (tester) async {
      final handle = tester.ensureSemantics();
      final moves = <int>[];
      final node = await pumpPage(tester, index: 2, rtl: false, moves: moves);
      expect(node.label, 'Page 3 of 20');
      expect(actionLabels(node), containsAll(['Next Page', 'Previous Page']));
      final first = await pumpPage(tester, index: 0, rtl: false, moves: moves);
      expect(actionLabels(first), ['Next Page'], reason: 'nothing comes before the first page');
      handle.dispose();
    });

    void perform(WidgetTester tester, SemanticsAction action) {
      final node = tester.getSemantics(find.byType(ReaderPageSemantics));
      node.owner!.performAction(node.id, action);
    }

    testWidgets('scrolling left goes on when reading left to right, and back when right to left', (tester) async {
      final handle = tester.ensureSemantics();
      final moves = <int>[];
      await pumpPage(tester, index: 5, rtl: false, moves: moves);
      perform(tester, SemanticsAction.scrollLeft);
      perform(tester, SemanticsAction.scrollRight);
      expect(moves, [1, -1]);
      moves.clear();
      await pumpPage(tester, index: 5, rtl: true, moves: moves);
      perform(tester, SemanticsAction.scrollLeft);
      perform(tester, SemanticsAction.scrollRight);
      expect(moves, [-1, 1]);
      final vertical = await pumpPage(tester, index: 5, rtl: false, moves: moves, horizontal: false);
      expect(vertical.getSemanticsData().hasAction(SemanticsAction.scrollLeft), isFalse, reason: 'vertical pages keep the list’s own scrolling');
      handle.dispose();
    });
  });

  group('announcements', () {
    testWidgets('a brief notice is said to TalkBack', (tester) async {
      final said = captureAnnouncements(tester);
      await tester.pumpWidget(
        host(
          Builder(
            builder: (context) => CupertinoButton(onPressed: () => showTransientMessage(context, 'Saved'), child: const Text('Go')),
          ),
        ),
      );
      await tester.tap(find.text('Go'));
      await tester.pump();
      expect(said, ['Saved']);
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('a verdict that replaces what was there is said once', (tester) async {
      final said = captureAnnouncements(tester);
      await tester.pumpWidget(host(const AnnounceOnShow(message: 'Correct', child: Text('Correct'))));
      await tester.pump();
      await tester.pump();
      expect(said, ['Correct']);
    });
  });

  testWidgets('a judged choice shows a mark as well as its colour, and says right or wrong', (tester) async {
    final handle = tester.ensureSemantics();
    Widget choices() => host(
      const Column(
        children: [
          StudyChoiceButton(state: StudyChoiceState.right, onPressed: null, child: Text('smile')),
          StudyChoiceButton(state: StudyChoiceState.wrong, onPressed: null, child: Text('frown')),
          StudyChoiceButton(state: StudyChoiceState.faded, onPressed: null, child: Text('wink')),
        ],
      ),
    );
    await tester.pumpWidget(choices());
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('study.choice.mark.right')), findsOneWidget);
    expect(find.byKey(const Key('study.choice.mark.wrong')), findsOneWidget);
    expect(find.byIcon(CupertinoIcons.checkmark_circle_fill), findsOneWidget);
    expect(find.byIcon(CupertinoIcons.xmark_circle_fill), findsOneWidget);
    expect(tester.getSemantics(find.ancestor(of: find.text('smile'), matching: find.byType(StudyChoiceButton))).value, 'Correct');
    expect(tester.getSemantics(find.ancestor(of: find.text('frown'), matching: find.byType(StudyChoiceButton))).value, 'Incorrect');
    handle.dispose();
  });

  testWidgets('the gesture settings page builds its semantics without an assertion', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(const CupertinoApp(home: ViewerGestureSettings()));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const CupertinoApp(home: ThumbnailGestureSettings(booru: true)));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    handle.dispose();
  });
}
