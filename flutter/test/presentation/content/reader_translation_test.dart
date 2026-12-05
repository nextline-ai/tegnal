// Translation mode from native-ios/TEGNAL/Presentation/Content/ReaderPageTranslation.swift: the
// visible spread first, then the next, with replies tied to the current page.

import 'dart:async';
import 'dart:io';

import 'dart:convert';

import 'package:tegnal/core/chat/chat_client.dart';
import 'package:tegnal/core/chat/cloud_translation.dart';
import 'package:tegnal/core/content/site_account.dart' show MemorySecretStore;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/content/fixture_content_source.dart';
import 'package:tegnal/core/content/gallery_content.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/presentation/content/image_translation.dart';
import 'package:tegnal/presentation/content/page_image_store.dart';
import 'package:tegnal/presentation/content/reader_models.dart';
import 'package:tegnal/presentation/content/reader_translation.dart';

void main() {
  test('translated text keeps the original ink when it stands out from the paper', () {
    const style = TranslationStyle();
    const red = TranslatedRegion(text: '안녕', left: 0.4, top: 0.4, width: 0.2, height: 0.2, background: Color(0xFFFFFFFF), ink: Color(0xFFD21E1E));
    expect(red.colors(style).text, const Color(0xFFD21E1E));
    const faint = TranslatedRegion(text: '안녕', left: 0.4, top: 0.4, width: 0.2, height: 0.2, background: Color(0xFFFFFFFF), ink: Color(0xFFF0E8A0));
    expect(faint.colors(style).text, const Color(0xFF000000));
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  const translation = MethodChannel('work.nextline.tegnal/translation');
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  late Directory cache;
  late List<Map<Object?, Object?>> calls;
  late List<Map<Object?, Object?>> refines;
  late Map<int, String> failures;
  late String aiStatus;

  setUp(() {
    ReaderTranslationCache.shared.clear();
    cache = Directory.systemTemp.createTempSync('reader-translation');
    calls = [];
    refines = [];
    failures = {};
    aiStatus = AITranslationModel.available;
    AITranslationModel.status = AITranslationModel.available;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(paths, (call) async => cache.path);
    messenger.setMockMethodCallHandler(translation, (call) async {
      final arguments = call.arguments as Map<Object?, Object?>;
      if (call.method == 'aiStatus') return aiStatus;
      if (call.method == 'refine') {
        refines.add(arguments);
        return {
          'balloons': [
            {'id': 1, 'text': 'AI ${refines.length}'},
          ],
        };
      }
      calls.add(arguments);
      final page = calls.length;
      if (failures[page] case final code?) throw PlatformException(code: code);
      return {
        'regions': [
          {'text': '번역 $page', 'source': 'line $page', 'left': 0.1, 'top': 0.1, 'width': 0.3, 'height': 0.1},
        ],
      };
    });
  });

  tearDown(() {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(paths, null);
    messenger.setMockMethodCallHandler(translation, null);
    cache.deleteSync(recursive: true);
  });

  Future<void> settle(ReaderTranslationSession session) async {
    for (var i = 0; i < 200 && session.isWorkingAny; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  test('AI translation sends the page’s lines to the chat server, without ML Kit’s own translation, with the page before as context', () async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(translation, (call) async {
      if (call.method == 'aiStatus') return AITranslationModel.available;
      if (call.method == 'refine') fail('The on-device model is not asked when the server translates');
      final arguments = call.arguments as Map<Object?, Object?>;
      calls.add(arguments);
      final machine = arguments['machine'] != false;
      return {
        'regions': [
          {
            'text': machine ? '기기 ${calls.length}' : 'line ${calls.length}',
            'source': 'line ${calls.length}',
            'left': 0.1,
            'top': 0.1,
            'width': 0.3,
            'height': 0.1,
          },
        ],
      };
    });
    final sent = <Map<String, Object?>>[];
    var answer = (200, '');
    final transport = _ServerTransport((request) {
      final body = jsonDecode(utf8.decode(request.body!)) as Map<String, Object?>;
      sent.add(body);
      if (answer.$1 != 200) return answer;
      return (
        200,
        jsonEncode({
          'translations': [for (final line in body['lines'] as List) '번역 $line'],
        }),
      );
    });
    final cloud = CloudTranslator(
      chat: ChatClient(base: Uri.parse('https://chat.test/'), transport: transport),
      credentials: MemoryChatCredentials(token: 'dev.tok'),
      key: CloudTranslationKey(MemorySecretStore()),
    );
    final source = FixtureContentSource();
    final gallery = await source.gallery(1001);
    final images = PageImageStore(source: source, allowsPrefetch: () => false);
    final session = ReaderTranslationSession(MemoryPreferences(), cloud: cloud, cache: ReaderTranslationCache())..toggle();
    addTearDown(session.dispose);

    session.follow(gallery, index: 0, count: 1, images: images, visibleSpreads: const [0]);
    await settle(session);
    expect(session.balloons(gallery.pages[0].hash)?.single.text, '번역 line 1');
    expect(calls.every((call) => call['machine'] == false), isTrue, reason: 'ML Kit only reads the page');
    expect(sent.first['work'], gallery.id);
    expect(sent.first['page'], 0);
    expect(sent.first['tags'], gallery.tags);
    // The page after it was translated ahead, with this page as context.
    expect(sent.firstWhere((body) => body['page'] == 1)['context'], [
      {'source': 'line 1', 'translation': '번역 line 1'},
    ]);

    // With Claude translation three pages are read ahead (the fixture has three).
    expect(sent.map((body) => body['page']).toSet(), {0, 1, 2});

    // Pages used up: the device translates this page and says why once.
    answer = (429, '{"error":"pages","pages":{"weekly":2,"weeklyLeft":0}}');
    final asked = sent.length;
    session.follow(gallery, index: 2, count: 1, images: images, visibleSpreads: const [2], retryCurrent: true);
    await settle(session);
    expect(session.message, "This week's AI translation pages are used up.");
    expect(session.balloons(gallery.pages[2].hash)?.single.text, startsWith('기기'));
    expect(sent.length, asked + 1);
    // Read again: the page is read and translated on the device once, then the server is asked only for a shared
    // translation (free); without one the device's stays.
    final read = calls.length;
    session.follow(gallery, index: 2, count: 1, images: images, visibleSpreads: const [2], retryCurrent: true);
    await settle(session);
    expect(session.balloons(gallery.pages[2].hash)?.single.text, startsWith('기기'));
    expect(sent.length, asked + 2);
    expect(calls.length - read, 1, reason: 'the page is read once');
    expect(calls.last['machine'], isNot(false), reason: 'and translated on the device');
    // A shared translation is there: it comes.
    answer = (200, '');
    session.follow(gallery, index: 2, count: 1, images: images, visibleSpreads: const [2], retryCurrent: true);
    await settle(session);
    expect(session.balloons(gallery.pages[2].hash)?.single.text, startsWith('번역 '));
  });

  test('Claude AI Translation off: the device translates, nothing goes to the server and no page can be reported', () async {
    final transport = _ServerTransport((request) => fail('nothing may reach ${request.url}'));
    var server = false;
    final cloud = CloudTranslator(
      chat: ChatClient(base: Uri.parse('https://chat.test/'), transport: transport),
      credentials: MemoryChatCredentials(token: 'dev.tok'),
      key: CloudTranslationKey(MemorySecretStore()),
      serverEnabled: () => server,
    );
    final source = FixtureContentSource();
    final gallery = await source.gallery(1001);
    final images = PageImageStore(source: source, allowsPrefetch: () => false);
    final session = ReaderTranslationSession(MemoryPreferences(), cloud: cloud, cache: ReaderTranslationCache())..toggle();
    addTearDown(session.dispose);
    expect(session.usesCloudForTesting, isFalse);

    session.follow(gallery, index: 0, count: 1, images: images, visibleSpreads: const [0]);
    await settle(session);
    expect(session.balloons(gallery.pages[0].hash)?.single.text, startsWith('AI '), reason: 'the on-device model translates');
    expect(refines, isNotEmpty);
    expect(session.reportId(gallery.pages[0].hash), isNull);
    // Turned back on, the next page goes to the server again.
    server = true;
    expect(session.usesCloudForTesting, isTrue);
  });

  test('Claude translation: a shared page shows with an id to report, and every page is asked for in full', () async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(translation, (call) async {
      if (call.method == 'aiStatus') return AITranslationModel.unavailable;
      final arguments = call.arguments as Map<Object?, Object?>;
      calls.add(arguments);
      return {
        'regions': [
          {'text': 'line ${calls.length}', 'source': 'line ${calls.length}', 'left': 0.1, 'top': 0.1, 'width': 0.3, 'height': 0.1},
        ],
      };
    });
    final sent = <Map<String, Object?>>[];
    final transport = _ServerTransport((request) {
      final body = jsonDecode(utf8.decode(request.body!)) as Map<String, Object?>;
      sent.add({...body, 'path': request.url.path});
      if (request.url.path == '/v1/translate/report') {
        // The first report has the page translated again; the next comes when no tries are left.
        return sent.where((r) => r['path'] == '/v1/translate/report').length == 1
            ? (200, '{"reported":true,"retried":true,"translations":["다시"]}')
            : (200, '{"reported":true}');
      }
      final lines = (body['lines'] as List).cast<String>();
      final again = sent.any((r) => r['path'] == '/v1/translate/report');
      return (200, jsonEncode({'translations': [for (final line in lines) again ? '다시 $line' : '번역 $line'], 'cached': true, 'id': 'a' * 64}));
    });
    final cloud = CloudTranslator(
      chat: ChatClient(base: Uri.parse('https://chat.test/'), transport: transport),
      credentials: MemoryChatCredentials(token: 'dev.tok'),
      key: CloudTranslationKey(MemorySecretStore()),
    );
    final source = FixtureContentSource();
    final gallery = await source.gallery(1001);
    final images = PageImageStore(source: source, allowsPrefetch: () => false);
    final session = ReaderTranslationSession(MemoryPreferences(), cloud: cloud, cache: ReaderTranslationCache())..toggle();
    addTearDown(session.dispose);

    session.follow(gallery, index: 0, count: 1, images: images, visibleSpreads: const [0]);
    await settle(session);
    final first = gallery.pages[0].hash, second = gallery.pages[1].hash;
    expect(session.balloons(first)?.single.text, '번역 line 1');
    expect(session.hasTranslation(first), isTrue);
    expect(session.reportId(first), 'a' * 64);
    expect(sent.first['cacheOnly'], isNull, reason: 'pages no one translated are translated too');
    expect(calls.every((call) => call['machine'] == false), isTrue);
    session.follow(gallery, index: 1, count: 1, images: images, visibleSpreads: const [1]);
    await settle(session);
    expect(session.hasTranslation(second), isTrue);

    // A report that has the page translated again: the page is read once more and shows the new shared translation,
    // and can be reported again; a report without one is taken once.
    expect(await session.report(first, CloudTranslationReport.inaccurate), ReaderTranslationReportOutcome.translatedAgain);
    expect(sent.last, containsPair('kind', 'inaccurate'));
    expect(session.isReported(first), isFalse);
    expect(session.balloons(first)?.single.text, '번역 line 1', reason: 'the old balloons stay until the page is read again');
    session.follow(gallery, index: 0, count: 1, images: images, visibleSpreads: const [0]);
    await settle(session);
    expect(session.balloons(first)?.single.text, startsWith('다시 '));
    expect(await session.report(first, CloudTranslationReport.misread), ReaderTranslationReportOutcome.sent);
    expect(session.isReported(first), isTrue);
    expect(await session.report(first, CloudTranslationReport.inaccurate), ReaderTranslationReportOutcome.failed);
  });

  test('Claude translation: a blocked work is not asked again', () async {
    final sent = <Map<String, Object?>>[];
    final transport = _ServerTransport((request) {
      sent.add(jsonDecode(utf8.decode(request.body!)) as Map<String, Object?>);
      return (403, '{"error":"blocked"}');
    });
    final cloud = CloudTranslator(
      chat: ChatClient(base: Uri.parse('https://chat.test/'), transport: transport),
      credentials: MemoryChatCredentials(token: 'dev.tok'),
      key: CloudTranslationKey(MemorySecretStore()),
    );
    final source = FixtureContentSource();
    final gallery = await source.gallery(1001);
    final images = PageImageStore(source: source, allowsPrefetch: () => false);
    final session = ReaderTranslationSession(MemoryPreferences(), cloud: cloud, cache: ReaderTranslationCache())..toggle();
    addTearDown(session.dispose);

    session.follow(gallery, index: 0, count: 1, images: images, visibleSpreads: const [0]);
    await settle(session);
    expect(session.message, 'This work isn’t sent to AI translation, so the standard translation is used.');
    session.follow(gallery, index: 2, count: 1, images: images, visibleSpreads: const [2]);
    await settle(session);
    expect(calls.last['machine'], isNot(false), reason: 'the standard (machine) translation takes the work');
    expect(refines, isEmpty, reason: 'the on-device AI is skipped');
    expect(session.balloons(gallery.pages[2].hash)?.single.text, '번역 4', reason: 'not refined by the on-device AI');
    expect(sent, hasLength(1));
  });

  test('Claude translation: an answer that leaves every line as it was goes to the device like a refusal', () async {
    final transport = _ServerTransport((request) {
      final lines = (jsonDecode(utf8.decode(request.body!)) as Map<String, Object?>)['lines'] as List;
      return (200, jsonEncode({'translations': lines}));
    });
    final cloud = CloudTranslator(
      chat: ChatClient(base: Uri.parse('https://chat.test/'), transport: transport),
      credentials: MemoryChatCredentials(token: 'dev.tok'),
      key: CloudTranslationKey(MemorySecretStore()),
    );
    final source = FixtureContentSource();
    final gallery = await source.gallery(1001);
    final images = PageImageStore(source: source, allowsPrefetch: () => false);
    final session = ReaderTranslationSession(MemoryPreferences(), cloud: cloud, cache: ReaderTranslationCache())..toggle();
    addTearDown(session.dispose);

    session.follow(gallery, index: 0, count: 1, images: images, visibleSpreads: const [0]);
    await settle(session);
    expect(session.message, 'AI translation declined this page.');
    expect(calls.last['machine'], isNot(false), reason: 'the device translation takes the page');
    expect(session.balloons(gallery.pages[0].hash), isNotEmpty);
  });

  test('translation mode sends only the current page to the AI', () async {
    final source = FixtureContentSource();
    final gallery = await source.gallery(1001);
    final images = PageImageStore(source: source, allowsPrefetch: () => false);
    final session = ReaderTranslationSession(MemoryPreferences());
    session.follow(gallery, index: 0, count: 1, images: images);
    expect(calls, isEmpty, reason: 'Nothing translates until the mode is on');

    session.toggle();
    session.follow(gallery, index: 0, count: 1, images: images);
    await settle(session);
    expect(calls, hasLength(2), reason: 'The visible page, then the next');
    expect(calls.first['language'], gallery.language, reason: "The work's language picks the recognizer");
    expect(session.balloons(gallery.pages[0].hash)?.single.text, 'AI 1', reason: "The AI model's reading replaces the quick translation");
    expect(refines.first['lines'], ['line 1']);
    expect(refines[1]['lines'], ['line 2']);
    expect(refines.every((request) => !request.containsKey('context')), isTrue);

    session.stop();
    expect(session.balloons(gallery.pages[0].hash), isNull, reason: 'Off shows the original page');
  });

  test('AI validates each balloon and carries verified names to the next page', () async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(translation, (call) async {
      if (call.method == 'aiStatus') return AITranslationModel.available;
      final arguments = call.arguments as Map<Object?, Object?>;
      if (call.method == 'refine') {
        refines.add(arguments);
        return {
          'balloons': [
            {'id': 1, 'text': '유우카, 가요! [[SKIP]] / 2. 다른 대사 TERM: 3'},
            {'id': 2, 'text': '대체 번역'},
            {'id': 2, 'text': '중복 번역'},
            {'id': 3, 'text': '[[SKIP]]'},
            {'id': 4, 'text': '  '},
            {'id': 5, 'text': '[오류]'},
          ],
          'terms': [
            {'source': 'ユウカ', 'translation': '유우카'},
            {'source': '先輩', 'translation': '선배'},
          ],
        };
      }
      calls.add(arguments);
      return {
        'regions': [
          {
            'text': '유카, 가자',
            'source': 'ユウカ、行こう',
            'left': 0.1,
            'top': 0.1,
            'width': 0.3,
            'height': 0.1,
            'placement': [0.09, 0.09, 0.32, 0.12],
            'erase': [0.1, 0.1, 0.3, 0.1],
            'background': 0xffffefb0,
          },
          {'text': '기본 번역', 'source': '次の電車', 'left': 0.5, 'top': 0.5, 'width': 0.3, 'height': 0.1},
          {'text': '문지르는 소리', 'source': 'スリッ', 'left': 0.2, 'top': 0.8, 'width': 0.1, 'height': 0.1},
          {'text': '퐁', 'source': 'ポン', 'left': 0.4, 'top': 0.8, 'width': 0.1, 'height': 0.1},
          {'text': '꾹', 'source': 'ギュッ', 'left': 0.6, 'top': 0.8, 'width': 0.1, 'height': 0.1, 'leaveEffectOriginal': true},
        ],
      };
    });
    final source = FixtureContentSource();
    final gallery = await source.gallery(1001);
    final images = PageImageStore(source: source, allowsPrefetch: () => false);
    final session = ReaderTranslationSession(MemoryPreferences({TranslationLanguage.key: 'ko'}))..toggle();
    session.follow(gallery, index: 0, count: 1, images: images, rtl: true);
    await settle(session);
    final regions = session.balloons(gallery.pages[0].hash)!;
    expect(regions.map((region) => region.text), ['유우카, 가요!', '기본 번역']);
    expect(regions.first.background, const Color(0xffffefb0));
    expect(regions.first.erase, const Rect.fromLTWH(0.1, 0.1, 0.3, 0.1));
    expect(refines.first['lines'], ['ユウカ、行こう', '次の電車'], reason: 'Effects and lines of one to three letters never reach the model');
    expect(calls.first['improved'], true);
    expect(calls.first['rtl'], true);
    expect(refines[1]['terms'], [
      {'source': 'ユウカ', 'translation': '유우카'},
    ]);
    session.stop();
    session.toggle();
    session.follow(gallery, index: 0, count: 1, images: images);
    await settle(session);
    expect(calls, hasLength(2), reason: 'Re-selecting AI reuses finished pages');
    session.dispose();
  });

  test('scroll translates both visible pages before prefetching in the scroll direction', () async {
    final source = FixtureContentSource();
    final gallery = await source.gallery(1001);
    final images = PageImageStore(source: source, allowsPrefetch: () => false);
    final session = ReaderTranslationSession(MemoryPreferences())..toggle();
    addTearDown(session.dispose);

    session.follow(gallery, index: 1, count: 1, images: images, visibleSpreads: [1, 2], direction: -1);
    await settle(session);
    expect(session.balloons(gallery.pages[1].hash)?.single.text, 'AI 1');
    expect(session.balloons(gallery.pages[2].hash)?.single.text, 'AI 2');
    expect(session.balloons(gallery.pages[0].hash)?.single.text, 'AI 3');
  });

  test('a neighbouring page being read is finished, not dropped, and kept for the next reader', () async {
    final gate = Completer<void>();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(translation, (call) async {
      if (call.method == 'aiStatus') return AITranslationModel.available;
      if (call.method == 'refine') return null;
      calls.add(call.arguments as Map<Object?, Object?>);
      if (calls.length == 1) await gate.future;
      return {
        'regions': [
          {'text': '번역 ${calls.length}', 'source': 'line', 'left': 0.1, 'top': 0.1, 'width': 0.3, 'height': 0.1},
        ],
      };
    });
    final source = FixtureContentSource();
    final gallery = await source.gallery(1001);
    final images = PageImageStore(source: source, allowsPrefetch: () => false);
    final session = ReaderTranslationSession(MemoryPreferences())..toggle();
    session.follow(gallery, index: 0, count: 1, images: images, visibleSpreads: const [0], continuous: true);
    for (var i = 0; i < 200 && calls.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    session.follow(gallery, index: 1, count: 1, images: images, visibleSpreads: const [1], continuous: true);
    gate.complete();
    await settle(session);
    expect(session.balloons(gallery.pages[0].hash), isNotEmpty, reason: 'The page in progress was finished');
    expect(session.balloons(gallery.pages[1].hash), isNotEmpty);
    final read = calls.length;

    final reopened = ReaderTranslationSession(MemoryPreferences())..toggle();
    reopened.follow(gallery, index: 0, count: 1, images: images, visibleSpreads: const [0], continuous: true);
    expect(reopened.balloons(gallery.pages[0].hash), isNotEmpty, reason: 'A translated page shows at once in a new reader');
    await settle(reopened);
    expect(calls.length, read, reason: 'Nothing is read again');
  });

  test('brackets and symbols in a reply stay; only SKIP is removed', () {
    // User's rule, 2026-12-02: inner thoughts in （…） must never lose their text.
    String? clean(String reply, [String source = 'ねえ']) => ImageTranslation.cleanReply(reply, source: source);
    expect(clean('SKIP'), '');
    expect(clean('[[skip]]'), '');
    expect(clean('고마워요 [[SKIP]]'), '고마워요');
    expect(clean("Let's skip it"), "Let's skip it", reason: 'The word skip in a translation is not the SKIP marker');
    expect(clean('(웃음)'), '(웃음)');
    expect(clean('[[윙크]] 있잖아'), '[[윙크]] 있잖아');
    expect(clean('【한숨】 정말이지…'), '【한숨】 정말이지…');
    expect(clean('그건 (비밀)이야', 'それは（秘密）だよ'), '그건 (비밀)이야', reason: 'Half-width brackets for a full-width original stay');
    expect(clean('*♡* 「좋아」 <정말>'), '*♡* 「좋아」 <정말>');
    expect(clean('[오류]'), isNull);
  });

  test('labels set by the comic text models merge only when they share their balloon', () {
    final patch = [TranslationPatch(area: Rect.zero, png: Uint8List(0))];
    TranslatedRegion typeset(String text, Rect label) => TranslatedRegion(
      text: text, left: label.left + 0.01, top: label.top + 0.01, width: label.width - 0.02, height: label.height - 0.02,
      vertical: true, placement: label, background: const Color(0xFFFFFFFF), patches: patch);
    // Two balloons drawn into one shape: labels side by side, touching, each in its own part.
    final left = typeset('꿈을 꿨어', const Rect.fromLTWH(0.10, 0.10, 0.20, 0.20));
    final right = typeset('기다리고 있어', const Rect.fromLTWH(0.305, 0.15, 0.20, 0.20));
    expect(TranslatedRegion.mergingNearby([left, right]).map((region) => region.text), ['꿈을 꿨어', '기다리고 있어']);
    // Two blocks in one balloon: their labels are nearly the same rectangle.
    final other = typeset('오래전에', const Rect.fromLTWH(0.12, 0.11, 0.19, 0.19));
    expect(TranslatedRegion.mergingNearby([left, other]).map((region) => region.text), ['꿈을 꿨어 오래전에']);
  });

  test('readings close enough to touch become one balloon; distant ones stay apart', () {
    const first = TranslatedRegion(text: '오늘은', source: '今日は', left: 0.40, top: 0.15, width: 0.05, height: 0.15, vertical: true);
    const second = TranslatedRegion(text: '날씨가 좋네', source: 'いい天気', left: 0.35, top: 0.15, width: 0.045, height: 0.15, vertical: true);
    const apart = TranslatedRegion(text: '내일 봐', source: 'また明日', left: 0.10, top: 0.65, width: 0.05, height: 0.15, vertical: true);
    final merged = TranslatedRegion.mergingNearby([first, second, apart]);
    expect(merged.map((region) => region.source), ['今日はいい天気', 'また明日']);
    expect(merged.first.text, '오늘은 날씨가 좋네');
    final label = merged.first.placement!;
    expect([label.left, label.top, label.right, label.bottom], [closeTo(0.35, 1e-9), closeTo(0.15, 1e-9), closeTo(0.45, 1e-9), closeTo(0.30, 1e-9)]);
    expect(identical(merged.last, apart), isTrue);
    expect(TranslatedRegion.isShortLettering('え？'), isTrue);
    expect(TranslatedRegion.isShortLettering('なんですって'), isFalse);
  });

  test('sound effects are kept from the model and left as drawn', () async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(translation, (call) async {
      if (call.method == 'aiStatus') return AITranslationModel.available;
      final arguments = call.arguments as Map<Object?, Object?>;
      if (call.method == 'refine') {
        refines.add(arguments);
        return {
          'balloons': [
            {'id': 1, 'text': '안녕하세요'},
          ],
        };
      }
      calls.add(arguments);
      return {
        'regions': [
          {'text': '쾅', 'source': 'ドン', 'left': 0.1, 'top': 0.1, 'width': 0.1, 'height': 0.1, 'leaveEffectOriginal': true},
          {'text': '안녕', 'source': 'こんにちは', 'left': 0.5, 'top': 0.5, 'width': 0.3, 'height': 0.1},
        ],
      };
    });
    final source = FixtureContentSource();
    final gallery = await source.gallery(1001);
    final images = PageImageStore(source: source, allowsPrefetch: () => false);
    final session = ReaderTranslationSession(MemoryPreferences())..toggle();
    session.followJobs([(index: 0, key: 'page', load: () => images.data(gallery.pages[0], galleryID: gallery.id))]);
    await settle(session);
    expect(calls.single['keepEffects'], isTrue);
    expect(refines.single['lines'], ['こんにちは'], reason: 'The effect never reaches the model');
    expect(session.balloons('page')?.map((region) => region.text), ['안녕하세요']);
  });

  test('a viewport translation projects its text and background to page coordinates', () {
    const area = Rect.fromLTWH(.25, .5, .5, .25);
    const region = TranslatedRegion(text: 'dialogue', left: .25, top: .5, width: .5, height: .25, placement: Rect.fromLTWH(.25, .5, .5, .25));
    final mapped = region.inArea(area);
    expect(mapped.placement, const Rect.fromLTWH(.375, .625, .25, .0625));
    expect(mapped.top, .625);
  });

  test('retry rereads only the current page and replaces its cached result', () async {
    final source = FixtureContentSource();
    final gallery = await source.gallery(1001);
    final images = PageImageStore(source: source, allowsPrefetch: () => false);
    final session = ReaderTranslationSession(MemoryPreferences())..toggle();

    session.follow(gallery, index: 0, count: 1, images: images);
    await settle(session);
    expect(calls, hasLength(2));
    final page1 = gallery.pages[0].hash, page2 = gallery.pages[1].hash;
    expect(session.balloons(page1)?.single.text, 'AI 1');
    expect(session.balloons(page2)?.single.text, 'AI 2');

    session.follow(gallery, index: 0, count: 1, images: images, retryCurrent: true);
    await settle(session);
    expect(calls, hasLength(3));
    expect(session.balloons(page1)?.single.text, 'AI 3');
    expect(session.balloons(page2)?.single.text, 'AI 2');

    session.follow(gallery, index: 0, count: 1, images: images);
    await settle(session);
    expect(calls, hasLength(3));
  });

  test('a page without text is quiet; a real failure is reported once', () async {
    final source = FixtureContentSource();
    final gallery = await source.gallery(1001);
    final images = PageImageStore(source: source, allowsPrefetch: () => false);
    final session = ReaderTranslationSession(MemoryPreferences())..toggle();
    failures[1] = 'noText';
    failures[2] = 'download';
    session.follow(gallery, index: 0, count: 1, images: images);
    await settle(session);
    expect(session.balloons(gallery.pages[0].hash), isEmpty);
    expect(session.message, isNotNull);
  });

  test('manual retry reports a page with no translatable text', () async {
    final source = FixtureContentSource();
    final gallery = await source.gallery(1001);
    final images = PageImageStore(source: source, allowsPrefetch: () => false);
    final session = ReaderTranslationSession(MemoryPreferences())..toggle();
    failures[1] = 'noText';
    failures[2] = 'noText';
    session.follow(gallery, index: gallery.pages.length - 1, count: 1, images: images);
    await settle(session);
    expect(session.message, isNull);

    session.follow(gallery, index: gallery.pages.length - 1, count: 1, images: images, retryCurrent: true);
    await settle(session);
    expect(session.message, isNotNull);
    expect(session.balloons(gallery.pages.last.hash), isEmpty);
    expect(calls, hasLength(2));
  });

  testWidgets('translation pads the wrapped text without filling the OCR area', (tester) async {
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: TranslatedRegionsLayer(
          regions: [TranslatedRegion(text: 'Translated', left: 0.2, top: 0.2, width: 0.5, height: 0.6, erase: Rect.fromLTWH(0.3, 0.3, 0.4, 0.5))],
        ),
      ),
    );

    final text = find.text('Translated');
    final background = find.byType(DecoratedBox);
    expect(text, findsOneWidget);
    expect(background, findsOneWidget);
    expect(find.byType(ColoredBox), findsNothing);
    final textSize = tester.getSize(text);
    final backingSize = tester.getSize(background);
    expect(backingSize.width, greaterThanOrEqualTo(textSize.width + 12));
    expect(backingSize.height, greaterThanOrEqualTo(textSize.height + 8));
    expect(backingSize.height, lessThan(100));
    expect(tester.getCenter(background), tester.getCenter(text));
    expect((tester.widget<DecoratedBox>(background).decoration as BoxDecoration).color, const Color(0xffffffff));
  });

  testWidgets('a translation set from the text mask sits on its painted-out lettering in the page colours', (tester) async {
    // A 1 × 1 opaque PNG stands in for the painted-out lettering.
    final png = Uint8List.fromList(const [
      0x89,
      0x50,
      0x4e,
      0x47,
      0x0d,
      0x0a,
      0x1a,
      0x0a,
      0x00,
      0x00,
      0x00,
      0x0d,
      0x49,
      0x48,
      0x44,
      0x52,
      0x00,
      0x00,
      0x00,
      0x01,
      0x00,
      0x00,
      0x00,
      0x01,
      0x08,
      0x06,
      0x00,
      0x00,
      0x00,
      0x1f,
      0x15,
      0xc4,
      0x89,
      0x00,
      0x00,
      0x00,
      0x0d,
      0x49,
      0x44,
      0x41,
      0x54,
      0x78,
      0x9c,
      0x63,
      0xf8,
      0xff,
      0xff,
      0x3f,
      0x00,
      0x05,
      0xfe,
      0x02,
      0xfe,
      0xa7,
      0x35,
      0x81,
      0x84,
      0x00,
      0x00,
      0x00,
      0x00,
      0x49,
      0x45,
      0x4e,
      0x44,
      0xae,
      0x42,
      0x60,
      0x82,
    ]);
    final balloon = TranslatedRegion(
      text: '정말 괜찮은 거야?',
      left: 0.6,
      top: 0.1,
      width: 0.1,
      height: 0.3,
      placement: const Rect.fromLTWH(0.55, 0.15, 0.3, 0.2),
      background: const Color(0xff141414),
      ink: const Color(0xfffafafa),
      patches: [TranslationPatch(area: const Rect.fromLTWH(0.6, 0.1, 0.1, 0.3), png: png)],
      characterHeight: 0.03,
    );
    final art = TranslatedRegion(
      text: '두근두근',
      left: 0.1,
      top: 0.7,
      width: 0.05,
      height: 0.1,
      placement: const Rect.fromLTWH(0.08, 0.7, 0.1, 0.1),
      background: const Color(0xffb422a0),
      ink: const Color(0xffffe628),
      patches: [TranslationPatch(area: const Rect.fromLTWH(0.1, 0.7, 0.05, 0.1), png: png)],
      outlined: true,
      characterHeight: 0.02,
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: 400, height: 600, child: TranslatedRegionsLayer(regions: [balloon, art])),
        ),
      ),
    );

    expect(find.byType(Image), findsNWidgets(2), reason: 'Each block lettering is painted out by its patch');
    expect(find.byType(DecoratedBox), findsNothing, reason: 'No backing box over a typeset balloon');
    // The label breaks between words, so its lines are matched with the breaks as spaces.
    Finder label(String text) => find.byWidgetPredicate((widget) => widget is Text && widget.data?.replaceAll('\n', ' ') == text);
    final balloonText = tester.widget<Text>(label('정말 괜찮은 거야?'));
    expect(balloonText.style!.color, const Color(0xfffafafa), reason: 'White lettering on black paper stays white');
    expect(balloonText.style!.fontSize, lessThanOrEqualTo(0.03 * 600 * 1.1 + 0.01), reason: 'No larger than the original characters');
    expect(tester.getCenter(label('정말 괜찮은 거야?')).dx, closeTo(0.7 * 400, 1));
    final artTexts = tester.widgetList<Text>(label('두근두근')).toList();
    expect(artTexts, hasLength(2), reason: 'Lettering on the art gets an outline under the text');
    expect(artTexts.first.style!.foreground!.color.toARGB32(), 0xffb422a0);
    expect(artTexts.last.style!.color, const Color(0xffffe628));
    expect(balloon.inArea(const Rect.fromLTWH(0, 0.5, 1, 0.5)).characterHeight, closeTo(0.015, 1e-9));
    expect(TranslatedRegion.mergingNearby([balloon, balloon.withText('x')]).single.patches, hasLength(2));
  });

  testWidgets('labels take the largest size that fits, and Korean breaks only between words', (tester) async {
    const style = TextStyle(fontSize: 14);
    const sentence = '이번에는 정말로 늦지 않을 거라고 약속했잖아';
    final big = TranslationLabelFit.fitted(sentence, const Size(200, 120), style: style, maximum: 25)!;
    final small = TranslationLabelFit.fitted(sentence, const Size(120, 60), style: style, maximum: 25)!;
    expect(big.fontSize, greaterThan(small.fontSize), reason: 'The size follows the balloon, not one fixed size');
    for (final (fit, width) in [(big, 200.0), (small, 120.0)]) {
      expect(fit.size.width, lessThanOrEqualTo(width + 0.5));
      expect(fit.text.replaceAll('\n', ' '), sentence, reason: 'Lines break only where the words already part');
    }
    expect(small.size.height, lessThanOrEqualTo(60));

    // A tall, narrow column (vertical Japanese) is laid out across instead of a letter per line.
    final column = TranslationLabelFit.place(sentence, const Rect.fromLTWH(180, 40, 24, 220), page: const Size(400, 600), style: style);
    expect(column.frame.width, greaterThan(24));
    expect(column.fontSize, greaterThanOrEqualTo(TranslationLabelFit.readable));
    expect(column.text.replaceAll('\n', ' '), sentence);
  });

  testWidgets('a label whose text cannot fit still shows all of it at the smallest size, never smaller', (tester) async {
    const text = '아주아주아주아주아주아주긴한단어가들어있는문장입니다';
    final label = TranslationLabelFit.place(text, const Rect.fromLTWH(10, 10, 30, 12), page: const Size(400, 600), style: const TextStyle(fontSize: 14));
    expect(label.fontSize, TranslationLabelFit.minimum);
    expect(label.text, text);
    expect(label.size.width, greaterThan(30), reason: 'It spreads past the tiny box instead of a letter per line');

    // English in a narrow column keeps whole words and is laid out across.
    final english = TranslationLabelFit.place(
      'I promise I will not be late this time',
      const Rect.fromLTWH(180, 30, 24, 210),
      page: const Size(400, 600),
      style: const TextStyle(fontSize: 14),
    );
    expect(english.text.split('\n').every((line) => line.split(' ').every(['I', 'promise', 'will', 'not', 'be', 'late', 'this', 'time'].contains)), isTrue);
    expect(english.frame.width, greaterThan(24));
  });

  test('AI translation style keeps text readable and opacity in range', () {
    const plain = TranslationStyle();
    expect(plain.fill, const Color(0xFFFFFFFF));
    expect(plain.text, const Color(0xFF000000));
    final preferences = MemoryPreferences({TranslationStyle.backgroundKey: 'black', TranslationStyle.opacityKey: 0.1});
    final dark = TranslationStyle.stored(preferences);
    expect(dark.opacity, TranslationStyle.minimumOpacity, reason: 'Too clear to read is raised to the lowest allowed');
    expect(dark.text, const Color(0xFFFFFFFF), reason: 'Text turns white on black');
    final unknown = TranslationStyle.stored(MemoryPreferences({TranslationStyle.backgroundKey: 'unknown', TranslationStyle.opacityKey: 2}));
    expect(unknown.background, TranslationBackground.white);
    expect(unknown.opacity, 1);
  });

  test('preferred language follows the system among work languages', () {
    expect(PreferredWorkLanguage.systemLanguage('ko-KR'), 'korean');
    expect(PreferredWorkLanguage.systemLanguage('ja'), 'japanese');
    expect(PreferredWorkLanguage.systemLanguage('en-US'), 'english');
    expect(PreferredWorkLanguage.systemLanguage('fr_FR'), 'english', reason: 'Other system languages fall back to English');
  });

  test('without the AI model the quick translation stays and AI translation cannot be on', () async {
    aiStatus = AITranslationModel.unavailable;
    AITranslationModel.status = AITranslationModel.unavailable;
    final source = FixtureContentSource();
    final gallery = await source.gallery(1001);
    final images = PageImageStore(source: source, allowsPrefetch: () => false);
    final session = ReaderTranslationSession(MemoryPreferences())..toggle();
    session.follow(gallery, index: 0, count: 1, images: images);
    await settle(session);
    expect(session.balloons(gallery.pages[0].hash)?.single.text, '번역 1');
    expect(refines, isEmpty);
    expect(ReaderPreferences.continuousTranslation, isFalse, reason: 'Off without the model, whatever was chosen');
  });

  test('standard translation follows turned pages without the AI model rewriting them', () async {
    final source = FixtureContentSource();
    final gallery = await source.gallery(1001);
    final images = PageImageStore(source: source, allowsPrefetch: () => false);
    final session = ReaderTranslationSession(MemoryPreferences())..toggle(ai: false);
    addTearDown(session.dispose);
    expect(session.usesAI, isFalse);

    session.follow(gallery, index: 0, count: 1, images: images);
    await settle(session);
    expect(session.balloons(gallery.pages[0].hash)?.single.text, '번역 1');
    session.follow(gallery, index: 1, count: 1, images: images);
    await settle(session);
    expect(session.balloons(gallery.pages[1].hash), isNotNull, reason: 'The next page is translated as the page turns');
    expect(refines, isEmpty, reason: 'Standard translation never asks the AI model, even where it is installed');

    // Switching to AI does not show the standard results as if the model had written them.
    session
      ..stop()
      ..toggle();
    expect(session.usesAI, isTrue);
    expect(session.balloons(gallery.pages[0].hash), isNull);
  });

  test('the mode switch offers AI only where the on-device AI model is', () {
    AITranslationModel.status = AITranslationModel.unavailable;
    expect(ReaderTranslationModes.available, [ReaderTranslationMode.standard, ReaderTranslationMode.off]);
    AITranslationModel.status = AITranslationModel.available;
    expect(ReaderTranslationModes.available, ReaderTranslationMode.values);
  });

  test('pages read ahead together share one batch call (ChatTests.testPagesReadAheadShareOneBatchCall)', () async {
    final sent = <(String, Map<String, Object?>)>[];
    final transport = _ServerTransport((request) {
      final body = jsonDecode(utf8.decode(request.body!)) as Map<String, Object?>;
      sent.add((request.url.path, body));
      return (
        200,
        jsonEncode({
          'results': [
            {'translations': ['다섯'], 'cached': false, 'id': 'a5'},
            {'error': 'refused'},
          ],
          'pages': {'weekly': 200, 'weeklyLeft': 190, 'resetsAt': '2026-12-13T15:00:00Z'},
        }),
      );
    });
    final cloud = CloudTranslator(
      chat: ChatClient(base: Uri.parse('https://chat.test/'), transport: transport),
      credentials: MemoryChatCredentials(token: 'dev.tok'),
      key: CloudTranslationKey(MemorySecretStore()),
    );
    CloudTranslationRequest page(int index, String line) => CloudTranslationRequest(
      lines: [line],
      target: 'ko',
      work: 77,
      page: index,
      context: index == 4 ? const [('前', '앞')] : const [],
    );
    final batch = ReaderCloudBatch(const [4, 5, 6], cloud);
    expect(batch.includes(4), isTrue);
    batch.leave(6);
    final four = batch.answer(4, page(4, 'ご'));
    expect(sent, isEmpty, reason: 'waits for page 5');
    expect(batch.includes(4), isFalse);
    final five = batch.answer(5, page(5, 'ろく'));
    final (first, second) = (await four, await five);
    expect(first?.lines, ['다섯']);
    expect(first?.id, 'a5');
    expect(second?.error?.kind, CloudTranslationFailure.refused);
    final (path, body) = sent.single;
    expect(path, '/v1/translate/batch');
    expect(body['pages'], [
      {'lines': ['ご'], 'page': 4},
      {'lines': ['ろく'], 'page': 5},
    ]);
    expect(body.containsKey('lines'), isFalse);
    expect(body['work'], 77);
    expect((body['context'] as List).single, {'source': '前', 'translation': '앞'});
    expect(cloud.status?.pages?.weeklyLeft, 190);

    // A page left alone in its batch is asked for on its own.
    final lone = ReaderCloudBatch(const [8, 9], cloud);
    lone.leave(9);
    expect(await lone.answer(8, page(8, 'はち')), isNull);
    expect(sent, hasLength(1));
  });
}

class _ServerTransport implements ChatTransport {
  _ServerTransport(this.respond);
  final (int, String) Function(ChatHttpRequest request) respond;

  @override
  Future<(int, List<int>)> data(ChatHttpRequest request) async {
    final (status, body) = respond(request);
    return (status, utf8.encode(body));
  }

  @override
  Future<(int, Stream<List<int>>)> stream(ChatHttpRequest request) async => (404, const Stream<List<int>>.empty());
}
