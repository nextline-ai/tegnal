// The translation skeleton from native-ios/TEGNAL/Presentation/Content/ReaderTranslationSkeleton.swift and the steps
// ReaderPageTranslation.swift records (ReaderUXTests: testAITranslationShowsItsStepsOnlyOnThePageOnScreen,
// testSkeletonLinesFitTheLabelAndFollowTheLettering, testSkeletonKeepsTheGlowOnlyOnBalloonsBeingTranslated).

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/presentation/content/image_translation.dart';
import 'package:tegnal/presentation/content/reader_translation.dart';
import 'package:tegnal/presentation/content/reader_translation_skeleton.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('work.nextline.tegnal/translation');
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  const speech = Rect.fromLTWH(0.1, 0.6, 0.2, 0.3), effect = Rect.fromLTWH(0.6, 0.2, 0.1, 0.1);

  group('session', () {
    late Directory cache;
    late Completer<void> answer;
    late int notified;

    setUp(() {
      ReaderTranslationCache.shared.clear();
      AITranslationModel.status = AITranslationModel.available;
      cache = Directory.systemTemp.createTempSync('reader-skeleton');
      answer = Completer<void>();
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(paths, (call) async => cache.path);
      messenger.setMockMethodCallHandler(channel, (call) async {
        final arguments = call.arguments as Map<Object?, Object?>;
        if (call.method == 'aiStatus') return AITranslationModel.available;
        if (call.method == 'refine') {
          // The translator takes its time, so the page waits with its balloons in place.
          await answer.future;
          return {
            'balloons': [
              {'id': 1, 'text': '오늘은 날씨가 좋네요.'},
            ],
          };
        }
        final id = arguments['steps'];
        expect(id, isA<int>(), reason: 'AI translation listens to the page’s steps');
        Future<void> step(Map<String, Object?> message) =>
            messenger.handlePlatformMessage(channel.name, channel.codec.encodeMethodCall(MethodCall('translationStep', {'id': id, ...message})), (_) {});
        await step({
          'kind': 'blocks',
          'blocks': [
            [effect.left, effect.top, effect.width, effect.height],
            [speech.left, speech.top, speech.width, speech.height],
          ],
        });
        final region = {'text': '今日はいい天気', 'source': '今日はいい天気', 'left': 0.12, 'top': 0.62, 'width': 0.16, 'height': 0.26};
        await step({
          'kind': 'read',
          'regions': [region],
        });
        return {
          'regions': [region],
        };
      });
    });

    tearDown(() {
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(paths, null);
      messenger.setMockMethodCallHandler(channel, null);
      cache.deleteSync(recursive: true);
    });

    Future<void> waitUntil(bool Function() done) async {
      for (var i = 0; i < 300 && !done(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(done(), isTrue, reason: 'Timed out waiting for the reader state');
    }

    test('AI translation shows its steps only on the page on screen', () async {
      final session = ReaderTranslationSession(MemoryPreferences(), cache: ReaderTranslationCache())..toggle();
      addTearDown(session.dispose);
      notified = 0;
      session.addListener(() => notified++);
      Future<Uint8List> load() async => Uint8List(4);
      final ReaderTranslationJob page = (index: 0, key: 'page 1', load: load), next = (index: 1, key: 'page 2', load: load);

      session.followJobs([page], language: 'japanese', rtl: true);
      await waitUntil(() => session.progress(page.key)?.translating ?? false);
      final waiting = session.progress(page.key)!;
      expect(waiting.read.map((region) => region.text), ['今日はいい天気'], reason: 'What waits is what was read');
      expect(waiting.blocks, [speech, effect].reversed.toList()..sort((a, b) => a.top.compareTo(b.top)), reason: 'Blocks in reading order');
      expect(waiting.glowing, [speech], reason: 'Only the balloon being translated keeps its glow');
      expect(session.balloons(page.key), isNull);

      // Turning to the next page: the page being translated is finished, its steps no longer drawn.
      session.followJobs([next, page], language: 'japanese', rtl: true, visibleCount: 1);
      expect(session.isWorking(page.key), isTrue);
      expect(session.progress(page.key), isNull, reason: 'A page off screen draws nothing');
      // Back again: it shows where it is at once.
      session.followJobs([page], language: 'japanese', rtl: true);
      expect(session.progress(page.key)?.translating, isTrue);

      answer.complete();
      await waitUntil(() => session.balloons(page.key) != null);
      expect(session.progress(page.key), isNull, reason: 'The translation takes the steps’ place');
      expect(session.balloons(page.key)?.map((region) => region.text), ['오늘은 날씨가 좋네요.']);
      await waitUntil(() => !session.isWorkingAny);
      expect(session.progress(next.key), isNull, reason: 'A page read ahead off screen keeps its steps to itself');
      session.stop();
      expect(session.progress(page.key), isNull);
    });

    test('standard translation shows no steps', () async {
      answer.complete();
      final session = ReaderTranslationSession(MemoryPreferences(), cache: ReaderTranslationCache())..toggle(ai: false);
      addTearDown(session.dispose);
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final asked = <Object?>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'translate') asked.add((call.arguments as Map)['steps']);
        return {'regions': const []};
      });
      session.followJobs([(index: 0, key: 'page', load: () async => Uint8List(4))]);
      await waitUntil(() => !session.isWorkingAny && asked.isNotEmpty);
      expect(asked, [null]);
      expect(session.progress('page'), isNull);
    });
  });

  test('skeleton lines fit the label and follow the lettering', () {
    const tall = Rect.fromLTWH(100, 50, 40, 200);
    final lines = translationSkeletonLines(tall, characterHeight: 18);
    expect(lines, isNotEmpty);
    expect(lines.length, lessThanOrEqualTo(5));
    for (final line in lines) {
      expect(tall.inflate(0.5).contains(line.topLeft) && tall.inflate(0.5).contains(line.bottomRight), isTrue, reason: '$line inside $tall');
      expect(line.height, lessThanOrEqualTo(18 * 0.55 + 0.01));
      expect(line.center.dx, closeTo(tall.center.dx, 0.5));
    }
    final top = lines.first.top - tall.top, bottom = tall.bottom - lines.last.bottom;
    expect(top, closeTo(bottom, 1), reason: 'Centred like set text');
    expect(lines.last.width, lessThan(lines.first.width), reason: 'The last line runs short');
    expect(translationSkeletonLines(const Rect.fromLTWH(0, 0, 120, 14)).length, 1);
    expect(translationSkeletonLines(const Rect.fromLTWH(0, 0, 1, 1)), isEmpty);
  });

  test('blocks are put in reading order, right to left for a right-to-left work', () {
    const right = Rect.fromLTWH(0.6, 0.1, 0.2, 0.1), left = Rect.fromLTWH(0.1, 0.12, 0.2, 0.1), below = Rect.fromLTWH(0.4, 0.5, 0.2, 0.1);
    expect(ReaderTranslationProgress.ordered([below, left, right]), [right, left, below]);
    expect(ReaderTranslationProgress.ordered([below, left, right], rightToLeft: false), [left, right, below]);
  });

  Widget overlay({List<TranslatedRegion> regions = const [], ReaderTranslationProgress? progress, bool reduceMotion = false}) => MediaQuery(
    data: MediaQueryData(disableAnimations: reduceMotion),
    child: Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: SizedBox(
          width: 400,
          height: 600,
          child: ReaderTranslationOverlay(regions: regions, progress: progress),
        ),
      ),
    ),
  );

  testWidgets('the skeleton keeps the glow only on balloons being translated, and the translation fades in over it', (tester) async {
    var progress = const ReaderTranslationProgress(blocks: [speech, effect]);
    await tester.pumpWidget(overlay(progress: progress));
    ReaderTranslationOverlayState state() => tester.state(find.byType(ReaderTranslationOverlay));
    expect(state().glowingBlocks, 2, reason: 'One glow per block');
    await tester.pump(const Duration(milliseconds: 600));

    const read = TranslatedRegion(text: '今日', left: 0.12, top: 0.62, width: 0.16, height: 0.26);
    progress = progress.copyWith(read: [read], translating: true);
    await tester.pumpWidget(overlay(progress: progress));
    expect(state().glowingBlocks, 1, reason: 'The effect’s glow lets go');
    expect(state().waitingBalloons, 1);
    await tester.pump(const Duration(milliseconds: 300));

    // The translation comes: it fades in over the skeleton, which fades before it goes.
    await tester.pumpWidget(overlay(regions: [read.withText('오늘')]));
    expect(state().reveals, isTrue, reason: 'The translation fades in over its skeleton');
    expect(find.byType(CustomPaint), findsWidgets, reason: 'It fades before it goes');
    expect(find.text('오늘'), findsOneWidget);
    // The skeleton lies under the translation, so the new text shows over its fading bars.
    final layers = tester.widget<Stack>(find.descendant(of: find.byType(ReaderTranslationOverlay), matching: find.byType(Stack)).first).children;
    expect(layers.last, isA<TranslatedRegionsLayer>());
    expect(layers.first, isA<ExcludeSemantics>());
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 700));
    expect(state().isShowing, isFalse);
    expect(state().reveals, isFalse);
    expect(state().isTicking, isFalse, reason: 'Nothing runs once the page is done');
    expect(find.text('오늘'), findsOneWidget);
  });

  testWidgets('a translation already at hand shows at once, and a failed page lets its skeleton go', (tester) async {
    const read = TranslatedRegion(text: '今日', left: 0.12, top: 0.62, width: 0.16, height: 0.26);
    await tester.pumpWidget(overlay(regions: [read.withText('오늘')]));
    ReaderTranslationOverlayState state() => tester.state(find.byType(ReaderTranslationOverlay));
    expect(state().reveals, isFalse);
    expect(state().isTicking, isFalse);

    await tester.pumpWidget(overlay(progress: const ReaderTranslationProgress(blocks: [speech])));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpWidget(overlay());
    expect(state().reveals, isFalse);
    await tester.pump(const Duration(milliseconds: 400));
    expect(state().isTicking, isFalse);
    expect(state().glowingBlocks, 0);
  });

  testWidgets('with Reduce Motion nothing loops', (tester) async {
    await tester.pumpWidget(
      overlay(
        reduceMotion: true,
        progress: const ReaderTranslationProgress(
          blocks: [speech],
          read: [TranslatedRegion(text: '今日', left: 0.12, top: 0.62, width: 0.16, height: 0.26)],
        ),
      ),
    );
    ReaderTranslationOverlayState state() => tester.state(find.byType(ReaderTranslationOverlay));
    expect(state().isTicking, isTrue, reason: 'The blocks fade in');
    await tester.pump(const Duration(milliseconds: 1100));
    expect(state().isTicking, isFalse, reason: 'and then nothing moves');
    expect(state().glowingBlocks, 1);

    // A hot or power-saving phone too.
    await tester.pumpWidget(overlay(progress: const ReaderTranslationProgress(blocks: [effect], light: true)));
    await tester.pump(const Duration(milliseconds: 1100));
    expect(state().isTicking, isFalse);
    await tester.pumpWidget(overlay(progress: const ReaderTranslationProgress(blocks: [effect])));
    await tester.pump(const Duration(milliseconds: 1100));
    expect(state().isTicking, isTrue, reason: 'Otherwise the glow turns while it waits');
    await tester.pumpWidget(const SizedBox());
  });
}
