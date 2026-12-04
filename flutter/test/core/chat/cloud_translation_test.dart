// AI translation through the chat server (`CloudTranslationTests` in native-ios/TEGNALTests/ChatTests.swift).

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/chat/chat_client.dart';
import 'package:tegnal/core/chat/cloud_translation.dart';
import 'package:tegnal/core/content/site_account.dart' show MemorySecretStore;

class _Transport implements ChatTransport {
  (int, String) Function(ChatHttpRequest request) respond = (_) => (404, '{"error":"not_found"}');
  final requests = <ChatHttpRequest>[];

  @override
  Future<(int, List<int>)> data(ChatHttpRequest request) async {
    requests.add(request);
    final (status, body) = respond(request);
    return (status, utf8.encode(body));
  }

  @override
  Future<(int, Stream<List<int>>)> stream(ChatHttpRequest request) async => (404, const Stream<List<int>>.empty());
}

Map<String, Object?> _body(ChatHttpRequest request) => jsonDecode(utf8.decode(request.body ?? const [])) as Map<String, Object?>;

void main() {
  late _Transport transport;
  late MemoryChatCredentials credentials;
  late CloudTranslationKey key;

  CloudTranslator translator() => CloudTranslator(
    chat: ChatClient(base: Uri.parse('https://chat.test/'), transport: transport),
    credentials: credentials,
    key: key,
    anthropic: Uri.parse('https://anthropic.test/v1/messages'),
  );

  setUp(() {
    transport = _Transport();
    credentials = MemoryChatCredentials(token: 'dev.tok');
    key = CloudTranslationKey(MemorySecretStore());
  });

  test('a page goes to the server with its work, page, tags and context', () async {
    transport.respond = (request) => (
      200,
      '{"translations":["안녕","좋아♡"],"cached":false,"pages":{"weekly":200,"weeklyLeft":199,"resetsAt":"2026-12-06T15:00:00Z","unlimitedUntil":"2026-12-06T00:00:00Z"}}',
    );
    final service = translator();
    final lines = await service.translate(
      const CloudTranslationRequest(
        lines: ['こんにちは', '好きッ♡'],
        target: 'ko',
        source: 'japanese',
        work: 3757937,
        page: 4,
        tags: ['female:big breasts'],
        context: [('前', '앞'), ('ドキドキ', ''), ('OK', 'OK')],
        effects: true,
      ),
    );
    expect(lines, ['안녕', '좋아♡']);
    final sent = _body(transport.requests.single);
    expect(transport.requests.single.url.toString(), 'https://chat.test/v1/translate');
    expect(transport.requests.single.headers['Authorization'], 'Bearer dev.tok');
    expect(sent['work'], 3757937);
    expect(sent['page'], 4);
    expect(sent['source'], 'japanese');
    expect(sent['own'], false);
    // Lines left as drawn are not sent as context.
    expect((sent['context'] as List).single, {'source': '前', 'translation': '앞'});
    expect(sent['effects'], isTrue);
    expect(service.pages?.weeklyLeft, 199);
    expect(service.pages?.isUnlimited(DateTime.utc(2026, 12, 5)), isTrue);
    expect(service.pages?.isUnlimited(DateTime.utc(2026, 12, 6, 0, 0, 1)), isFalse);
  });

  test('a work counts its shared pages; a page is reported; cache only asks without the model and a miss says so', () async {
    transport.respond = (request) {
      if (request.url.path == '/v1/translation/work') return (200, '{"cached":12}');
      if (request.url.path == '/v1/translate/report') return (200, '{"reported":true}');
      return (404, '{"error":"miss"}');
    };
    final service = translator();
    expect(await service.sharedPages(work: 3757937, target: 'ko', source: 'japanese'), 12);
    expect(transport.requests.single.url.queryParameters, {'work': '3757937', 'target': 'ko', 'source': 'japanese'});
    expect((await service.report('b' * 64, CloudTranslationReport.misread)).translations, isNull);
    expect(_body(transport.requests.last), {'id': 'b' * 64, 'kind': 'misread'});
    await expectLater(
      service.translated(const CloudTranslationRequest(lines: ['x'], target: 'ko', cacheOnly: true)),
      throwsA(const CloudTranslationError(CloudTranslationFailure.miss)),
    );
    expect(_body(transport.requests.last)['cacheOnly'], isTrue);
    expect(const CloudTranslationError(CloudTranslationFailure.miss).allowsDeviceFallback, isFalse);
    transport.respond = (_) => (500, '');
    expect(await service.sharedPages(work: 1, target: 'ko'), 0);
  });

  test('a report can bring back the page translated again, or say the week\'s pages are used up', () async {
    var reports = 0;
    transport.respond = (_) => ++reports == 1
        ? (200, '{"reported":true,"retried":true,"translations":["다시"],"pages":{"weekly":200,"weeklyLeft":150,"resetsAt":null,"unlimitedUntil":null}}')
        : (200, '{"reported":true,"retried":false,"error":"pages","pages":{"weekly":200,"weeklyLeft":0,"resetsAt":null,"unlimitedUntil":null}}');
    final service = translator();
    final answer = await service.report('c' * 64, CloudTranslationReport.other);
    expect(answer.translations, ['다시']);
    expect(service.pages?.weeklyLeft, 150);
    final used = await service.report('c' * 64, CloudTranslationReport.other);
    expect(used.translations, isNull);
    expect(used.pagesUsedUp, isTrue);
  });

  test('with an own key a refusal or a page of dialogue left empty is asked again, up to three more times', () async {
    key.apiKey = 'sk-ant-test';
    var sent = 0;
    String answer(List<String> lines) => jsonEncode({
      'stop_reason': 'end_turn',
      'content': [
        {'type': 'text', 'text': jsonEncode({'translations': lines})},
      ],
    });
    transport.respond = (request) {
      if (request.url.host != 'anthropic.test') return (200, '{"request":{"model":"claude-haiku-5-5"}}');
      sent++;
      return switch (sent) {
        1 => (200, '{"stop_reason":"refusal","content":[]}'),
        2 => (200, answer([''])),
        _ => (200, answer(['좋아해요, 선배'])),
      };
    };
    const page = CloudTranslationRequest(lines: ['ずっと好きでした先輩'], target: 'ko');
    expect(await translator().translate(page), ['좋아해요, 선배']);
    expect(sent, 3);
    sent = 0;
    transport.respond = (request) {
      if (request.url.host != 'anthropic.test') return (200, '{"request":{"model":"claude-haiku-5-5"}}');
      sent++;
      return (200, '{"stop_reason":"refusal","content":[]}');
    };
    await expectLater(translator().translate(page), throwsA(const CloudTranslationError(CloudTranslationFailure.refused)));
    expect(sent, 4);
    expect(CloudTranslator.silentRefusal(['ドキドキ'], ['']), isFalse, reason: 'sound effects alone');
  });

  test('server answers become errors that say what happened and whether the device may stand in', () async {
    final cases = <(int, String, CloudTranslationFailure)>[
      (429, '{"error":"pages","pages":{"weekly":200,"weeklyLeft":0,"resetsAt":"2026-12-06T15:00:00Z"}}', CloudTranslationFailure.pagesUsedUp),
      (429, '{"error":"budget"}', CloudTranslationFailure.budget),
      (422, '{"error":"refused"}', CloudTranslationFailure.refused),
      (403, '{"error":"blocked"}', CloudTranslationFailure.blocked),
      (404, '{"error":"off"}', CloudTranslationFailure.off),
      (502, '{"error":"upstream"}', CloudTranslationFailure.server),
    ];
    for (final (status, answer, kind) in cases) {
      transport.respond = (_) => (status, answer);
      await expectLater(
        translator().translate(const CloudTranslationRequest(lines: ['x'], target: 'ko')),
        throwsA(isA<CloudTranslationError>().having((error) => error.kind, 'kind', kind)),
      );
    }
    expect(const CloudTranslationError(CloudTranslationFailure.pagesUsedUp).allowsDeviceFallback, isTrue);
    expect(const CloudTranslationError(CloudTranslationFailure.pagesUsedUp).lasts, isTrue);
    expect(const CloudTranslationError(CloudTranslationFailure.refused).lasts, isFalse);
    expect(const CloudTranslationError(CloudTranslationFailure.ownKey).allowsDeviceFallback, isFalse);
  });

  test('an unknown device registers, and a stale token is replaced once', () async {
    credentials = MemoryChatCredentials();
    var redeemed = 0;
    transport.respond = (request) {
      if (request.url.path == '/v1/redeem') return (200, '{"token":"dev.new${++redeemed}","unlocked":false}');
      return request.headers['Authorization'] == 'Bearer dev.new1' ? (401, '{"error":"token"}') : (200, '{"translations":["a"]}');
    };
    expect(await translator().translate(const CloudTranslationRequest(lines: ['x'], target: 'ko')), ['a']);
    expect(redeemed, 2);
    expect(credentials.token, 'dev.new2');
  });

  test('an own key sends the server’s request to Anthropic from the device', () async {
    key
      ..apiKey = ' sk-ant-test '
      ..workspace = 'wrkspc_1';
    transport.respond = (request) {
      if (request.url.host == 'anthropic.test') {
        return (200, '{"stop_reason":"end_turn","content":[{"type":"text","text":"{\\"translations\\":[\\"가자ッ\\"]}"}]}');
      }
      expect(_body(request)['own'], true);
      return (200, '{"request":{"model":"claude-haiku-5-5","max_tokens":4000,"messages":[]}}');
    };
    expect(await translator().translate(const CloudTranslationRequest(lines: ['行こうッ'], target: 'ko')), ['가자']);
    final anthropic = transport.requests.last;
    expect(anthropic.headers['x-api-key'], 'sk-ant-test');
    expect(anthropic.headers['anthropic-workspace-id'], 'wrkspc_1');
    expect(anthropic.headers['anthropic-version'], '2023-06-01');
    expect(_body(anthropic), {'model': 'claude-haiku-5-5', 'max_tokens': 4000, 'messages': []});

    transport.respond = (request) => request.url.host == 'anthropic.test'
        ? (401, '{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}')
        : (200, '{"request":{"model":"claude-haiku-5-5"}}');
    await expectLater(
      translator().translate(const CloudTranslationRequest(lines: ['x'], target: 'ko')),
      throwsA(const CloudTranslationError(CloudTranslationFailure.ownKey, detail: 'invalid x-api-key')),
    );
    key.apiKey = null;
    expect(key.isSet, isFalse);
  });

  test('leftover small tsu is dropped unless the target is Japanese', () {
    expect(CloudTranslator.translations('{"translations":["좋아ッ♡","가자っ!"]}', 'ko'), ['좋아♡', '가자!']);
    expect(CloudTranslator.translations('{"translations":["いくッ"]}', 'ja'), ['いくッ']);
    expect(CloudTranslator.translations('not json', 'ko'), isNull);
  });
}
