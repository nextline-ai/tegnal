import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/video/tube_client.dart';
import 'package:tegnal/core/video/video_models.dart';
import 'package:tegnal/core/video/video_playback.dart';
import 'package:tegnal/core/video/video_site_clients.dart';
import 'package:tegnal/core/video/video_sources.dart';
import 'package:tegnal/presentation/video/video_kit.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => VideoSources.select(null));

  test('lists read with the website chosen now, not the reader a playing video keeps', () {
    const scripted = VideoSite(id: 's', name: 'S', baseURL: 'https://scripted.example', engine: VideoEngine.scripted);
    const hydrated = VideoSite(id: 'h', name: 'H', baseURL: 'https://hydrated.example', engine: VideoEngine.hydrated);
    // A video from the tube website is still playing from another screen: the player keeps its reader.
    VideoPlayback.shared.source = TubeClient.shared;
    VideoSources.select(scripted);
    expect(VideoRouter.shared.source, isA<ScriptedClient>());
    VideoSources.select(hydrated);
    expect(VideoRouter.shared.source, isA<HydratedClient>());
    VideoSources.select(null);
    expect(VideoRouter.shared.source, same(TubeClient.shared));
  });
}
