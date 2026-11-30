// Translation mode from native-ios/TEGNAL/Presentation/Content/ReaderPageTranslation.swift: the
// visible spread first, then the next, with replies tied to the current page.

import 'dart:async';
import 'dart:io';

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

  test('notes the model adds, such as [[윙크]], are removed and a note alone shows nothing', () {
    String? clean(String reply, [String source = 'ねえ']) => ImageTranslation.cleanReply(reply, source: source);
    expect(clean('[[윙크]]'), '');
    expect(clean('*윙크*'), '');
    expect(clean('(웃음)'), '');
    expect(clean('SKIP'), '');
    expect(clean('[[skip]]'), '');
    expect(clean('[[윙크]] 있잖아'), '있잖아');
    expect(clean('있잖아 (웃음)'), '있잖아');
    expect(clean('【한숨】 정말이지…'), '정말이지…');
    expect(clean('그건 （비밀）이야', 'それは（秘密）だよ'), '그건 （비밀）이야', reason: 'A bracket the original uses stays');
    expect(clean('[오류]'), isNull);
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
    const region = TranslatedRegion(
      text: 'dialogue', left: .25, top: .5, width: .5, height: .25,
      placement: Rect.fromLTWH(.25, .5, .5, .25),
    );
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
}
