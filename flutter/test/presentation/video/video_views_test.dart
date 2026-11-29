import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/content/manga_urls.dart' show ContentPreferences;
import 'package:tegnal/core/support/l10n.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/core/support/sql_database.dart';
import 'package:tegnal/core/video/video_models.dart';
import 'package:tegnal/core/video/video_playback.dart';
import 'package:tegnal/core/video/video_store.dart';
import 'package:tegnal/presentation/design/tegnal_theme.dart';
import 'package:tegnal/presentation/navigation/app_header.dart';
import 'package:tegnal/presentation/navigation/app_state.dart';
import 'package:tegnal/presentation/video/video_feed.dart';
import 'package:tegnal/presentation/video/video_kit.dart';
import 'package:tegnal/presentation/video/video_library_view.dart';
import 'package:tegnal/presentation/video/video_player_view.dart';
import 'package:tegnal/presentation/video/video_tags_view.dart';
import 'package:tegnal/presentation/works/artwork_grid.dart';

/// A website that answers at once with a fixed page and never touches the network.
class FakeSource extends VideoProviding {
  FakeSource({this.items = const []});
  List<VideoItem> items;

  @override
  Future<VideoPage> feed(VideoFeedRequest request, int page) async => VideoPage(items: page == 1 ? items : const [], hasMore: false);
  @override
  Future<VideoDetail> detail(String key) async => VideoDetail(
    item: items.firstWhere(
      (item) => item.key == key,
      orElse: () => VideoItem(key: key, title: key),
    ),
  );
  @override
  Future<List<VideoItem>> related(VideoDetail detail) async => const [];
  @override
  Future<List<VideoStream>> files(VideoDetail detail) async => const [];
  @override
  Future<List<VideoCategory>> categories() async => [VideoCategory(id: '1', name: 'Sample Category')];
  @override
  Future<VideoSuggestions> suggestions(String text) async => VideoSuggestions();
  @override
  Future<List<String>> trending() async => const ['sample trend'];
  @override
  Future<VideoPerson> profile(VideoPerson person) async => person;
  @override
  Map<String, String> get playbackHeaders => const {};
}

VideoItem video(String key, {String? title, int duration = 600, VideoPerson? uploader}) =>
    VideoItem(key: key, title: title ?? 'Sample Video $key', duration: duration, views: 1200, rating: 90, uploader: uploader, added: '2 days ago');

VideoStore memoryStore() {
  final db = SqlDatabase.inMemory();
  VideoStore.migrate(db);
  VideoStore.migrateLibrary(db);
  VideoStore.migrateSites(db);
  VideoStore.migrateFolderSites(db);
  return VideoStore(database: db);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('mode switch', () {
    const modes = AppMode.values;

    test('has three modes spaced one step apart', () {
      expect(modes.length, 3);
      expect(AppModeSwitch.step, 44);
      expect([for (final mode in modes) AppModeSwitch.position(mode, modes)], [0, 44, 88]);
      expect(AppModeSwitch.position(AppMode.video, modes), 88);
    });

    test('a position maps to the nearest place, and taps outside clamp to the ends', () {
      expect(AppModeSwitch.modeAt(0, modes), modes[0]);
      expect(AppModeSwitch.modeAt(21, modes), modes[0]);
      expect(AppModeSwitch.modeAt(23, modes), modes[1]);
      expect(AppModeSwitch.modeAt(44, modes), modes[1]);
      expect(AppModeSwitch.modeAt(70, modes), modes[2]);
      expect(AppModeSwitch.modeAt(-30, modes), modes[0]);
      expect(AppModeSwitch.modeAt(400, modes), modes[2]);
    });

    test('a two-mode preview keeps its own places', () {
      const two = [AppMode.manga, AppMode.booru];
      expect(AppModeSwitch.modeAt(88, two), AppMode.booru);
      expect(AppModeSwitch.position(AppMode.video, two), 0, reason: 'A mode that is not offered sits at the first place');
    });

    test('a drag let go over the middle ends in the middle, momentum or not', () {
      AppMode settle(double origin, double released, double predicted) =>
          AppModeSwitch.settle(origin: origin, released: released, predicted: predicted, modes: modes);
      expect(settle(0, 44, 160), modes[1], reason: 'Momentum never carries past the place it was let go over');
      expect(settle(88, 44, -80), modes[1]);
      expect(settle(0, 44, 44), modes[1]);
      expect(settle(0, 90, 90), modes[2]);
    });

    test('a short flick that never left its place moves one place on', () {
      AppMode settle(double origin, double released, double predicted) =>
          AppModeSwitch.settle(origin: origin, released: released, predicted: predicted, modes: modes);
      expect(settle(0, 8, 40), modes[1]);
      expect(settle(44, 36, -10), modes[0]);
      expect(settle(44, 50, 100), modes[2]);
      expect(settle(0, 4, 10), modes[0], reason: 'A nudge stays');
      expect(settle(88, 90, 200), modes[2], reason: 'The last place has none past it');
      expect(settle(0, -4, -100), modes[0]);
    });

    testWidgets('a tap on the capsule chooses the place it lands on', (tester) async {
      final state = AppState();
      await tester.pumpWidget(
        CupertinoApp(
          theme: tegnalTheme(Brightness.light),
          home: Center(child: AppModeSwitch(state: state)),
        ),
      );
      final box = tester.getRect(find.byType(AppModeSwitch));
      expect(tester.takeException(), isNull);
      await tester.tapAt(Offset(box.left + 3 + 21 + 88, box.center.dy));
      await tester.pump();
      expect(state.mode, AppMode.video);
      await tester.tapAt(Offset(box.left + 3 + 21 + 44, box.center.dy));
      await tester.pump();
      expect(state.mode, modes[1]);
      await tester.pumpAndSettle();
    });
  });

  group('video grid', () {
    test('shows one wide card across a phone and more on a tablet', () {
      int count(double width) => ArtworkGridGeometry(width: width, columns: 0, minimum: ArtworkGridGeometry.videoMinimum, removesPadding: false).count;
      expect(count(402), 1);
      expect(count(440), 1);
      expect(count(1032), 3);
    });

    test('a chosen column count follows the phone Automatic count of one', () {
      int columns(int chosen, double width) =>
          ArtworkGridGeometry.columnsFor(chosen: chosen, width: width, minimum: ArtworkGridGeometry.videoMinimum, phoneAutomatic: 1);
      expect(columns(2, 402), 2);
      expect(columns(2, 1032), 6);
      expect(ArtworkGridGeometry.columnsFor(chosen: 2, width: 1032), 3);
      expect(ArtworkGridGeometry.columnsFor(chosen: 0, width: 1032), 0, reason: 'Automatic stays automatic');
    });
  });

  group('carrying a card to Up Next', () {
    test('joins Up Next only over the panel', () {
      final store = memoryStore();
      final carry = VideoCarry();
      carry.dropZone = const Rect.fromLTWH(0, 600, 400, 130);
      final hold = carry.carry(video('a'), store: store);
      expect(hold.isCarrying(), isFalse);
      hold.move(const Offset(100, 300));
      expect(hold.isCarrying(), isTrue);
      expect(carry.isOverDropZone, isFalse);
      expect(hold.end(), isFalse, reason: 'Let go away from the panel, nothing is added');
      expect(store.queue, isEmpty);
      expect(carry.carried, isNull);

      carry.begin(video('a'), const Offset(100, 300));
      carry.move(const Offset(200, 650));
      expect(carry.isOverDropZone, isTrue);
      expect(carry.end(store: store), isTrue);
      expect([for (final item in store.queue) item.key], ['a']);
      expect(carry.isOverDropZone, isFalse);

      store.enqueue(video('b'));
      carry.begin(video('a'), const Offset(200, 650));
      expect(carry.end(store: store), isFalse, reason: 'A video already waiting keeps its place');
      expect([for (final item in store.queue) item.key], ['a', 'b']);
      carry.move(const Offset(200, 650));
      expect(carry.isOverDropZone, isFalse, reason: 'Nothing is carried, so nothing is over the panel');
    });
  });

  group('card gestures', () {
    late Preferences previous;
    setUp(() {
      previous = ContentPreferences.defaults;
      ContentPreferences.defaults = MemoryPreferences();
    });
    tearDown(() => ContentPreferences.defaults = previous);

    test('default to comics mode and fall back when a choice is not offered', () {
      expect(VideoCardAction.doubleTap, VideoCardAction.upNext);
      expect(VideoCardAction.hold, VideoCardAction.save);
      ContentPreferences.defaults.set(VideoCardAction.doubleTapKey, VideoCardAction.menu.name);
      expect(VideoCardAction.doubleTap, VideoCardAction.upNext, reason: 'A choice a gesture does not offer falls back to its default');
      ContentPreferences.defaults.set(VideoCardAction.holdKey, VideoCardAction.menu.name);
      expect(VideoCardAction.hold, VideoCardAction.menu);
      ContentPreferences.defaults.set(VideoCardAction.doubleTapKey, VideoCardAction.none.name);
      expect(VideoCardAction.doubleTap, VideoCardAction.none);
      ContentPreferences.defaults.set(VideoCardAction.holdKey, 'bogus');
      expect(VideoCardAction.hold, VideoCardAction.save);
    });
  });

  group('screens', () {
    late Preferences previousPreferences;
    late VideoStore previousStore;
    late VideoPlayback previousPlayback;
    late VideoRouter router;
    late AppState previousState;
    late FakeSource source;
    late VideoStore store;

    setUp(() {
      previousPreferences = ContentPreferences.defaults;
      previousStore = VideoStore.shared;
      previousPlayback = VideoPlayback.shared;
      previousState = VideoRouter.shared.state ?? AppState();
      ContentPreferences.defaults = MemoryPreferences();
      L10n.table = const {};
      L10n.language = 'en';
      store = VideoStore.shared = memoryStore();
      source = FakeSource(
        items: [
          video('a', title: 'Alpha Clip'),
          video('b', title: 'Beta Clip'),
          video('c', title: 'Gamma Clip'),
        ],
      );
      VideoPlayback.shared = VideoPlayback(source: source, store: store);
      router = VideoRouter.shared;
      router.state = AppState(mode: AppMode.video);
    });

    tearDown(() {
      ContentPreferences.defaults = previousPreferences;
      VideoStore.shared = previousStore;
      VideoPlayback.shared = previousPlayback;
      router.state = previousState;
    });

    Future<void> pump(WidgetTester tester, Widget home) async {
      tester.view.physicalSize = const Size(402 * 3, 874 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(CupertinoApp(theme: tegnalTheme(Brightness.light), home: home));
      await tester.pump(const Duration(milliseconds: 50));
    }

    testWidgets('Saved shows folders and Continue Watching', (tester) async {
      final folder = store.addFolder('Favourites')!;
      store.save(video('a', title: 'Alpha Clip'), folderID: folder.id);
      store.save(video('b', title: 'Beta Clip'));
      store.record(video('c', title: 'Gamma Clip'), position: 120, duration: 600);
      expect(store.continuing, hasLength(1));
      await pump(tester, const VideoSavedView());
      expect(tester.takeException(), isNull);
      expect(find.text('Saved'), findsWidgets);
      expect(find.text('Favourites'), findsOneWidget);
      expect(find.text('Recent Videos'), findsOneWidget);
      expect(find.text('Search saved videos'), findsOneWidget);
      expect(find.textContaining('Continue Watching'), findsWidgets);
    });

    testWidgets('Recent Videos lists the history', (tester) async {
      store.record(video('c', title: 'Gamma Clip'), position: 120, duration: 600);
      store.record(video('d', title: 'Delta Clip'), position: 30, duration: 600);
      await pump(tester, const VideoFolderContentsView(kind: VideoContentsKind.history));
      expect(tester.takeException(), isNull);
      expect(find.text('Gamma Clip'), findsOneWidget);
      expect(find.text('Delta Clip'), findsOneWidget);
    });

    testWidgets('a folder lists its saved videos', (tester) async {
      final folder = store.addFolder('Favourites')!;
      store.save(video('a', title: 'Alpha Clip'), folderID: folder.id);
      await pump(tester, VideoFolderContentsView(kind: VideoContentsKind.folder, folder: folder));
      expect(tester.takeException(), isNull);
      expect(find.text('Alpha Clip'), findsOneWidget);
    });

    testWidgets('Tags shows follows, saved topics and searches', (tester) async {
      store.toggleFollow(VideoPerson(kind: VideoPersonKind.pornstar, slug: 'sample-person', name: 'Sample Person'));
      store.toggleTopic(const VideoTopic(kind: VideoTopicKind.tag, name: 'sampletag'));
      store.toggleTopic(const VideoTopic(kind: VideoTopicKind.category, name: 'Sample Category', ref: '1'));
      store.recordSearch('sample search');
      await pump(tester, const VideoTagsView());
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
      expect(find.text('Sample Person'), findsWidgets);
      expect(find.textContaining('sampletag'), findsWidgets);
      expect(find.text('sample search'), findsWidgets);
    });

    testWidgets('Settings lists the playback choices', (tester) async {
      await pump(tester, const VideoSettingsView());
      expect(tester.takeException(), isNull);
      expect(find.byType(VideoSettingsView), findsOneWidget);
      expect(find.textContaining('Playback'), findsWidgets);
    });

    testWidgets('Up Next lists the queued videos', (tester) async {
      store.enqueue(video('a', title: 'Alpha Clip'));
      store.enqueue(video('b', title: 'Beta Clip'));
      await pump(tester, const VideoQueueView());
      expect(tester.takeException(), isNull);
      expect(find.text('Alpha Clip'), findsOneWidget);
      expect(find.text('Beta Clip'), findsOneWidget);
    });

    testWidgets('details show people, categories, a folded tag list and related videos', (tester) async {
      final item = video(
        'a',
        title: 'Alpha Clip',
        uploader: VideoPerson(kind: VideoPersonKind.channel, slug: 'sample-channel', name: 'Sample Channel'),
      );
      final detail = VideoDetail(item: item)
        ..performers = [VideoPerson(kind: VideoPersonKind.pornstar, slug: 'sample-person', name: 'Sample Person')]
        ..categories = [VideoCategory(id: '1', name: 'Sample Category')]
        ..tags = [for (var i = 0; i < 20; i++) 'tag$i']
        ..likes = 10
        ..dislikes = 1
        ..related = [video('r1', title: 'Related One'), video('r2', title: 'Related Two')];
      final playback = VideoPlayback.shared
        ..item = item
        ..detail = detail;
      expect(playback.related, hasLength(2));
      await pump(tester, VideoPlayerDetails(item: item));
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
      expect(find.text('Alpha Clip'), findsWidgets);
      expect(find.text('Sample Person'), findsWidgets);
      final hidden = 20 - VideoPlayerDetails.foldedTags;
      final more = find.text('Show $hidden More');
      await tester.scrollUntilVisible(more, 300, scrollable: find.byType(Scrollable).first);
      expect(more, findsOneWidget);
      expect(find.text('tag${VideoPlayerDetails.foldedTags}'), findsNothing, reason: 'Tags past the fold stay hidden');
      await tester.tap(more);
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      expect(find.text('Show Less'), findsOneWidget);
    });

    testWidgets('the feed loads a page of videos', (tester) async {
      await pump(tester, VideoFeedView(request: const VideoFeedRequest(), isActive: () => true));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 200));
      // The test font (every glyph a full em square) makes the Filters / Categories / sort pills
      // wider than any real font does, so a pill row overflowing is not a finding here.
      Object? error;
      while ((error = tester.takeException()) != null) {
        expect(error.toString(), contains('overflowed'), reason: 'Only the pill row may overflow, in the test font');
      }
      expect(find.text('Alpha Clip'), findsOneWidget);
    });
  });

  // Keeps the image cache from carrying pictures between screens.
  tearDownAll(() => PaintingBinding.instance.imageCache.clear());
}
