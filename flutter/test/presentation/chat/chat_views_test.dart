// The chatbot screens: the exercise marker's states and the exercise panel's two resting heights
// (`ChatToolViews.swift`'s marker and panel).

import 'dart:convert';
import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/chat/chat_client.dart';
import 'package:tegnal/core/chat/chat_fixture.dart';
import 'package:tegnal/core/chat/chat_models.dart';
import 'package:tegnal/core/chat/chat_store.dart';
import 'package:tegnal/core/support/l10n.dart';
import 'package:tegnal/presentation/chat/chat_conversation_view.dart';
import 'package:tegnal/presentation/chat/chat_views.dart';
import 'package:tegnal/presentation/design/tegnal_theme.dart';

import '../study/study_test_support.dart';

const exerciseJSON =
    '{"title":"명암 3단계 크로키","instruction":"밝은 면, 중간, 그림자만 칠해 보세요.","tags":["solo","monochrome","chiaroscuro"],"goal":{"kind":"time","value":300}}';

void main() {
  setUpAll(() {
    L10n.language = 'ko';
    L10n.table = (jsonDecode(File('assets/l10n/ko.json').readAsStringSync()) as Map).cast<String, String>();
  });

  String plain(String text) => text.replaceAll('⁠', '');

  /// A store with the fixture's bot list saved and one coach answer that proposes an exercise.
  ChatStore store(Directory folder, {ChatToolCall? tool}) {
    final disk = ChatDisk(folder);
    disk.saveState(disk.state()..noticeAccepted = true);
    disk.saveBots(ChatBotList.parse(jsonDecode(ChatFixtureTransport.bots(unlocked: false)))!);
    disk.saveConversation([
      ChatMessage(role: ChatRole.user, text: '명암이 부족해'),
      ChatMessage(
        role: ChatRole.assistant,
        text: '명암 연습을 해 볼까요?',
        tools: [tool ?? ChatToolCall(name: 'exercise', input: jsonDecode(exerciseJSON))],
      ),
    ], 'croquis-coach');
    return ChatStore(
      client: ChatClient(transport: ChatFixtureTransport(cannedEverything: true)),
      credentials: MemoryChatCredentials(token: 't'),
      disk: disk,
    );
  }

  Future<(ChatStore, StudyHarness)> pumpConversation(WidgetTester tester, {ChatToolCall? tool}) async {
    final harness = StudyHarness();
    final folder = Directory.systemTemp.createTempSync('chat-view-');
    addTearDown(() => folder.deleteSync(recursive: true));
    final chat = store(folder, tool: tool);
    tester.view.physicalSize = const Size(1206, 2622);
    tester.view.devicePixelRatio = 3;
    tester.view.padding = const FakeViewPadding(top: 62 * 3, bottom: 34 * 3);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      CupertinoApp(
        theme: tegnalTheme(Brightness.dark),
        home: ChatConversationView(chat: chat, botID: 'croquis-coach', booru: harness.booru),
      ),
    );
    await tester.pump();
    return (chat, harness);
  }

  testWidgets('the marker shows proposed, running, finished and skipped', (tester) async {
    final (chat, _) = await pumpConversation(tester);
    final marker = find.byKey(const Key('chat.exercise.marker'));
    expect(marker, findsOneWidget);
    String state() => plain(tester.widgetList<Text>(find.descendant(of: marker, matching: find.byType(Text))).map((text) => text.data).join('|'));
    expect(state(), contains('시작 전 · 5분'));

    await tester.tap(find.byKey(const Key('chat.exercise.start')));
    await tester.pump();
    expect(chat.run, isNotNull);
    expect(state(), contains('진행 중 5:00'));
    expect(chat.run!.controller.session.deadline, isNotNull, reason: 'Start starts the roulette engine\'s clock');

    chat.stopRun();
    await tester.pumpAndSettle();
  });

  testWidgets('a finished exercise offers Do it again; a skipped one says so', (tester) async {
    final done = ChatToolCall(
      name: 'exercise',
      input: jsonDecode(exerciseJSON),
      result: 'completed',
      outcome: const ChatExerciseOutcome(completed: true, seconds: 252, goal: 300),
    );
    await pumpConversation(tester, tool: done);
    final marker = find.byKey(const Key('chat.exercise.marker'));
    String state() => plain(tester.widgetList<Text>(find.descendant(of: marker, matching: find.byType(Text))).map((text) => text.data).join('|'));
    expect(state(), contains('완료 · 4분 12초'));
    expect(find.byKey(const Key('chat.exercise.again')), findsOneWidget);
    expect(find.byKey(const Key('chat.exercise.panel')), findsNothing, reason: 'A finished exercise leaves the panel');
  });

  testWidgets('a skipped exercise reads 건너뜀', (tester) async {
    final skipped = ChatToolCall(
      name: 'exercise',
      input: jsonDecode(exerciseJSON),
      result: 'skipped',
      outcome: const ChatExerciseOutcome(completed: false, goal: 300),
    );
    await pumpConversation(tester, tool: skipped);
    final marker = find.byKey(const Key('chat.exercise.marker'));
    final texts = tester.widgetList<Text>(find.descendant(of: marker, matching: find.byType(Text))).map((text) => plain(text.data ?? ''));
    expect(texts, contains('건너뜀'));
  });

  testWidgets('the panel rests at peek or full, and full reaches the top inset', (tester) async {
    final (chat, _) = await pumpConversation(tester);
    final panel = find.byKey(const Key('chat.exercise.panel'));
    final input = find.byKey(const Key('chat.input'));
    await tester.pumpAndSettle();
    expect(tester.getSize(panel).height, 80, reason: 'A proposed exercise rests at peek');
    expect(tester.getBottomLeft(panel).dy, lessThanOrEqualTo(tester.getTopLeft(input).dy), reason: 'It sits above the input bar');

    await tester.tap(find.byKey(const Key('chat.exercise.start')));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(tester.getTopLeft(panel).dy, closeTo(62, 0.5), reason: 'Start raises it to full, up to the top inset');
    expect(find.byKey(const Key('chat.new')).hitTestable(), findsNothing, reason: 'Full hides the bar');
    expect(find.byKey(const Key('chat.exercise.clock')), findsOneWidget);

    await tester.tap(find.byKey(const Key('chat.panel.grabber')));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(tester.getSize(panel).height, 80, reason: 'Tapping the grabber toggles');

    // A short slow drag settles back; a fling up goes to full.
    await tester.drag(find.byKey(const Key('chat.panel.grabber')), const Offset(0, -60));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(tester.getSize(panel).height, 80);
    await tester.fling(find.byKey(const Key('chat.panel.grabber')), const Offset(0, -120), 1500);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(tester.getTopLeft(panel).dy, closeTo(62, 0.5));

    // Typing lowers it to peek; it never goes below peek.
    await tester.tap(input, warnIfMissed: false);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    await tester.tap(find.byKey(const Key('chat.input')));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(tester.getSize(panel).height, 80);
    await tester.drag(find.byKey(const Key('chat.panel.grabber')), const Offset(0, 200));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(tester.getSize(panel).height, 80);

    // Done: the panel goes and the coach is asked to react.
    await tester.tap(find.byKey(const Key('chat.exercise.peekDone')));
    await tester.pump();
    expect(chat.run, isNull);
    expect(chat.messages('croquis-coach')[1].tools.first.result, 'completed');
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(panel, findsNothing);
    await tester.runAsync(() => chat.idle());
    await tester.pumpAndSettle();
  });

  testWidgets('the settings row and the card grid', (tester) async {
    final harness = StudyHarness();
    final folder = Directory.systemTemp.createTempSync('chat-grid-');
    addTearDown(() => folder.deleteSync(recursive: true));
    final chat = store(folder);
    tester.view.physicalSize = const Size(1206, 2622);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      CupertinoApp(
        theme: tegnalTheme(Brightness.dark),
        home: Builder(
          builder: (context) => CupertinoPageScaffold(
            child: Center(
              child: ChatSettingsRow(
                onTap: () => Navigator.of(context).push(
                  CupertinoPageRoute<void>(
                    builder: (_) => ChatHomeView(booru: harness.booru, chat: chat),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.text(L10n.text('chat.beta')), findsOneWidget);
    await tester.tap(find.byKey(const Key('booru.chatLink')));
    await tester.pumpAndSettle();
    // The saved list shows at once: two columns of 3:4 cards on a phone.
    final coach = tester.getRect(find.byKey(const Key('chat.bot.croquis-coach')));
    final mentor = tester.getRect(find.byKey(const Key('chat.bot.pose-mentor')));
    expect(coach.top, mentor.top);
    expect(coach.width, closeTo(179, 1));
    expect(coach.height / coach.width, closeTo(4 / 3, 0.01));
    expect(find.text(L10n.text('chat.card.locked')), findsOneWidget);
    expect(find.text(L10n.text('chat.card.update')), findsWidgets);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 400)));
    await tester.pumpAndSettle();
  });
}
