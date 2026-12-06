// Ported from native-ios/TEGNALTests/SettingsCatalogTests.swift (`SettingsAssistantTests`): applying an answer's tools,
// the reply, what the server is sent (settings list, values, history), failures, the wire through the chat store, and
// the card in Settings. No network: every answer comes from `_StubTransport` or a canned `send`.

import 'dart:convert';
import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/chat/chat_client.dart';
import 'package:tegnal/core/chat/chat_models.dart';
import 'package:tegnal/core/chat/chat_store.dart';
import 'package:tegnal/core/content/content_environment.dart';
import 'package:tegnal/core/content/manga_urls.dart' show ContentPreferences;
import 'package:tegnal/core/support/l10n.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/presentation/chat/chat_views.dart' show ChatFormat;
import 'package:tegnal/presentation/content/reader_models.dart';
import 'package:tegnal/presentation/settings/settings_assistant.dart';
import 'package:tegnal/presentation/settings/settings_home.dart';

/// Canned HTTP for the chat client.
class _StubTransport implements ChatTransport {
  Future<(int, String)> Function(ChatHttpRequest request) respond = (_) async => (404, '{"error":"not_found"}');

  @override
  Future<(int, List<int>)> data(ChatHttpRequest request) async {
    final (status, body) = await respond(request);
    return (status, utf8.encode(body));
  }

  @override
  Future<(int, Stream<List<int>>)> stream(ChatHttpRequest request) async => (404, Stream<List<int>>.value(utf8.encode('{"error":"not_found"}')));
}

void main() {
  late Directory temporary;
  late Preferences defaults;

  void useLanguage(String language) {
    L10n.language = language;
    L10n.table = Map<String, String>.from(jsonDecode(File('assets/l10n/$language.json').readAsStringSync()) as Map);
  }

  setUp(() {
    useLanguage('en');
    temporary = Directory.systemTemp.createTempSync('settings-assistant-test');
    defaults = MemoryPreferences();
    ContentPreferences.defaults = defaults;
    ReaderPreferences.booruDefaults = MemoryPreferences();
  });

  tearDown(() {
    temporary.deleteSync(recursive: true);
    L10n.table = const {};
    L10n.language = 'en';
  });

  var restyled = 0;
  SettingsEnvironment environment({ChatStore? chat}) {
    restyled = 0;
    return SettingsEnvironment(
      content: ContentEnvironment(browserPreferences: defaults),
      appearanceChanged: () => restyled++,
      chat: chat == null ? null : () => chat,
    );
  }

  (ChatStore, _StubTransport) makeStore({String? token = 'tok'}) {
    final transport = _StubTransport();
    final store = ChatStore(
      client: ChatClient(base: Uri.parse('https://chat.test'), transport: transport),
      credentials: MemoryChatCredentials(token: token),
      disk: ChatDisk(Directory('${temporary.path}/Chat-${DateTime.now().microsecondsSinceEpoch}')),
      locale: () => 'en',
    );
    return (store, transport);
  }

  final comicsPages = SettingsCategory.shown(video: false);

  test('applying changes only listed settings to allowed values and tells the model what happened', () {
    final env = environment();
    env.content.mangaColumns = 0;
    env.content.defaultExcludedTags = 'tag:a';
    final items = SettingsCatalog.items(booru: false);
    final tools = [
      ChatAssistTool.changing([
        const ChatAssistChange('appearance.thumbnailSize', '5'),
        const ChatAssistChange('appearance.thumbnailSize', '2'),
        const ChatAssistChange('search.hideTags', 'male:males_only tag:a'),
        const ChatAssistChange('unknown.setting', 'on'),
        const ChatAssistChange('reader.mode', 'sideways'),
        ChatAssistChange('appearance.noSpacing', env.content.mangaRemovesGridPadding ? 'on' : 'off'),
        const ChatAssistChange('browse.recent', 'on'),
      ]),
      const ChatAssistTool.opening('viewer'),
    ];
    final result = SettingsAssistant.apply(tools, items: items, pages: comicsPages, env: env);
    expect(env.content.mangaColumns, 2, reason: 'a setting named twice keeps the last value');
    expect(env.content.defaultExcludedTags, 'tag:a male:males_only', reason: 'tags join the list once');
    expect(result.changes.map((change) => change.itemID), ['appearance.thumbnailSize', 'search.hideTags'], reason: 'unknown ids, disallowed values and unchanged settings are skipped');
    expect(result.changes.first.previous, '0');
    expect(result.changes.first.from, L10n.text('Automatic'));
    expect(result.changes.first.to, '2');
    expect(result.open, SettingsCategory.viewer, reason: 'the page is offered alongside the changes');
    expect(result.results, hasLength(2), reason: 'one result per tool, in order');
    final lines = result.results[0];
    expect(lines, contains('appearance.thumbnailSize: changed from automatic to 5'));
    expect(lines, contains('search.hideTags: changed from 1 tags to 2 tags'), reason: 'the model sees a tag list\'s size, never its tags');
    expect(lines, isNot(contains('tag:a')));
    expect(lines, contains('unknown.setting: no such setting'));
    expect(lines, contains('reader.mode: "sideways" is not an allowed value'));
    expect(lines, contains('appearance.noSpacing: already'));
    expect(lines, contains("browse.recent: can't be changed here, only on its page"));
    expect(result.results[1], 'a button that opens viewer is shown');
    expect(result.notChanged, hasLength(3), reason: 'the unknown id, the disallowed value and the page-only setting');

    final remove = SettingsAssistant.apply([
      ChatAssistTool.changing(const [ChatAssistChange('search.showHiddenTags', 'tag:a')]),
    ], items: items, pages: comicsPages, env: env);
    expect(env.content.defaultExcludedTags, 'male:males_only');
    expect(remove.changes, hasLength(1));
    for (final change in [...result.changes, ...remove.changes].reversed) {
      items.firstWhere((item) => item.id == change.itemID).control!.set(env, change.previous);
    }
    expect(env.content.mangaColumns, 0);
    expect(env.content.defaultExcludedTags, 'tag:a');

    final elsewhere = SettingsAssistant.apply(const [ChatAssistTool.opening('playback')], items: items, pages: comicsPages, env: env);
    expect(elsewhere.open, isNull, reason: 'video mode\'s page is not in comics mode');
    expect(elsewhere.results, ['no page playback in this mode']);
  });

  test('model names, toggles, numbers and choices read as the model writes them and land in the screens\' stores', () {
    final env = environment();
    final items = SettingsCatalog.items(booru: false);
    SettingsAssistant.apply([
      ChatAssistTool.changing(const [
        ChatAssistChange('reader.mode', 'webtoonScroll'),
        ChatAssistChange('reader.rtl', 'ON'),
        ChatAssistChange('reader.dimming', '30'),
        ChatAssistChange('reader.autoSeconds', '500'),
        ChatAssistChange('browse.gesture.hold', 'upNext'),
      ]),
    ], items: items, pages: comicsPages, env: env);
    expect(ReaderPreferences.defaults.string(ReaderSettingKeys.mode), ReaderMode.continuous.rawValue);
    expect(ReaderPreferences.defaults.boolean(ReaderSettingKeys.rtl), isTrue);
    expect(ReaderPreferences.defaults.object(ReaderSettingKeys.dimming), 0.3);
    expect(ReaderPreferences.defaults.object(ReaderSettingKeys.autoSeconds), isNull, reason: 'out of range');
    expect(ThumbnailGesture.hold.action(), ThumbnailAction.upNext);

    // Image mode keeps its viewer apart.
    final images = SettingsCatalog.items(booru: true);
    SettingsAssistant.apply([
      ChatAssistTool.changing(const [ChatAssistChange('reader.rtl', 'on'), ChatAssistChange('reader.imageQuality', 'original')]),
    ], items: images, pages: comicsPages, env: env);
    expect(ReaderPreferences.booruDefaults.boolean(ReaderSettingKeys.rtl), isTrue);
    expect(ReaderPreferences.booruDefaults.string('booru.imageQuality'), 'original');
    expect(SettingsCatalog.search('tap', images).where((item) => !item.listed), isEmpty, reason: 'controls only the assistant uses are not listed');
  });

  test('a reply never claims a change that did not happen', () {
    final applied = SettingsAssistantApplied();
    expect(SettingsAssistant.reply(' Done. ', applied), 'Done.');
    expect(SettingsAssistant.reply('', applied), L10n.text('Nothing was changed. Try saying which setting and how.'));
    applied.notChanged.addAll(['Viewer Mode', 'Viewer Mode', 'x.y']);
    expect(SettingsAssistant.reply('Switched it.', applied), 'Switched it.\n${L10n.text('assistant.notChanged', ['Viewer Mode, x.y'])}');
  });

  test('the catalog lists pages and allowed values in the app language, and the values go separately', () {
    final env = environment();
    defaults.set('app_theme', 'light');
    env.content.defaultExcludedTags = 'secret:one secret:two';
    final items = SettingsCatalog.items(booru: false);
    useLanguage('ko');
    final catalog = SettingsAssistant.catalog(SettingsCatalog.items(booru: false), pages: comicsPages, mode: SettingsAssistant.mode(booru: false, video: false));
    final lines = catalog.split('\n');
    expect(lines.first, 'mode: comics');
    expect(lines, contains('viewer = ${SettingsCategory.viewer.title}'), reason: 'pages by id and their names on screen');
    final theme = lines.firstWhere((line) => line.startsWith('appearance.theme |'));
    expect(theme, contains('| ${L10n.text('Appearance')} | Appearance'), reason: 'the name on screen, then the English name');
    expect(theme, contains('light = '), reason: 'choices list the word the model sends and the name on screen');
    expect(catalog, isNot(contains('now:')), reason: 'the values now are not in the cached list');
    expect(lines.any((line) => line.startsWith('browse.recent |') && line.endsWith('| -')), isTrue, reason: 'a page-only item is listed without values');
    expect(catalog, isNot(contains('secret:')));
    final size = lines.firstWhere((line) => line.startsWith('appearance.thumbnailSize |'));
    expect(size, contains('| Thumbnail Size (Grid Columns): how many thumbnails per row | appearance |'));
    expect(size, contains('automatic = '));
    expect(size, contains('1 = 1, 1 column (tag list)'), reason: 'a model name with spaces is described, the stored value is the word');
    expect(lines.firstWhere((line) => line.startsWith('reader.mode |')), contains('webtoonScroll = '));
    expect(lines.firstWhere((line) => line.startsWith('reader.dimming |')), endsWith('| a number from 0 to 65'));
    expect(lines.firstWhere((line) => line.startsWith('search.hideTags |')), endsWith('| tags separated by spaces, with underscores inside a tag'));
    expect(lines.firstWhere((line) => line.startsWith('reader.rtl |')), endsWith('| on, off'));
    expect(lines.where((line) => line.startsWith('appearance.theme |')), hasLength(1), reason: 'each id once');

    final values = SettingsAssistant.values(items, env).split('\n');
    expect(values, contains('appearance.theme=light'));
    expect(values, contains('search.hideTags=2 tags'), reason: 'the user\'s own tags never reach the model');
    expect(values.any((line) => line.startsWith('browse.recent=')), isFalse);
    expect(SettingsAssistant.mode(booru: true, video: true), 'video');
    expect(SettingsAssistant.mode(booru: true, video: false), 'images');
    expect(SettingsCatalog.items(booru: true, video: true).where((item) => item.id == 'appearance.theme').single.control, isNotNull);
  });

  test('each request carries the answered turns and what the app did with them', () async {
    final env = environment();
    defaults.set('app_theme', 'dark');
    final sent = <ChatAssistRequest>[];
    final answers = [
      ChatAssistAnswer(
        text: 'Switched to the light theme.',
        tools: [ChatAssistTool.changing(const [ChatAssistChange('appearance.theme', 'light')])],
        stop: 'tool_use',
        cost: 3,
      ),
      const ChatAssistAnswer(text: "You'll find that on the Viewer page.", tools: [ChatAssistTool.opening('viewer')], stop: 'tool_use', cost: 3),
    ];
    final assistant = SettingsAssistant(
      send: (request) async {
        sent.add(request);
        return answers.removeAt(0);
      },
    );

    await assistant.ask('  use the light theme  ', env: env, booru: false);
    expect(defaults.string('app_theme'), 'light');
    expect(restyled, 1, reason: 'the app restyles as the Appearance page makes it');
    final first = assistant.turns.first;
    expect(first.pending, isFalse);
    expect(first.failed, isFalse);
    expect(first.reply, 'Switched to the light theme.');
    expect(first.changes.map((change) => change.itemID), ['appearance.theme']);
    expect(sent.first.locale, L10n.language);
    expect(sent.first.messages, [const ChatAssistMessage(role: 'user', text: 'use the light theme')], reason: 'trimmed, and nothing before it');
    expect(sent.first.values, contains('appearance.theme=dark'), reason: 'the values before the change');

    assistant.undo(first.id, env: env, booru: false);
    expect(defaults.string('app_theme'), 'dark');

    await assistant.ask('where is right to left?', env: env, booru: false);
    final second = sent.last;
    expect(second.messages.map((message) => message.role), ['user', 'assistant', 'user']);
    expect(second.messages[1].text, 'Switched to the light theme.');
    expect(second.messages[1].tools, [ChatAssistTool.changing(const [ChatAssistChange('appearance.theme', 'light')])]);
    expect(second.messages[2].text, 'where is right to left?');
    final results = second.messages[2].results!;
    expect(results, hasLength(1));
    expect(results[0], startsWith('appearance.theme: changed from dark to light'));
    expect(results[0], endsWith('then the user undid these changes'));
    expect(assistant.turns.last.open, SettingsCategory.viewer);
    expect(assistant.turns.last.changes, isEmpty);
  });

  test('the history keeps the newest three answered turns', () {
    SettingsAssistantTurn answered(String request) {
      final turn = SettingsAssistant.debugTurn(request)
        ..answered = true
        ..answerText = 'ok $request'
        ..pending = false;
      return turn;
    }

    final turns = [for (final request in ['a', 'b', 'c', 'd']) answered(request)];
    final messages = SettingsAssistant.messages(turns, 'e');
    expect(messages.map((message) => message.text), ['b', 'ok b', 'c', 'ok c', 'd', 'ok d', 'e']);
    expect(messages.first.results, isNull);
    expect(messages.last.results, isNull, reason: 'no tools, no results');
  });

  test('a long request is cut to the server\'s limit and an empty one is not sent', () async {
    final env = environment();
    final sent = <ChatAssistRequest>[];
    final assistant = SettingsAssistant(
      send: (request) async {
        sent.add(request);
        return const ChatAssistAnswer(text: 'ok');
      },
    );
    await assistant.ask('   ', env: env, booru: false);
    expect(sent, isEmpty);
    await assistant.ask('  ${'가' * 1200}  ', env: env, booru: true, video: true);
    expect(sent.single.messages.single.text, '가' * SettingsAssistant.maximumRequest);
    expect(sent.single.catalog, startsWith('mode: video\n'));
    expect(sent.single.catalog, contains('playback = '));
    expect(sent.single.catalog, isNot(contains('\nviewer = ')), reason: 'only this mode\'s pages');
  });

  test('a refusal or a failure changes nothing and is not sent back', () async {
    final env = environment();
    defaults.set('app_theme', 'dark');
    final sent = <ChatAssistRequest>[];
    final outcomes = <Object>[
      ChatAssistAnswer(text: '', tools: [ChatAssistTool.changing(const [ChatAssistChange('appearance.theme', 'light')])], stop: 'refusal', cost: 0),
      ChatError.offline,
      ChatError.off,
    ];
    final assistant = SettingsAssistant(
      send: (request) async {
        sent.add(request);
        final outcome = outcomes.removeAt(0);
        if (outcome is ChatError) throw outcome;
        return outcome as ChatAssistAnswer;
      },
    );
    await assistant.ask('something odd', env: env, booru: false);
    expect(defaults.string('app_theme'), 'dark', reason: 'a refused answer\'s tools are never applied');
    expect(assistant.turns.last.reply, L10n.text('assistant.error.refused'));
    expect(assistant.turns.last.failed, isTrue);
    await assistant.ask('again', env: env, booru: false);
    expect(assistant.turns.last.reply, L10n.text('chat.error.offline'));
    await assistant.ask('and again', env: env, booru: false);
    expect(assistant.turns.last.reply, L10n.text('assistant.error.off'));
    expect(sent.last.messages, hasLength(1), reason: 'failed and refused turns are not history');
    expect(assistant.busy, isFalse);
  });

  test('failures say what happened as the chat does', () {
    final reset = DateTime.now().add(const Duration(days: 2));
    final credits = ChatCredits(weekly: 50, weeklyLeft: 2, resetsAt: reset);
    expect(
      SettingsAssistant.message(ChatError.credits, credits: credits),
      '${L10n.text('chat.error.creditsLeft', [ChatFormat.count(2)])} ${L10n.text('chat.error.creditsReset', [ChatFormat.reset(reset)])}',
    );
    expect(SettingsAssistant.message(ChatError.credits), L10n.text('chat.error.credits'));
    expect(SettingsAssistant.message(ChatError.offline), L10n.text('chat.error.offline'));
    expect(SettingsAssistant.message(ChatError.budget), L10n.text('chat.error.budget'));
    expect(SettingsAssistant.message(ChatError.closed), L10n.text('assistant.error.off'));
    expect(SettingsAssistant.message(ChatError.request), L10n.text('This request is too long. Try a shorter one.'));
    expect(SettingsAssistant.message(ChatError.upstream), L10n.text('chat.error.upstream'));
    expect(SettingsAssistant.message(ChatError.server(500)), L10n.text('chat.error.upstream'));
    expect(ChatError.from(code: 'off', status: 404), ChatError.off);
    expect(ChatError.off.message, L10n.text('assistant.error.off'));
    for (final language in ['en', 'ko', 'ja']) {
      useLanguage(language);
      for (final key in [
        'assistant.ask',
        'assistant.askQuery',
        'assistant.working',
        'assistant.footer',
        'assistant.creditsLeft',
        'assistant.notChanged',
        'assistant.error.refused',
        'assistant.error.off',
        'Settings Assistant',
        'Ask for a change',
        'Changed %@.',
        'This request is too long. Try a shorter one.',
      ]) {
        expect(L10n.table.containsKey(key), isTrue, reason: '$key in $language');
        if (key.startsWith('assistant.')) expect(L10n.text(key), isNot(key), reason: '$key in $language');
      }
    }
  });

  test('the client sends the request and the store shows the credits left', () async {
    final (store, transport) = makeStore();
    late ChatHttpRequest seen;
    transport.respond = (request) async {
      seen = request;
      return (
        200,
        '{"text":"Done.","tools":[{"name":"change_settings","input":{"changes":[{"id":"reader.rtl","value":"on"}]}},{"name":"web_search","input":{}},{"name":"open_page","input":{"page":"viewer"}}],"stop":"tool_use","cost":4,"credits":{"weekly":50,"weeklyLeft":46,"bonus":0,"resetsAt":"2026-12-07T15:00:00Z","bonusExpiresAt":null}}',
      );
    };
    var notified = 0;
    store.addListener(() => notified++);
    final request = ChatAssistRequest(
      locale: 'ko',
      catalog: 'mode: comics',
      values: 'reader.rtl=off',
      messages: [
        const ChatAssistMessage(role: 'user', text: 'a'),
        ChatAssistMessage(
          role: 'assistant',
          text: 'b',
          tools: [ChatAssistTool.changing(const [ChatAssistChange('reader.rtl', 'on')]), const ChatAssistTool.opening('viewer')],
        ),
        const ChatAssistMessage(role: 'user', text: 'c', results: ['reader.rtl: changed from off to on', 'a button that opens viewer is shown']),
      ],
    );
    final answer = await store.assist(request);
    expect(seen.url.path, '/v1/assist');
    expect(seen.method, 'POST');
    expect(seen.headers['Authorization'], 'Bearer tok');
    expect(seen.headers['Content-Type'], 'application/json');
    expect(seen.headers['X-Tegnal-Client'], ChatClient.clientTag);
    expect(seen.timeout, const Duration(seconds: 60));
    final body = jsonDecode(utf8.decode(seen.body!)) as Map<String, Object?>;
    expect(body.keys.toSet(), {'locale', 'catalog', 'values', 'messages'}, reason: 'data only: no prompt, model or tool definitions');
    final messages = (body['messages'] as List).cast<Map<String, Object?>>();
    expect(messages[0].keys.toSet(), {'role', 'text'}, reason: 'no tools or results when there are none');
    final tools = (messages[1]['tools'] as List).cast<Map<String, Object?>>();
    expect(tools[0]['name'], 'change_settings');
    expect(tools[0]['input'], {
      'changes': [
        {'id': 'reader.rtl', 'value': 'on'},
      ],
    });
    expect(tools[1], {
      'name': 'open_page',
      'input': {'page': 'viewer'},
    });
    expect(messages[2]['results'], ['reader.rtl: changed from off to on', 'a button that opens viewer is shown']);

    expect(answer.text, 'Done.');
    expect(answer.tools, [
      ChatAssistTool.changing(const [ChatAssistChange('reader.rtl', 'on')]),
      const ChatAssistTool.opening('viewer'),
    ], reason: 'a tool this build does not know is left out');
    expect(answer.cost, 4);
    expect(answer.refused, isFalse);
    expect(store.credits?.left, 46, reason: 'the credits left follow the answer');
    expect(notified, greaterThan(0));
  });

  test('the store registers again for a stale token and reads the list when credits run out', () async {
    final (store, transport) = makeStore();
    final paths = <String>[];
    var assists = 0;
    transport.respond = (request) async {
      final path = request.url.path;
      paths.add(path);
      switch (path) {
        case '/v1/redeem':
          return (200, '{"token":"fresh","unlocked":false,"credits":{"weekly":50,"weeklyLeft":1,"bonus":0}}');
        case '/v1/assist':
          assists++;
          if (assists == 1) return (401, '{"error":"token"}');
          expect(request.headers['Authorization'], 'Bearer fresh');
          return (429, '{"error":"credits"}');
        default:
          return (404, '{"error":"not_found"}');
      }
    };
    const request = ChatAssistRequest(locale: 'en', catalog: 'mode: comics', values: '', messages: [ChatAssistMessage(role: 'user', text: 'hi')]);
    await expectLater(store.assist(request), throwsA(ChatError.credits));
    expect(paths.take(3), ['/v1/assist', '/v1/redeem', '/v1/assist'], reason: 'a stale token registers once and asks again');
    expect(paths.skip(3), contains('/v1/bots'), reason: 'out of credits reads the list again, for the reset time: $paths');
    expect(store.credits?.left, 1);

    final (offline, quiet) = makeStore();
    quiet.respond = (_) async => throw const SocketException('no network');
    await expectLater(offline.assist(request), throwsA(ChatError.offline));
    quiet.respond = (_) async => (404, '{"error":"off"}');
    await expectLater(offline.assist(request), throwsA(ChatError.off));
    quiet.respond = (_) async => (400, '{"error":"request"}');
    await expectLater(offline.assist(request), throwsA(ChatError.request));
  });

  testWidgets('the card asks, applies the answer\'s change and undoes it; search offers to ask', (tester) async {
    tester.view.physicalSize = const Size(1206, 2622);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final (chat, transport) = makeStore();
    final sent = <Map<String, Object?>>[];
    transport.respond = (request) async {
      sent.add(jsonDecode(utf8.decode(request.body!)) as Map<String, Object?>);
      return (
        200,
        '{"text":"Switched to the **light** theme.","tools":[{"name":"change_settings","input":{"changes":[{"id":"appearance.theme","value":"light"}]}},{"name":"open_page","input":{"page":"appearance"}}],"stop":"tool_use","cost":3,"credits":{"weekly":50,"weeklyLeft":46,"bonus":0}}',
      );
    };
    defaults.set('app_theme', 'dark');
    final env = environment(chat: chat);
    final opened = <SettingsCategory>[];
    await tester.pumpWidget(
      CupertinoApp(
        home: CupertinoPageScaffold(
          child: ListView(
            children: [SettingsHome(booru: false, open: opened.add, top: const [], assistant: env)],
          ),
        ),
      ),
    );
    expect(find.byKey(const Key('settings.assistant')), findsOneWidget);
    expect(find.text('Settings Assistant'), findsOneWidget);
    expect(find.byKey(const Key('settings.assistant.suggestion')), findsNWidgets(3));
    expect(find.text('Read right to left like manga'), findsOneWidget);
    expect(find.byKey(const Key('settings.assistant.credits')), findsNothing, reason: 'credits show once known');
    expect(
      tester.getTopLeft(find.byKey(const Key('settings.assistant'))).dy,
      lessThan(tester.getTopLeft(find.byKey(const Key('settings.search'))).dy),
      reason: 'search waits below the assistant',
    );

    await tester.enterText(find.byKey(const Key('settings.assistant.field')), 'use the light theme');
    await tester.pump();
    await tester.tap(find.byKey(const Key('settings.assistant.send')));
    await tester.pump();
    expect(find.text('use the light theme'), findsOneWidget, reason: 'the request shows at once');
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    expect(defaults.string('app_theme'), 'light');
    expect(restyled, 1);
    expect(sent.single['messages'], [
      {'role': 'user', 'text': 'use the light theme'},
    ]);
    expect(find.byKey(const Key('settings.assistant.reply')), findsOneWidget);
    expect(find.textContaining('Switched to the light theme.', findRichText: true), findsOneWidget, reason: 'Markdown marks are drawn, not shown');
    expect(find.text('Dark Mode → Light Mode'), findsOneWidget);
    expect(find.text('46 credits left'), findsNothing, reason: 'the explanation and credits wait behind ⓘ');
    expect(find.text(L10n.text('assistant.footer')), findsNothing);
    await tester.tap(find.byKey(const Key('settings.assistant.info')));
    await tester.pumpAndSettle();
    expect(find.text(L10n.text('assistant.footer')), findsOneWidget);
    expect(find.text('46 credits left'), findsOneWidget);
    expect(find.byKey(const Key('settings.assistant.onDeviceOnly')), findsNothing, reason: 'no on-device model in tests');
    await tester.tap(find.text(L10n.text('Done')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('settings.assistant.open')));
    expect(opened, [SettingsCategory.appearance]);

    await tester.tap(find.byKey(const Key('settings.assistant.undo')));
    await tester.pump();
    expect(defaults.string('app_theme'), 'dark');
    expect(find.text('Undone'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('settings.search')), 'right to left');
    await tester.pump();
    expect(find.byKey(const Key('settings.assistant.ask')), findsOneWidget);
    expect(find.text('Ask the Settings Assistant: “right to left”'), findsOneWidget);
    expect(find.byKey(const Key('settings.result.reader.rtl')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('settings.assistant.ask')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('settings.assistant.ask')));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('settings.assistant.ask')), findsNothing, reason: 'the query is cleared once asked');
    final messages = (sent.last['messages'] as List).cast<Map<String, Object?>>();
    expect(messages.last['text'], 'right to left');
    expect((messages.last['results'] as List).first, endsWith('then the user undid these changes'));
  });
}
