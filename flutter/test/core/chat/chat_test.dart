// Ported from native-ios/TEGNALTests/ChatTests.swift: the wire format, the stream, the conversation kept on the device,
// and the exercise played with the roulette's machinery (`docs/features/chatbots.md`). No network: every answer comes
// from `_StubTransport`.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/challenge/challenge_engine.dart';
import 'package:tegnal/core/challenge/challenge_models.dart';
import 'package:tegnal/core/chat/chat_capabilities.dart';
import 'package:tegnal/core/chat/chat_client.dart';
import 'package:tegnal/core/chat/chat_exercise_run.dart';
import 'package:tegnal/core/chat/chat_fixture.dart';
import 'package:tegnal/core/chat/chat_markdown.dart';
import 'package:tegnal/core/chat/chat_models.dart';
import 'package:tegnal/core/chat/chat_sse.dart';
import 'package:tegnal/core/chat/chat_store.dart';
import 'package:tegnal/core/lab/lab_course.dart';
import 'package:tegnal/core/lab/lab_records.dart';
import 'package:tegnal/core/lab/lab_shop.dart';
import 'package:tegnal/core/lab/lab_store.dart';
import 'package:tegnal/core/support/l10n.dart';

/// Canned HTTP for the client: `respond` for JSON calls, `sse` for the SSE call (status and body pieces).
class _StubTransport implements ChatTransport {
  (int, String) Function(ChatHttpRequest request) respond = (_) => (404, '{"error":"not_found"}');
  (int, List<String>) Function(ChatHttpRequest request) sse = (_) => (404, ['{"error":"not_found"}']);

  @override
  Future<(int, List<int>)> data(ChatHttpRequest request) async {
    final (status, body) = respond(request);
    return (status, utf8.encode(body));
  }

  @override
  Future<(int, Stream<List<int>>)> stream(ChatHttpRequest request) async {
    final (status, pieces) = sse(request);
    return (status, Stream<List<int>>.fromIterable(pieces.map(utf8.encode)));
  }
}

Map<String, Object?> _body(ChatHttpRequest request) => jsonDecode(utf8.decode(request.body ?? const [])) as Map<String, Object?>;

const exerciseJSON =
    '{"title":"명암 3단계 크로키","instruction":"밝은 면, 중간, 그림자만 칠해 보세요.","tags":["solo","monochrome","chiaroscuro"],"goal":{"kind":"time","value":300}}';
Object? get exerciseInput => jsonDecode(exerciseJSON);

const characterList = '''
{"access":"code","dailyLimit":30,"remaining":30,"bots":[{"id":"cafe-haru","name":"Haru","safe":true,"userName":"Guest",
 "starts":[{"id":"rain","title":"Rain","situation":"{{user}} comes in","message":"Hi {{user}}"},
           {"id":"night","title":"Night","situation":"Closing time","message":"Late again, {{user}}?","guide":"Talk","suggestions":["Coffee"]}]}]}''';

Future<void> expectChatError(ChatError expected, Future<void> Function() run, [String reason = '']) async {
  try {
    await run();
    fail('No error. $reason');
  } on ChatError catch (error) {
    expect(error, expected, reason: reason);
  }
}

void main() {
  late Directory temporary;

  setUpAll(() {
    L10n.language = 'ko';
    L10n.table = (jsonDecode(File('assets/l10n/ko.json').readAsStringSync()) as Map).cast<String, String>();
  });
  setUp(() => temporary = Directory.systemTemp.createTempSync('chat-test'));
  tearDown(() => temporary.deleteSync(recursive: true));

  (ChatStore, _StubTransport, MemoryChatCredentials, ChatDisk) makeStore({String? token = 'tok'}) {
    final disk = ChatDisk(Directory('${temporary.path}/Chat'));
    disk.saveState(disk.state()..noticeAccepted = true);
    final transport = _StubTransport();
    final credentials = MemoryChatCredentials(token: token);
    final store = ChatStore(
      client: ChatClient(base: Uri.parse('https://chat.test'), transport: transport),
      credentials: credentials,
      disk: disk,
      locale: () => 'ko',
    );
    return (store, transport, credentials, disk);
  }

  // MARK: SSE

  group('SSE', () {
    test('the parser joins pieces of any size', () {
      const wire = 'event: text\ndata: {"delta": "그럼 "}\n\nevent: done\r\ndata: {"remaining": 57, "stop": "end_turn"}\r\n\r\n';
      final bytes = utf8.encode(wire);
      final expected = ChatSSEParser().feed(bytes);
      expect(expected, const [ChatSSEEvent('text', '{"delta": "그럼 "}'), ChatSSEEvent('done', '{"remaining": 57, "stop": "end_turn"}')]);
      // Byte by byte: lines, CRLF pairs and the Korean letters are all cut somewhere.
      var parser = ChatSSEParser();
      final events = <ChatSSEEvent>[];
      for (final byte in bytes) {
        events.addAll(parser.feed([byte]));
      }
      expect(events, expected);
      parser = ChatSSEParser();
      events.clear();
      for (var start = 0; start < bytes.length; start += 5) {
        events.addAll(parser.feed(bytes.sublist(start, start + 5 > bytes.length ? bytes.length : start + 5)));
      }
      expect(events, expected);
    });

    test('the parser follows the event-stream rules', () {
      final parser = ChatSSEParser();
      final events = parser.feedText(
        ': a comment\nevent: text\ndata:first\ndata:  second\nid: 7\nretry: 100\n\ndata: no name\n\nevent: empty\n\n\rdata: cr only\r\r',
      );
      expect(events, const [ChatSSEEvent('text', 'first\n second'), ChatSSEEvent('message', 'no name'), ChatSSEEvent('message', 'cr only')]);
      expect(parser.feedText('event: tool\ndata: {}'), isEmpty, reason: 'Nothing until the blank line');
      expect(parser.finish(), isEmpty, reason: 'An unfinished event is dropped at the end');
    });

    test('events read their data and unknown ones are skipped', () {
      expect(ChatEvent.from(const ChatSSEEvent('text', '{"delta":"a"}')), const ChatTextEvent('a'));
      expect(
        ChatEvent.from(const ChatSSEEvent('tool', '{"name":"choices","input":{"options":["a","b"]}}')),
        ChatToolEvent('choices', {
          'options': ['a', 'b'],
        }),
      );
      expect(ChatEvent.from(const ChatSSEEvent('done', '{"remaining":3,"stop":"refusal","extra":1}')), const ChatDoneEvent(remaining: 3, stop: 'refusal'));
      expect(ChatEvent.from(const ChatSSEEvent('error', '{"error":"upstream"}')), const ChatErrorEvent('upstream'));
      expect(ChatEvent.from(const ChatSSEEvent('thinking', '{}')), isNull, reason: "A later server's event is ignored");
      expect(ChatEvent.from(const ChatSSEEvent('text', 'not json')), isNull);
    });
  });

  // MARK: Models

  group('Models', () {
    test('text picks the device language, then English, then Korean', () {
      final all = ChatText.values({'ko': '크로키 코치', 'en': 'Croquis Coach', 'ja': 'クロッキーコーチ'});
      expect(all.resolved('ja'), 'クロッキーコーチ');
      expect(all.resolved('de'), 'Croquis Coach');
      expect(all.resolved('ko-KR'), '크로키 코치');
      expect(ChatText.values({'ko': '코치', 'ja': 'コーチ'}).resolved('fr'), '코치');
      expect(ChatText.values({'ja': 'コーチ', 'zh': '教练'}).resolved('fr'), 'コーチ', reason: 'Otherwise a fixed order');
      expect(ChatText('Plain').resolved('ja'), 'Plain');
      expect(ChatText.values({'ko': '', 'en': ' '}).isEmpty, isTrue, reason: 'An empty notice shows nothing');
      expect(ChatText.values({'ja': '', 'en': 'Hi'}).resolved('ja'), 'Hi', reason: 'An empty translation falls back');
    });

    test('the bot list reads leniently and keeps unknown fields out', () {
      const json = '''
{"access": "code", "unlocked": true, "dailyLimit": 60, "remaining": 57, "notice": {"ko": "", "en": ""}, "later": [1, 2],
 "bots": [
  {"id": "croquis-coach", "revision": 3, "safe": true, "order": 10, "name": {"ko": "크로키 코치", "en": "Croquis Coach"},
   "summary": "Weak points in, exercises out", "avatar": "https://addons.nextline.work/v1/chat/croquis-coach/a.webp",
   "color": "8E5CF6", "product": null, "minBuild": {"ios": 55, "android": 27}, "capabilities": ["exercise", "choices"], "voice": {"id": 1}},
  {"id": "Bad Id", "name": "No"},
  {"id": "no-name"},
  {"id": "odd-fields", "name": "Odd", "color": "purple", "avatar": "http://insecure.example/a.png", "order": 2.5, "product": "", "capabilities": "exercise"},
  {"id": "croquis-coach", "name": "Duplicate"}
 ]}''';
      final list = ChatBotList.parse(jsonDecode(json))!;
      expect(list.access, ChatAccess.code);
      expect(list.unlocked, isTrue);
      expect(list.remaining, 57);
      expect(list.notice?.isEmpty, isTrue);
      expect(list.bots.map((bot) => bot.id), ['croquis-coach', 'odd-fields'], reason: 'Malformed and repeated bots are left out');
      final coach = list.bots[0];
      expect(coach.minBuild?.android, 27);
      expect(coach.summary?.resolved('ja'), 'Weak points in, exercises out');
      expect(coach.avatarURL, isNotNull);
      expect(coach.product, isNull);
      expect(coach.safe, isTrue);
      final odd = list.bots[1];
      expect(odd.safe, isFalse, reason: 'A bot that does not say it is safe is a tester bot');
      expect(odd.color, isNull);
      expect(odd.avatarURL, isNull, reason: 'Only https pictures load');
      expect(odd.product, isNull);
      expect(odd.order, 2.5);
      expect(odd.capabilities, isEmpty);
      // Saved and read back for the offline list.
      final again = ChatBotList.parse(jsonDecode(jsonEncode(list.toJson())))!;
      expect(jsonEncode(again.toJson()), jsonEncode(list.toJson()));
      final closed = ChatBotList.parse(jsonDecode('{"access": "paused", "bots": []}'))!;
      expect(closed.access, ChatAccess.closed, reason: 'An access this app does not know reads as closed');
      expect(closed.unlocked, isFalse);
    });

    test('availability asks for updates and gems', () {
      ChatBot bot({List<String> capabilities = const ['exercise', 'choices'], String? product}) => ChatBot(
        id: 'croquis-coach',
        name: ChatText('Coach'),
        minBuild: const ChatMinBuild(ios: 55, android: 27),
        capabilities: capabilities,
        product: product,
      );
      expect(ChatBotAvailability.of(bot(), build: 26, owns: (_) => true), const ChatNeedsUpdate());
      expect(ChatBotAvailability.of(bot(), build: 27, owns: (_) => false), const ChatAvailable(), reason: 'Free without a product');
      expect(
        ChatBotAvailability.of(bot(capabilities: ['exercise', 'voice']), build: 99, owns: (_) => true),
        const ChatNeedsUpdate(),
        reason: 'A capability this app lacks',
      );
      final locked = bot(capabilities: ['images'], product: 'chatbot.croquis-coach');
      expect(ChatBotAvailability.of(locked, build: 99, owns: (_) => false), const ChatLocked('chatbot.croquis-coach'));
      expect(ChatBotAvailability.of(locked, build: 99, owns: (id) => id == 'chatbot.croquis-coach'), const ChatAvailable());
    });
  });

  // MARK: Request

  group('Request', () {
    test('tools pair with the next user message results', () {
      final history = [
        ChatMessage(role: ChatRole.user, text: '명암이 좀 부족해'),
        ChatMessage(
          role: ChatRole.assistant,
          text: '그럼 명암 크로키를 해 볼까요?',
          tools: [
            ChatToolCall(name: 'exercise', input: exerciseInput, result: 'completed'),
            ChatToolCall(name: 'sticker', input: {'id': 3.0}),
          ],
        ),
        ChatMessage(role: ChatRole.user, text: '', results: ['completed', 'shown']),
      ];
      final request = ChatWireRequest.make(bot: 'croquis-coach', locale: 'ko', history: history)!;
      final wire = utf8.decode(request.encode());
      final object = jsonDecode(wire) as Map<String, Object?>;
      expect(object['bot'], 'croquis-coach');
      expect(object['locale'], 'ko');
      final messages = (object['messages'] as List).cast<Map<String, Object?>>();
      expect(messages.map((message) => message['role']), ['user', 'assistant', 'user']);
      expect(messages[0].containsKey('tools'), isFalse);
      expect(messages[0].containsKey('results'), isFalse);
      final tools = (messages[1]['tools'] as List).cast<Map<String, Object?>>();
      expect(tools.map((tool) => tool['name']), ['exercise', 'sticker'], reason: 'An unknown tool goes back too; the server drops it');
      expect(tools[0].containsKey('result'), isFalse, reason: "What happened on the device travels only as the next message's results");
      expect(((tools[0]['input'] as Map)['goal'] as Map)['value'], 300);
      expect(wire, contains('"value":300'), reason: 'Whole numbers stay integers');
      expect(wire, contains('"id":3}'), reason: 'Even ones that arrived as 3.0');
      expect(messages[2]['results'], ['completed', 'shown']);
      expect(
        ChatWireRequest.make(bot: 'croquis-coach', locale: 'ko', history: history.take(2).toList()),
        isNull,
        reason: "The last message must be the user's",
      );
    });

    test("pending results follow the last answer's tools", () {
      final answer = ChatMessage(
        role: ChatRole.assistant,
        text: '',
        tools: [
          ChatToolCall(name: 'exercise', input: exerciseInput, result: 'skipped'),
          ChatToolCall(name: 'choices', input: <String, Object?>{}),
        ],
      );
      expect(ChatStore.pendingResults([answer]), ['skipped', 'shown']);
      answer.tools = [];
      expect(ChatStore.pendingResults([answer]), isNull);
      expect(ChatStore.pendingResults([ChatMessage(role: ChatRole.user, text: 'hi')]), isNull);
    });

    test("long histories drop the oldest and start on the user's text", () {
      final long = '가' * 1990;
      final history = <ChatMessage>[];
      for (var index = 0; index < 40; index++) {
        history.add(ChatMessage(role: ChatRole.user, text: index == 0 ? '' : long, results: index == 0 ? ['shown'] : null));
        history.add(
          ChatMessage(
            role: ChatRole.assistant,
            text: long,
            tools: [
              ChatToolCall(
                name: 'choices',
                input: {
                  'options': ['a', 'b'],
                },
              ),
            ],
          ),
        );
      }
      history.add(ChatMessage(role: ChatRole.user, text: '', results: ['a']));
      final request = ChatWireRequest.make(bot: 'croquis-coach', locale: 'en', history: history)!;
      expect(request.encode().length, lessThanOrEqualTo(ChatWireRequest.maximumBytes));
      expect(request.messages.length, lessThan(history.length));
      expect(request.messages.first.role, ChatRole.user);
      expect(request.messages.first.text, isNotEmpty);
      expect(request.messages.first.results, isNull, reason: 'The first message has no answer before it to pair with');
      expect(request.messages.last.results, ['a']);
    });
  });

  // MARK: Errors

  group('Errors', () {
    test('codes map to typed errors with messages', () {
      final cases = <(String?, int, ChatError)>[
        ('code', 403, ChatError.badCode),
        ('closed', 403, ChatError.closed),
        ('full', 403, ChatError.full),
        ('rate', 429, ChatError.rate),
        ('token', 401, ChatError.token),
        ('daily', 429, ChatError.daily),
        ('budget', 429, ChatError.budget),
        ('bot', 404, ChatError.bot),
        ('request', 400, ChatError.request),
        ('upstream', 502, ChatError.upstream),
        (null, 401, ChatError.token),
        ('new_code', 418, ChatError.server(418)),
        (null, 500, ChatError.server(500)),
      ];
      for (final (code, status, expected) in cases) {
        expect(
          ChatError.from(code: code, status: status),
          expected,
          reason: code ?? '$status',
        );
        expect(expected.message.startsWith('chat.error.'), isFalse, reason: '$expected has a localized message');
      }
      expect(ChatError.needsCode.message.startsWith('chat.error.'), isFalse);
      expect(ChatError.offline.message.startsWith('chat.error.'), isFalse);
      expect(ChatError.server(500).message, contains('500'));
      expect(ChatError.upstream.retryable, isTrue);
      expect(ChatError.offline.retryable, isTrue);
      expect(ChatError.daily.retryable, isFalse);
      expect(ChatError.request.retryable, isFalse);
    });

    test('the client maps HTTP errors, stream endings and lost connections', () async {
      final transport = _StubTransport();
      final client = ChatClient(base: Uri.parse('https://chat.test'), transport: transport);
      transport.respond = (request) {
        expect(request.url.path, '/v1/redeem');
        return (403, '{"error":"code"}');
      };
      await expectChatError(ChatError.badCode, () => client.redeem(device: 'd', code: 'wrong'));
      transport.respond = (_) => (200, '{"token":"t","unlocked":true}');
      expect(await client.redeem(device: 'd', code: 'right'), const ChatRegistration(token: 't', unlocked: true));
      transport.respond = (_) => (200, '{"token":"t"}');
      expect((await client.redeem(device: 'd')).unlocked, isFalse, reason: 'An answer without unlocked reads as not opened');
      transport.respond = (request) {
        expect(request.headers['Authorization'], 'Bearer t');
        return (401, '{"error":"token"}');
      };
      await expectChatError(ChatError.token, () => client.bots(token: 't'));
      transport.respond = (_) => throw const SocketException('offline');
      await expectChatError(ChatError.offline, () => client.bots(token: 't'));

      final request = ChatWireRequest.make(
        bot: 'croquis-coach',
        locale: 'en',
        history: [ChatMessage(role: ChatRole.user, text: 'hi')],
      )!;
      Future<void> drain() => client.chat(token: 't', request: request).drain<void>();
      transport.sse = (_) => (429, ['{"error":"daily"}']);
      await expectChatError(ChatError.daily, drain);
      transport.sse = (_) => (403, ['{"error":"code"}']);
      await expectChatError(ChatError.needsCode, drain, 'A tester bot on a device without the code');
      transport.sse = (_) => (200, ['event: text\ndata: {"delta":"a"}\n\n', 'event: error\ndata: {"error":"upstream"}\n\n']);
      await expectChatError(ChatError.upstream, drain);
      transport.sse = (_) => (200, ['event: text\ndata: {"delta":"cut"}\n\n']);
      await expectChatError(ChatError.upstream, drain, 'A body that ends without done was cut off');
      transport.sse = (_) =>
          (200, ['event: text\ndata: {"de', 'lta":"a"}\n\nevent: ping\ndata: {}\n\nevent: done\ndata: {"remaining":2,"stop":"end_turn"}\n\n']);
      expect(await client.chat(token: 't', request: request).toList(), const [ChatTextEvent('a'), ChatDoneEvent(remaining: 2, stop: 'end_turn')]);
    });
  });

  // MARK: Store

  group('Store', () {
    test('the device registers itself and the code opens tester bots', () async {
      final (store, transport, credentials, _) = makeStore(token: null);
      expect(store.registered, isFalse);
      final codes = <String?>[];
      var unlocked = false;
      (int, String) respond(ChatHttpRequest request) {
        if (request.url.path == '/v1/bots') {
          expect(request.headers['Authorization'], 'Bearer tok');
          final tester = unlocked ? ',{"id":"sketch-buddy","safe":false,"name":"Buddy"}' : '';
          return (
            200,
            '{"access":"code","unlocked":$unlocked,"dailyLimit":60,"remaining":60,"bots":[{"id":"croquis-coach","safe":true,"name":"Coach"}$tester]}',
          );
        }
        final body = _body(request);
        expect(body['device'], credentials.device);
        final code = body['code'] as String?;
        codes.add(code);
        if (code != null) {
          if (code != 'tegnal') return (403, '{"error":"code"}');
          unlocked = true;
        }
        return (200, '{"token":"tok","unlocked":$unlocked}');
      }

      transport.respond = respond;
      await store.refreshBots();
      expect(store.registered, isTrue, reason: 'Opening the list registers the device without a code');
      expect(codes, [null]);
      expect(credentials.token, 'tok');
      expect(store.unlocked, isFalse);
      expect(store.list?.bots.map((bot) => bot.id), ['croquis-coach']);

      expect(await store.unlock('wrong'), isFalse);
      expect(store.unlockError, ChatError.badCode);
      expect(store.unlocked, isFalse);
      expect(await store.unlock(' tegnal '), isTrue);
      expect(store.unlocked, isTrue);
      expect(store.unlockError, isNull);
      expect(codes, [null, 'wrong', 'tegnal']);
      expect(store.list?.bots.map((bot) => bot.id), ['croquis-coach', 'sketch-buddy'], reason: 'The tester bots are listed after the code');

      // The server forgot the token: the device registers again by itself and keeps its list.
      var forgotten = true;
      transport.respond = (request) {
        if (request.url.path == '/v1/bots' && forgotten) {
          forgotten = false;
          return (401, '{"error":"token"}');
        }
        return respond(request);
      };
      await store.refreshBots();
      expect(store.registered, isTrue);
      expect(codes.last, isNull);
      expect(store.list?.bots.length, 2);
    });

    test('a tester bot without the code asks for it', () async {
      final (store, transport, _, _) = makeStore();
      transport.sse = (_) => (403, ['{"error":"code"}']);
      store.send('hi', to: 'sketch-buddy');
      await store.idle();
      expect(store.failure('sketch-buddy'), ChatError.needsCode);
      expect(ChatError.needsCode.retryable, isFalse, reason: 'Asking again does not help: the code does');
      expect(store.unlocked, isFalse);
    });

    test('the list is saved and shown offline', () async {
      final (store, transport, credentials, disk) = makeStore();
      transport.respond = (_) =>
          (200, '{"access":"code","dailyLimit":60,"remaining":12,"notice":"","bots":[{"id":"croquis-coach","name":"Coach","capabilities":[]}]}');
      await store.refreshBots();
      expect(store.list?.bots.map((bot) => bot.id), ['croquis-coach']);
      expect(store.remaining, 12);
      expect(store.offline, isFalse);
      final later = ChatStore(client: store.client, credentials: credentials, disk: disk);
      expect(later.list?.bots.map((bot) => bot.id), ['croquis-coach'], reason: 'The saved list shows before the server answers');
      transport.respond = (_) => throw TimeoutException('slow');
      await later.refreshBots();
      expect(later.offline, isTrue);
      expect(later.listError, ChatError.offline);
      expect(later.list?.bots.length, 1);
    });

    test('a conversation streams, is kept on the device, and New Conversation clears it', () async {
      final (store, transport, credentials, disk) = makeStore();
      final bodies = <Map<String, Object?>>[];
      transport.sse = (request) {
        bodies.add(_body(request));
        return (
          200,
          [
            'event: text\ndata: {"delta":"그럼 "}\n\nevent: text\ndata: {"delta":"해 볼까요?"}\n\n',
            'event: tool\ndata: {"name":"exercise","input":$exerciseJSON}\n\n',
            'event: tool\ndata: {"name":"choices","input":{"options":["좋아요","다른 거"]}}\n\n',
            'event: tool\ndata: {"name":"hologram","input":{"x":1}}\n\n',
            'event: done\ndata: {"remaining":41,"stop":"end_turn"}\n\n',
          ],
        );
      };
      store.send('  명암이 좀 부족해 ', to: 'croquis-coach');
      await store.idle();
      var messages = store.messages('croquis-coach');
      expect(messages.map((message) => message.role), [ChatRole.user, ChatRole.assistant]);
      expect(messages[0].text, '명암이 좀 부족해');
      expect(messages[1].text, '그럼 해 볼까요?');
      expect(messages[1].tools.map((tool) => tool.name), ['exercise', 'choices', 'hologram'], reason: 'An unknown tool stays in the history');
      expect(store.remaining, 41);
      expect((bodies[0]['messages'] as List).length, 1);

      // Finishing the exercise asks the coach to react at once, with every tool's result in order.
      final answer = messages[1];
      store.finishExercise(
        const ChatExerciseOutcome(completed: true, seconds: 252, goal: 300),
        tool: answer.tools[0].id,
        message: answer.id,
        botID: 'croquis-coach',
      );
      await store.idle();
      messages = store.messages('croquis-coach');
      expect(messages.map((message) => message.role), [ChatRole.user, ChatRole.assistant, ChatRole.user, ChatRole.assistant]);
      expect(messages[2].text, '');
      expect(messages[2].results, ['completed', 'shown', 'shown']);
      expect(messages[1].tools[0].result, 'completed');
      expect(messages[1].tools[0].outcome?.seconds, 252, reason: 'How it went stays on the marker');
      expect(((bodies.last['messages'] as List).last as Map)['results'], ['completed', 'shown', 'shown']);

      // A choice is that tool's result and the next message.
      final second = messages[3];
      final choices = second.tools.firstWhere((tool) => tool.name == 'choices');
      store.choose('다른 거', tool: choices.id, message: second.id, botID: 'croquis-coach');
      await store.idle();
      messages = store.messages('croquis-coach');
      expect(messages[4].text, '다른 거');
      expect(messages[4].results, ['shown', '다른 거', 'shown']);

      // Kept on the device: another store over the same folder sees it.
      final reopened = ChatStore(client: store.client, credentials: credentials, disk: disk);
      expect(reopened.messages('croquis-coach'), messages);
      reopened.newConversation('croquis-coach');
      expect(reopened.messages('croquis-coach'), isEmpty);
      expect(
        ChatStore(client: store.client, credentials: credentials, disk: disk).messages('croquis-coach'),
        isEmpty,
        reason: 'Cleared on disk too',
      );
    });

    test('a failed answer keeps the question for retry and a refusal is marked', () async {
      final (store, transport, _, _) = makeStore();
      transport.sse = (_) => (502, ['{"error":"upstream"}']);
      store.send('hi', to: 'croquis-coach');
      await store.idle();
      expect(store.failure('croquis-coach'), ChatError.upstream);
      expect(store.messages('croquis-coach').map((message) => message.role), [ChatRole.user], reason: 'No half answer is kept');
      transport.sse = (_) => (
        200,
        [
          'event: text\ndata: {"delta":"Sorry."}\n\nevent: tool\ndata: {"name":"choices","input":{"options":["a","b"]}}\n\nevent: done\ndata: {"remaining":0,"stop":"refusal"}\n\n',
        ],
      );
      store.retry('croquis-coach');
      await store.idle();
      expect(store.failure('croquis-coach'), isNull);
      expect(store.messages('croquis-coach').last.refused, isTrue);
      expect(store.remaining, 0);
      transport.sse = (_) => (429, ['{"error":"daily"}']);
      store.send('again', to: 'croquis-coach');
      await store.idle();
      expect(store.failure('croquis-coach'), ChatError.daily);
    });

    test('a 401 while chatting forgets the token; Try Again registers silently and asks again', () async {
      final (store, transport, credentials, _) = makeStore();
      transport.sse = (_) => (401, ['{"error":"token"}']);
      store.send('hi', to: 'croquis-coach');
      await store.idle();
      expect(store.failure('croquis-coach'), ChatError.token);
      expect(store.registered, isFalse);
      expect(credentials.token, isNull);
      transport.respond = (_) => (200, '{"token":"fresh","unlocked":false}');
      String? used;
      transport.sse = (request) {
        used = request.headers['Authorization'];
        return (200, ['event: text\ndata: {"delta":"ok"}\n\nevent: done\ndata: {}\n\n']);
      };
      store.retry('croquis-coach');
      await store.idle();
      await store.idle();
      expect(used, 'Bearer fresh');
      expect(store.messages('croquis-coach').last.text, 'ok');
    });

    test('stop keeps what arrived, without its tools', () async {
      final (store, transport, _, _) = makeStore();
      final controller = StreamController<List<int>>();
      transport.sse = (_) => (200, const []);
      final client = ChatClient(base: Uri.parse('https://chat.test'), transport: _ControlledTransport(controller.stream));
      final stopping = ChatStore(
        client: client,
        credentials: MemoryChatCredentials(token: 't'),
        disk: store.disk,
        locale: () => 'ko',
      );
      stopping.send('hi', to: 'croquis-coach');
      controller.add(utf8.encode('event: text\ndata: {"delta":"half "}\n\nevent: tool\ndata: {"name":"choices","input":{"options":["a","b"]}}\n\n'));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(stopping.streaming?.text, 'half ');
      stopping.cancel();
      expect(stopping.sendingBot, isNull);
      expect(stopping.messages('croquis-coach').last.text, 'half ');
      expect(stopping.messages('croquis-coach').last.tools, isEmpty);
      await controller.close();
    });

    test('an exercise left without finishing is sent as shown', () async {
      final (store, transport, _, _) = makeStore();
      transport.sse = (_) => (200, ['event: tool\ndata: {"name":"exercise","input":$exerciseJSON}\n\nevent: done\ndata: {}\n\n']);
      store.send('hands', to: 'croquis-coach');
      await store.idle();
      store.send('I looked but did not draw', to: 'croquis-coach');
      await store.idle();
      expect(store.messages('croquis-coach')[2].results, ['shown']);
    });

    test('the panel shows the running exercise, else one raised, else the latest open one', () async {
      final (store, transport, _, _) = makeStore();
      transport.sse = (_) =>
          (200, ['event: text\ndata: {"delta":"a"}\n\nevent: tool\ndata: {"name":"exercise","input":$exerciseJSON}\n\nevent: done\ndata: {}\n\n']);
      store.send('one', to: 'croquis-coach');
      await store.idle();
      final first = store.messages('croquis-coach')[1];
      expect(store.panelExercise('croquis-coach')?.tool.id, first.tools[0].id);
      store.dismissExercise(first.tools[0].id, botID: 'croquis-coach');
      expect(store.panelExercise('croquis-coach'), isNull, reason: 'Closed before it was started');
      final raise = store.panelRaise;
      store.showExercise(first.tools[0].id, botID: 'croquis-coach');
      expect(store.panelExercise('croquis-coach')?.tool.id, first.tools[0].id, reason: 'Raised again from its marker');
      expect(store.panelRaise, raise + 1);
      store.send('two', to: 'croquis-coach');
      await store.idle();
      final second = store.messages('croquis-coach')[3];
      expect(store.panelExercise('croquis-coach')?.tool.id, first.tools[0].id, reason: 'The raised one stays until it is done');
      store.dismissExercise(first.tools[0].id, botID: 'croquis-coach');
      expect(store.panelExercise('croquis-coach')?.tool.id, second.tools[0].id);
      final run = ChatExerciseRun(exercise: ChatExercise.parse(first.tools[0].input)!, botID: 'croquis-coach', messageID: first.id, toolID: first.tools[0].id);
      store.begin(run);
      expect(store.panelExercise('croquis-coach')?.tool.id, first.tools[0].id, reason: 'The running one comes first');
      store.stopRun();
      run.dispose();
    });
  });

  // MARK: Exercise

  group('Exercise', () {
    test('an exercise becomes a roulette mission', () {
      final exercise = ChatExercise.parse(exerciseInput)!;
      final mission = exercise.mission();
      expect(mission.kind, ChallengeGoalMode.time);
      expect(mission.goal, 300);
      expect(mission.text, '밝은 면, 중간, 그림자만 칠해 보세요.');
      expect(mission.selections.map((option) => option.text), ['명암 3단계 크로키']);
      expect(mission.tags.toSet(), {'solo', 'monochrome', 'chiaroscuro'});
      expect(exercise.mission(['solo']).tags, ['solo']);

      final count = ChatExercise.parse({
        'title': 'Gesture',
        'instruction': '',
        'tags': <String>[],
        'goal': {'kind': 'count', 'value': 10.0},
      })!;
      expect(count.mission().kind, ChallengeGoalMode.count);
      expect(count.mission().text, 'Gesture', reason: 'No instruction: the title is the mission');

      Object input(List<String> tags, {String kind = 'time', num value = 60, String title = 'T'}) => {
        'title': title,
        'instruction': 'i',
        'tags': tags,
        'goal': {'kind': kind, 'value': value},
      };
      expect(ChatExercise.parse(input(['a', 'b', 'c', 'd'])), isNull, reason: 'At most three tags');
      expect(ChatExercise.parse(input(['rating:explicit'])), isNull, reason: 'Tags never carry filters');
      expect(ChatExercise.parse(input(['-solo'])), isNull);
      expect(ChatExercise.parse(input([], value: 5)), isNull, reason: 'time is 10–3600 seconds');
      expect(ChatExercise.parse(input([], kind: 'count', value: 101)), isNull, reason: 'count is 1–100');
      expect(ChatExercise.parse(input([], kind: 'laps')), isNull);
      expect(ChatExercise.parse(input([], title: ' ')), isNull);
      expect(ChatImages.parse({'tags': <String>[], 'caption': 'x'}), isNull, reason: 'images needs 1–3 tags');
      expect(
        ChatChoices.parse({
          'options': ['only one'],
        }),
        isNull,
      );
      expect(
        ChatChoices.parse({
          'options': ['a', 'b'],
        }),
        isNotNull,
      );
    });

    test('empty searches drop tags from the end', () async {
      expect(ChatTags.attempts(['solo', 'monochrome', 'chiaroscuro']), [
        ['solo', 'monochrome', 'chiaroscuro'],
        ['solo', 'monochrome'],
        ['solo'],
        <String>[],
      ]);
      expect(ChatTags.attempts([]), [<String>[]]);
      final tried = <List<String>>[];
      final found = await ChatTags.firstWithResults(['a', 'b', 'c'], (tags) async {
        tried.add(tags);
        return tags.length == 1 && tags.first == 'a';
      });
      expect(found, ['a']);
      expect(tried, [
        ['a', 'b', 'c'],
        ['a', 'b'],
        ['a'],
      ]);
      final failing = await ChatTags.firstWithResults(['a', 'b', 'c'], (tags) async => tags.length >= 3 ? null : tags.length == 2);
      expect(failing, ['a', 'b'], reason: "A failed search (a guest's tag limit) is passed over like an empty one");
      final nothing = await ChatTags.firstWithResults(['a', 'b'], (_) async => false);
      expect(nothing, ['a', 'b'], reason: 'Nothing anywhere: the feed shows its own empty state');
    });

    test('a preset mission uses the roulette controls without reels or ending', () {
      var now = DateTime.fromMillisecondsSinceEpoch(1000000);
      final mission = ChatExercise.parse(exerciseInput)!.mission();
      final controller = ChallengeSessionController.preset(mission, title: '명암 3단계 크로키', now: () => now);
      expect(controller.session.phase, ChallengePhase.active);
      expect(controller.session.mission, same(mission));
      expect(controller.session.remaining, 300);
      expect(controller.session.canSearchImages, isTrue);
      controller.toggleTimer();
      now = now.add(const Duration(seconds: 301));
      controller.tick();
      expect(controller.session.phase, ChallengePhase.ready);
      controller.complete();
      expect(controller.session.phase, ChallengePhase.idle, reason: 'No ending: the score target is never reached');
      expect(controller.session.score, greaterThan(0));

      final counting = ChallengeSessionController.preset(
        ChallengeMission(
          selections: [ChallengeOption(text: 'x')],
          kind: ChallengeGoalMode.count,
          goal: 2,
          text: 'x',
        ),
        title: 'x',
      );
      counting.skip();
      expect(counting.session.phase, ChallengePhase.idle);
      expect(counting.session.score, 0, reason: 'Skipping scores nothing');
      expect(() => ChallengeSessionController.preset(mission, title: '긴' * 300), returnsNormally, reason: 'Long titles still make a valid game');
    });

    test('a running exercise uses the roulette engine and tells the coach', () async {
      final (store, transport, _, _) = makeStore();
      transport.sse = (_) => (200, ['event: tool\ndata: {"name":"exercise","input":$exerciseJSON}\n\nevent: done\ndata: {}\n\n']);
      store.send('shading', to: 'croquis-coach');
      await store.idle();
      final answer = store.messages('croquis-coach')[1];
      final exercise = ChatExercise.parse(answer.tools[0].input)!;
      final run = ChatExerciseRun(exercise: exercise, botID: 'croquis-coach', messageID: answer.id, toolID: answer.tools[0].id);
      store.begin(run);
      expect(run.paused, isFalse, reason: 'Start starts the clock');
      run.togglePause();
      expect(run.paused, isTrue);
      run.togglePause();
      expect(run.paused, isFalse);
      // The user talks to the coach mid-exercise: the tool is answered as shown.
      transport.sse = (_) => (200, ['event: text\ndata: {"delta":"Keep going"}\n\nevent: done\ndata: {}\n\n']);
      store.send('is this right?', to: 'croquis-coach');
      await store.idle();
      expect(store.messages('croquis-coach')[2].results, ['shown']);
      expect(store.run, same(run), reason: 'The exercise keeps running while the user talks');
      // Done later: the coach hears it as a note, since the tool was already answered.
      store.finishRun(completed: true);
      await store.idle();
      expect(store.run, isNull);
      final messages = store.messages('croquis-coach');
      expect(messages[4].note, isTrue);
      expect(messages[4].text, isNotEmpty);
      expect(messages[4].text, isNot(contains('⁠')), reason: 'The note goes to the server without layout joiners');
      expect(messages[1].tools[0].result, 'completed');
      expect(messages[1].tools[0].outcome?.completed, isTrue);
      expect(run.controller.session.phase, ChallengePhase.idle, reason: 'Ended through the engine, which closes a viewer opened from it');
      run.dispose();
    });

    test('exercise wording is the chat’s own', () {
      expect(ChatExerciseText.clock(305), '5:05');
      expect(ChatExerciseText.clock(3725), '1:02:05');
      expect(ChatExerciseText.clock(-3), '0:00');
      expect(ChatExerciseText.duration(300), isNot(ChatExerciseText.duration(90)));
      expect(ChatExerciseText.duration(90), allOf(contains('1'), contains('30')));
      expect(ChatExerciseText.duration(30), contains('30'));
      expect(ChatExerciseText.duration(300), isNot(contains('0 ')), reason: 'Whole minutes have no seconds part');
      expect(ChatExerciseText.summary(const ChatExerciseOutcome(completed: true, count: 2, goal: 5)), contains('2'));
      expect(
        ChatExerciseText.summary(const ChatExerciseOutcome(completed: false, goal: 5)),
        isNot(ChatExerciseText.summary(const ChatExerciseOutcome(completed: true, seconds: 60, goal: 300))),
      );
      expect(ChatExerciseText.note(const ChatExerciseOutcome(completed: true, seconds: 252, goal: 300)), '과제를 마쳤어요 (4분 12초).');
    });
  });

  // MARK: Characters (§7)

  group('Characters', () {
    test('character fields decode leniently', () {
      const json = '''
{"id": "cafe-haru", "name": "Haru", "safe": true, "userName": "  ", "hashtags": ["a", "", "b"],
 "description": {"ko": "**소개**"},
 "images": [{"name": "smile", "url": "https://example.com/a.png"}, {"name": "bad"}, {"name": "plain", "url": "http://example.com/b.png"}],
 "starts": [{"id": "rain", "title": "Rain", "situation": "{{user}} walks in", "message": "Hi {{user}}", "suggestions": ["a", "b", "c", "d"]}, {"title": "no id"}]}''';
      final bot = ChatBot.parse(jsonDecode(json))!;
      expect(bot.userName, isNull, reason: 'A blank default name is no name');
      expect(bot.hashtags, ['a', 'b']);
      expect(bot.images.map((image) => image.name), ['smile', 'plain']);
      expect(bot.image('smile')?.link, isNotNull);
      expect(bot.image('plain')?.link, isNull, reason: 'Only https pictures load');
      expect(bot.starts.map((start) => start.id), ['rain']);
      expect(bot.starts[0].suggestions.length, 3);
      expect(bot.starts[0].guide, '');
      expect(bot.start('unknown')?.id, 'rain', reason: 'An unknown start is the first, as the server picks');
      expect(bot.description?.resolved('ko'), '**소개**');
    });

    test('the user name fills only when there is one', () {
      expect(ChatUserName.apply('Hi {{user}}, {{user}}!', 'Mina'), 'Hi Mina, Mina!');
      expect(ChatUserName.apply('Hi {{user}}', null), 'Hi {{user}}');
      expect(ChatUserName.apply('Hi {{user}}', '  '), 'Hi {{user}}');
    });

    test('a start opens the history and travels with start and user', () async {
      final (store, transport, _, disk) = makeStore();
      transport.respond = (_) => (200, characterList);
      await store.refreshBots();
      final bot = store.bot('cafe-haru')!;
      expect(store.startOf(bot)?.id, 'rain', reason: 'The first start until one is chosen');
      store.setStart('night', botID: 'cafe-haru');
      expect(store.startOf(bot)?.id, 'night');
      expect(store.userName(bot), 'Guest', reason: "The bot's default name");
      store.setUserName(' Mina ', botID: 'cafe-haru');
      expect(store.userName(bot), 'Mina');
      expect(store.display('Hi {{user}}', bot), 'Hi Mina');
      var body = <String, Object?>{};
      transport.sse = (request) {
        body = _body(request);
        return (200, ['event: text\ndata: {"delta":"*smiles*"}\n\nevent: done\ndata: {}\n\n']);
      };
      store.send('hello', to: 'cafe-haru');
      await store.idle();
      final messages = store.messages('cafe-haru');
      expect(messages.map((message) => message.role), [ChatRole.assistant, ChatRole.user, ChatRole.assistant]);
      expect(messages[0].start, 'night');
      expect(messages[0].text, 'Late again, {{user}}?', reason: 'Kept as the settings wrote it');
      expect(body['start'], 'night');
      expect(body['user'], 'Mina');
      final sent = (body['messages'] as List).cast<Map<String, Object?>>();
      expect(sent.first['role'], 'assistant');
      expect(sent.first['text'], 'Late again, Mina?', reason: 'The opening message goes first, with the name filled in');
      // Choosing another start now changes nothing in this conversation, only the next one.
      store.setStart('rain', botID: 'cafe-haru');
      expect(store.startOf(bot)?.id, 'night');
      store.newConversation('cafe-haru', start: 'rain');
      expect(store.startOf(bot)?.id, 'rain');
      expect(disk.state().userNames?['cafe-haru'], 'Mina', reason: 'Kept per bot on the device');
    });

    test('the opening message goes only while nothing after it was dropped', () {
      final opening = ChatMessage(role: ChatRole.assistant, text: 'Hello {{user}}', start: 'a');
      final short = ChatWireRequest.make(
        bot: 'cafe-haru',
        locale: 'ko',
        start: 'a',
        history: [
          opening,
          ChatMessage(role: ChatRole.user, text: 'hi'),
        ],
      )!;
      expect(short.messages.map((message) => message.role), [ChatRole.assistant, ChatRole.user]);
      expect(short.messages[0].text, 'Hello {{user}}', reason: 'No name: left as written');
      expect(short.user, isNull);
      final long = 'x' * 1990;
      final history = [opening];
      for (var i = 0; i < 40; i++) {
        history.addAll([ChatMessage(role: ChatRole.user, text: long), ChatMessage(role: ChatRole.assistant, text: long)]);
      }
      history.add(ChatMessage(role: ChatRole.user, text: 'last'));
      final trimmed = ChatWireRequest.make(bot: 'cafe-haru', locale: 'ko', start: 'a', user: 'n' * 60, history: history)!;
      expect(trimmed.messages.first.role, ChatRole.user, reason: 'Trimmed: the server has the opening in its prompt');
      expect(trimmed.user?.length, 40);
    });
  });

  // MARK: Pictures and Markdown (§7.5, §7.7)

  group('Pictures and Markdown', () {
    test('image tags become pictures and unfinished ones hide', () {
      bool known(String name) => const ['smile', '라테'].contains(name);
      expect(ChatImageTags.pieces('Hi <img name="smile"> there', known), const [ChatTextPiece('Hi '), ChatImagePiece('smile'), ChatTextPiece(' there')]);
      expect(ChatImageTags.pieces("<IMG  name='라테' />done", known), const [ChatImagePiece('라테'), ChatTextPiece('done')]);
      expect(ChatImageTags.pieces('“smile”<img name=“smile”>', known), const [ChatTextPiece('“smile”'), ChatImagePiece('smile')], reason: 'Curly quotes too');
      expect(ChatImageTags.pieces('a<img name="unknown">b', known), const [ChatTextPiece('ab')], reason: 'Unknown names show nothing');
      expect(ChatImageTags.pieces('a < b', known), const [ChatTextPiece('a < b')], reason: 'A plain < stays');
      // While streaming, a tag arrives in pieces: nothing of it shows until it closes.
      const full = 'Look <img name="smile"> here';
      for (var end = 0; end < full.length; end++) {
        for (final piece in ChatImageTags.pieces(full.substring(0, end), known)) {
          if (piece is ChatTextPiece) expect(piece.text, isNot(contains('<')), reason: 'Half a tag never shows: ${piece.text}');
        }
      }
      expect(ChatImageTags.hidingIncomplete('text <im'), 'text ');
      expect(ChatImageTags.hidingIncomplete('text <img name="sm'), 'text ');
      expect(ChatImageTags.hidingIncomplete('2 <'), '2 ');
      expect(ChatImageTags.hidingIncomplete('<b>bold</b>'), '<b>bold</b>');
      expect(ChatImageTags.plain('a<img name="smile">b'), 'ab');
    });

    test('markdown blocks', () {
      const text = '''
# Title
First line
second line

> "Next," she said.
> Softly.

- one
- two
  more of two
3. three

---
```status
HP: 10
<img name="x">
```
Tail''';
      expect(ChatMarkdown.blocks(text), const [
        ChatHeading(1, 'Title'),
        ChatParagraph('First line\nsecond line'),
        ChatQuote('"Next," she said.\nSoftly.'),
        ChatList(ordered: false, start: 1, items: ['one', 'two\nmore of two']),
        ChatList(ordered: true, start: 3, items: ['three']),
        ChatRule(),
        ChatCode(language: 'status', text: 'HP: 10\n<img name="x">', closed: true),
        ChatParagraph('Tail'),
      ]);
      expect(ChatMarkdown.blocks('```\nHP: 1\nMP'), const [
        ChatCode(language: '', text: 'HP: 1\nMP', closed: false),
      ], reason: 'A status window still streaming is already a code block');
      expect(ChatMarkdown.blocks('#hashtag and *stars*'), const [ChatParagraph('#hashtag and *stars*')], reason: 'No space after # is not a heading');
      expect(ChatMarkdown.blocks('-not a list\n1.5 times'), const [ChatParagraph('-not a list\n1.5 times')]);
      expect(ChatMarkdown.blocks('\n\n'), isEmpty);
    });

    test('inline markdown: bold, italics, code and links; unclosed markers stay', () {
      expect(ChatInline.spans('a **b** *c* `d` [e](https://x.y)'), const [
        ChatSpan('a '),
        ChatSpan('b', bold: true),
        ChatSpan(' '),
        ChatSpan('c', italic: true),
        ChatSpan(' '),
        ChatSpan('d', code: true),
        ChatSpan(' '),
        ChatSpan('e', link: 'https://x.y'),
      ]);
      expect(ChatInline.spans('2 * 3 = 6 and **open'), const [ChatSpan('2 * 3 = 6 and **open')]);
      expect(ChatInline.spans('snake_case_name'), const [ChatSpan('snake_case_name')]);
    });
  });

  // MARK: Shop

  test('the shop sells chatbots', () {
    const json = '''
{"format": "tegnal-lab-shop", "schemaVersion": 1, "currency": "보석", "sections": [{"title": "챗봇", "items": [
  {"id": "chatbot.pose-mentor", "kind": "chatbot", "bot": "pose-mentor", "name": "포즈 멘토", "price": 0},
  {"id": "chatbot.nobody", "kind": "chatbot", "name": "봇 없음", "price": 10},
  {"id": "chatbot.bad", "kind": "chatbot", "bot": "Bad Id", "name": "틀린 ID", "price": 10}
]}]}''';
    final shop = LabShop.decode(utf8.encode(json));
    final item = shop.item('chatbot.pose-mentor')!;
    expect(item.supported, isTrue);
    expect(item.bot, 'pose-mentor');
    expect(shop.item('chatbot.nobody')!.supported, isFalse);
    expect(shop.item('chatbot.bad')!.supported, isFalse);
    final lab = LabStore(course: LabCourse.empty, shop: shop, records: LabMemoryRecords());
    final bot = ChatBot(id: 'pose-mentor', name: ChatText('Pose'), product: 'chatbot.pose-mentor');
    expect(ChatBotAvailability.of(bot, build: 99, owns: lab.owns), const ChatLocked('chatbot.pose-mentor'));
    expect(lab.buy(item), LabBuyResult.bought);
    expect(ChatBotAvailability.of(bot, build: 99, owns: lab.owns), const ChatAvailable(), reason: 'Buying it opens the bot');
  });

  // MARK: Fixture

  test('the fixture transport answers like the server', () async {
    final transport = ChatFixtureTransport(cannedEverything: true)..pace = Duration.zero;
    final disk = ChatDisk(Directory('${temporary.path}/Fixture'));
    final store = ChatStore(
      client: ChatClient(transport: transport),
      credentials: MemoryChatCredentials(),
      disk: disk,
      locale: () => 'ko',
    );
    await store.refreshBots();
    expect(store.list?.bots.map((bot) => bot.id), ['croquis-coach', 'pose-mentor', 'voice-tutor', 'cafe-haru', 'star-academy']);
    store.send('명암', to: 'croquis-coach');
    await store.idle();
    expect(store.panelExercise('croquis-coach')?.exercise.title, '명암 3단계 크로키');
    store.send('카페', to: 'cafe-haru');
    await store.idle();
    expect(store.messages('cafe-haru').first.start, 'rainy');
    expect(store.messages('cafe-haru').last.text, contains('<img name="라테">'));
  });
}

/// One chat answer fed by hand, to stop it midway.
class _ControlledTransport implements ChatTransport {
  _ControlledTransport(this.body);
  final Stream<List<int>> body;
  @override
  Future<(int, List<int>)> data(ChatHttpRequest request) async => (404, const <int>[]);
  @override
  Future<(int, Stream<List<int>>)> stream(ChatHttpRequest request) async => (200, body);
}
