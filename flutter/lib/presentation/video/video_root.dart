import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';

import '../../core/censor/censor_settings.dart';
import '../../core/support/l10n.dart';
import '../../core/video/video_downloads.dart';
import '../../core/video/video_models.dart';
import '../../core/video/video_playback.dart';
import '../../core/video/video_sources.dart';
import '../../core/video/video_store.dart';
import '../../core/video/video_thumbnail_cache.dart';
import '../booru/booru_settings_views.dart';
import '../chat/chat_area_views.dart';
import '../chat/chat_views.dart';
import '../content/reading_queue_views.dart' show ReadingQueueDropPanel, ReadingQueuePlayButton, readingQueueBarHeight;
import '../design/app_sheet.dart';
import '../design/glass.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import '../library/folders_view.dart' show ContentUnavailable;
import '../navigation/app_header.dart';
import '../navigation/app_state.dart';
import '../navigation/root_tab_view.dart';
import '../navigation/tab_navigator.dart';
import '../settings/settings_rows.dart';
import '../settings/website_setup.dart';
import '../../core/content/content_environment.dart';
import '../../core/booru/booru_store.dart';
import 'video_downloads_view.dart';
import 'video_feed.dart';
import 'video_kit.dart';
import 'video_library_view.dart';
import 'video_player_view.dart';
import 'video_sites_view.dart';
import '../design/symbols.dart';
import 'video_tags_view.dart';
import '../taste/recap/recap_home_view.dart';
import '../taste/taste_context.dart';
import '../../core/taste/taste_models.dart';
import '../settings/settings_split.dart';

/// Video mode: the tabs every library has, with the player over them (`VideoRootView`).
class VideoRootPages {
  VideoRootPages({
    required this.state,
    required this.settings,
    required this.safeMode,
    required this.content,
    this.booru,
    this.importLinks,
    this.taste,
    Future<void> Function()? syncLibrary,
  }) {
    // Saved's pull to refresh syncs the library too, where the app syncs it.
    VideoSavedView.syncLibrary = syncLibrary;
    final router = VideoRouter.shared;
    router.state = state;
    router.feedBuilder = (title, request) => VideoFeedView(title: title, request: request, isActive: () => _active);
    router.showQueue = _showQueue;
    router.connect = (context) =>
        (WebsiteConnect.open ?? (context) => showWebsiteConnectionEditor(context, content: content, state: state, booru: booru))(context);
    VideoCategoriesRoute.builder = () => const VideoCategoriesView();
    installVideoDownloadsAndAccount();
    _wire();
    // Another website chosen: its own reader takes over.
    _siteID = VideoStore.shared.selectedSite?.id;
    VideoStore.shared.addListener(_siteChanged);
    state.addListener(_stateChanged);
    _playback.addListener(_syncPreviews);
    // Censor on: a clip already playing in a list stops; none starts while it stays on.
    CensorState.shared?.addListener(_censorChanged);
    _lifecycle = AppLifecycleListener(
      onStateChange: (value) {
        _foreground = value == AppLifecycleState.resumed;
        // Another mode, the home scene or the app switcher: the video stops unless it floats in its own window.
        if (value == AppLifecycleState.paused || value == AppLifecycleState.hidden) _playback.leftScreen();
        if (_foreground) unawaited(VideoNetwork.refresh());
        _syncPreviews();
      },
    );
    unawaited(VideoNetwork.refresh());
    unawaited(VideoPlayback.checkPictureInPicture());
  }

  final AppState state;
  final BooruSettingsDependencies settings;
  final bool Function() safeMode;
  final ContentEnvironment content;
  final BooruStore? booru;
  final Widget Function()? importLinks;

  /// What recaps read and open; video mode's recap is built from its own library.
  final TasteContext? taste;
  late final AppLifecycleListener _lifecycle;
  bool _foreground = true;
  AppMode _mode = AppMode.manga;
  bool _wasSafe = false;

  VideoPlayback get _playback => VideoPlayback.shared;
  bool get _active => state.mode == AppMode.video;

  String? _siteID;

  void _siteChanged() {
    final id = VideoStore.shared.selectedSite?.id;
    if (id == _siteID) return;
    _siteID = id;
    _wire();
  }

  /// Hands the chosen website's reader to the player, downloads, previews and picture refresh. A made-up
  /// source (fixtures, tests) is no website's reader and stays as it is; a video still playing from another
  /// screen keeps its reader until it closes.
  void _wire() {
    final current = _playback.source;
    final source = current is VideoSiteClient ? VideoSources.current : current;
    if (_playback.host == VideoHost.videoMode || _playback.item == null) _playback.source = source;
    VideoDownloads.shared.source = source;
    VideoPreviewer.shared.headers = source.playbackHeaders;
    _syncPreviews();
    // A saved or watched video whose picture address has gone stale gets a fresh one from its page.
    final store = VideoStore.shared;
    VideoThumbnailCache.shared
      ?..refresh = (item) async {
        if (!store.holds(item)) return null;
        try {
          return (await source.detail(item.key)).item.thumbnailURL;
        } on Object {
          return null;
        }
      }
      // A library video keeps its picture once it loads, even one that came from another device.
      ..holds = store.holds;
    // A video saved by hand without its tags has its own page read once, so search finds it by them.
    store.readPage = (item) async {
      try {
        return await source.detail(item.key);
      } on Object {
        return null;
      }
    };
  }

  void dispose() {
    VideoStore.shared.removeListener(_siteChanged);
    state.removeListener(_stateChanged);
    _playback.removeListener(_syncPreviews);
    CensorState.shared?.removeListener(_censorChanged);
    _lifecycle.dispose();
  }

  void _censorChanged() {
    if (CensorState.shared?.enabled ?? false) {
      VideoPreviewer.shared.stop();
    } else {
      VideoPreviewer.shared.schedule();
    }
  }

  void _stateChanged() {
    if (state.mode != _mode) {
      _mode = state.mode;
      if (!_active) _playback.leftScreen();
    }
    final safe = safeMode();
    if (safe && !_wasSafe) _playback.close();
    _wasSafe = safe;
    _syncPreviews();
  }

  // Lists stop previewing while a video plays, in the full player or the small one, so the clips never take the network
  // or a decoder from it.
  void _syncPreviews() => VideoPreviewer.shared.suspended =
      !_active || !_foreground || _playback.stage == VideoStage.full || (_playback.stage == VideoStage.mini && _playback.isPlaying);

  void _showQueue() {
    final context = VideoRouter.shared.explore.currentContext ?? VideoRouter.shared.library.currentContext;
    if (context == null) return;
    showAppSheet<void>(context, grabber: true, builder: (context, controller) => VideoQueueView(scrollController: controller));
  }

  bool _isActive(AppTab tab) => _active && state.tab == tab;

  /// A tab's root. Safe Mode shows only all-ages images, so it hides the videos; with no video website
  /// connected yet the tab shows the same way in as the other libraries.
  Widget _tab(String title, WidgetBuilder build) => ListenableBuilder(
    listenable: VideoStore.shared,
    builder: (context, _) {
      if (safeMode()) return _SafeModeHidden(state: state, title: title);
      if (VideoStore.shared.sites.isEmpty) {
        return ColoredBox(
          color: TegnalColors.background.resolveFrom(context),
          child: Stack(
            children: [
              Positioned.fill(
                child: WebsiteSetupView(
                  content: content,
                  state: state,
                  booru: booru,
                  importLinks: importLinks?.call(),
                  topInset: rootContentTop(context),
                  bottomInset: tabBarClearance(context),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                child: RootHeader(title: L10n.text(title), state: state),
              ),
            ],
          ),
        );
      }
      // Each website's lists start afresh.
      return KeyedSubtree(key: ValueKey(VideoStore.shared.selectedSite?.id), child: build(context));
    },
  );

  Map<AppTab, Widget> pages() => {
    AppTab.folders: TabNavigator(
      key: ValueKey('video.folders.${safeMode()}'),
      navigatorKey: VideoRouter.shared.library,
      active: _isActive(AppTab.folders),
      builder: (context) => _tab('Saved', (context) => const VideoSavedView()),
    ),
    AppTab.works: TabNavigator(
      key: ValueKey('video.works.${safeMode()}'),
      navigatorKey: VideoRouter.shared.explore,
      active: _isActive(AppTab.works),
      builder: (context) => _tab('Explore', (context) => VideoFeedView(request: VideoFeedView.exploring(), isActive: () => _active)),
    ),
    AppTab.artists: TabNavigator(
      key: ValueKey('video.artists.${safeMode()}'),
      navigatorKey: VideoRouter.shared.tags,
      active: _isActive(AppTab.artists),
      builder: (context) => _tab('Tags', (context) => const VideoTagsView()),
    ),
    AppTab.settings: SettingsSplitHost(
      state: state,
      active: _isActive(AppTab.settings),
      builder: (context) => BooruMoreView(
        dependencies: settings,
        video: (context) => [
          // First, as in the other modes: which websites video mode reads.
          ListenableBuilder(
            listenable: VideoStore.shared,
            builder: (context, _) => SettingsLinkRow(
              title: L10n.text('Website Connection'),
              symbol: (color) => ServerRackSymbol(color: color),
              tile: SystemColors.blue,
              value: VideoStore.shared.selectedSite?.name,
              onTap: () => Navigator.of(context).push(CupertinoPageRoute<void>(builder: (_) => const VideoSitesView())),
            ),
          ),
          SettingsLinkRow(
            title: L10n.text('Video Playback'),
            icon: CupertinoIcons.play_rectangle_fill,
            tile: SystemColors.orange,
            onTap: () => Navigator.of(context).push(CupertinoPageRoute<void>(builder: (_) => const VideoSettingsView())),
          ),
          if (taste case final taste?)
            SettingsLinkRow(
              title: L10n.text('Recap'),
              symbol: (color) => BookPagesSymbol(color: color),
              tile: SystemColors.indigo,
              onTap: () => Navigator.of(context).push(
                CupertinoPageRoute<void>(
                  // Beside a split Settings list the page is its column's first, with nothing to go back to.
                  builder: (context) => RecapHomeView(
                    taste: taste,
                    mode: TasteMode.comics,
                    video: true,
                    onBack: Navigator.canPop(context) ? () => Navigator.of(context).pop() : null,
                  ),
                ),
              ),
            ),
          // The chatbots open as their own space over everything, as from image mode's settings.
          ChatSettingsRow(onTap: () => openChatArea(context, booru: settings.booru)),
        ],
      ),
    ),
    AppTab.insights: TabNavigator(
      key: ValueKey('video.insights.${safeMode()}'),
      navigatorKey: VideoRouter.shared.smart,
      active: _isActive(AppTab.insights),
      builder: (context) => _tab(
        'Smart',
        (context) => VideoSmartView(
          explore: () => state.tab = AppTab.works,
          // Recap, as the other modes' Smart tabs open it.
          recap: taste == null ? null : RecapEntryCard(taste: taste!, mode: TasteMode.comics, video: true),
        ),
      ),
    ),
  };

  /// What lists leave room for at their end: the bar above the tabs.
  double pageInset() => VideoBar.inset;

  Listenable get listenable => Listenable.merge([VideoStore.shared, _playback, VideoCarry.shared]);

  /// Up Next and the player, drawn above the tabs.
  Widget accessory(BuildContext context) {
    if (safeMode()) return const SizedBox.shrink();
    return Stack(
      children: [
        Positioned.fill(child: _QueueAccessory(hidden: state.tab == AppTab.settings)),
        if (_playback.host == VideoHost.videoMode) const Positioned.fill(child: VideoPlayerOverlay()),
        const Positioned.fill(child: _VideoCarryOverlay()),
      ],
    );
  }
}

class _SafeModeHidden extends StatelessWidget {
  const _SafeModeHidden({required this.state, required this.title});
  final AppState state;
  final String title;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: TegnalColors.background.resolveFrom(context),
    child: Stack(
      children: [
        Positioned.fill(
          child: Center(
            child: ContentUnavailable(
              icon: CupertinoIcons.eye_slash,
              title: L10n.text('Hidden in Safe Mode'),
              description: L10n.text('Safe Mode shows only all-ages images. Video Mode comes back when you turn it off in Settings.'),
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          child: RootHeader(title: L10n.text(title), state: state),
        ),
      ],
    ),
  );
}

/// What plays next, as a bar above the tabs while nothing is playing: the place, and the look, of
/// comics mode's Up Next. Once a video plays, the small player takes this place.
class _QueueAccessory extends StatefulWidget {
  const _QueueAccessory({required this.hidden});
  final bool hidden;

  @override
  State<_QueueAccessory> createState() => _QueueAccessoryState();
}

class _QueueAccessoryState extends State<_QueueAccessory> {
  int _count = VideoStore.shared.queue.length;
  bool _bounce = false;

  @override
  Widget build(BuildContext context) {
    final store = VideoStore.shared;
    final playback = VideoPlayback.shared;
    final count = store.queue.length;
    if (count > _count) {
      _bounce = true;
      Future<void>.delayed(const Duration(milliseconds: 180), () {
        if (mounted) setState(() => _bounce = false);
      });
    }
    _count = count;
    final next = store.queue.firstOrNull;
    final visible = !widget.hidden && playback.stage == VideoStage.hidden && next != null && VideoCarry.shared.carried == null;
    final label = TegnalColors.label.resolveFrom(context), secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return Stack(
      children: [
        Positioned(
          left: rootAccessoryInset(context),
          right: rootAccessoryInset(context),
          bottom: rootAccessoryBottom(context),
          child: IgnorePointer(
            ignoring: !visible,
            child: AnimatedSlide(
              offset: visible ? Offset.zero : const Offset(0, 0.4),
              duration: const Duration(milliseconds: 260),
              curve: Curves.easeOutCubic,
              child: AnimatedOpacity(
                opacity: visible ? 1 : 0,
                duration: const Duration(milliseconds: 200),
                child: next == null
                    ? const SizedBox(height: readingQueueBarHeight)
                    : Glass.capsule(
                        child: SizedBox(
                          height: readingQueueBarHeight,
                          child: Row(
                            children: [
                              Expanded(
                                child: Semantics(
                                  button: true,
                                  label: L10n.text('video.upNext'),
                                  value: L10n.text('%@ videos', ['$count']),
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () => VideoRouter.shared.showQueue?.call(),
                                    child: Padding(
                                      padding: const EdgeInsets.only(left: 14),
                                      child: Row(
                                        children: [
                                          AnimatedScale(
                                            scale: _bounce ? 1.12 : 1,
                                            duration: const Duration(milliseconds: 180),
                                            child: ClipRSuperellipse(
                                              borderRadius: BorderRadius.circular(12),
                                              child: SizedBox(width: 89, height: 50, child: VideoThumbnail(item: next)),
                                            ),
                                          ),
                                          const SizedBox(width: 10),
                                          Expanded(
                                            child: Column(
                                              mainAxisSize: MainAxisSize.min,
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  next.title,
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: TegnalType.style(15, weight: FontWeight.w600, color: label),
                                                ),
                                                Text(L10n.text('video.upNextCount', ['$count']), maxLines: 1, style: TegnalType.style(12, color: secondary)),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              Semantics(
                                button: true,
                                label: L10n.text('video.play'),
                                excludeSemantics: true,
                                child: ReadingQueuePlayButton(
                                  color: label,
                                  onTap: () {
                                    final item = store.popQueue();
                                    if (item != null) playback.open(item);
                                  },
                                ),
                              ),
                              const SizedBox(width: 10),
                            ],
                          ),
                        ),
                      ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The panel a carried video is let go on, with its card following the finger: comics mode's, worded for videos.
class _VideoCarryOverlay extends StatefulWidget {
  const _VideoCarryOverlay();

  @override
  State<_VideoCarryOverlay> createState() => _VideoCarryOverlayState();
}

class _VideoCarryOverlayState extends State<_VideoCarryOverlay> {
  final _panel = GlobalKey();
  final _area = GlobalKey();
  Offset _origin = Offset.zero;
  VideoItem? _shown;
  bool _wasOver = false;
  VideoCarry get _carry => VideoCarry.shared;

  @override
  void initState() {
    super.initState();
    _carry.addListener(_changed);
  }

  @override
  void dispose() {
    _carry.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (_carry.carried != null) {
      _shown = _carry.carried;
      WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
    }
    if (_carry.isOverDropZone != _wasOver) {
      _wasOver = _carry.isOverDropZone;
      if (_wasOver) HapticFeedback.selectionClick();
    }
    if (mounted) setState(() {});
  }

  void _measure() {
    final area = _area.currentContext?.findRenderObject() as RenderBox?;
    if (area != null && area.hasSize) {
      final origin = area.localToGlobal(Offset.zero);
      if (origin != _origin && mounted) setState(() => _origin = origin);
    }
    final box = _panel.currentContext?.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize) _carry.dropZone = box.localToGlobal(Offset.zero) & box.size;
  }

  @override
  Widget build(BuildContext context) {
    final active = _carry.carried != null, over = _carry.isOverDropZone;
    final item = _shown;
    final count = VideoStore.shared.queue.length;
    final inset = (MediaQuery.sizeOf(context).width - 560) / 2;
    final side = inset > 16 ? inset : 16.0;
    final location = _carry.location - _origin;
    return IgnorePointer(
      key: _area,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            left: side,
            right: side,
            bottom: rootAccessoryBottom(context) - 4,
            child: AnimatedSlide(
              offset: active ? Offset.zero : const Offset(0, 0.3),
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeOutCubic,
              child: AnimatedOpacity(
                opacity: active ? 1 : 0,
                duration: const Duration(milliseconds: 220),
                child: ReadingQueueDropPanel(
                  key: _panel,
                  over: over,
                  title: L10n.text(over ? 'video.releaseToUpNext' : 'video.dragToUpNext'),
                  count: count == 0 ? null : L10n.text('video.upNextCount', ['$count']),
                ),
              ),
            ),
          ),
          if (item != null)
            Positioned(
              left: location.dx,
              top: location.dy,
              child: FractionalTranslation(
                // Centred on the finger, even where that reaches past the screen's edge.
                translation: const Offset(-0.5, -0.5),
                child: AnimatedScale(
                  scale: active ? (over ? 0.82 : 1) : 0.3,
                  duration: const Duration(milliseconds: 300),
                  curve: Curves.easeOutBack,
                  child: AnimatedOpacity(
                    opacity: active ? 1 : 0,
                    duration: const Duration(milliseconds: 220),
                    child: _CarryCard(item: item),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The card a carried video shows: its picture beside its title, as a carried work shows its cover.
class _CarryCard extends StatelessWidget {
  const _CarryCard({required this.item});
  final VideoItem item;

  @override
  Widget build(BuildContext context) {
    final byline = VideoText.byline(item);
    return Container(
      width: 320,
      padding: const EdgeInsets.all(14),
      decoration: ShapeDecoration(
        color: const CupertinoDynamicColor.withBrightness(color: Color(0xFFFFFFFF), darkColor: Color(0xFF1C1C1E)).resolveFrom(context),
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(24),
          side: const BorderSide(color: Color(0x1FFFFFFF), width: 0.5),
        ),
        shadows: const [BoxShadow(color: Color(0x47000000), blurRadius: 24, offset: Offset(0, 12))],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRSuperellipse(
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(width: 142, height: 80, child: VideoThumbnail(item: item)),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.title,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TegnalType.style(17, weight: FontWeight.w600),
                ),
                if (byline.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    byline,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TegnalType.style(15, color: TegnalColors.secondaryLabel.resolveFrom(context)),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
