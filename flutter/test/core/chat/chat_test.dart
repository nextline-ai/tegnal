// Ported from native-ios/TEGNALTests/ChatTests.swift: the wire format, the stream, the conversation kept on the device,
// and the exercise played with the roulette's machinery (`docs/features/chatbots.md`). No network: every answer comes
// from `_StubTransport`.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Size;

import 'package:characters/characters.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/booru/booru_client.dart';
import 'package:tegnal/core/booru/booru_store.dart';
import 'package:tegnal/core/censor/censor_settings.dart';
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
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/presentation/chat/chat_rich_text.dart' show ChatInlineText;
import 'package:tegnal/presentation/chat/chat_views.dart' show ChatCodeField;
import 'package:tegnal/presentation/chat/chat_pet_view.dart';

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

const pickerList = '''
{"access":"code","tier":"","credits":{"weekly":100,"weeklyLeft":90,"bonus":0},"bots":[
 {"id":"moon-inn","name":"Moon","safe":true,"view":"novel","continueText":"이어서","models":["claude-haiku-5-5","claude-sonnet-5-5"],"efforts":["low","medium","high"],
  "options":{"models":[{"id":"claude-haiku-5-5","cost":58},{"id":"claude-sonnet-5-5","cost":220}],"efforts":[{"id":"low","cost":150},{"id":"medium","cost":220},{"id":"high","cost":320}],
             "default":{"model":"claude-sonnet-5-5","effort":"medium","cost":220},
             "costs":{"claude-haiku-5-5":{"low":40,"medium":58,"high":"lots"},"claude-sonnet-5-5":{"low":150,"high":320}}}},
 {"id":"croquis-coach","name":"Coach","safe":true,"models":["claude-haiku-5-5"],"efforts":["low"]}]}''';

const characterList = '''
{"access":"code","tier":"","bots":[{"id":"cafe-haru","name":"Haru","safe":true,"userName":"Guest",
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
      expect(
        ChatEvent.from(const ChatSSEEvent('done', '{"stop":"refusal","cost":318,"credits":{"daily":100,"dailyLeft":95,"bonus":0},"extra":1}')),
        const ChatDoneEvent(stop: 'refusal', cost: 318, credits: ChatCredits(weekly: 100, weeklyLeft: 95)),
        reason: 'The earlier daily shape still reads',
      );
      expect(
        ChatEvent.from(const ChatSSEEvent('done', '{"stop":"end_turn","cost":5,"credits":null}')),
        const ChatDoneEvent(stop: 'end_turn', cost: 5),
        reason: 'Credits may be null when the ledger write failed: the last known numbers stay',
      );
      expect(
        ChatEvent.from(const ChatSSEEvent('done', '{"stop":"max_tokens","cost":"x","credits":{"daily":"y"}}')),
        const ChatDoneEvent(stop: 'max_tokens', credits: ChatCredits(weekly: 0, weeklyLeft: 0)),
      );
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
{"access": "code", "unlocked": true, "tier": " 베타 테스터 ", "credits": {"weekly": 5000, "weeklyLeft": 4120, "bonus": 300, "resetsAt": "2026-12-06T15:00:00Z", "bonusExpiresAt": "2027-05-30T14:59:59.000Z"}, "notice": {"ko": "", "en": ""}, "later": [1, 2],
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
      expect(list.tier, '베타 테스터');
      expect(list.credits?.left, 4420);
      expect(list.credits?.resetsAt, DateTime.fromMillisecondsSinceEpoch(1796569200 * 1000, isUtc: true), reason: 'Monday 00:00 in Korea');
      expect(list.credits?.bonusExpiresAt, DateTime.fromMillisecondsSinceEpoch(1811689199 * 1000, isUtc: true), reason: 'Fractions allowed');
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
      expect(closed.tier, '', reason: 'No tier: 일반');
      expect(closed.credits, isNull, reason: 'Missing credits stay unknown');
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
        ('credits', 429, ChatError.credits),
        ('daily', 429, ChatError.credits),
        ('expired', 403, ChatError.expired),
        ('used', 403, ChatError.used),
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
      expect(ChatError.credits.retryable, isFalse);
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
      transport.respond = (request) {
        expect(request.headers['X-Tegnal-Client'], 'android/${ChatClient.build}', reason: 'Every request says its platform and build');
        return (
          200,
          '{"token":"t","unlocked":true,"tier":"베타 테스터","kind":"tier","granted":0,"credits":{"weekly":5000,"weeklyLeft":5000,"bonus":0,"resetsAt":null,"bonusExpiresAt":null}}',
        );
      };
      expect(
        await client.redeem(device: 'd', code: 'right'),
        const ChatRegistration(
          token: 't',
          unlocked: true,
          tier: '베타 테스터',
          kind: ChatCodeKind.tier,
          granted: 0,
          credits: ChatCredits(weekly: 5000, weeklyLeft: 5000),
        ),
      );
      transport.respond = (_) => (
        200,
        '{"token":"t","unlocked":false,"tier":"","kind":"coupon","granted":10000,"credits":{"weekly":100,"weeklyLeft":90,"bonus":10000,"bonusExpiresAt":"2027-05-30T14:59:59Z"},"expiresAt":"2027-05-30T14:59:59Z"}',
      );
      final coupon = await client.redeem(device: 'd', code: 'gift');
      expect(coupon.kind, ChatCodeKind.coupon);
      expect(coupon.granted, 10000);
      expect(coupon.credits?.left, 10090);
      expect(coupon.expiresAt, DateTime.fromMillisecondsSinceEpoch(1811689199 * 1000, isUtc: true));
      // An event code (2026-12-06 (e)): translation pages, with or without credits, and the line that says so.
      transport.respond = (_) => (200, '{"token":"t","unlocked":false,"tier":"","kind":"coupon","granted":0,"pages":50}');
      final event = await client.redeem(device: 'd', code: 'event');
      expect(event.pages, 50);
      String plain(String text) => text.replaceAll('\u2060', '');
      expect(plain(ChatCodeField.result(event)), '번역 50쪽을 받았어요');
      expect(
        plain(ChatCodeField.result(const ChatRegistration(token: 't', unlocked: false, kind: ChatCodeKind.coupon, granted: 300, pages: 20))),
        '300 크레딧과 번역 20쪽을 받았어요',
      );
      expect(coupon.pages, isNull, reason: 'A code without pages says nothing of them');
      expect(plain(ChatCodeField.result(coupon)), startsWith('10,000'));
      transport.respond = (_) => (403, '{"error":"used"}');
      await expectChatError(ChatError.used, () => client.redeem(device: 'd', code: 'gift'));
      transport.respond = (_) => (200, '{"token":"t"}');
      final older = await client.redeem(device: 'd');
      expect(older.unlocked, isFalse, reason: 'An answer without unlocked reads as not opened');
      expect(older.kind, isNull);
      expect(older.tier, '');
      expect(older.credits, isNull);
      transport.respond = (request) {
        expect(request.headers['Authorization'], 'Bearer t');
        expect(request.headers['X-Tegnal-Client'], startsWith('android/'));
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
      transport.sse = (request) {
        expect(request.headers['X-Tegnal-Client'], startsWith('android/'));
        return (429, ['{"error":"credits"}']);
      };
      await expectChatError(ChatError.credits, drain);
      transport.sse = (_) => (403, ['{"error":"code"}']);
      await expectChatError(ChatError.needsCode, drain, 'A tester bot on a device without the code');
      transport.sse = (_) => (200, ['event: text\ndata: {"delta":"a"}\n\n', 'event: error\ndata: {"error":"upstream"}\n\n']);
      await expectChatError(ChatError.upstream, drain);
      transport.sse = (_) => (200, ['event: text\ndata: {"delta":"cut"}\n\n']);
      await expectChatError(ChatError.upstream, drain, 'A body that ends without done was cut off');
      transport.sse = (_) => (200, ['event: text\ndata: {"de', 'lta":"a"}\n\nevent: ping\ndata: {}\n\nevent: done\ndata: {"stop":"end_turn","cost":4}\n\n']);
      expect(await client.chat(token: 't', request: request).toList(), const [ChatTextEvent('a'), ChatDoneEvent(stop: 'end_turn', cost: 4)]);
    });
  });

  // MARK: Store

  group('Store', () {
    test('the device registers itself and a code opens tester bots', () async {
      final (store, transport, credentials, _) = makeStore(token: null);
      expect(store.registered, isFalse);
      final codes = <String?>[];
      var unlocked = false;
      (int, String) respond(ChatHttpRequest request) {
        if (request.url.path == '/v1/bots') {
          expect(request.headers['Authorization'], 'Bearer tok');
          final tester = unlocked ? ',{"id":"sketch-buddy","safe":false,"name":"Buddy"}' : '';
          return (200, '{"access":"code","unlocked":$unlocked,"bots":[{"id":"croquis-coach","safe":true,"name":"Coach"}$tester]}');
        }
        final body = _body(request);
        expect(body['device'], credentials.device);
        final code = body['code'] as String?;
        codes.add(code);
        if (code != null) {
          if (code != 'tegnal') return (403, '{"error":"code"}');
          unlocked = true;
        }
        return (200, '{"token":"tok","unlocked":$unlocked,"tier":"${unlocked ? 'Beta' : ''}","kind":${code == null ? 'null' : '"tier"'}}');
      }

      transport.respond = respond;
      await store.refreshBots();
      expect(store.registered, isTrue, reason: 'Opening the list registers the device without a code');
      expect(codes, [null]);
      expect(credentials.token, 'tok');
      expect(store.unlocked, isFalse);
      expect(store.list?.bots.map((bot) => bot.id), ['croquis-coach']);

      expect(await store.redeem('wrong'), isFalse);
      expect(store.redeemError, ChatError.badCode);
      expect(store.unlocked, isFalse);
      expect(await store.redeem(' tegnal '), isTrue);
      expect(store.unlocked, isTrue);
      expect(store.redeemError, isNull);
      expect(store.redeemed?.kind, ChatCodeKind.tier);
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
      final thread = store.newThread('sketch-buddy');
      store.send('hi', thread: thread);
      await store.idle();
      expect(store.failure(thread), ChatError.needsCode);
      expect(ChatError.needsCode.retryable, isFalse, reason: 'Asking again does not help: the code does');
      expect(store.unlocked, isFalse);
    });

    test('the list and credits are saved and shown offline', () async {
      final (store, transport, credentials, disk) = makeStore();
      transport.respond = (_) => (
        200,
        '{"access":"code","tier":"","credits":{"weekly":100,"weeklyLeft":12,"bonus":0},"notice":"","bots":[{"id":"croquis-coach","name":"Coach","capabilities":[]}]}',
      );
      await store.refreshBots();
      expect(store.list?.bots.map((bot) => bot.id), ['croquis-coach']);
      expect(store.credits?.left, 12);
      expect(store.offline, isFalse);
      final later = ChatStore(client: store.client, credentials: credentials, disk: disk);
      expect(later.list?.bots.map((bot) => bot.id), ['croquis-coach'], reason: 'The saved list shows before the server answers');
      expect(later.credits?.weeklyLeft, 12, reason: 'So do the credits');
      transport.respond = (_) => throw TimeoutException('slow');
      await later.refreshBots();
      expect(later.offline, isTrue);
      expect(later.listError, ChatError.offline);
      expect(later.list?.bots.length, 1);
    });

    test('a conversation streams, is kept on the device, and can be deleted', () async {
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
            'event: done\ndata: {"stop":"end_turn","cost":31,"credits":{"weekly":100,"weeklyLeft":41,"bonus":5}}\n\n',
          ],
        );
      };
      final thread = store.newThread('croquis-coach');
      store.send('  명암이 좀 부족해 ', thread: thread);
      await store.idle();
      var messages = store.messages(thread);
      expect(messages.map((message) => message.role), [ChatRole.user, ChatRole.assistant]);
      expect(messages[0].text, '명암이 좀 부족해');
      expect(messages[1].text, '그럼 해 볼까요?');
      expect(messages[1].tools.map((tool) => tool.name), ['exercise', 'choices', 'hologram'], reason: 'An unknown tool stays in the history');
      expect(messages[1].cost, 31, reason: 'The answer keeps what it cost');
      expect(store.credits, const ChatCredits(weekly: 100, weeklyLeft: 41, bonus: 5));
      expect(store.credits?.left, 46);
      expect((bodies[0]['messages'] as List).length, 1);
      expect(bodies[0].containsKey('model'), isFalse, reason: "No pick made: the server's default");

      // Finishing the exercise sends nothing yet: the person picks an answer, and it goes with every tool's result in order.
      final answer = messages[1];
      store.finishExercise(const ChatExerciseOutcome(completed: true, seconds: 252, goal: 300), tool: answer.tools[0].id, message: answer.id, thread: thread);
      await store.idle();
      expect(store.messages(thread).length, 2, reason: 'Done waits for an answer');
      final finish = store.finishReplies(thread)!;
      expect(finish.completed, isTrue);
      expect(finish.replies, ChatExerciseText.replies(completed: true), reason: "A card without its own answers gets the app's");
      expect(finish.replies, hasLength(3));
      store.answerFinish(finish.replies[1], thread: thread);
      await store.idle();
      expect(store.finishReplies(thread), isNull);
      messages = store.messages(thread);
      expect(messages.map((message) => message.role), [ChatRole.user, ChatRole.assistant, ChatRole.user, ChatRole.assistant]);
      expect(messages[2].text, finish.replies[1].replaceAll('\u2060', ''), reason: 'Sent without layout joiners');
      expect(messages[2].results, ['completed', 'shown', 'shown']);
      expect(messages[1].tools[0].result, 'completed');
      expect(messages[1].tools[0].outcome?.seconds, 252, reason: 'How it went stays on the marker');
      expect(((bodies.last['messages'] as List).last as Map)['results'], ['completed', 'shown', 'shown']);

      // A choice is that tool's result and the next message.
      final second = messages[3];
      final choices = second.tools.firstWhere((tool) => tool.name == 'choices');
      store.choose('다른 거', tool: choices.id, message: second.id, thread: thread);
      await store.idle();
      messages = store.messages(thread);
      expect(messages[4].text, '다른 거');
      expect(messages[4].results, ['shown', '다른 거', 'shown']);

      // Kept on the device: another store over the same folder sees it, in the list too.
      final reopened = ChatStore(client: store.client, credentials: credentials, disk: disk);
      expect(reopened.messages(thread), messages);
      expect(reopened.recentThreads.map((thread) => thread.id), [thread]);
      expect(reopened.recentThreads.first.preview, '그럼 해 볼까요?');
      expect(reopened.recentThreads.first.previewMine, isFalse);
      reopened.deleteThread(thread);
      expect(reopened.messages(thread), isEmpty);
      final again = ChatStore(client: store.client, credentials: credentials, disk: disk);
      expect(again.messages(thread), isEmpty, reason: 'Deleted on disk too');
      expect(again.threads, isEmpty);
    });

    test('a failed answer keeps the question for retry and a refusal is marked', () async {
      final (store, transport, _, _) = makeStore();
      transport.sse = (_) => (502, ['{"error":"upstream"}']);
      final thread = store.newThread('croquis-coach');
      store.send('hi', thread: thread);
      await store.idle();
      expect(store.failure(thread), ChatError.upstream);
      expect(store.messages(thread).map((message) => message.role), [ChatRole.user], reason: 'No half answer is kept');
      transport.sse = (_) => (
        200,
        [
          'event: text\ndata: {"delta":"Sorry."}\n\nevent: tool\ndata: {"name":"choices","input":{"options":["a","b"]}}\n\nevent: done\ndata: {"stop":"refusal","cost":2}\n\n',
        ],
      );
      store.retry(thread);
      await store.idle();
      expect(store.failure(thread), isNull);
      expect(store.messages(thread).last.refused, isTrue);
      transport.sse = (_) => (429, ['{"error":"credits"}']);
      store.send('again', thread: thread);
      await store.idle();
      expect(store.failure(thread), ChatError.credits);
    });

    test('a 401 while chatting forgets the token; Try Again registers silently and asks again', () async {
      final (store, transport, credentials, _) = makeStore();
      transport.sse = (_) => (401, ['{"error":"token"}']);
      final thread = store.newThread('croquis-coach');
      store.send('hi', thread: thread);
      await store.idle();
      expect(store.failure(thread), ChatError.token);
      expect(store.registered, isFalse);
      expect(credentials.token, isNull);
      transport.respond = (_) => (200, '{"token":"fresh","unlocked":false}');
      String? used;
      transport.sse = (request) {
        used = request.headers['Authorization'];
        return (200, ['event: text\ndata: {"delta":"ok"}\n\nevent: done\ndata: {}\n\n']);
      };
      store.retry(thread);
      await store.idle();
      await store.idle();
      expect(used, 'Bearer fresh');
      expect(store.messages(thread).last.text, 'ok');
    });

    test('stop keeps what arrived, without its tools', () async {
      final (store, _, _, _) = makeStore();
      final controller = StreamController<List<int>>();
      final client = ChatClient(base: Uri.parse('https://chat.test'), transport: _ControlledTransport(controller.stream));
      final stopping = ChatStore(
        client: client,
        credentials: MemoryChatCredentials(token: 't'),
        disk: store.disk,
        locale: () => 'ko',
      );
      final thread = stopping.newThread('croquis-coach');
      stopping.send('hi', thread: thread);
      controller.add(utf8.encode('event: text\ndata: {"delta":"half "}\n\nevent: tool\ndata: {"name":"choices","input":{"options":["a","b"]}}\n\n'));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(stopping.streaming?.text, 'half ');
      stopping.cancel();
      expect(stopping.sendingThread, isNull);
      expect(stopping.messages(thread).last.text, 'half ');
      expect(stopping.messages(thread).last.tools, isEmpty);
      await controller.close();
    });

    test('an exercise left without finishing is sent as shown', () async {
      final (store, transport, _, _) = makeStore();
      transport.sse = (_) => (200, ['event: tool\ndata: {"name":"exercise","input":$exerciseJSON}\n\nevent: done\ndata: {}\n\n']);
      final thread = store.newThread('croquis-coach');
      store.send('hands', thread: thread);
      await store.idle();
      store.send('I looked but did not draw', thread: thread);
      await store.idle();
      expect(store.messages(thread)[2].results, ['shown']);
    });

    test('the panel shows the running exercise, else one raised, else the latest open one', () async {
      final (store, transport, _, _) = makeStore();
      transport.sse = (_) =>
          (200, ['event: text\ndata: {"delta":"a"}\n\nevent: tool\ndata: {"name":"exercise","input":$exerciseJSON}\n\nevent: done\ndata: {}\n\n']);
      final thread = store.newThread('croquis-coach');
      store.send('one', thread: thread);
      await store.idle();
      final first = store.messages(thread)[1];
      expect(store.panelExercise(thread)?.tool.id, first.tools[0].id);
      store.dismissExercise(first.tools[0].id, thread: thread);
      expect(store.panelExercise(thread), isNull, reason: 'Closed before it was started');
      final raise = store.panelRaise;
      store.showExercise(first.tools[0].id, thread: thread);
      expect(store.panelExercise(thread)?.tool.id, first.tools[0].id, reason: 'Raised again from its marker');
      expect(store.panelRaise, raise + 1);
      store.send('two', thread: thread);
      await store.idle();
      final second = store.messages(thread)[3];
      expect(store.panelExercise(thread)?.tool.id, first.tools[0].id, reason: 'The raised one stays until it is done');
      store.dismissExercise(first.tools[0].id, thread: thread);
      expect(store.panelExercise(thread)?.tool.id, second.tools[0].id);
      final run = ChatExerciseRun(exercise: ChatExercise.parse(first.tools[0].input)!, threadID: thread, messageID: first.id, toolID: first.tools[0].id);
      store.begin(run);
      expect(store.panelExercise(thread)?.tool.id, first.tools[0].id, reason: 'The running one comes first');
      store.stopRun();
      run.dispose();
    });
  });

  // MARK: Dock, conversations, novel mode, models, credits (§8, §9, §10)

  group('Conversations and credits', () {
    test('old one-per-bot files become each bot’s first conversation', () {
      final disk = ChatDisk(Directory('${temporary.path}/Migrate'));
      final coach = [
        ChatMessage(role: ChatRole.user, text: '손이 어려워요', date: DateTime.fromMillisecondsSinceEpoch(1000000)),
        ChatMessage(role: ChatRole.assistant, text: '상자 두 개로 잡아 봐요', stop: 'end_turn', date: DateTime.fromMillisecondsSinceEpoch(2000000), cost: 4),
      ];
      final cafe = [
        ChatMessage(role: ChatRole.assistant, text: '어서 와', date: DateTime.fromMillisecondsSinceEpoch(3000000), start: 'rain'),
        ChatMessage(role: ChatRole.user, text: '라테', date: DateTime.fromMillisecondsSinceEpoch(4000000)),
      ];
      disk.saveLegacy(coach, 'croquis-coach');
      disk.saveLegacy(cafe, 'cafe-haru');
      File('${disk.legacyFolder.path}/broken-bot.json').writeAsStringSync('not json');
      final client = ChatClient(transport: _StubTransport());
      final store = ChatStore(client: client, credentials: MemoryChatCredentials(), disk: disk);
      expect(store.threads.map((thread) => thread.bot).toSet(), {'croquis-coach', 'cafe-haru'});
      expect(store.recentThreads.map((thread) => thread.bot), ['cafe-haru', 'croquis-coach'], reason: 'Ordered by their last message');
      final coachThread = store.threadsOf('croquis-coach').single;
      expect(coachThread.id, ChatDisk.legacyID('croquis-coach'));
      expect(store.messages(coachThread.id).map((message) => message.text), coach.map((message) => message.text));
      expect(store.messages(coachThread.id).last.cost, 4);
      expect(coachThread.count, 2);
      expect(coachThread.preview, '상자 두 개로 잡아 봐요');
      expect(coachThread.previewMine, isFalse);
      expect(coachThread.created, DateTime.fromMillisecondsSinceEpoch(1000000));
      expect(store.messages(ChatDisk.legacyID('cafe-haru')).first.start, 'rain', reason: "The start's opening stays first");
      expect(disk.legacyConversation('croquis-coach'), isEmpty, reason: 'The old files are gone once moved');
      expect(File('${disk.legacyFolder.path}/broken-bot.json').existsSync(), isTrue, reason: 'An unreadable file is left alone');
      expect(store.threadToOpen('croquis-coach'), coachThread.id, reason: 'The card opens it');
      expect(File('${disk.directory.path}/threads/${coachThread.id.toLowerCase()}.json').existsSync(), isTrue, reason: 'Its file name is the lower-case id');

      // A migration cut short (the old file still there after the move): no second copy.
      disk.saveLegacy(coach, 'croquis-coach');
      final again = ChatStore(client: client, credentials: MemoryChatCredentials(), disk: disk);
      expect(again.threadsOf('croquis-coach').length, 1);
      expect(disk.legacyConversation('croquis-coach'), isEmpty);
      // Interrupted before the index was written: the messages file is there, the index is not. It is written once.
      final other = ChatDisk(Directory('${temporary.path}/Interrupted'));
      other.saveLegacy(coach, 'croquis-coach');
      other.saveMessages(coach, ChatDisk.legacyID('croquis-coach'));
      final third = ChatStore(client: client, credentials: MemoryChatCredentials(), disk: other);
      expect(third.threadsOf('croquis-coach').length, 1);
      expect(third.messages(ChatDisk.legacyID('croquis-coach')).length, 2);
      expect(other.legacyFolder.existsSync(), isFalse, reason: 'The empty old folder is removed');
    });

    test('the legacy id is the one iOS makes', () {
      final id = ChatDisk.legacyID('croquis-coach');
      expect(RegExp(r'^[0-9A-F]{8}-[0-9A-F]{4}-5[0-9A-F]{3}-[89AB][0-9A-F]{3}-[0-9A-F]{12}$').hasMatch(id), isTrue, reason: 'Version 5, RFC variant');
      expect(ChatDisk.legacyID('croquis-coach'), id, reason: 'The same every time');
      expect(ChatDisk.legacyID('cafe-haru'), isNot(id));
    });

    test('the chat list is newest first and deletions stick', () async {
      final (store, transport, credentials, disk) = makeStore();
      transport.sse = (_) => (200, ['event: text\ndata: {"delta":"ok"}\n\nevent: done\ndata: {"stop":"end_turn","cost":3}\n\n']);
      final a = store.newThread('croquis-coach');
      expect(store.newThread('croquis-coach'), a, reason: 'An empty conversation waiting is reused');
      expect(store.recentThreads, isEmpty, reason: 'Empty conversations are not listed');
      store.send('first', thread: a);
      await store.idle();
      await Future<void>.delayed(const Duration(milliseconds: 2));
      final b = store.newThread('cafe-haru');
      store.send('second', thread: b);
      await store.idle();
      await Future<void>.delayed(const Duration(milliseconds: 2));
      final c = store.newThread('croquis-coach');
      expect(c, isNot(a));
      store.send('third', thread: c);
      await store.idle();
      expect(store.recentThreads.map((thread) => thread.id), [c, b, a]);
      expect(store.threadsOf('croquis-coach').map((thread) => thread.id), [c, a]);
      expect(store.threadToOpen('croquis-coach'), c);
      await Future<void>.delayed(const Duration(milliseconds: 2));
      store.send('more', thread: a);
      await store.idle();
      expect(store.recentThreads.first.id, a, reason: 'Talking again brings it to the top');
      store.deleteThread(b);
      expect(store.recentThreads.map((thread) => thread.id), [a, c]);
      store.newThread('star-academy');
      final reopened = ChatStore(client: store.client, credentials: credentials, disk: disk);
      expect(reopened.recentThreads.map((thread) => thread.id), [a, c]);
      expect(reopened.threads.length, 2, reason: 'An empty conversation left behind is not kept');
      expect(reopened.messages(b), isEmpty);
      expect(reopened.threadToOpen('cafe-haru'), isNot(b), reason: 'A deleted conversation is never reopened');
    });

    test('costs are read from the table and missing pairs are unknown', () {
      final list = ChatBotList.parse(jsonDecode(pickerList))!;
      final moon = list.bots[0];
      final options = moon.options!;
      expect(moon.view, ChatView.novel);
      expect(moon.continueText, '이어서');
      expect(options.cost(model: 'claude-haiku-5-5', effort: 'low'), 40);
      expect(
        options.cost(model: 'claude-haiku-5-5', effort: 'high'),
        isNull,
        reason: 'A value that is not a number is unknown',
      );
      expect(
        options.cost(model: 'claude-sonnet-5-5', effort: 'medium'),
        220,
        reason: "Missing from the table: the default pair's own value",
      );
      expect(
        options.cost(model: 'claude-opus-5-5', effort: 'low'),
        isNull,
        reason: 'A pair nobody priced stays unknown, never worked out from the lists',
      );
      expect(moon.offersChoice, isTrue);
      expect(moon.defaultModel, 'claude-sonnet-5-5');
      expect(moon.defaultEffort, 'medium');
      final coach = list.bots[1];
      expect(coach.offersChoice, isFalse, reason: 'One model and one effort: nothing to choose');
      expect(coach.options, isNull);
      expect(coach.view, ChatView.chat, reason: 'Chat unless the bot says novel');
      final odd = ChatBot.parse(jsonDecode('{"id":"odd-bot","name":"Odd","view":"comic","continueText":"  ","models":"x"}'))!;
      expect(odd.view, ChatView.chat);
      expect(odd.continueText, isNull);
      expect(odd.models, isEmpty);
      // Saved and read back for the offline list.
      final again = ChatBotList.parse(jsonDecode(jsonEncode(list.toJson())))!;
      expect(again.bots[0].options?.cost(model: 'claude-haiku-5-5', effort: 'low'), 40);
      expect(again.bots[0].view, ChatView.novel);
    });

    test('the chosen model and effort travel and price the message', () async {
      final (store, transport, _, disk) = makeStore();
      transport.respond = (_) => (200, pickerList);
      await store.refreshBots();
      final bot = store.bot('moon-inn')!;
      expect(store.choiceOf(bot).model, 'claude-sonnet-5-5');
      expect(store.costOf(bot), 220);
      expect(store.cheaperChoiceOf(bot)?.cost, 40, reason: 'The cheapest pick the 90 credits left cover');
      store.setChoice(model: 'claude-haiku-5-5', botID: 'moon-inn');
      store.setChoice(effort: 'low', botID: 'moon-inn');
      expect(store.costOf(bot), 40);
      expect(store.cheaperChoiceOf(bot), isNull, reason: 'Nothing cheaper than the cheapest');
      var body = <String, Object?>{};
      transport.sse = (request) {
        expect(request.headers['X-Tegnal-Client'], startsWith('android/'));
        body = _body(request);
        return (
          200,
          ['event: text\ndata: {"delta":"…"}\n\nevent: done\ndata: {"stop":"end_turn","cost":41,"credits":{"weekly":100,"weeklyLeft":49,"bonus":0}}\n\n'],
        );
      };
      final thread = store.newThread('moon-inn');
      store.send('hello', thread: thread);
      await store.idle();
      expect(body['model'], 'claude-haiku-5-5');
      expect(body['effort'], 'low');
      expect(store.credits?.left, 49);
      expect(disk.state().models?['moon-inn'], 'claude-haiku-5-5', reason: 'Remembered per bot');
      // A pick the bot no longer offers falls back to its default and is not sent.
      store.setChoice(model: 'claude-opus-5-5', botID: 'moon-inn');
      expect(store.choiceOf(bot).model, 'claude-sonnet-5-5');
      store.send('again', thread: thread);
      await store.idle();
      expect(body.containsKey('model'), isFalse);
      expect(body['effort'], 'low');
      // The request itself.
      final request = ChatWireRequest.make(
        bot: 'moon-inn',
        locale: 'ko',
        model: 'm',
        effort: 'high',
        history: [ChatMessage(role: ChatRole.user, text: 'hi')],
      )!;
      final object = jsonDecode(utf8.decode(request.encode())) as Map;
      expect(object['model'], 'm');
      expect(object['effort'], 'high');
      // View: the bot's default, then the user's own choice per bot.
      expect(store.viewOf(bot), ChatView.novel);
      store.setView(ChatView.chat, botID: 'moon-inn');
      expect(store.viewOf(bot), ChatView.chat);
      expect(disk.state().views?['moon-inn'], 'chat');
    });

    test('model names are friendly and unknown ids show as they are', () {
      expect(ChatModelName.name('claude-haiku-5-5'), 'Haiku 5.5');
      expect(ChatModelName.name('claude-sonnet-5-5'), 'Sonnet 5.5');
      expect(ChatModelName.name('claude-opus-5-5'), 'Opus 5.5');
      expect(ChatModelName.name('claude-opus-6'), 'Opus 6');
      expect(ChatModelName.name('gpt-9'), 'gpt-9');
      expect(ChatModelName.trait('gpt-9'), isNull);
      expect(ChatModelName.name('claude-mystery-5-5'), 'claude-mystery-5-5');
      // Korean wording carries word joiners for line breaking; read without them.
      String plain(String? text) => (text ?? '').replaceAll('\u2060', '');
      expect(plain(ChatModelName.trait('claude-sonnet-5-5')), '균형');
      expect(plain(ChatModelName.full('claude-haiku-5-5')), 'Haiku 5.5 · 빠름');
      expect(plain(ChatModelName.full('claude-opus-5-5')), 'Opus 5.5 · 정교');
      expect(ChatModelName.effort('turbo'), 'turbo');
      expect(plain(ChatModelName.effort('medium')), '보통');
    });

    test('tier and credits read with fields missing', () {
      final partial = ChatCredits.parse(jsonDecode('{"weekly": 600, "weeklyLeft": -4, "resetsAt": "soon", "bonusExpiresAt": null}'));
      expect(partial, const ChatCredits(weekly: 600, weeklyLeft: 0), reason: 'Negative counts read as 0, an unreadable time as unknown');
      expect(ChatCredits.parse(jsonDecode('{"daily": 100, "dailyLeft": 95, "bonus": 7}')), const ChatCredits(weekly: 100, weeklyLeft: 95, bonus: 7));
      expect(
        ChatCredits.parse(jsonDecode('{"weekly": 5000, "weeklyLeft": 1, "daily": 100, "dailyLeft": 99}'))?.weekly,
        5000,
        reason: 'Weekly wins when both are there',
      );
      final saved = ChatCredits(weekly: 5, weeklyLeft: 4, bonus: 3, resetsAt: DateTime.fromMillisecondsSinceEpoch(1796569200 * 1000, isUtc: true));
      expect(ChatCredits.parse(jsonDecode(jsonEncode(saved.toJson()))), saved, reason: 'Saved with the list and read back');
      final list = ChatBotList.parse(jsonDecode('{"access":"open","tier":null,"credits":"lots","bots":[]}'))!;
      expect(list.tier, '');
      expect(list.credits, isNull);
    });

    test('novel mode colours dialogue across quote styles', () {
      List<String> dialogue(String text) => [
        for (final segment in ChatNovel.segments(text))
          if (segment.dialogue) segment.text,
      ];
      expect(dialogue('그가 말했다. "안녕." 그리고 떠났다.'), ['"안녕."'], reason: 'Straight quotes, marks included');
      expect(dialogue('“어서 와요.” 그녀가 웃었다.'), ['“어서 와요.”']);
      expect(dialogue('「잠깐」 그리고 『책』'), ['「잠깐」', '『책』']);
      expect(dialogue('“그가 「안녕」이라고 했어.” 끝'), ['“그가 「안녕」이라고 했어.”'], reason: 'A quote inside a quote stays dialogue throughout');
      expect(dialogue('“He said "go" twice.” Then'), ['“He said "go" twice.”'], reason: 'Straight quotes nest in curly ones');
      expect(dialogue('문을 닫았다.” 끝'), isEmpty, reason: 'A closing mark with nothing open is narration');
      expect(dialogue('“열린 채로\n\n다음 문단'), ['“열린 채로\n'], reason: 'A blank line ends a quote left open');
      expect(dialogue('“한 줄\n둘째 줄” 끝'), ['“한 줄\n둘째 줄”'], reason: 'A single line break does not');
      // Streaming: every prefix colours exactly as the whole text does, so nothing shown ever changes colour.
      const full = '그녀가 속삭였다. “「비밀」이야. "정말"로.” 그리고 『끝』.\n\n“새 문단';
      final whole = ChatNovel.flags(full);
      final characters = full.characters.toList();
      for (var end = 0; end <= characters.length; end++) {
        expect(ChatNovel.flags(characters.take(end).join()), whole.take(end).toList(), reason: 'Prefix $end');
      }
      expect(ChatNovel.flags('“아직 닫히지').every((flag) => flag), isTrue, reason: 'An open quote is dialogue to the end while it streams');
      // Applied to Markdown as drawn: the marks are gone, the colours follow the drawn text.
      final parts = ChatInlineText.coloured(ChatInline.spans('**그가** "안녕" 했다'), novel: true);
      expect(parts.map((part) => part.$1.text).join(), '그가 "안녕" 했다');
      expect(parts.where((part) => part.$2 == true).map((part) => part.$1.text), ['"안녕"']);
      expect(parts.first.$1.bold, isTrue);
    });

    test('a cut answer offers to continue, closes its fence and survives reopening', () async {
      final (store, transport, credentials, disk) = makeStore();
      transport.respond = (_) => (200, pickerList);
      await store.refreshBots();
      final sent = <String>[];
      transport.sse = (request) {
        final body = _body(request);
        sent.add(((body['messages'] as List).last as Map)['text'] as String);
        final stop = sent.length == 1 ? 'max_tokens' : 'end_turn';
        return (200, ['event: text\ndata: {"delta":"```\\n[상태]\\nHP: 3"}\n\nevent: done\ndata: {"stop":"$stop","cost":300}\n\n']);
      };
      final thread = store.newThread('moon-inn');
      expect(store.continuation(thread), isNull);
      store.send('들어간다', thread: thread);
      await store.idle();
      expect(store.messages(thread).last.cut, isTrue);
      expect(store.continuation(thread), '이어서');
      final reopened = ChatStore(client: store.client, credentials: credentials, disk: disk);
      expect(reopened.continuation(thread), '이어서', reason: 'The cut state is kept with the answer');
      expect(ChatMarkdown.closingOpenFence('```\n[상태]\nHP: 3'), '```\n[상태]\nHP: 3\n```');
      expect(ChatMarkdown.closingOpenFence('a\n~~~~\nb\n~~~~\n'), 'a\n~~~~\nb\n~~~~\n', reason: 'A closed block is left alone');
      expect(ChatMarkdown.closingOpenFence('plain'), 'plain');
      // The continuation picks up inside the block the cut answer left open.
      expect(ChatMarkdown.blocks(ChatMarkdown.continuing('호감도 +1\n```\n\n"따뜻하네."', after: '글\n```\n[상태]')), const [
        ChatCode(language: '', text: '호감도 +1', closed: true),
        ChatParagraph('"따뜻하네."'),
      ]);
      expect(ChatMarkdown.continuing('next', after: 'no block'), 'next');
      expect(ChatMarkdown.continuing('next'), 'next');
      store.continueAnswer(thread);
      await store.idle();
      expect(sent, ['들어간다', '이어서']);
      expect(store.continuation(thread), isNull, reason: 'Only the latest answer offers it');
      // A bot without continueText: the note only.
      final coach = store.newThread('croquis-coach');
      store.send('x', thread: coach);
      await store.idle();
      transport.sse = (_) => (200, ['event: text\ndata: {"delta":"long"}\n\nevent: done\ndata: {"stop":"max_tokens"}\n\n']);
      store.send('y', thread: coach);
      await store.idle();
      expect(store.continuation(coach), '');
      store.continueAnswer(coach);
      expect(store.messages(coach).length, 4, reason: 'Nothing is sent without text to send');
    });

    test('regenerate replaces the last answer only when nothing is lost', () async {
      final (store, transport, _, _) = makeStore();
      final asked = <List<String>>[];
      var answers = 0;
      transport.sse = (request) {
        asked.add([for (final message in _body(request)['messages'] as List) (message as Map)['text'] as String]);
        answers += 1;
        return (
          200,
          ['event: text\ndata: {"delta":"answer $answers"}\n\nevent: tool\ndata: {"name":"exercise","input":$exerciseJSON}\n\nevent: done\ndata: {}\n\n'],
        );
      };
      final thread = store.newThread('croquis-coach');
      expect(store.canRegenerate(thread), isFalse, reason: 'No answer yet');
      store.send('shading', thread: thread);
      await store.idle();
      expect(store.canRegenerate(thread), isTrue);
      store.regenerate(thread);
      await store.idle();
      expect(store.messages(thread).map((message) => message.text), ['shading', 'answer 2'], reason: 'The old answer is gone, the question is the same');
      expect(asked.last, ['shading']);
      // A finished exercise on the answer: regenerating would lose it.
      final answer = store.messages(thread)[1];
      store.finishExercise(const ChatExerciseOutcome(completed: true, seconds: 10, goal: 300), tool: answer.tools[0].id, message: answer.id, thread: thread);
      store.answerFinish(store.finishReplies(thread)!.replies.first, thread: thread);
      await store.idle();
      expect(store.canRegenerate(thread), isFalse, reason: 'The last turn carried a finished exercise');
      store.regenerate(thread);
      expect(store.messages(thread).length, 4);
      // The user talks again: offered again.
      store.send('next', thread: thread);
      await store.idle();
      expect(store.canRegenerate(thread), isTrue);
      // A failed question has no answer to replace.
      transport.sse = (_) => (502, ['{"error":"upstream"}']);
      store.send('fails', thread: thread);
      await store.idle();
      expect(store.canRegenerate(thread), isFalse);
    });

    test('names: per bot, then 내 정보, then the bot’s own', () async {
      final (store, transport, _, disk) = makeStore();
      transport.respond = (_) => (200, characterList);
      await store.refreshBots();
      final bot = store.bot('cafe-haru')!;
      expect(store.userName(bot), 'Guest');
      store.setDefaultUserName(' Jun ');
      expect(store.userName(bot), 'Jun');
      store.setUserName('Mina', botID: 'cafe-haru');
      expect(store.userName(bot), 'Mina');
      store.setUserName('', botID: 'cafe-haru');
      expect(store.userName(bot), 'Jun');
      expect(disk.state().defaultUserName, 'Jun');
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
      expect(ChatExercise.parse(input(['a', 'b', 'c', 'd', 'e', 'f'])), isNull, reason: 'At most five tags');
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
      final thread = store.newThread('croquis-coach');
      store.send('shading', thread: thread);
      await store.idle();
      final answer = store.messages(thread)[1];
      final exercise = ChatExercise.parse(answer.tools[0].input)!;
      final run = ChatExerciseRun(exercise: exercise, threadID: thread, messageID: answer.id, toolID: answer.tools[0].id);
      store.begin(run);
      expect(run.paused, isFalse, reason: 'Start starts the clock');
      run.togglePause();
      expect(run.paused, isTrue);
      run.togglePause();
      expect(run.paused, isFalse);
      // The user talks to the coach mid-exercise: the tool is answered as shown.
      transport.sse = (_) => (200, ['event: text\ndata: {"delta":"Keep going"}\n\nevent: done\ndata: {}\n\n']);
      store.send('is this right?', thread: thread);
      await store.idle();
      expect(store.messages(thread)[2].results, ['shown']);
      expect(store.run, same(run), reason: 'The exercise keeps running while the user talks');
      // Done later: the coach hears it as a note in front of the answer picked, since the tool was already answered.
      store.finishRun(completed: true);
      await store.idle();
      expect(store.run, isNull);
      expect(store.messages(thread).length, 4, reason: 'Done waits for an answer');
      final finish = store.finishReplies(thread)!;
      store.answerFinish(finish.replies[0], thread: thread);
      await store.idle();
      final messages = store.messages(thread);
      expect(messages[4].note, isNull);
      expect(messages[4].text, endsWith('\n${finish.replies[0].replaceAll('\u2060', '')}'));
      expect(store.finishReplies(thread), isNull);
      expect(messages[4].text, isNot(contains('⁠')), reason: 'The note goes to the server without layout joiners');
      expect(messages[1].tools[0].result, 'completed');
      expect(messages[1].tools[0].outcome?.completed, isTrue);
      expect(run.controller.session.phase, ChallengePhase.idle, reason: 'Ended through the engine, which closes a viewer opened from it');
      run.dispose();
    });

    test('a character who holds the censor plays her tagged task in Image Mode', () async {
      final previous = CensorState.shared;
      addTearDown(() => CensorState.shared = previous);
      final censor = CensorState.shared = CensorState(MemoryPreferences());
      final (store, transport, _, _) = makeStore();
      transport.respond = (_) => (
        200,
        '{"access":"code","tier":"","credits":{"weekly":100,"weeklyLeft":12,"bonus":0},"notice":"",'
            '"bots":[{"id":"dot","name":"Dot","capabilities":["exercise","censor_preset","censor_lock"],'
            '"images":[{"name":"stay","url":"https://example.com/stay.png"},{"name":"play","url":"https://example.com/play.png"}],'
            '"poses":[{"when":"speaking","image":"play"},{"when":"playing","image":"play"},{"when":"staying","image":"stay"}]}]}',
      );
      await store.refreshBots();
      final dot = store.bot('dot')!;
      expect(dot.poseImage({'staying'}).toString(), 'https://example.com/stay.png');
      expect(dot.poseImage({'staying', 'speaking'}).toString(), 'https://example.com/play.png', reason: 'Her own order decides');
      expect(dot.poseImage({'finished'}), isNull);
      expect(dot.poseFace({'staying'}), (url: Uri.parse('https://example.com/stay.png'), closeUp: false), reason: 'Without a close-up the pose is cropped');
      final faced = ChatBot.parse({
        'id': 'faced', 'name': 'F',
        'images': [{'name': 'pose', 'url': 'https://example.com/pose.png'}, {'name': 'face', 'url': 'https://example.com/face.png'}],
        'poses': [{'when': 'playing', 'image': 'pose', 'face': 'face'}, {'when': 'staying', 'image': 'pose', 'face': ''}],
      })!;
      expect(faced.poseFace({'playing'}), (url: Uri.parse('https://example.com/face.png'), closeUp: true));
      expect(faced.poses[1].face, isNull, reason: 'An empty face is none');
      final square = ChatPetFace.crop(const Size(832, 1216));
      expect(square.width, closeTo(square.height, 0.001));
      expect(square.center.dx, closeTo(416, 0.5));
      expect(square.bottom, lessThan(608), reason: 'The upper half, where her face is');
      var switched = 0;
      store.playInImageMode = () => switched++;
      transport.sse = (_) => (200, ['event: text\ndata: {"delta":"Look."}\n\nevent: tool\ndata: {"name":"exercise","input":$exerciseJSON}\n\nevent: done\ndata: {}\n\n']);
      final thread = store.newThread('dot');
      store.send('give me one', thread: thread);
      await store.idle();
      final run = store.run!;
      expect(run.resident, isTrue, reason: 'She starts the task herself');
      expect(run.searching, isFalse, reason: 'No reference search: the pictures are Image Mode\'s');
      expect(store.playThread, thread);
      expect(store.handoff?.query, 'solo monochrome chiaroscuro');
      expect(switched, 1);
      expect(censor.locked, isTrue);
      expect(store.panelExercise(thread), isNull, reason: 'No picture panel in the chat');
      final token = store.handoff!.token;
      store.showExercise(run.toolID, thread: thread);
      expect(store.handoff!.token, token + 1, reason: 'The marker goes back to the pictures');
      expect(switched, 2);
      store.present(thread);
      expect(store.presentation?.threadID, thread);
      store.putPetAway();
      expect(store.playThread, thread, reason: 'She stays while the timer runs');

      store.finishRun(completed: false);
      expect(store.run, isNull);
      expect(store.finishReplies(thread)?.completed, isFalse);
      expect(censor.locked, isTrue, reason: 'The hold outlasts the task');
      store.putPetAway();
      expect(store.playThread, isNull);
      expect(censor.locked, isFalse, reason: 'Putting her away gives the censor back');

      // A coach without a censor tool keeps the chat's own panel.
      transport.sse = (_) => (200, ['event: tool\ndata: {"name":"exercise","input":$exerciseJSON}\n\nevent: done\ndata: {}\n\n']);
      final coach = store.newThread('croquis-coach');
      store.send('one', thread: coach);
      await store.idle();
      expect(store.run, isNull);
      expect(store.panelExercise(coach), isNotNull);
      run.dispose();
    });

    test('an exercise carries its own answers for Done and Skip', () {
      final card = ChatExercise.parse({
        'title': '손 떼기',
        'instruction': '',
        'tags': ['feet'],
        'goal': {'kind': 'time', 'value': 30},
        'done_replies': [' 다 참았어. ', '다 참았어.', '거의 쌀 뻔했어.', '더 줘.'],
        'skip_replies': ['못 참겠어.', '싫어.'],
      })!;
      expect(card.replies(completed: true), ['다 참았어.', '거의 쌀 뻔했어.', '더 줘.'], reason: 'Trimmed, repeats dropped');
      expect(card.replies(completed: false), ChatExerciseText.replies(completed: false), reason: "Too few: the app's own");
      expect(ChatExerciseText.replies(completed: false), hasLength(3));
      expect(ChatExerciseText.replies(completed: true), isNot(ChatExerciseText.replies(completed: false)));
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

  // MARK: §11 video mode and free tags

  group('Video mode and free tags (§11)', () {
    Map<String, Object?> input(Map<String, Object?> extra, {List<String> tags = const []}) => {
      'title': 'T',
      'instruction': 'i',
      'tags': tags,
      'goal': {'kind': 'time', 'value': 60},
      ...extra,
    };

    test('tags are free but atomic, and a video exercise needs a query', () {
      expect(ChatExercise.parse(input({}, tags: ['some_artist', 'not_in_any_list'])), isNotNull, reason: 'Any atomic tag, in the list or not');
      expect(ChatExercise.parse(input({}, tags: ['long hair'])), isNull, reason: 'Still one word');
      expect(
        ChatImages.parse({
          'tags': ['artist_name'],
          'caption': '',
        }),
        isNotNull,
      );
      // §11.2 revised: references are what the exercise carries — tags and/or a query.
      final video = ChatExercise.parse(input({'query': ' figure drawing '}))!;
      expect(video.hasVideos, isTrue);
      expect(video.hasImages, isFalse);
      expect(video.videoQuery, 'figure drawing');
      final both = ChatExercise.parse(input({'query': 'figure drawing'}, tags: ['solo']))!;
      expect(both.hasVideos && both.hasImages, isTrue, reason: 'Both kinds of references');
      final neither = ChatExercise.parse(input({'query': ''}))!;
      expect(neither.hasVideos, isFalse);
      expect(neither.hasImages, isTrue, reason: 'Neither: the image feed, as before §11');
      expect(ChatExercise.parse(input({'query': '가' * 81})), isNull);
      expect(ChatExercise.parse(input({'query': '가' * 80})), isNotNull);
      // The first §11 builds stored `media`; those still read.
      final legacy = ChatExercise.parse(input({'media': 'video', 'query': 'figure drawing'}))!;
      expect(legacy.hasVideos && !legacy.hasImages, isTrue);
      expect(ChatExercise.parse(input({'media': 'video'})), isNull, reason: 'An old video exercise needs its query');
      expect(ChatExercise.parse(input({'media': 'video', 'query': '  '})), isNull);
      expect(ChatExercise.parse(input({'media': 'audio', 'query': 'q'})), isNull, reason: 'Only image or video');
      expect(ChatExercise.parse(input({'media': 'image', 'query': ''}))!.hasVideos, isFalse);
      expect(ChatExercise.parse(exerciseInput)!.hasVideos, isFalse, reason: 'No query: images only, as before');
      expect(ChatVideos.parse({'query': 'croquis', 'caption': 'c'}), const ChatVideos(query: 'croquis', caption: 'c'));
      expect(ChatVideos.parse({'query': '', 'caption': 'c'}), isNull);
      expect(ChatVideos.parse({'caption': 'c'}), isNull);
      expect(ChatCapability.known, contains('videos'), reason: 'A bot with videos does not ask for an update');
      expect(ChatCapability.known, contains('censor'), reason: 'A bot with the censor tool does not ask for an update either');
      expect(ChatCapability.known, contains('censor_preset'), reason: 'Nor one with the preset censor tool');
      expect(ChatCapability.known, isNot(contains('censorPreset')));
      expect(ChatCapability.named('censor_preset')?.changesCensor, isTrue);
      expect(ChatCapability.named('choices')?.changesCensor, isFalse);
    });

    test('the censor state line goes only to bots with a censor tool, and both tools change the censor once', () async {
      final history = [ChatMessage(role: ChatRole.user, text: 'hi')];
      expect(ChatWireRequest.make(bot: 'b', locale: 'ko', history: history)!.toJson().containsKey('censorState'), isFalse);
      expect(ChatWireRequest.make(bot: 'b', locale: 'ko', censorState: 'x' * 400, history: history)!.toJson()['censorState'], 'x' * 300);

      final (store, transport, _, _) = makeStore();
      transport.respond = (_) => (
        200,
        '{"access":"code","tier":"","credits":{"weekly":100,"weeklyLeft":12,"bonus":0},"notice":"",'
            '"bots":[{"id":"guard","name":"Guard","capabilities":["censor_preset"]},{"id":"croquis-coach","name":"Coach","capabilities":["exercise"]}]}',
      );
      await store.refreshBots();
      final sent = <Object?>[];
      transport.sse = (request) {
        sent.add(_body(request)['censorState']);
        return (
          200,
          [
            'event: tool\ndata: {"name":"censor_preset","input":{"preset":"strong","effect":"same","strength":"same","words":"same"}}\n\n',
            'event: tool\ndata: {"name":"censor","input":{"censor":"on"}}\n\n',
            'event: done\ndata: {}\n\n',
          ],
        );
      };
      final calls = <String>[];
      store.censor = (tool, input) {
        calls.add(tool);
        return tool == 'censor_preset' ? (result: 'Image censor on, preset strong.', record: ChatCensorRecord(before: null, needsModels: false)) : null;
      };
      store.censorState = () => 'Image censor off, preset standard.';
      final guard = store.newThread('guard');
      store.send('cover more', thread: guard);
      await store.idle();
      final coach = store.newThread('croquis-coach');
      store.send('hi', thread: coach);
      await store.idle();
      expect(sent, ['Image censor off, preset standard.', null], reason: 'Only the bot with a censor tool is told');
      expect(calls, ['censor_preset', 'censor', 'censor_preset', 'censor'], reason: 'Each answer\'s censor tools run once, by name');
      final tools = store.messages(guard).last.tools;
      expect(tools[0].result, 'Image censor on, preset strong.');
      expect(tools[0].censor, isNotNull);
      expect(tools[1].result, startsWith('Not changed'));
    });

    test('videos are offered only while video mode is usable, read at each send', () async {
      expect(ChatSupports.current(safeMode: false, videoSites: 1), ['videos', 'censor', 'replies']);
      expect(ChatSupports.current(safeMode: true, videoSites: 2), ['censor', 'replies'], reason: 'Safe Mode (or censor) hides video mode');
      expect(ChatSupports.current(safeMode: false, videoSites: 0), ['censor', 'replies'], reason: 'No video website connected');
      final history = [ChatMessage(role: ChatRole.user, text: 'hi')];
      expect(ChatWireRequest.make(bot: 'croquis-coach', locale: 'ko', supports: ['videos'], history: history)!.toJson()['supports'], ['videos']);
      expect(ChatWireRequest.make(bot: 'croquis-coach', locale: 'ko', history: history)!.toJson().containsKey('supports'), isFalse);

      final (store, transport, _, _) = makeStore();
      final sent = <Object?>[];
      transport.sse = (request) {
        sent.add(_body(request)['supports']);
        return (200, ['event: done\ndata: {}\n\n']);
      };
      var usable = true;
      store.supports = () => ChatSupports.current(safeMode: !usable, videoSites: 1);
      final thread = store.newThread('croquis-coach');
      store.send('a', thread: thread);
      await store.idle();
      usable = false;
      store.send('b', thread: thread);
      await store.idle();
      expect(sent, [
        ['videos', 'censor', 'replies'],
        ['censor', 'replies'],
      ]);
    });

    test('a video exercise finds video mode\'s videos, or says it cannot', () async {
      final (store, _, _, _) = makeStore();
      final booru = BooruStore.inMemory();
      final exercise = ChatExercise.parse(input({'media': 'video', 'query': 'figure drawing'}))!;
      final run = ChatExerciseRun(exercise: exercise, threadID: 't', messageID: 'm', toolID: 'x');
      run.prepare(chat: store, booru: booru, source: BooruClient(), videos: ChatFixtureVideos.shared);
      for (var i = 0; i < 100 && run.searchingVideos; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(run.searchingVideos, isFalse);
      expect(run.videos.length, ChatVideoSearch.limit, reason: "The first page of video mode's search, at most twelve");
      expect(run.videoFailure, isNull);
      expect(run.place, isNull, reason: 'No image search for a video exercise');

      final empty = ChatExerciseRun(exercise: ChatExercise.parse(input({'media': 'video', 'query': 'empty'}))!, threadID: 't', messageID: 'm', toolID: 'y');
      empty.prepare(chat: store, booru: booru, source: BooruClient(), videos: ChatFixtureVideos.shared);
      for (var i = 0; i < 100 && empty.searchingVideos; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(empty.videos, isEmpty);

      // Both kinds: the image search and the video search each run.
      final both = ChatExerciseRun(
        exercise: ChatExercise.parse(input({'query': 'figure drawing'}, tags: ['solo']))!,
        threadID: 't',
        messageID: 'm',
        toolID: 'w',
      );
      both.prepare(chat: store, booru: booru, source: BooruClient(), videos: ChatFixtureVideos.shared);
      expect(both.place, isNotNull, reason: 'Tags: the image search runs too');
      for (var i = 0; i < 100 && both.searchingVideos; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(both.videos.length, ChatVideoSearch.limit);
      both.dispose();

      final off = ChatExerciseRun(exercise: exercise, threadID: 't', messageID: 'm', toolID: 'z');
      off.prepare(chat: store, booru: booru, source: BooruClient());
      expect(off.videoUnavailable, isTrue, reason: 'Video mode cannot be used now: a quiet state, never a search');
      expect(off.searchingVideos, isFalse);
      for (final value in [run, empty, off]) {
        value.dispose();
      }
    });
  });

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
      final thread = store.threadToOpen('cafe-haru');
      expect(store.startOf(bot, thread: thread)?.id, 'rain', reason: 'The first start until one is chosen');
      store.setStart('night', botID: 'cafe-haru');
      expect(store.startOf(bot, thread: thread)?.id, 'night');
      expect(store.userName(bot), 'Guest', reason: "The bot's default name");
      store.setUserName(' Mina ', botID: 'cafe-haru');
      expect(store.userName(bot), 'Mina');
      expect(store.display('Hi {{user}}', bot), 'Hi Mina');
      var body = <String, Object?>{};
      transport.sse = (request) {
        body = _body(request);
        return (200, ['event: text\ndata: {"delta":"*smiles*"}\n\nevent: done\ndata: {}\n\n']);
      };
      store.send('hello', thread: thread);
      await store.idle();
      final messages = store.messages(thread);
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
      expect(store.startOf(bot, thread: thread)?.id, 'night');
      final next = store.newThread('cafe-haru', start: 'rain');
      expect(next, isNot(thread));
      expect(store.startOf(bot, thread: next)?.id, 'rain');
      expect(store.threadToOpen('cafe-haru'), thread, reason: 'A card opens the latest conversation with something in it');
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

  group('Compaction (§12)', () {
    ChatMessage m(ChatRole role, String text) => ChatMessage(role: role, text: text);
    List<String> texts(Object? messages) => [for (final message in messages as List) (message as Map)['text'] as String];

    test('the done event carries the compaction hint', () {
      expect(
        ChatEvent.from(const ChatSSEEvent('done', '{"stop":"end_turn","cost":3,"compact":{"keep":12}}')),
        const ChatDoneEvent(stop: 'end_turn', cost: 3, compact: 12),
      );
      expect(ChatEvent.from(const ChatSSEEvent('done', '{"stop":"end_turn","compact":{"keep":"x"}}')), const ChatDoneEvent(stop: 'end_turn'));
      expect(ChatEvent.from(const ChatSSEEvent('done', '{"compact":{"keep":0}}')), const ChatDoneEvent());
    });

    test('the plan keeps the newest half, starting on the user\'s text', () {
      final messages = [
        m(ChatRole.assistant, 'opening'),
        m(ChatRole.user, 'u1'),
        m(ChatRole.assistant, 'a1'),
        m(ChatRole.user, 'u2'),
        m(ChatRole.assistant, 'a2'),
        m(ChatRole.user, 'u3'),
        m(ChatRole.assistant, 'a3'),
      ];
      final plan = ChatStore.compactionPlan(messages, keep: 3);
      expect(plan?.folded.map((x) => x.text), ['opening', 'u1', 'a1'], reason: 'Keeping 3 would start on a2: the cut moves back to u2');
      expect(plan?.through, messages[2].id);
      expect(ChatStore.compactionPlan(messages, after: messages[2].id, keep: 2)?.folded.map((x) => x.text), ['u2', 'a2']);
      expect(ChatStore.compactionPlan(messages, after: messages[4].id, keep: 2), isNull);
      expect(ChatStore.compactionPlan(messages, keep: 7), isNull);
      final quiet = [
        m(ChatRole.user, 'u1'),
        m(ChatRole.assistant, 'a1'),
        ChatMessage(role: ChatRole.user, text: '', results: ['completed']),
        m(ChatRole.assistant, 'a2'),
        m(ChatRole.user, 'u3'),
      ];
      expect(ChatStore.compactionPlan(quiet, keep: 3)?.folded.map((x) => x.text), [
        'u1',
        'a1',
        '',
        'a2',
      ], reason: 'No user text before u3: the cut moves forward');
    });

    test('an answer over the window compacts once, and later requests carry the summary', () async {
      final (store, transport, _, disk) = makeStore();
      final bodies = <Map<String, Object?>>[];
      final compactions = <Map<String, Object?>>[];
      transport.sse = (request) {
        final body = _body(request);
        bodies.add(body);
        final hint = (body['messages'] as List).length > 4 ? ',"compact":{"keep":2}' : '';
        return (200, ['event: text\ndata: {"delta":"a${bodies.length}"}\n\nevent: done\ndata: {"stop":"end_turn","cost":3$hint}\n\n']);
      };
      transport.respond = (request) {
        expect(request.url.path, '/v1/compact');
        compactions.add(_body(request));
        return (200, '{"summary":{"text":"summary ${compactions.length}"},"cost":2,"credits":{"weekly":100,"weeklyLeft":50,"bonus":0}}');
      };
      final thread = store.newThread('croquis-coach');
      for (final word in ['u1', 'u2', 'u3']) {
        store.send(word, thread: thread);
        await store.idle();
      }
      expect(compactions, hasLength(1));
      expect(texts(compactions.first['messages']), ['u1', 'a1', 'u2', 'a2']);
      expect(compactions.first.containsKey('summary'), isFalse);
      expect(store.summaryOf(thread)?.text, 'summary 1');
      expect(store.summaryOf(thread)?.through, store.messages(thread)[3].id);
      expect(store.credits?.weeklyLeft, 50);
      expect(store.messages(thread).map((x) => x.text), ['u1', 'a1', 'u2', 'a2', 'u3', 'a3'], reason: 'The transcript is unchanged');
      store.send('u4', thread: thread);
      await store.idle();
      expect((bodies.last['summary'] as Map)['text'], 'summary 1');
      expect(texts(bodies.last['messages']), ['u3', 'a3', 'u4']);
      expect(compactions, hasLength(1));
      // Kept on disk with the thread; an older index without the field still reads.
      expect(disk.threads().firstWhere((t) => t.id == thread).summary?.text, 'summary 1');
      expect(ChatThread.parse({'id': store.newThread('cafe-haru'), 'bot': 'cafe-haru', 'count': 1})?.summary, isNull);
    });

    test('a second compaction folds the earlier summary in', () async {
      final (store, transport, _, _) = makeStore();
      final compactions = <Map<String, Object?>>[];
      transport.sse = (request) {
        final count = (_body(request)['messages'] as List).length;
        return (200, ['event: text\ndata: {"delta":"ok"}\n\nevent: done\ndata: {"stop":"end_turn"${count > 4 ? ',"compact":{"keep":2}' : ''}}\n\n']);
      };
      transport.respond = (request) {
        compactions.add(_body(request));
        return (200, '{"summary":{"text":"s${compactions.length}"}}');
      };
      final thread = store.newThread('croquis-coach');
      for (var i = 1; i <= 5; i++) {
        store.send('u$i', thread: thread);
        await store.idle();
      }
      expect(compactions, hasLength(2));
      expect((compactions[1]['summary'] as Map)['text'], 's1');
      expect(texts(compactions[1]['messages']), ['u3', 'ok', 'u4', 'ok']);
      expect(store.summaryOf(thread)?.text, 's2');
    });

    test('a failed compaction is quiet and tried again at the next hint', () async {
      final (store, transport, _, _) = makeStore();
      var calls = 0;
      transport.sse = (_) => (200, ['event: done\ndata: {"stop":"end_turn","compact":{"keep":1}}\n\n']);
      transport.respond = (_) {
        calls += 1;
        return (429, '{"error":"credits"}');
      };
      final thread = store.newThread('croquis-coach');
      store.send('u1', thread: thread);
      await store.idle();
      expect(calls, 0, reason: 'One message: nothing to fold yet');
      store.send('u2', thread: thread);
      await store.idle();
      expect(calls, 1);
      expect(store.summaryOf(thread), isNull);
      expect(store.failure(thread), isNull, reason: 'Never shown to the user');
      store.send('u3', thread: thread);
      await store.idle();
      expect(calls, 2, reason: 'Once per hint, not in a loop');
    });

    test('a summary is dropped when folded history changes and kept when the latest answer is regenerated', () async {
      final (store, transport, _, _) = makeStore();
      transport.sse = (_) =>
          (200, ['event: text\ndata: {"delta":"answer"}\n\nevent: tool\ndata: {"name":"exercise","input":$exerciseJSON}\n\nevent: done\ndata: {}\n\n']);
      final thread = store.newThread('croquis-coach');
      for (final word in ['u1', 'u2', 'u3']) {
        store.send(word, thread: thread);
        await store.idle();
      }
      store.keepSummary(
        ChatSummary(text: 's', through: store.messages(thread)[1].id),
        thread: thread,
      );
      expect(store.summaryOf(thread), isNotNull);
      store.regenerate(thread);
      await store.idle();
      expect(store.summaryOf(thread)?.text, 's', reason: 'Regenerating the latest answer keeps it');
      final folded = store.messages(thread)[1];
      store.finishExercise(const ChatExerciseOutcome(completed: true, seconds: 5, goal: 300), tool: folded.tools[0].id, message: folded.id, thread: thread);
      await store.idle();
      expect(store.summaryOf(thread), isNull, reason: 'The folded part changed');
      expect(store.thread(thread)?.summary, isNull);
      expect(store.summaryOf(store.newThread('croquis-coach')), isNull);
    });

    test('a result arriving after the conversation moved on is kept only if it still matches', () async {
      final (store, transport, _, _) = makeStore();
      transport.sse = (_) => (200, ['event: text\ndata: {"delta":"answer"}\n\nevent: done\ndata: {}\n\n']);
      final thread = store.newThread('croquis-coach');
      for (final word in ['u1', 'u2', 'u3']) {
        store.send(word, thread: thread);
        await store.idle();
      }
      final messages = store.messages(thread);
      store.keepSummary(
        ChatSummary(text: 'first', through: messages[1].id),
        thread: thread,
      );
      store.keepSummary(
        ChatSummary(text: 'late', through: messages[3].id),
        thread: thread,
      );
      expect(store.summaryOf(thread)?.text, 'first');
      final current = store.summaryOf(thread);
      store.keepSummary(
        const ChatSummary(text: 'gone', through: 'nope'),
        over: current,
        thread: thread,
      );
      expect(store.summaryOf(thread)?.text, 'first');
      store.keepSummary(
        ChatSummary(text: 'second', through: messages[3].id),
        over: current,
        thread: thread,
      );
      expect(store.summaryOf(thread)?.text, 'second');
      expect(ChatStore.sent(store.messages(thread), store.summaryOf(thread)).history.map((x) => x.text), ['u3', 'answer']);
    });

    test('the compact request is shaped like chat and size-checked', () {
      final folded = [
        m(ChatRole.user, 'hi'),
        ChatMessage(
          role: ChatRole.assistant,
          text: 'hello {{user}}',
          tools: [
            ChatToolCall(
              name: 'choices',
              input: {
                'options': ['a'],
              },
            ),
          ],
        ),
      ];
      final request = ChatCompactRequest.make(bot: 'b', locale: 'ko', user: ' 민수 ', summary: 'before', folded: folded)!;
      final body = jsonDecode(utf8.decode(request.encode())) as Map<String, Object?>;
      expect(body['user'], '민수');
      expect((body['summary'] as Map)['text'], 'before');
      expect(((body['messages'] as List).last as Map)['text'], 'hello 민수');
      expect(ChatCompactRequest.make(bot: 'b', locale: 'ko', folded: const []), isNull);
      expect(ChatCompactRequest.make(bot: 'b', locale: 'ko', folded: List.filled(8, m(ChatRole.assistant, 'x' * 10000))), isNull);
      expect(ChatWireRequest.make(bot: 'b', locale: 'ko', summary: 's', history: [m(ChatRole.user, 'hi')])?.toJson()['summary'], {'text': 's'});
      expect(ChatWireRequest.make(bot: 'b', locale: 'ko', summary: '  ', history: [m(ChatRole.user, 'hi')])?.toJson().containsKey('summary'), isFalse);
    });

    test('the fixture server hints past its window and answers /v1/compact', () async {
      final transport = ChatFixtureTransport(cannedEverything: true)..pace = Duration.zero;
      final store = ChatStore(
        client: ChatClient(base: Uri.parse('https://chat.test'), transport: transport),
        credentials: MemoryChatCredentials(token: 'fixture-token'),
        disk: ChatDisk(Directory('${temporary.path}/Fixture'))..saveState(ChatDiskState()..noticeAccepted = true),
        locale: () => 'ko',
      );
      final thread = store.newThread('cafe-haru');
      for (var i = 0; i < 5; i++) {
        store.send('hello $i', thread: thread);
        await store.idle();
      }
      expect(transport.device.compactions, 1);
      expect(store.summaryOf(thread)?.text, startsWith('Fixture summary #1'));
    });
  });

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
    expect(store.list?.bots.map((bot) => bot.id), ['croquis-coach', 'pose-mentor', 'voice-tutor', 'cafe-haru', 'star-academy', 'moon-inn']);
    expect(store.credits?.left, 640);
    expect(store.credits?.resetsAt?.weekday, DateTime.sunday, reason: 'Monday 00:00 in Korea is Sunday 15:00 UTC');
    final coach = store.newThread('croquis-coach');
    store.send('명암', thread: coach);
    await store.idle();
    expect(store.panelExercise(coach)?.exercise.title, '명암 3단계 크로키');
    final cafe = store.newThread('cafe-haru');
    store.send('카페', thread: cafe);
    await store.idle();
    expect(store.messages(cafe).first.start, 'rainy');
    expect(store.messages(cafe).last.text, contains('<img name="라테">'));
    final moon = store.newThread('moon-inn');
    store.send('들어간다', thread: moon);
    await store.idle();
    expect(store.messages(moon).last.cut, isTrue);
    store.continueAnswer(moon);
    await store.idle();
    expect(store.messages(moon).last.cut, isFalse);
    expect(await store.redeem('coupon'), isTrue);
    expect(store.redeemed?.kind, ChatCodeKind.coupon);
    expect(store.credits?.bonus, 10000);
    expect(await store.redeem('coupon'), isFalse);
    expect(store.redeemError, ChatError.used);
    expect(await store.redeem('fixture'), isTrue);
    expect(store.tier, '베타 테스터');
    expect(store.list?.bots.map((bot) => bot.id), contains('sketch-buddy'));
    // The seeded conversations, one of them migrated from the old file.
    final seeded = ChatDisk(Directory('${temporary.path}/Seeded'));
    ChatFixture.seed(seeded);
    final reopened = ChatStore(client: store.client, credentials: MemoryChatCredentials(), disk: seeded);
    expect(reopened.recentThreads.map((thread) => thread.bot), ['moon-inn', 'croquis-coach', 'star-academy', 'croquis-coach', 'cafe-haru', 'cafe-haru']);
    final videoThread = reopened.recentThreads[1];
    expect(reopened.messages(videoThread.id).last.tools.map((tool) => tool.name), [
      'videos',
      'exercise',
    ], reason: 'The coach\'s video cards and video exercise (§11.2)');
    expect(reopened.messages(reopened.recentThreads.first.id).last.cut, isTrue);
  });

  test('her line is never blank and a long one keeps its end', () {
    final exercise = ChatToolCall(
      name: 'exercise',
      input: {
        'title': '계속 만져',
        'instruction': '손 멈추지 마.',
        'tags': ['ahegao'],
        'goal': {'kind': 'time', 'value': 120},
      },
    );
    final toolsOnly = ChatMessage(role: ChatRole.assistant, text: '  ', tools: [exercise]);
    expect(ChatPetText.spoken(toolsOnly, (text) => text), '계속 만져 손 멈추지 마.', reason: 'an answer of tools alone says its task');
    expect(ChatPetText.spoken(ChatMessage(role: ChatRole.assistant, text: '후후'), (text) => text), '후후');
    final long = '${'가나다 ' * 60}끝까지 들어.';
    final tail = ChatPetText.tail(long);
    expect(tail.startsWith('…'), isTrue);
    expect(tail.endsWith('끝까지 들어.'), isTrue, reason: 'the start is cut, the end stays');
    expect(tail.characters.length, lessThanOrEqualTo(111));
    expect(ChatPetText.tail('짧아'), '짧아');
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
