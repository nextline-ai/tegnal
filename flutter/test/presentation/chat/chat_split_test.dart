// 채팅 on a wide window (iOS `ChatAreaViews.swift`, docs/plans/large-screen.md phase 4): the conversations beside the
// open one, the newest when none was chosen, the chosen row tinted, the area's tabs still showing. Phones and small
// tablets upright push the conversation over the list as before.
import 'dart:convert';
import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/app/app_notice.dart';
import 'package:tegnal/core/chat/chat_client.dart';
import 'package:tegnal/core/chat/chat_fixture.dart';
import 'package:tegnal/core/chat/chat_models.dart';
import 'package:tegnal/core/chat/chat_store.dart';
import 'package:tegnal/core/support/l10n.dart';
import 'package:tegnal/presentation/chat/chat_area_views.dart';
import 'package:tegnal/presentation/chat/chat_conversation_view.dart';
import 'package:tegnal/presentation/design/layout_metrics.dart';
import 'package:tegnal/presentation/design/tegnal_theme.dart';

import '../study/study_test_support.dart';

void main() {
  setUpAll(() {
    AppNotices.shared.build = 99;
    L10n.language = 'ko';
    L10n.table = (jsonDecode(File('assets/l10n/ko.json').readAsStringSync()) as Map).cast<String, String>();
  });

  /// A store with two conversations; the coach's is the newer. Returns it and the two ids, newest first.
  (ChatStore, String, String) store() {
    final folder = Directory.systemTemp.createTempSync('chat-split-');
    addTearDown(() => folder.deleteSync(recursive: true));
    final disk = ChatDisk(folder);
    disk.saveState(disk.state()..noticeAccepted = true);
    disk.saveBots(ChatBotList.parse(jsonDecode(ChatFixtureTransport.bots(ChatFixtureDevice())))!);
    final now = DateTime.now();
    final newer = ChatThread(bot: 'croquis-coach', count: 2, preview: '명암 연습을 해 볼까요?', updated: now);
    final older = ChatThread(bot: 'croquis-coach', count: 2, preview: '좋아요', created: now.subtract(const Duration(days: 1)));
    for (final (thread, line) in [(newer, '명암 연습을 해 볼까요?'), (older, '좋아요')]) {
      disk.saveMessages([ChatMessage(role: ChatRole.user, text: '안녕'), ChatMessage(role: ChatRole.assistant, text: line)], thread.id);
    }
    disk.saveThreads([older, newer]);
    final chat = ChatStore(
      client: ChatClient(transport: ChatFixtureTransport(cannedEverything: true)..pace = Duration.zero),
      credentials: MemoryChatCredentials(token: 't'),
      disk: disk,
    );
    return (chat, newer.id, older.id);
  }

  void window(WidgetTester tester, double width, double height, {double scale = 2}) {
    tester.view.physicalSize = Size(width * scale, height * scale);
    tester.view.devicePixelRatio = scale;
    tester.view.padding = FakeViewPadding(top: 24 * scale, bottom: 20 * scale);
    addTearDown(tester.view.reset);
  }

  Future<(ChatStore, String, String)> pumpChats(WidgetTester tester, {String? opening}) async {
    final harness = StudyHarness();
    final (chat, newer, older) = store();
    await tester.pumpWidget(
      CupertinoApp(
        theme: tegnalTheme(Brightness.dark),
        home: Builder(
          builder: (context) => CupertinoPageScaffold(
            child: Center(
              child: CupertinoButton(
                key: const Key('open'),
                onPressed: () => openChatArea(context, booru: harness.booru, chat: chat, opening: opening == 'older' ? older : null),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('open')));
    await tester.pumpAndSettle();
    if (opening == null) {
      await tester.tap(find.byKey(const Key('chat.tab.chats')));
      await tester.pumpAndSettle();
    }
    return (chat, newer, older);
  }

  Finder conversation() => find.byType(ChatConversationView);
  String showing(WidgetTester tester) => tester.widget<ChatConversationView>(conversation()).thread;

  /// The row's fill: the chat's tint, lightly, while its conversation shows.
  bool tinted(WidgetTester tester, String id) =>
      tester.widget<ColoredBox>(find.descendant(of: find.byKey(Key('chat.thread.croquis-coach.$id')), matching: find.byType(ColoredBox)).first).color.a > 0;

  testWidgets('a phone pushes the conversation over the list, its tabs stepping aside', (tester) async {
    window(tester, 402, 874, scale: 3);
    final (_, newer, _) = await pumpChats(tester);
    expect(find.byType(ChatThreadsView), findsOneWidget);
    expect(conversation(), findsNothing, reason: 'nothing opens beside the list');
    await tester.tap(find.byKey(Key('chat.thread.croquis-coach.$newer')));
    await tester.pumpAndSettle();
    expect(showing(tester), newer);
    expect(find.byKey(const Key('chat.back')), findsOneWidget);
    expect(find.byKey(const Key('chat.tab.chats')).hitTestable(), findsNothing, reason: 'the dock steps aside inside a conversation');
  });

  testWidgets('a small tablet upright keeps the list alone', (tester) async {
    window(tester, 744, 1133);
    await pumpChats(tester);
    expect(conversation(), findsNothing);
  });

  for (final (width, height, listWidth) in [(1194.0, 834.0, 360.0), (1376.0, 1032.0, 400.0)]) {
    testWidgets('${width.toInt()} × ${height.toInt()}: the conversations beside the open one', (tester) async {
      window(tester, width, height);
      final (_, newer, older) = await pumpChats(tester);

      // The newest opens when none was chosen, beside a list of the list's width, without a way back.
      expect(showing(tester), newer);
      expect(tester.widget<ChatConversationView>(conversation()).beside, isTrue);
      expect(find.byKey(const Key('chat.back')), findsNothing);
      expect(tester.getRect(find.byType(ChatThreadsView)).width, listWidth);
      expect(tester.getRect(conversation()).left, closeTo(listWidth + 0.5, 0.5));
      expect(tinted(tester, newer), isTrue);
      expect(tinted(tester, older), isFalse);

      // The tabs stay, in a capsule at the top of the window as iPadOS draws them, above the conversation's header.
      final chats = find.byKey(const Key('chat.tab.chats'));
      expect(chats.hitTestable(), findsOneWidget);
      final capsule = tester.getRect(find.byKey(const Key('chat.topTabs')));
      expect(capsule.center.dx, closeTo(width / 2, 1));
      expect(capsule.top, lessThan(80));

      // A row shows its conversation there.
      await tester.tap(find.byKey(Key('chat.thread.croquis-coach.$older')));
      await tester.pumpAndSettle();
      expect(showing(tester), older);
      expect(find.byType(ChatThreadsView), findsOneWidget, reason: 'the list stays');
      expect(tinted(tester, older), isTrue);
      expect(tinted(tester, newer), isFalse);

      // The conversation's column keeps the text column's reading width.
      expect(ReadableWidth.text.value, 720);

      // The other tabs keep the whole window, under the same capsule.
      await tester.tap(find.byKey(const Key('chat.tab.characters')));
      await tester.pumpAndSettle();
      expect(tester.getRect(find.byKey(const Key('chat.topTabs'))).center.dx, closeTo(width / 2, 1));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a conversation opened into the area shows beside the list', (tester) async {
    window(tester, 1194, 834);
    final (_, _, older) = await pumpChats(tester, opening: 'older');
    expect(showing(tester), older);
    expect(find.byType(ChatThreadsView), findsOneWidget);
    expect(find.byKey(const Key('chat.back')), findsNothing);
  });
}
