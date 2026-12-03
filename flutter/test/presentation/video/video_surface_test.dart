import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/censor/censor_settings.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/core/video/video_playback.dart';
import 'package:tegnal/presentation/video/video_feed.dart' show VideoPreviewer;
import 'package:tegnal/presentation/video/video_player_view.dart';
import 'package:video_player/video_player.dart' as vp;

/// A controller that never reaches a platform player: the test sets its value by hand.
class _StandInController extends vp.VideoPlayerController {
  _StandInController() : super.networkUrl(Uri.parse('https://video.invalid/stream.m3u8'));

  void ready(Size size) => value = vp.VideoPlayerValue(duration: const Duration(minutes: 1), size: size, isInitialized: true);
}

void main() {
  late VideoPlayback previous;

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    previous = VideoPlayback.shared;
    VideoPlayback.shared = VideoPlayback();
  });

  tearDown(() => VideoPlayback.shared = previous);

  Future<void> pump(WidgetTester tester) => tester.pumpWidget(
    const Directionality(
      textDirection: TextDirection.ltr,
      child: Center(child: SizedBox(width: 400, height: 225, child: VideoSurface())),
    ),
  );

  testWidgets('the picture appears once the stream is ready, though the surface was built before it', (tester) async {
    await pump(tester);
    expect(find.byType(vp.VideoPlayer), findsNothing);

    // The player gets its controller while the surface is already on screen (the stream is still being read)...
    final controller = _StandInController();
    VideoPlayback.shared
      ..controller = controller
      ..notifyListeners();
    await tester.pump();
    expect(find.byType(vp.VideoPlayer), findsNothing);

    // ...and the controller becomes ready later: the picture must show without the surface being built again from above.
    controller.ready(const Size(1920, 1080));
    await tester.pump();
    expect(find.byType(vp.VideoPlayer), findsOneWidget);
    expect(tester.getSize(find.byType(vp.VideoPlayer)), const Size(1920, 1080));
  });

  testWidgets('a new controller (next video, other picture size) replaces the old picture', (tester) async {
    final first = _StandInController()..ready(const Size(1280, 720));
    VideoPlayback.shared.controller = first;
    await pump(tester);
    expect(tester.widget<vp.VideoPlayer>(find.byType(vp.VideoPlayer)).controller, same(first));

    final second = _StandInController()..ready(const Size(854, 480));
    VideoPlayback.shared
      ..controller = second
      ..notifyListeners();
    await tester.pump();
    expect(tester.widget<vp.VideoPlayer>(find.byType(vp.VideoPlayer)).controller, same(second));
  });

  testWidgets('a ready stream that has not told its size is shown in the film shape, not at 0 x 0', (tester) async {
    VideoPlayback.shared.controller = _StandInController()..ready(Size.zero);
    await pump(tester);
    final size = tester.getSize(find.byType(vp.VideoPlayer));
    expect(size.isEmpty, isFalse);
    expect(size.width / size.height, closeTo(16 / 9, 0.01));
  });

  group('with Censor on', () {
    CensorState? previousCensor;
    setUp(() => previousCensor = CensorState.shared);
    tearDown(() => CensorState.shared = previousCensor);

    CensorState censor(bool on) => CensorState.shared = CensorState(MemoryPreferences({CensorSettings.enabledKey: on}));

    testWidgets('the surface draws no frames while the sound plays on, and draws them again once Censor is off', (tester) async {
      final state = censor(true);
      VideoPlayback.shared = VideoPlayback();
      final controller = _StandInController()..ready(const Size(1920, 1080));
      VideoPlayback.shared.controller = controller;
      expect(VideoPlayback.shared.soundOnly, isTrue);
      await pump(tester);
      expect(find.byType(vp.VideoPlayer), findsNothing, reason: "the video's texture is never attached");
      expect(find.byType(VideoSoundOnlyCover), findsOneWidget);
      expect(VideoPlayback.shared.controller, same(controller), reason: 'the player keeps its sound');

      state.settings = CensorSettings();
      await tester.pump();
      expect(find.byType(VideoSoundOnlyCover), findsNothing);
      expect(find.byType(vp.VideoPlayer), findsOneWidget);
    });

    test('no preview clip plays and the picture never floats', () {
      censor(true);
      expect(VideoPreviewer.allowed, isFalse);
      expect(VideoPlayback().canPictureInPicture, isFalse);
    });
  });
}
