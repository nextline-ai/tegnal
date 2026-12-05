// The chatbot screens: the exercise marker's states and the exercise panel's two resting heights, the area with its own
// dock, the card → page → conversation flow, the page's action, the viewer pill, and the settings tile
// (`ChatToolViews.swift`, `ChatAreaViews.swift`, `ChatBotInfoView.swift`, `SettingsIconTile`).

import 'dart:convert';
import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/app/app_notice.dart';
import 'package:tegnal/core/chat/chat_capabilities.dart';
import 'package:tegnal/core/chat/chat_client.dart';
import 'package:tegnal/core/chat/chat_exercise_run.dart';
import 'package:tegnal/core/chat/chat_fixture.dart';
import 'package:tegnal/core/chat/chat_models.dart';
import 'package:tegnal/core/chat/chat_store.dart';
import 'package:tegnal/core/support/l10n.dart';
import 'package:tegnal/presentation/chat/chat_area_views.dart';
import 'package:tegnal/presentation/chat/chat_bot_info_view.dart';
import 'package:tegnal/presentation/chat/chat_conversation_view.dart';
import 'package:tegnal/presentation/chat/chat_pet_view.dart';
import 'package:tegnal/presentation/chat/chat_tool_views.dart';
import 'package:tegnal/presentation/chat/chat_views.dart';
import 'package:tegnal/presentation/design/context_menu.dart';
import 'package:tegnal/presentation/design/system_colors.dart';
import 'package:tegnal/presentation/design/tegnal_theme.dart';
import 'package:tegnal/presentation/settings/settings_rows.dart';

import '../study/study_test_support.dart';

const exerciseJSON =
    '{"title":"명암 3단계 크로키","instruction":"밝은 면, 중간, 그림자만 칠해 보세요.","tags":["solo","monochrome","chiaroscuro"],"goal":{"kind":"time","value":300}}';

void main() {
  setUpAll(() {
    // A build that runs every fixture bot but the one that needs a later app (its unknown capability).
    AppNotices.shared.build = 99;
    L10n.language = 'ko';
    L10n.table = (jsonDecode(File('assets/l10n/ko.json').readAsStringSync()) as Map).cast<String, String>();
  });

  String plain(String text) => text.replaceAll('⁠', '');

  /// The fixture's bot list as the server would send it, with [edit] applied to its device first.
  ChatBotList fixtureList({void Function(ChatFixtureDevice device)? edit, bool? unlocked}) {
    final device = ChatFixtureDevice();
    edit?.call(device);
    final list = ChatBotList.parse(jsonDecode(ChatFixtureTransport.bots(device)))!;
    if (unlocked == null) return list;
    return ChatBotList(access: list.access, unlocked: unlocked, tier: list.tier, credits: list.credits, notice: list.notice, bots: list.bots);
  }

  /// A store with the fixture's bot list saved and, when [tool] or [coach] asks, one coach conversation whose answer
  /// proposes an exercise. Returns the store and that conversation's id.
  (ChatStore, String?) store(Directory folder, {ChatToolCall? tool, bool coach = true, ChatBotList? list}) {
    final disk = ChatDisk(folder);
    disk.saveState(disk.state()..noticeAccepted = true);
    disk.saveBots(list ?? fixtureList());
    String? id;
    if (coach) {
      final messages = [
        ChatMessage(role: ChatRole.user, text: '명암이 부족해'),
        ChatMessage(
          role: ChatRole.assistant,
          text: '명암 연습을 해 볼까요?',
          tools: [tool ?? ChatToolCall(name: 'exercise', input: jsonDecode(exerciseJSON))],
        ),
      ];
      final thread = ChatThread(bot: 'croquis-coach', count: messages.length, preview: '명암 연습을 해 볼까요?');
      disk.saveMessages(messages, thread.id);
      disk.saveThreads([thread]);
      id = thread.id;
    }
    final ChatTransport transport = list == null ? (ChatFixtureTransport(cannedEverything: true)..pace = Duration.zero) : _Offline();
    return (
      ChatStore(
        client: ChatClient(transport: transport),
        credentials: MemoryChatCredentials(token: 't'),
        disk: disk,
      ),
      id,
    );
  }

  void phone(WidgetTester tester) {
    tester.view.physicalSize = const Size(1206, 2622);
    tester.view.devicePixelRatio = 3;
    tester.view.padding = const FakeViewPadding(top: 62 * 3, bottom: 34 * 3);
    addTearDown(tester.view.reset);
  }

  Directory folder() {
    final folder = Directory.systemTemp.createTempSync('chat-view-');
    addTearDown(() => folder.deleteSync(recursive: true));
    return folder;
  }

  Future<(ChatStore, String, StudyHarness)> pumpConversation(WidgetTester tester, {ChatToolCall? tool}) async {
    final harness = StudyHarness();
    final (chat, thread) = store(folder(), tool: tool);
    phone(tester);
    await tester.pumpWidget(
      CupertinoApp(
        theme: tegnalTheme(Brightness.dark),
        home: ChatConversationView(chat: chat, thread: thread!, booru: harness.booru),
      ),
    );
    await tester.pump();
    return (chat, thread, harness);
  }

  /// The chatbot area as the settings row opens it.
  Future<(ChatStore, StudyHarness)> pumpArea(WidgetTester tester, {ChatBotList? list, bool coach = false}) async {
    final harness = StudyHarness();
    final (chat, _) = store(folder(), coach: coach, list: list);
    phone(tester);
    await tester.pumpWidget(
      CupertinoApp(
        theme: tegnalTheme(Brightness.dark),
        home: Builder(
          builder: (context) => CupertinoPageScaffold(
            child: Center(
              child: ChatSettingsRow(
                onTap: () => openChatArea(context, booru: harness.booru, chat: chat),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('booru.chatLink')));
    await tester.pumpAndSettle();
    return (chat, harness);
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 400)));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
  }

  testWidgets('§11.2: video cards and a video exercise say quietly that video mode cannot be used now', (tester) async {
    // No video website is connected in the harness, so video mode is not usable: no search, no empty hole.
    await pumpConversation(
      tester,
      tool: ChatToolCall(name: 'videos', input: {'query': 'figure drawing', 'caption': '동세 크로키 영상'}),
    );
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const Key('chat.videos')), findsOneWidget);
    expect(find.text('동세 크로키 영상'), findsOneWidget);
    expect(find.byKey(const Key('chat.videos.unavailable')), findsOneWidget);
    expect(find.byKey(const Key('chat.video.card')), findsNothing);
  });

  testWidgets('§11.2: a video exercise shows its search and the quiet unavailable state', (tester) async {
    await pumpConversation(
      tester,
      tool: ChatToolCall(
        name: 'exercise',
        input: {
          'title': '영상 크로키',
          'instruction': '',
          'tags': <String>[],
          'goal': {'kind': 'time', 'value': 120},
          'media': 'video',
          'query': 'figure drawing',
        },
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('영상 크로키'), findsWidgets, reason: 'The marker and the panel');
    await tester.tap(find.byKey(const Key('chat.panel.grabber')));
    await tester.pumpAndSettle();
    expect(find.text('figure drawing'), findsOneWidget, reason: 'The search, where an image exercise shows its tags');
    expect(find.byKey(const Key('chat.videos.unavailable')), findsOneWidget);
  });

  testWidgets('the marker shows proposed, running, finished and skipped', (tester) async {
    final (chat, _, _) = await pumpConversation(tester);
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

  testWidgets('a line broken in the middle of a long message keeps the caret in view', (tester) async {
    await pumpConversation(tester);
    await tester.pumpAndSettle();
    final input = find.byKey(const Key('chat.input'));
    await tester.tap(input);
    await tester.pumpAndSettle();
    await tester.enterText(input, List.generate(9, (line) => 'line $line').join('\n'));
    await tester.pumpAndSettle();
    final field = find.descendant(of: input, matching: find.byType(EditableText));
    final editable = tester.state<EditableTextState>(field);
    // The caret on a line in the middle, then the field scrolled so that line is its last visible one.
    final scrollable = tester.state<ScrollableState>(find.descendant(of: field, matching: find.byType(Scrollable)));
    editable.userUpdateTextEditingValue(
      editable.textEditingValue.copyWith(selection: TextSelection.collapsed(offset: editable.textEditingValue.text.indexOf('line 5') - 1)),
      SelectionChangedCause.tap,
    );
    await tester.pumpAndSettle();
    scrollable.position.jumpTo(17.0 * 1);
    await tester.pumpAndSettle();
    for (var step = 0; step < 4; step++) {
      final value = editable.textEditingValue;
      final at = value.selection.start;
      tester.testTextInput.updateEditingValue(
        TextEditingValue(
          text: value.text.replaceRange(at, value.selection.end, '\n'),
          selection: TextSelection.collapsed(offset: at + 1),
        ),
      );
      await tester.pumpAndSettle();
      final render = editable.renderEditable;
      final caret = render.getLocalRectForCaret(render.selection!.extent);
      expect(render.size.height, lessThan(6 * render.preferredLineHeight), reason: 'The field stops growing at five lines');
      expect(caret.top, greaterThanOrEqualTo(-0.5), reason: 'Step $step: the caret line is not above the field');
      expect(caret.bottom, lessThanOrEqualTo(render.size.height + 0.5), reason: 'Step $step: the caret line is not below the field');
    }
  });

  testWidgets('the panel rests at peek or full, and full reaches the top inset', (tester) async {
    final (chat, thread, _) = await pumpConversation(tester);
    final panel = find.byKey(const Key('chat.exercise.panel'));
    final input = find.byKey(const Key('chat.input'));
    await tester.pumpAndSettle();
    expect(tester.getSize(panel).height, 80, reason: 'A proposed exercise rests at peek');
    expect(tester.getBottomLeft(panel).dy, lessThanOrEqualTo(tester.getTopLeft(input).dy), reason: 'It sits above the input bar');

    await tester.tap(find.byKey(const Key('chat.exercise.start')));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(tester.getTopLeft(panel).dy, closeTo(62, 0.5), reason: 'Start raises it to full, up to the top inset');
    expect(find.byKey(const Key('chat.more')).hitTestable(), findsNothing, reason: 'Full hides the bar');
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
    expect(chat.messages(thread)[1].tools.first.result, 'completed');
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(panel, findsNothing);
    await tester.runAsync(() => chat.idle());
    await tester.pumpAndSettle();
  });

  testWidgets('the More menu lists its rows in order and hides what cannot be done', (tester) async {
    final (chat, thread, _) = await pumpConversation(tester);
    await tester.tap(find.byKey(const Key('chat.more')));
    await tester.pumpAndSettle();
    final state = tester.state<State<ChatConversationView>>(find.byType(ChatConversationView));
    List<String> titles() => [for (final action in (state as dynamic).moreActions() as List<ContextMenuAction>) plain(action.title)];
    // The coach offers one model and one effort: no 모델·추론; its answer can be made again.
    expect(titles(), ['새 대화', '대화 목록', '다시 생성', '보기', '내 이름', '챗봇 정보', '이 대화 삭제']);
    expect(find.text(L10n.text('chat.more.regenerate')), findsOneWidget, reason: 'The menu is on screen');
    await tester.tapAt(const Offset(20, 600));
    await tester.pumpAndSettle();
    chat.deleteThread(thread);
    await tester.pumpAndSettle();
  });

  testWidgets('the settings row opens the area with its own dock and tabs', (tester) async {
    final (chat, _) = await pumpArea(tester, coach: true);
    expect(find.byKey(const Key('chat.area')), findsOneWidget);
    expect(find.byKey(const Key('booru.chatLink')).hitTestable(), findsNothing, reason: 'The area covers settings');
    for (final tab in ['characters', 'chats', 'me']) {
      expect(find.byKey(Key('chat.tab.$tab')), findsOneWidget);
    }
    // The personal tab stands apart at the right end.
    expect(tester.getCenter(find.byKey(const Key('chat.tab.me'))).dx, greaterThan(tester.getCenter(find.byKey(const Key('chat.tab.chats'))).dx + 100));
    // Square cards, the name and line under the picture, no ⓘ.
    final coach = tester.getRect(find.byKey(const Key('chat.bot.croquis-coach')));
    final mentor = tester.getRect(find.byKey(const Key('chat.bot.pose-mentor')));
    expect(coach.top, mentor.top);
    expect(coach.width, closeTo(178, 1));
    expect(coach.height, greaterThan(coach.width + 30), reason: 'The picture is square and the text sits under it');
    expect(find.byKey(const Key('chat.info.croquis-coach')), findsNothing);
    expect(find.text(L10n.text('chat.card.locked')), findsOneWidget);

    await tester.tap(find.byKey(const Key('chat.tab.chats')));
    await tester.pumpAndSettle();
    expect(find.text(L10n.text('chat.tab.chats')), findsWidgets);
    expect(find.byType(ChatThreadRow), findsOneWidget);

    await tester.tap(find.byKey(const Key('chat.tab.me')));
    await tester.pumpAndSettle();
    expect(plain(tester.widget<Text>(find.byKey(const Key('chat.me.tier'))).data!), '일반');
    expect(find.byKey(const Key('chat.me.credits')), findsOneWidget);
    expect(find.byKey(const Key('chat.code')), findsOneWidget);
    expect(chat.credits?.weeklyLeft, 640);
    await settle(tester);
  });

  testWidgets('a card opens the page; talking opens the conversation; the dock steps aside', (tester) async {
    final (chat, _) = await pumpArea(tester);
    await tester.tap(find.byKey(const Key('chat.bot.cafe-haru')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat.page')), findsOneWidget);
    expect(chat.threads, isEmpty, reason: 'A card never starts a conversation by itself');
    expect(find.byKey(const Key('chat.tab.chats')).hitTestable(), findsNothing, reason: 'No dock on the page');
    expect(plain(tester.widget<Text>(find.byKey(const Key('chat.page.name'))).data!), '카페 하루');
    expect(find.byKey(const Key('chat.page.view')), findsOneWidget);
    expect(find.byKey(const Key('chat.page.model')), findsOneWidget, reason: 'Two models to choose from');

    await tester.tap(find.byKey(const Key('chat.page.talk')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat.input')), findsOneWidget);
    expect(chat.threads.length, 1);
    expect(find.byKey(const Key('chat.tab.chats')).hitTestable(), findsNothing, reason: 'No dock in a conversation');

    // Back twice: the grid and the dock again.
    await tester.tap(find.byKey(const Key('chat.back')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('chat.page.backButton')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat.tab.chats')).hitTestable(), findsOneWidget);
    await settle(tester);
  });

  testWidgets('the page shows what stands in the way, in order', (tester) async {
    Future<void> page(String bot, {ChatBotList? list}) async {
      await tester.pumpWidget(const SizedBox());
      await pumpArea(tester, list: list);
      await tester.dragUntilVisible(find.byKey(Key('chat.bot.$bot')), find.byType(CustomScrollView), const Offset(0, -200));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Key('chat.bot.$bot')));
      await tester.pumpAndSettle();
    }

    await page('pose-mentor');
    expect(find.byKey(const Key('chat.page.shop')), findsOneWidget, reason: 'Locked: the shop');
    await page('voice-tutor');
    expect(find.byKey(const Key('chat.page.update')), findsOneWidget, reason: 'Needs an update: the store');
    expect(find.byKey(const Key('chat.page.view')), findsNothing, reason: 'Nothing to set for a bot this app cannot run');
    // A tester bot listed on a device without a tier (`access` is code): the code.
    await page('sketch-buddy', list: fixtureList(edit: (device) => device.setTier('Beta', weekly: 10), unlocked: false));
    expect(find.byKey(const Key('chat.page.code')), findsOneWidget);
    // Paused: a disabled 대화하기 with the note.
    await page('cafe-haru', list: fixtureList(edit: (device) => device.access = 'closed'));
    final talk = find.byKey(const Key('chat.page.talk'));
    expect(talk, findsOneWidget);
    expect(tester.widget<GestureDetector>(talk).onTap, isNull);
    expect(find.text(L10n.text('chat.list.closed')), findsWidgets);
    await settle(tester);
  });

  testWidgets('with conversations the page continues the latest, and 새 대화 sits beside it', (tester) async {
    final (chat, _) = await pumpArea(tester, coach: true);
    await tester.tap(find.byKey(const Key('chat.bot.croquis-coach')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat.page.continue')), findsOneWidget);
    expect(find.byKey(const Key('chat.page.new')), findsOneWidget);
    expect(find.byKey(const Key('chat.page.thread.0')), findsOneWidget, reason: '이전 대화');
    await tester.tap(find.byKey(const Key('chat.page.continue')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat.exercise.marker')), findsOneWidget, reason: 'The latest conversation opened');
    expect(chat.threads.length, 1);
    await settle(tester);
  });

  testWidgets('over a conversation the page returns to it and marks it', (tester) async {
    final (chat, thread, harness) = await pumpConversation(tester);
    String? opened;
    await tester.pumpWidget(
      CupertinoApp(
        theme: tegnalTheme(Brightness.dark),
        home: ChatBotPage(botID: 'croquis-coach', chat: chat, booru: harness.booru, over: thread, open: (id) => opened = id),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat.page.back')), findsOneWidget);
    expect(find.byKey(const Key('chat.page.close')), findsOneWidget);
    expect(find.text(plain(L10n.text('chat.page.current'))).evaluate().isNotEmpty || find.text(L10n.text('chat.page.current')).evaluate().isNotEmpty, isTrue);
    expect(opened, isNull);
  });

  testWidgets('the viewer pill opens in place; folded it never finishes the exercise', (tester) async {
    final (chat, thread) = store(folder());
    final answer = chat.messages(thread!)[1];
    final run = ChatExerciseRun(exercise: ChatExercise.parse(answer.tools[0].input)!, threadID: thread, messageID: answer.id, toolID: answer.tools[0].id);
    chat.begin(run);
    phone(tester);
    await tester.pumpWidget(
      CupertinoApp(
        theme: tegnalTheme(Brightness.dark),
        home: Stack(
          children: [
            const Positioned.fill(child: ColoredBox(color: Color(0xFF000000))),
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: ChatExercisePill(run: run, chat: chat, tint: const Color(0xFF8E5CF6)),
            ),
          ],
        ),
      ),
    );
    final pill = find.byKey(const Key('chat.exercise.pill'));
    expect(find.byKey(const Key('chat.exercise.pillDone')), findsNothing, reason: 'Folded: only the time');
    expect(tester.getSize(pill).width, lessThan(120), reason: 'A small pill, not the wide bar');
    await tester.tap(pill);
    await tester.pump();
    expect(chat.run, same(run), reason: 'Tapping the folded pill only opens it');
    expect(find.byKey(const Key('chat.exercise.pillDone')), findsOneWidget);
    // A tap anywhere else folds it, and finishes nothing.
    await tester.tapAt(const Offset(60, 700));
    await tester.pump();
    expect(find.byKey(const Key('chat.exercise.pillDone')), findsNothing);
    expect(chat.run, same(run));
    // Open, then left alone: it folds after a few quiet seconds.
    await tester.tap(pill);
    await tester.pump(const Duration(seconds: 5));
    expect(find.byKey(const Key('chat.exercise.pillDone')), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(find.byKey(const Key('chat.exercise.pillDone')), findsNothing);
    // Open: Done finishes it.
    await tester.tap(pill);
    await tester.pump();
    await tester.tap(find.byKey(const Key('chat.exercise.pillDone')));
    await tester.pump();
    expect(chat.run, isNull);
    expect(chat.messages(thread)[1].tools.first.result, 'completed');
    await tester.runAsync(() => chat.idle());
    await tester.pumpWidget(const SizedBox());
    run.dispose();
  });

  testWidgets('the character on the screen: her bubble marks the task, then offers answers that go with the result', (tester) async {
    final (chat, thread) = store(folder());
    ChatStore.shared = chat;
    final answer = chat.messages(thread!)[1];
    final run = ChatExerciseRun(exercise: ChatExercise.parse(answer.tools[0].input)!, threadID: thread, messageID: answer.id, toolID: answer.tools[0].id)
      ..resident = true;
    chat.begin(run);
    chat.playThread = thread;
    phone(tester);
    await tester.pumpWidget(
      CupertinoApp(
        theme: tegnalTheme(Brightness.dark),
        home: const CupertinoPageScaffold(
          child: Stack(children: [Positioned.fill(child: ChatPet(place: ChatPetPlace.library))]),
        ),
      ),
    );
    expect(find.byKey(const Key('chat.pet')), findsOneWidget);
    expect(find.byKey(const Key('chat.pet.timer')), findsOneWidget, reason: 'The task\'s clock sits on her');
    expect(find.byKey(const Key('chat.pet.field')), findsNothing, reason: 'The bubble opens on a tap');
    await tester.tap(find.byKey(const Key('chat.pet')));
    await tester.pump();
    expect(
      find.descendant(
        of: find.byKey(const Key('chat.pet.line')),
        matching: find.byWidgetPredicate((widget) => widget is RichText && widget.text.toPlainText().replaceAll('\u2060', '') == '명암 연습을 해 볼까요?'),
      ),
      findsOneWidget,
      reason: 'Her latest line',
    );
    expect(find.byKey(const Key('chat.pet.away')), findsNothing, reason: 'She stays while the timer runs');
    await tester.tap(find.byKey(const Key('chat.pet.done')));
    await tester.pump();
    expect(chat.run, isNull);
    expect(chat.messages(thread).length, 2, reason: 'Done waits for an answer');
    expect(find.byKey(const Key('chat.pet.replies')), findsOneWidget);
    expect(find.byKey(const Key('chat.pet.away')), findsNothing, reason: 'Not while an answer is waiting');
    final reply = chat.finishReplies(thread)!.replies[1];
    await tester.tap(find.byKey(const Key('chat.pet.reply.1')));
    await tester.pump();
    expect(chat.messages(thread)[2].text, plain(reply));
    expect(chat.messages(thread)[2].results, ['completed'], reason: 'The result goes with the answer');
    await tester.runAsync(() => chat.idle());
    await tester.pump();
    expect(find.byKey(const Key('chat.pet.replies')), findsNothing);
    await tester.tap(find.byKey(const Key('chat.pet.away')));
    await tester.pump();
    expect(chat.playThread, isNull);
    expect(find.byKey(const Key('chat.pet')), findsNothing);
    await tester.pumpWidget(const SizedBox());
    run.dispose();
  });

  testWidgets('her field comes up over the keyboard apart from her panel, folds with it, and keeps what was written', (tester) async {
    final (chat, thread) = store(folder());
    ChatStore.shared = chat;
    chat.playThread = thread;
    phone(tester);
    final session = ChatPetSession.shared
      ..open = false
      ..draft = '';
    addTearDown(() {
      session.open = false;
      session.draft = '';
      session.hidePeek();
      tester.view.resetViewInsets();
    });
    await tester.pumpWidget(
      CupertinoApp(
        theme: tegnalTheme(Brightness.dark),
        home: const CupertinoPageScaffold(
          child: Stack(children: [Positioned.fill(child: ChatPet(place: ChatPetPlace.library))]),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('chat.pet')));
    await tester.pump();
    final panel = tester.getRect(find.byKey(const Key('chat.pet.panel')));
    expect(find.byKey(const Key('chat.pet.composer')), findsNothing, reason: 'The panel only shows a field');
    await tester.tap(find.byKey(const Key('chat.pet.field')));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('chat.pet.composer')), findsOneWidget);
    tester.view.viewInsets = const FakeViewPadding(bottom: 900);
    await tester.pump();
    expect(tester.getRect(find.byKey(const Key('chat.pet.panel'))), panel, reason: 'The keyboard does not push her panel');
    final keyboardTop = tester.view.physicalSize.height / tester.view.devicePixelRatio - 900 / tester.view.devicePixelRatio;
    expect(tester.getBottomLeft(find.byKey(const Key('chat.pet.composer'))).dy, lessThanOrEqualTo(keyboardTop), reason: 'The field rides on the keyboard');
    expect(tester.getSize(find.byKey(const Key('chat.pet.composer.send'))).height, 40);
    await tester.enterText(find.byKey(const Key('chat.pet.composer')), '안녕');
    await tester.pump();
    expect(session.draft, '안녕');
    // The keyboard goes down (Android's back): the field folds, what was written stays in the panel's field.
    tester.view.resetViewInsets();
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('chat.pet.composer')), findsNothing);
    expect(find.descendant(of: find.byKey(const Key('chat.pet.field')), matching: find.text('안녕')), findsOneWidget);
    expect(session.open, isTrue, reason: 'Her panel stays open');
    final before = chat.messages(thread!).length;
    await tester.tap(find.byKey(const Key('chat.pet.send')));
    await tester.pump();
    expect(chat.messages(thread)[before].text, '안녕');
    expect(session.draft, isEmpty);
    await tester.runAsync(() => chat.idle());
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the character is dragged to the other side and stays at that height on every screen', (tester) async {
    final (chat, thread) = store(folder());
    ChatStore.shared = chat;
    final answer = chat.messages(thread!)[1];
    final run = ChatExerciseRun(exercise: ChatExercise.parse(answer.tools[0].input)!, threadID: thread, messageID: answer.id, toolID: answer.tools[0].id)
      ..resident = true;
    chat.begin(run);
    chat.playThread = thread;
    phone(tester);
    Widget surface(ChatPetPlace place) => CupertinoApp(
      theme: tegnalTheme(Brightness.dark),
      home: CupertinoPageScaffold(child: Stack(children: [Positioned.fill(child: ChatPet(place: place))])),
    );
    await tester.pumpWidget(surface(ChatPetPlace.library));
    await tester.pump();
    final pet = find.byKey(const Key('chat.pet'));
    final start = tester.getCenter(pet);
    expect(start.dx, greaterThan(300), reason: 'She starts on the trailing side');
    await tester.timedDrag(pet, const Offset(-250, -200), const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    final landed = tester.getCenter(pet);
    expect(landed.dx, lessThan(100), reason: 'Let go on the left, she rests against the left edge');
    expect(landed.dy, closeTo(start.dy - 200, 2), reason: 'At the height she was let go');
    expect(ChatPetSession.shared.anchor?.trailing, isFalse);
    await tester.pumpWidget(surface(ChatPetPlace.viewer));
    await tester.pumpAndSettle();
    expect(tester.getCenter(pet), offsetMoreOrLessEquals(landed, epsilon: 1), reason: 'The same place in the viewer');
    ChatPetSession.shared.move(trailing: true, screenY: start.dy);
    await tester.pumpWidget(const SizedBox());
    run.dispose();
  });

  testWidgets('talking opens her conversation in the area; going back to the pictures closes it', (tester) async {
    final harness = StudyHarness();
    final (chat, thread) = store(folder());
    ChatStore.shared = chat;
    final answer = chat.messages(thread!)[1];
    final run = ChatExerciseRun(exercise: ChatExercise.parse(answer.tools[0].input)!, threadID: thread, messageID: answer.id, toolID: answer.tools[0].id)
      ..resident = true;
    chat.begin(run);
    chat.playThread = thread;
    var switched = 0;
    chat.playInImageMode = () => switched++;
    phone(tester);
    await tester.pumpWidget(
      CupertinoApp(
        theme: tegnalTheme(Brightness.dark),
        home: Builder(
          builder: (context) => CupertinoPageScaffold(
            child: Center(
              child: CupertinoButton(
                key: const Key('open'),
                onPressed: () => openChatArea(context, booru: harness.booru, chat: chat, opening: thread),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('open')));
    await tester.pumpAndSettle();
    expect(find.byType(ChatConversationView), findsOneWidget, reason: 'The conversation opens at once');
    expect(find.byKey(const Key('chat.pet')), findsOneWidget, reason: 'She sits over the area too');
    chat.returnToPictures();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat.area')), findsNothing, reason: 'The area closes for the pictures');
    expect(switched, 1);
    chat.finishRun(completed: true);
    await tester.pumpWidget(const SizedBox());
    ChatPetSession.shared.hidePeek();
    run.dispose();
  });

  testWidgets('settings tiles are the iOS tile: 29 pt, the system tint, a white symbol at 52 %', (tester) async {
    await tester.pumpWidget(
      CupertinoApp(
        theme: tegnalTheme(Brightness.dark),
        home: CupertinoPageScaffold(
          child: ListView(
            children: [
              SettingsLinkRow(title: 'Pools', icon: CupertinoIcons.rectangle_stack_fill, tile: SystemColors.brown, onTap: () {}),
              ChatSettingsRow(onTap: () {}),
            ],
          ),
        ),
      ),
    );
    final tiles = find.byType(SettingsIconTile);
    expect(tiles, findsNWidgets(2));
    final pools = tester.widget<SettingsIconTile>(tiles.first);
    final context = tester.element(tiles.first);
    expect(pools.tint, SystemColors.brown.resolveFrom(context), reason: "The system colour for the screen's appearance");
    expect(tester.getSize(tiles.first), const Size(29, 29));
    final icon = tester.widget<Icon>(find.descendant(of: tiles.first, matching: find.byType(Icon)));
    expect(icon.size, closeTo(29 * 0.52, 0.01));
    expect(icon.color, const Color(0xFFFFFFFF));
    expect(icon.fontWeight, FontWeight.w600);
    // Centred 28 pt into the row (16 + 12), the title at 56 pt, as iOS lays a `Label` with a tile.
    expect(tester.getCenter(tiles.first).dx, closeTo(28, 0.5));
    expect(tester.getTopLeft(find.text('Pools')).dx, closeTo(56, 0.5));
    final chat = tester.widget<SettingsIconTile>(tiles.last);
    expect(chat.tint, SystemColors.indigo.resolveFrom(context));
    expect(chat.icon, CupertinoIcons.ellipses_bubble_fill);
    expect(find.text(L10n.text('chat.beta')), findsOneWidget, reason: 'The beta badge is the trailing value');
  });
}

/// A server out of reach: the saved list stays on screen.
class _Offline implements ChatTransport {
  @override
  Future<(int, List<int>)> data(ChatHttpRequest request) async => throw const SocketException('offline');
  @override
  Future<(int, Stream<List<int>>)> stream(ChatHttpRequest request) async => throw const SocketException('offline');
}
