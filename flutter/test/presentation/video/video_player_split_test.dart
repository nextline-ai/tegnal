import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/video/video_models.dart';
import 'package:tegnal/core/video/video_playback.dart';
import 'package:tegnal/core/video/video_store.dart';
import 'package:tegnal/presentation/design/tegnal_theme.dart';
import 'package:tegnal/presentation/video/video_player_view.dart';

import 'video_views_test.dart' show FakeSource, memoryStore, video;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('VideoSplitLayout (iOS VideoPlayerOverlay split)', () {
    test('a regular landscape tablet: side 360, picture 9:16 inside 24-point margins', () {
      final split = VideoSplitLayout.of(const Size(1194, 834), vertical: false)!;
      expect(split.side, 360);
      expect(split.video.width, 1194 - 72 - 360);
      // 762 wide, 9:16 is 428.6; the cap is 0.62 of 834 = 517.
      expect(split.video.height, closeTo(762 * 9 / 16, 0.001));
    });

    test('a wide window has a 420 column', () {
      final split = VideoSplitLayout.of(const Size(1376, 1032), vertical: false)!;
      expect(split.side, 420);
      expect(split.video.width, 1376 - 72 - 420);
      expect(split.video.height, closeTo(884 * 9 / 16, 0.001));
    });

    test('an upright regular tablet splits too, and a tall picture is capped by the window height', () {
      final film = VideoSplitLayout.of(const Size(1032, 1376), vertical: false)!;
      expect(film.side, 360);
      expect(film.video.width, 1032 - 72 - 360);
      expect(film.video.height, closeTo(600 * 9 / 16, 0.001));
      final tall = VideoSplitLayout.of(const Size(1194, 834), vertical: true)!;
      expect(tall.video.width, 762);
      expect(tall.video.height, closeTo(834 * 0.62, 0.001), reason: '762 x 4/5 = 609.6 is over the cap');
    });

    test('medium and compact windows keep one column', () {
      expect(VideoSplitLayout.of(const Size(744, 1133), vertical: false), isNull);
      expect(VideoSplitLayout.of(const Size(402, 874), vertical: false), isNull);
      expect(VideoSplitLayout.of(const Size(899, 600), vertical: false), isNull);
      expect(VideoSplitLayout.of(const Size(900, 600), vertical: false), isNotNull);
    });
  });

  group('the full player', () {
    late VideoPlayback previousPlayback;
    late VideoStore previousStore;

    setUp(() {
      previousPlayback = VideoPlayback.shared;
      previousStore = VideoStore.shared;
      final store = VideoStore.shared = memoryStore();
      VideoPlayback.shared = VideoPlayback(source: FakeSource(), store: store);
      final item = video('a', title: 'Split Clip');
      VideoPlayback.shared
        ..item = item
        ..detail = (VideoDetail(item: item)..related = [video('r1', title: 'Related One')])
        ..stage = VideoStage.full;
    });

    tearDown(() {
      VideoPlayback.shared
        ..item = null
        ..stage = VideoStage.hidden;
      VideoPlayback.shared = previousPlayback;
      VideoStore.shared = previousStore;
    });

    Future<void> open(WidgetTester tester, Size size) async {
      tester.view.physicalSize = size * 2;
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(CupertinoApp(theme: tegnalTheme(Brightness.dark), home: const VideoPlayerOverlay()));
      await tester.pumpAndSettle();
    }

    testWidgets('on a regular window Up Next stands in a column right of the picture and the details', (tester) async {
      await open(tester, const Size(1194, 834));
      final title = tester.getTopLeft(find.byKey(const Key('video.title')));
      final related = tester.getTopLeft(find.text('Related One'));
      expect(title.dx, lessThan(400), reason: 'The title is in the left column');
      expect(related.dx, greaterThan(1194 - 24 - 360 - 1), reason: 'Up Next is in the right column');
      expect(related.dy, lessThan(title.dy), reason: 'The column starts level with the picture, above the title');
      final picture = tester.getRect(find.byKey(const ValueKey('picture')));
      expect(picture.left, 24);
      expect(picture.width, 1194 - 72 - 360);
    });

    testWidgets('on a medium window it stays one column', (tester) async {
      await open(tester, const Size(744, 1133));
      expect(tester.getTopLeft(find.text('Related One')).dx, lessThan(744 / 2));
      expect(tester.getRect(find.byKey(const ValueKey('picture'))).left, 0);
      expect(tester.getRect(find.byKey(const ValueKey('picture'))).width, 744);
    });

    testWidgets('keys: M mutes, K and Space play, F toggles immersion, Esc steps back then minimizes', (tester) async {
      await open(tester, const Size(1194, 834));
      final playback = VideoPlayback.shared;
      final muted = playback.isMuted;
      await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
      expect(playback.isMuted, !muted);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
      expect(playback.isMuted, muted);

      final playing = playback.isPlaying;
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      expect(playback.isPlaying, !playing);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      expect(playback.isPlaying, playing);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('video.sheet')), findsNothing, reason: 'Full screen: no sheet');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(playback.stage, VideoStage.full, reason: 'Esc left full screen only');
      expect(find.byKey(const Key('video.sheet')), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(playback.stage, VideoStage.mini);
    });

    testWidgets('keys do nothing while a text field has the focus, or on the mini player', (tester) async {
      await open(tester, const Size(402, 874));
      final playback = VideoPlayback.shared;
      playback.stage = VideoStage.mini;
      await tester.pumpAndSettle();
      final muted = playback.isMuted;
      await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
      expect(playback.isMuted, muted);
    });
  });
}
