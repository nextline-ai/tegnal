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

/// A proof made of fixed values.
class _Prover extends DeviceProver {
  const _Prover();
  @override
  bool isAvailable(CloudTranslationStatus status) => true;
  @override
  Future<Map<String, Object?>> proof(String challenge, CloudTranslationStatus status) async => {
    'platform': 'android',
    'challenge': challenge,
    'integrityToken': 'tok',
    'hardware': 'a' * 64,
  };
}

Map<String, Object?> _body(ChatHttpRequest request) => jsonDecode(utf8.decode(request.body ?? const [])) as Map<String, Object?>;

void main() {
  late _Transport transport;
  late MemoryChatCredentials credentials;
  late CloudTranslationKey key;

  CloudTranslator translator({bool server = true}) => CloudTranslator(
    chat: ChatClient(base: Uri.parse('https://chat.test/'), transport: transport),
    credentials: credentials,
    key: key,
    anthropic: Uri.parse('https://anthropic.test/v1/messages'),
    serverEnabled: () => server,
    prover: const _Prover(),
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

  const serverRequest =
      '{"request":{"model":"claude-haiku-5-5","max_tokens":4000,"system":[{"type":"text","text":"You translate."}],"messages":[{"role":"user","content":"This page:\\n1. 好き"}]}}';
  const page = CloudTranslationRequest(lines: ['好き'], target: 'ko', source: 'japanese', context: [('前', '앞')]);

  test('ChatGPT and Hugging Face get the server\'s prompt as chat messages; a refusal is asked again', () async {
    final sent = <ChatHttpRequest>[];
    var answer = jsonEncode({
      'choices': [
        {
          'finish_reason': 'stop',
          'message': {'content': '```json\n{"translations":["좋아"]}\n```'},
        },
      ],
    });
    transport.respond = (request) {
      if (request.url.host == 'chat.test') return (200, serverRequest);
      sent.add(request);
      return (200, answer);
    };
    final keys = CloudTranslationKey(MemorySecretStore())
      ..provider = CloudTranslationProvider.openai
      ..apiKey = 'sk-o'
      ..setModel('gpt-test', CloudTranslationProvider.openai);
    final openai = CloudTranslator(chat: ChatClient(base: Uri.parse('https://chat.test/'), transport: transport), credentials: credentials, key: keys);
    expect(await openai.translate(page), ['좋아']);
    expect(sent.single.url.toString(), 'https://api.openai.com/v1/chat/completions');
    expect(sent.single.headers['Authorization'], 'Bearer sk-o');
    final body = _body(sent.single);
    expect(body['model'], 'gpt-test');
    final messages = (body['messages'] as List).cast<Map>();
    expect(messages.first['content'], startsWith('You translate.'));
    expect(messages.first['content'], contains('Answer only with JSON'));
    expect(messages.last['content'], 'This page:\n1. 好き');
    expect(body['response_format'], isNotNull);

    keys
      ..provider = CloudTranslationProvider.huggingface
      ..apiKey = 'hf_x';
    sent.clear();
    expect(await openai.translate(page), ['좋아']);
    expect(sent.single.url.host, 'router.huggingface.co');
    expect(_body(sent.single)['model'], CloudTranslationProvider.huggingface.defaultModel);

    keys.provider = CloudTranslationProvider.openai;
    answer = '{"choices":[{"finish_reason":"stop","message":{"content":null,"refusal":"No."}}]}';
    sent.clear();
    await expectLater(openai.translate(page), throwsA(const CloudTranslationError(CloudTranslationFailure.refused)));
    expect(sent, hasLength(4));
  });

  test('Gemini and DeepL', () async {
    final sent = <ChatHttpRequest>[];
    var status = 200;
    var answer = '{"candidates":[{"finishReason":"STOP","content":{"parts":[{"text":"{\\"translations\\":[\\"좋아\\"]}"}]}}]}';
    transport.respond = (request) {
      if (request.url.host == 'chat.test') return (200, serverRequest);
      sent.add(request);
      return (status, answer);
    };
    final keys = CloudTranslationKey(MemorySecretStore())
      ..provider = CloudTranslationProvider.gemini
      ..apiKey = 'AIza'
      ..setModel('gemini-test', CloudTranslationProvider.gemini);
    final service = CloudTranslator(chat: ChatClient(base: Uri.parse('https://chat.test/'), transport: transport), credentials: credentials, key: keys);
    expect(await service.translate(page), ['좋아']);
    expect(sent.single.url.toString(), 'https://generativelanguage.googleapis.com/v1beta/models/gemini-test:generateContent');
    expect(sent.single.headers['x-goog-api-key'], 'AIza');
    answer = '{"promptFeedback":{"blockReason":"PROHIBITED_CONTENT"}}';
    await expectLater(service.translate(page), throwsA(const CloudTranslationError(CloudTranslationFailure.refused)));

    keys
      ..provider = CloudTranslationProvider.deepl
      ..apiKey = 'abc:fx';
    sent.clear();
    answer = '{"translations":[{"detected_source_language":"JA","text":"좋아ッ"}]}';
    expect(await service.translate(page), ['좋아']);
    expect(sent.single.url.toString(), 'https://api-free.deepl.com/v2/translate');
    expect(sent.single.headers['Authorization'], 'DeepL-Auth-Key abc:fx');
    expect(_body(sent.single), {'text': ['好き'], 'target_lang': 'KO', 'source_lang': 'JA', 'context': '前'});
    expect(CloudTranslator.deepLTarget('en-US'), 'EN-US');
    expect(CloudTranslator.deepLTarget('zh-Hant'), 'ZH-HANT');
    expect(CloudTranslator.deepLTarget('pt'), 'PT-BR');
    status = 403;
    answer = '{"message":"Wrong endpoint"}';
    await expectLater(service.translate(page), throwsA(const CloudTranslationError(CloudTranslationFailure.ownKey, detail: 'Wrong endpoint')));
  });

  test('each service lists its text models, newest first; an own Anthropic key can choose its model', () async {
    transport.respond = (request) => switch (request.url.host) {
      'api.openai.com' => (200, '{"data":[{"id":"gpt-old","created":1},{"id":"gpt-new","created":3},{"id":"gpt-audio-mini","created":4},{"id":"text-embedding-3","created":5}]}'),
      'generativelanguage.googleapis.com' => (
        200,
        '{"models":[{"name":"models/gemini-x-flash","displayName":"Gemini X Flash","supportedGenerationMethods":["generateContent"]},{"name":"models/gemini-embedding-1","supportedGenerationMethods":["embedContent"]}]}',
      ),
      'anthropic.test' => (200, '{"data":[{"id":"claude-a","display_name":"Claude A"}]}'),
      _ => (401, '{"error":"Invalid credentials in Authorization header"}'),
    };
    final service = translator();
    expect((await service.models(const CloudTranslationOwnKey(provider: CloudTranslationProvider.openai, key: 'k'))).map((m) => m.id), ['gpt-new', 'gpt-old']);
    expect(await service.models(const CloudTranslationOwnKey(provider: CloudTranslationProvider.gemini, key: 'k')), [const CloudTranslationModel('gemini-x-flash', 'Gemini X Flash')]);
    expect((await service.models(const CloudTranslationOwnKey(key: 'k'))).single.name, 'Claude A');
    expect(transport.requests.last.url.toString(), 'https://anthropic.test/v1/models?limit=1000');
    expect(await service.models(const CloudTranslationOwnKey(provider: CloudTranslationProvider.deepl, key: 'k')), isEmpty);
    await expectLater(
      service.models(const CloudTranslationOwnKey(provider: CloudTranslationProvider.huggingface, key: 'bad')),
      throwsA(const CloudTranslationError(CloudTranslationFailure.ownKey, detail: 'Invalid credentials in Authorization header')),
    );
    expect(CloudTranslator.withModel({'model': 'claude-haiku-5-5', 'max_tokens': 4000}, 'claude-a'), {'model': 'claude-a', 'max_tokens': 4000});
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
    // Pages refilled each day (2026-12-06): the error carries how many come back, and its message is not the plain one.
    transport.respond = (_) => (429, '{"error":"pages","pages":{"weekly":300,"weeklyLeft":0,"resetsAt":"2026-12-06T15:00:00Z","daily":40,"shared":0,"sharedMax":100}}');
    await expectLater(
      translator().translate(const CloudTranslationRequest(lines: ['x'], target: 'ko')),
      throwsA(isA<CloudTranslationError>()
          .having((error) => error.daily, 'daily', 40)
          .having((error) => error.message, 'message', isNot(const CloudTranslationError(CloudTranslationFailure.pagesUsedUp).message))),
    );
    final daily = CloudTranslationPages.parse({'weekly': 300, 'weeklyLeft': 12, 'daily': 40, 'shared': 7, 'sharedMax': 100})!;
    expect((daily.daily, daily.shared, daily.sharedMax), (40, 7, 100));
    final weekly = CloudTranslationPages.parse({'weekly': 200, 'weeklyLeft': 3})!;
    expect((weekly.daily, weekly.sharedMax), (null, null));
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

  test('Claude AI Translation off: nothing goes to the server and the device translates', () async {
    transport.respond = (request) => fail('nothing may reach ${request.url}');
    final service = translator(server: false);
    expect(service.usesServer, isFalse);
    expect(service.isAvailable, isFalse, reason: 'the reader session then translates on the device');
    expect(service.batchPages, 1);
    await service.refresh();
    expect(service.status, isNull);
    expect(await service.sharedPages(work: 1, target: 'ko'), 0);
    await expectLater(
      service.translate(const CloudTranslationRequest(lines: ['x'], target: 'ko')),
      throwsA(const CloudTranslationError(CloudTranslationFailure.off)),
    );
    await expectLater(service.report('id', CloudTranslationReport.values.first), throwsA(isA<CloudTranslationError>()));
    expect(transport.requests, isEmpty);
    expect(CloudTranslationSwitch.isOn, isTrue, reason: 'on unless the reader turns it off');
  });

  test('Claude AI Translation off: an own key sends the page straight to its service with the prompt built here', () async {
    key.apiKey = 'sk-ant-test';
    transport.respond = (request) {
      expect(request.url.host, 'anthropic.test', reason: 'TEGNAL\'s server is never asked for the prompt');
      return (200, '{"stop_reason":"end_turn","content":[{"type":"text","text":"{\\"translations\\":[\\"안녕\\"]}"}]}');
    };
    final service = translator(server: false);
    expect(service.isAvailable, isTrue);
    expect(service.usesServer, isFalse);
    final page = await service.translated(
      const CloudTranslationRequest(lines: ['こんにちは'], target: 'ko', source: 'japanese', context: [('前', '앞')], effects: true),
    );
    expect(page.lines, ['안녕']);
    expect(page.id, isNull);
    final sent = _body(transport.requests.single);
    expect(sent['model'], CloudTranslationLocalPrompt.model);
    final system = ((sent['system'] as List).single as Map)['text'] as String;
    expect(system, contains('Korean'));
    expect(system, contains('Japanese'));
    final text = ((sent['messages'] as List).single as Map)['content'] as String;
    expect(text, contains('Previous pages:\n前 → 앞'));
    expect(text, endsWith('This page:\n1. こんにちは'));
    expect(((sent['output_config'] as Map)['format'] as Map)['type'], 'json_schema');

    // No work is held back by its tags here: the page goes to the reader's own service whatever the work is tagged.
    await service.translate(const CloudTranslationRequest(lines: ['x'], target: 'ko', tags: ['female:Low_Lolicon']));
    expect(transport.requests, hasLength(2));
  });

  test('tiers and the limited-time benefit are read (2026-12-06 (d))', () async {
    transport.respond = (_) => (
      200,
      '{"enabled":true,"tier":"테스터","rank":"tester","batchPages":3,"verified":false,"attest":{"mode":"off"},'
          '"pages":{"weekly":500,"weeklyLeft":480,"resetsAt":"2026-12-06T15:00:00Z","unlimitedUntil":null,"daily":75,"shared":0,"sharedMax":100,'
          '"base":{"weekly":200,"daily":29},"benefitUntil":"2027-02-28T15:00:00Z"},'
          '"ranks":[{"rank":"base","label":"","weekly":200,"daily":29,"shared":0,"until":null},'
          '{"rank":"tester","label":"테스터","weekly":500,"daily":75,"shared":100,"until":"2027-02-28T15:00:00Z"},'
          '{"rank":"admin","label":"관리자","weekly":5000,"daily":715,"shared":0,"until":null}]}',
    );
    final service = translator();
    await service.refresh();
    final status = service.status!;
    expect(status.rank, 'tester');
    expect(status.ranks.map((r) => r.kind), [CloudTranslationRankKind.base, CloudTranslationRankKind.tester, CloudTranslationRankKind.admin]);
    final end = DateTime.utc(2027, 2, 28, 15);
    expect(status.ranks[1].until, end);
    expect(status.ranks[1].lastDay, end.subtract(const Duration(seconds: 1)));
    expect(status.ranks[2].until, isNull);
    expect(status.pages!.base, (weekly: 200, daily: 29));
    expect(status.pages!.benefitUntil, end);
    expect(status.pages!.hasBenefit(end.subtract(const Duration(seconds: 1))), isTrue);
    expect(status.pages!.hasBenefit(end), isFalse);
    expect(status.wantsProof, isFalse);
    expect(transport.requests.map((r) => r.url.path), ['/v1/translation']);
    // A page answer keeps the tier and ladder.
    transport.respond = (_) => (200, '{"translations":["a"],"pages":{"weekly":500,"weeklyLeft":479,"daily":75}}');
    await service.translate(const CloudTranslationRequest(lines: ['x'], target: 'ko'));
    expect(service.status!.rank, 'tester');
    expect(service.status!.ranks.length, 3);
    expect(service.pages!.weeklyLeft, 479);
    // An older server sends none of it.
    final old = CloudTranslationPages.parse({'weekly': 300, 'weeklyLeft': 12})!;
    expect(old.base, isNull);
    expect(old.benefitUntil, isNull);
  });

  test('the device proves itself once when the server asks; an unproved page says why', () async {
    var verified = true;
    Map<String, Object?>? sent;
    transport.respond = (request) => switch (request.url.path) {
      '/v1/attest/challenge' => (200, '{"challenge":"1.abc.mac"}'),
      '/v1/attest' => () {
        sent = _body(request);
        return verified
            ? (200, '{"verified":true,"fresh":true,"pages":{"weekly":200,"weeklyLeft":200,"daily":29}}')
            : (200, '{"verified":false,"reason":"unavailable"}');
      }(),
      _ => (200, '{"enabled":true,"tier":"","verified":false,"attest":{"mode":"soft","cloudProject":123},"pages":{"weekly":200,"weeklyLeft":0,"daily":29}}'),
    };
    final service = translator();
    await service.refresh();
    expect(transport.requests.map((r) => r.url.path), ['/v1/translation', '/v1/attest/challenge', '/v1/attest']);
    expect(sent, {'platform': 'android', 'challenge': '1.abc.mac', 'integrityToken': 'tok', 'hardware': 'a' * 64});
    expect(service.status!.verified, isTrue);
    expect(service.status!.cloudProject, 123);
    expect(service.pages!.weeklyLeft, 200);

    // Not verified (the server can't check yet): not tried again this launch.
    transport.requests.clear();
    verified = false;
    final other = translator();
    await other.refresh();
    await other.refresh();
    expect(transport.requests.map((r) => r.url.path), ['/v1/translation', '/v1/attest/challenge', '/v1/attest', '/v1/translation']);
    expect(other.status!.verified, isFalse);

    // Proofs off: nothing is sent.
    transport.requests.clear();
    transport.respond = (_) => (200, '{"enabled":true,"tier":"","verified":false,"attest":{"mode":"off"},"pages":{"weekly":200,"weeklyLeft":5,"daily":29}}');
    await translator().refresh();
    expect(transport.requests.map((r) => r.url.path), ['/v1/translation']);

    // An unproved device's new page: the reason, and the device may translate it instead.
    transport.respond = (_) => (429, '{"error":"unverified"}');
    await expectLater(
      translator().translate(const CloudTranslationRequest(lines: ['x'], target: 'ko')),
      throwsA(const CloudTranslationError(CloudTranslationFailure.unverified)),
    );
    const unverified = CloudTranslationError(CloudTranslationFailure.unverified);
    expect(unverified.allowsDeviceFallback, isTrue);
    expect(unverified.lasts, isTrue);
    expect(unverified.message, isNot(const CloudTranslationError(CloudTranslationFailure.off).message));
  });

  test('leftover small tsu is dropped unless the target is Japanese', () {
    expect(CloudTranslator.translations('{"translations":["좋아ッ♡","가자っ!"]}', 'ko'), ['좋아♡', '가자!']);
    expect(CloudTranslator.translations('{"translations":["いくッ"]}', 'ja'), ['いくッ']);
    expect(CloudTranslator.translations('not json', 'ko'), isNull);
  });

  test('event pages are read and counted in what is left (2026-12-06 (e))', () {
    final pages = CloudTranslationPages.parse({'weekly': 200, 'weeklyLeft': 250, 'daily': 30, 'extra': 50})!;
    expect(pages.extra, 50);
    expect(pages.weeklyLeft, 250);
    expect(CloudTranslationPages.parse({'weekly': 200, 'weeklyLeft': 200})!.extra, 0, reason: 'An older server sends none');
  });
}
