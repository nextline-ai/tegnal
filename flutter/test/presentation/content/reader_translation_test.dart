// Translation mode from native-ios/TEGNAL/Presentation/Content/ReaderPageTranslation.swift: the
// visible spread first, then the next, with replies tied to the current page.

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
    expect(refines.first['lines'], ['ユウカ、行こう', '次の電車', 'スリッ', 'ポン', 'ギュッ']);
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
