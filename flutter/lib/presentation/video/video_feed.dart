import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart' as vp;

import '../works/comics_tag_row.dart' show GridColumnsButton;
import '../booru/censor_settings_view.dart';
import '../../core/censor/censor_settings.dart';
import '../../core/content/gallery_content.dart' show PageJump;
import '../../core/content/manga_urls.dart' show ContentPreferences;
import '../../core/support/l10n.dart';
import '../../core/video/video_downloads.dart';
import '../../core/video/video_models.dart';
import '../../core/video/video_playback.dart';
import '../../core/video/video_sources.dart';
import '../../core/video/video_store.dart';
import '../content/feed_title_translation.dart';
import '../content/reading_queue_views.dart' show WorkHold, WorkCarry;
import '../design/context_menu.dart';
import '../design/glass.dart';
import '../design/symbols.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import '../design/on_screen_spinner.dart';
import '../library/folders_view.dart' show ContentUnavailable, anchorOf;
import '../navigation/app_header.dart';
import '../navigation/root_tab_view.dart';
import '../works/artwork_grid.dart';
import '../works/search_controls.dart';
import 'video_kit.dart';
import '../../core/usage/usage_ledger.dart';
import '../../core/usage/usage_recorder.dart';
import '../navigation/app_commands.dart';
import '../design/pointer_hover.dart';

/// One list of videos, read a page at a time as the person scrolls (`VideoFeedLoader`).
/// A tube website numbers the pages of its listings, searches and people's pages (`page=N`, as
/// its own pager links them), so any page is one request. Its front page is one page only.
PageJump videoPageJump(VideoScope scope) => scope is VideoHomeScope ? const PageJump.unavailable() : const PageJump.numbered();

class VideoFeedLoader extends ChangeNotifier {
  List<VideoItem> items = [];
  VideoPhaseKind phase = VideoPhaseKind.idle;
  VideoError? failure;
  bool hasMore = true;
  bool loadingMore = false;
  int? total;
  VideoFeedRequest? request;
  int _page = 0;

  /// The last page read.
  int get page => _page;

  /// The page the list starts on: 1, or the page a jump went to.
  int get firstPage => _firstPage;
  int _firstPage = 1;
  final _seen = <String>{};
  int _generation = 0;

  bool get loaded => phase == VideoPhaseKind.ready;

  /// Reads the first page of a request, or [startPage] with the one request the website's own
  /// "page N" link makes. The list on screen stays until the new one arrives when [keeps] is set,
  /// as a pull to refresh wants.
  Future<void> load(VideoFeedRequest next, VideoProviding source, {bool keeps = false, int startPage = 1}) async {
    final generation = ++_generation;
    request = next;
    if (!keeps) {
      items = [];
      _seen.clear();
    }
    if (items.isEmpty) phase = VideoPhaseKind.loading;
    _firstPage = videoPageJump(next.scope).page(startPage) ?? 1;
    _page = _firstPage - 1;
    hasMore = true;
    notifyListeners();
    await _next(source, replacing: true, generation: generation);
  }

  /// A pull to refresh: the website is asked again, past the short memory of lists, and the list on
  /// screen stays until the new one arrives.
  Future<void> refresh(VideoFeedRequest next, VideoProviding source, {int startPage = 1}) async {
    await source.forgetLists();
    await load(next, source, keeps: true, startPage: startPage);
  }

  void loadMoreIfNeeded(VideoItem item, VideoProviding source) {
    if (!hasMore || loadingMore || phase != VideoPhaseKind.ready) return;
    final index = items.indexWhere((other) => other.id == item.id);
    if (index < 0 || index < items.length - 6) return;
    loadingMore = true;
    notifyListeners();
    unawaited(_next(source, replacing: false, generation: _generation));
  }

  Future<void> _next(VideoProviding source, {required bool replacing, required int generation}) async {
    final asked = request;
    if (asked == null) return;
    try {
      final result = await source.feed(asked, _page + 1);
      if (generation != _generation) return;
      _page += 1;
      if (replacing) {
        items = [];
        _seen.clear();
      }
      final fresh = result.items.where((item) => _seen.add(item.id)).toList();
      items = [...items, ...fresh];
      total = result.total ?? total;
      // A page that brought nothing new is the end, whatever the website's page links say.
      hasMore = result.hasMore && fresh.isNotEmpty;
      phase = VideoPhaseKind.ready;
    } on Object catch (error) {
      if (generation != _generation) return;
      if (items.isEmpty) {
        phase = VideoPhaseKind.failed;
        failure = error is VideoError ? error : VideoError.blocked;
      } else {
        hasMore = false;
        phase = VideoPhaseKind.ready;
      }
    } finally {
      if (generation == _generation) {
        loadingMore = false;
        notifyListeners();
      }
    }
  }
}

/// Plays the short clip of whichever card sits in the middle of the screen. One player for all lists.
class VideoPreviewer extends ChangeNotifier {
  static final shared = VideoPreviewer();

  /// The card whose clip is on screen.
  String? playing;
  vp.VideoPlayerController? controller;
  final _cells = <String, (GlobalKey, VideoItem)>{};
  String? _target;
  Timer? _dwell;
  Timer? _scan;
  bool _suspended = false;
  Map<String, String> headers = const {};

  /// Lists stop previewing while the full player covers them or the app is elsewhere.
  bool get suspended => _suspended;
  set suspended(bool value) {
    if (value == _suspended) return;
    _suspended = value;
    value ? stop() : schedule();
  }

  static bool get allowed {
    // With Censor on no clip plays: lists show only a strong blur of each video's picture.
    if (CensorVeiled.on) return false;
    // Off in Battery Saver and with animations turned off (Android's Reduce Motion).
    if (VideoNetwork.lowPower || WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.disableAnimations) return false;
    return switch (VideoPreferences.previews) {
      VideoPreviews.always => !VideoNetwork.isConstrained,
      VideoPreviews.wifi => !VideoNetwork.isExpensive && !VideoNetwork.isConstrained,
      VideoPreviews.never => false,
    };
  }

  void register(VideoItem item, GlobalKey key) {
    if (item.previewURL == null) return;
    _cells[item.id] = (key, item);
    schedule();
  }

  /// How long the list must rest before the clip of the card in the middle starts: one card, one clip, and none while
  /// the person is looking through the list.
  static const rest = Duration(seconds: 2);

  /// The list moved: the wait for a clip is dropped at once and starts over once the list rests.
  void moved() {
    _dwell?.cancel();
    schedule();
  }

  void unregister(VideoItem item) {
    if (_cells.remove(item.id) != null && (_target == item.id || playing == item.id)) schedule();
  }

  /// Looks again for the card resting mid-screen, soon after the list moved.
  void schedule() {
    _scan?.cancel();
    _scan = Timer(const Duration(milliseconds: 80), _evaluate);
  }

  void _evaluate() {
    String? target;
    if (!_suspended && allowed) {
      // The middle band of the screen: where the eye rests while scrolling.
      double? best;
      for (final MapEntry(:key, value: (cell, _)) in _cells.entries) {
        final box = cell.currentContext?.findRenderObject() as RenderBox?;
        if (box == null || !box.attached || !box.hasSize) continue;
        final view = cell.currentContext!.findAncestorRenderObjectOfType<RenderBox>();
        final height = MediaQueryData.fromView(View.of(cell.currentContext!)).size.height;
        if (view == null) continue;
        final mid = box.localToGlobal(Offset(0, box.size.height / 2)).dy;
        if (mid > height * 0.2 && mid < height * 0.62 && (best == null || mid < best)) {
          best = mid;
          target = key;
        }
      }
    }
    if (target != _target) {
      _target = target;
      if (controller != null && playing != target) _release();
    }
    _dwell?.cancel();
    final item = target == null ? null : _cells[target]?.$2;
    if (item == null || playing == item.id) return;
    // A card must rest in the middle with the list still for a while; every movement starts the wait over.
    _dwell = Timer(rest, () {
      if (_target == item.id && !_suspended && playing != item.id) unawaited(_start(item));
    });
  }

  Future<void> _start(VideoItem item) async {
    final url = item.previewURL;
    if (url == null) return;
    final next = vp.VideoPlayerController.networkUrl(Uri.parse(url), httpHeaders: headers, videoPlayerOptions: vp.VideoPlayerOptions(mixWithOthers: true));
    final old = controller;
    controller = next;
    unawaited(old?.dispose());
    try {
      await next.initialize();
      await next.setVolume(0);
      await next.setLooping(true);
      if (controller != next || _target != item.id) {
        // Stopped or replaced while it was starting (the full player opened, the list moved): it is let go here, or
        // it stayed loaded, holding a hardware decoder and the network, beside the video being watched.
        if (controller != next) unawaited(next.dispose());
        return;
      }
      await next.play();
      // The picture gives way to the clip only once the clip has a frame to show.
      playing = item.id;
      notifyListeners();
    } on Object {
      if (controller == next) {
        controller = null;
        unawaited(next.dispose());
      }
    }
  }

  void stop() {
    _dwell?.cancel();
    _target = null;
    _release();
  }

  /// Lets the one clip go; only one ever plays.
  void _release() {
    final old = controller;
    controller = null;
    if (playing != null) {
      playing = null;
      notifyListeners();
    }
    unawaited(old?.dispose());
  }
}

/// A video's picture as lists show it: the clip while it rests mid-screen, its length, whether it is
/// saved and how far it was watched.
class VideoPicture extends StatelessWidget {
  const VideoPicture({super.key, required this.item, required this.style, this.previews = true, this.showsSaved = true});
  final VideoItem item;
  final ArtworkCellStyle style;
  final bool previews;

  /// Off in the person's own lists, where every video is a saved one.
  final bool showsSaved;

  @override
  Widget build(BuildContext context) {
    final store = VideoStore.shared;
    final previewer = VideoPreviewer.shared;
    final downloads = VideoDownloads.shared;
    return ListenableBuilder(
      listenable: Listenable.merge([store, downloads, if (previews) previewer, ?CensorState.shared]),
      builder: (context, _) {
        final controller = previews && !CensorVeiled.on && previewer.playing == item.id ? previewer.controller : null;
        final parts = [if (item.isHD) 'HD', if (item.duration > 0) VideoFormat.duration(item.duration)];
        // Kept on this device: it plays from here.
        final downloaded = downloads.isDownloaded(item);
        // The mark comics wear once bookmarked.
        final bookmark = Glass.circle(
          child: Padding(
            padding: EdgeInsets.all(style.inset(8)),
            child: Icon(CupertinoIcons.bookmark_fill, size: style.fontSize(13), color: SystemColors.yellow.resolveFrom(context)),
          ),
        );
        final saved = showsSaved && store.isSaved(item);
        return ClipRSuperellipse(
          borderRadius: BorderRadius.circular(style.radius(12)),
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: Stack(
              fit: StackFit.expand,
              children: [
                const ColoredBox(color: Color(0xFF000000)),
                VideoThumbnail(item: item),
                if (controller != null && controller.value.isInitialized)
                  AnimatedOpacity(
                    opacity: 1,
                    duration: const Duration(milliseconds: 250),
                    child: FittedBox(
                      fit: BoxFit.cover,
                      clipBehavior: Clip.hardEdge,
                      child: SizedBox(width: controller.value.size.width, height: controller.value.size.height, child: vp.VideoPlayer(controller)),
                    ),
                  ),
                if (parts.isNotEmpty)
                  Positioned(
                    right: style.inset(6),
                    bottom: style.inset(6),
                    child: VideoBadge(parts: parts, scale: style.scale),
                  ),
                if (downloaded)
                  Positioned(
                    left: style.inset(6),
                    top: style.inset(6),
                    child: Semantics(
                      value: L10n.text('Downloaded'),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          VideoDownloadedBadge(scale: style.scale),
                          if (saved)
                            Padding(
                              padding: EdgeInsets.only(left: style.inset(2)),
                              child: bookmark,
                            ),
                        ],
                      ),
                    ),
                  )
                else if (saved)
                  Positioned(left: style.inset(8), top: style.inset(8), child: bookmark),
                Positioned(left: 0, right: 0, bottom: 0, child: VideoWatchedBar(watch: store.watch(item))),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// A video in a grid, lettered as the other libraries letter a work: the title, then who and how many.
class VideoCard extends StatelessWidget {
  const VideoCard({super.key, required this.item, required this.style, this.showsUploader = true, this.caption, this.previews = true, this.showsSaved = true});
  final VideoItem item;

  @override
  Widget build(BuildContext context) =>
      FeedTitleBuilder(title: item.title, video: true, builder: (context, title) => _card(context, title));

  final ArtworkCellStyle style;
  final bool showsUploader;

  /// Shown in the byline's place: how much is left, when it was watched.
  final String? caption;
  final bool previews;
  final bool showsSaved;

  Widget _card(BuildContext context, String title) {
    final scaler = MediaQuery.textScalerOf(context);
    final line = caption ?? VideoText.byline(item, showsUploader: showsUploader);
    return Semantics(
      button: true,
      label: title,
      value: [if (item.duration > 0) VideoFormat.duration(item.duration), line].where((part) => part.isNotEmpty).join(', '),
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          VideoPicture(item: item, style: style, previews: previews, showsSaved: showsSaved),
          SizedBox(height: style.inset(6)),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: style.inset(2)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TegnalType.style(
                    style.fontSize(scaler.scale(15), minimum: 10),
                    weight: FontWeight.w500,
                    color: TegnalColors.label.resolveFrom(context),
                  ).copyWith(height: 1.2),
                  textScaler: TextScaler.noScaling,
                ),
                if (line.isNotEmpty) ...[
                  SizedBox(height: style.inset(2)),
                  Text(
                    line,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TegnalType.style(style.fontSize(scaler.scale(12), minimum: 9), color: TegnalColors.secondaryLabel.resolveFrom(context)),
                    textScaler: TextScaler.noScaling,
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

/// A video's card being carried to Up Next: held in a list, then moved, as comics mode carries a work.
class VideoCarry extends ChangeNotifier {
  static final shared = VideoCarry();
  VideoItem? carried;
  Offset location = Offset.zero;
  bool isOverDropZone = false;

  /// The drop panel's frame on screen, measured while it shows.
  Rect dropZone = Rect.zero;

  /// The hold gesture's side of it, for one card.
  WorkCarry carry(VideoItem item, {VideoStore? store}) => WorkCarry(
    isCarrying: () => carried != null,
    move: (location) => carried == null ? begin(item, location) : move(location),
    end: () => end(store: store),
  );

  void begin(VideoItem item, Offset at) {
    carried = item;
    move(at);
  }

  void move(Offset to) {
    if (carried == null) return;
    location = to;
    isOverDropZone = dropZone.contains(to);
    notifyListeners();
  }

  /// Lets go of the card: it joins Up Next when let go over the panel. A video already waiting keeps its place.
  bool end({VideoStore? store}) {
    final library = store ?? VideoStore.shared;
    final item = carried, over = isOverDropZone;
    carried = null;
    isOverDropZone = false;
    notifyListeners();
    if (item == null || !over || library.isQueued(item)) return false;
    library.enqueue(item);
    return true;
  }
}

/// A card in a website's list: a tap plays it, and a double tap and a hold do what Settings gives them.
class VideoFeedCell extends StatefulWidget {
  const VideoFeedCell({super.key, required this.item, required this.style, this.showsUploader = true, this.caption, this.opensUploader = true});
  final VideoItem item;
  final ArtworkCellStyle style;
  final bool showsUploader;
  final String? caption;
  final bool opensUploader;

  @override
  State<VideoFeedCell> createState() => _VideoFeedCellState();
}

class _VideoFeedCellState extends State<VideoFeedCell> {
  final _key = GlobalKey();

  @override
  void initState() {
    super.initState();
    VideoPreviewer.shared.register(widget.item, _key);
  }

  @override
  void didUpdateWidget(VideoFeedCell old) {
    super.didUpdateWidget(old);
    if (old.item.id != widget.item.id) {
      VideoPreviewer.shared.unregister(old.item);
      VideoPreviewer.shared.register(widget.item, _key);
    }
  }

  @override
  void dispose() {
    VideoPreviewer.shared.unregister(widget.item);
    super.dispose();
  }

  void _menu(BuildContext context) => showContextMenu(
    context,
    anchor: anchorOf(context),
    child: SizedBox.fromSize(size: (context.findRenderObject()! as RenderBox).size, child: _card()),
    actions: videoItemMenu(context, widget.item, opensUploader: widget.opensUploader),
  );

  Widget _card() => VideoCard(item: widget.item, style: widget.style, showsUploader: widget.showsUploader, caption: widget.caption);

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final doubleTap = VideoCardAction.doubleTap, hold = VideoCardAction.hold;
    final card = KeyedSubtree(key: _key, child: _card());
    return Builder(
      builder: (context) {
        void tap() => VideoPlayback.shared.open(item);
        final onDoubleTap = doubleTap == VideoCardAction.none ? null : () => VideoActions.perform(context, doubleTap, item);
        if (hold == VideoCardAction.menu) {
          return GestureDetector(behavior: HitTestBehavior.opaque, onTap: tap, onDoubleTap: onDoubleTap, onLongPress: () => _menu(context), child: HoverHighlight(radius: widget.style.radius(12), child: card));
        }
        // As in comics mode: a hold does its action, and moving the finger soon after the hold carries the card to Up Next.
        return Listener(
          // The page is asked for while a second tap may still come, so playing starts no later for the wait.
          onPointerUp: onDoubleTap == null ? null : (_) => unawaited(VideoRouter.shared.source.detail(item.key).then((_) {}, onError: (_) {})),
          child: WorkHold(
            onTap: tap,
            onDoubleTap: onDoubleTap,
            bookmark: () => VideoActions.perform(context, hold, item),
            carry: VideoCarry.shared.carry(item),
            child: HoverHighlight(radius: widget.style.radius(12), child: card),
          ),
        );
      },
    );
  }
}

/// A card in the person's own lists: a tap plays it, a hold opens its menu, and while choosing it is ticked.
class VideoLibraryCell extends StatelessWidget {
  const VideoLibraryCell({super.key, required this.item, required this.style, this.caption, this.selected, this.toggle, this.showsSaved = false, this.menu});
  final VideoItem item;
  final ArtworkCellStyle style;
  final String? caption;

  /// Whether it is ticked while choosing; null when not choosing.
  final bool? selected;
  final VoidCallback? toggle;
  final bool showsSaved;
  final List<ContextMenuAction> Function(BuildContext context)? menu;

  @override
  Widget build(BuildContext context) {
    final card = VideoCard(item: item, style: style, caption: caption, previews: false, showsSaved: showsSaved);
    final selected = this.selected;
    if (selected != null) {
      return Semantics(
        selected: selected,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: toggle,
          child: Stack(
            children: [
              card,
              Positioned(
                top: 10,
                right: 10,
                child: Icon(
                  selected ? CupertinoIcons.checkmark_circle_fill : CupertinoIcons.circle,
                  size: 26,
                  color: selected ? TegnalColors.tint.resolveFrom(context) : const Color(0xFFFFFFFF),
                ),
              ),
            ],
          ),
        ),
      );
    }
    return Builder(
      builder: (cellContext) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => VideoPlayback.shared.open(item),
        onLongPress: menu == null
            ? null
            : () {
                HapticFeedback.mediumImpact();
                showContextMenu(
                  cellContext,
                  anchor: anchorOf(cellContext),
                  child: SizedBox.fromSize(size: (cellContext.findRenderObject()! as RenderBox).size, child: card),
                  actions: menu!(cellContext),
                );
              },
        child: card,
      ),
    );
  }
}

/// The shape of a card, shown while a list loads.
class VideoCardPlaceholder extends StatelessWidget {
  const VideoCardPlaceholder({super.key, required this.style});
  final ArtworkCellStyle style;

  @override
  Widget build(BuildContext context) {
    final fill = TegnalColors.coverPlaceholder.resolveFrom(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        ClipRSuperellipse(
          borderRadius: BorderRadius.circular(style.radius(12)),
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: ColoredBox(color: fill),
          ),
        ),
        SizedBox(height: style.inset(6)),
        Container(
          height: 13,
          decoration: ShapeDecoration(
            color: fill,
            shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(4)),
          ),
        ),
        const SizedBox(height: 6),
        Container(
          width: 110,
          height: 11,
          decoration: ShapeDecoration(
            color: fill.withValues(alpha: fill.a * 0.6),
            shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(4)),
          ),
        ),
      ],
    );
  }
}

/// Video mode's grid density, kept per mode (`video.grid_columns`, `video.grid.noPadding`, `video.folder_columns`).
abstract final class VideoGrid {
  static ArtworkGridPreferences get preferences => ArtworkGridPreferences(
    columns: ContentPreferences.defaults.integer('video.grid_columns').clamp(0, 5),
    removesPadding: ContentPreferences.defaults.boolean('video.grid.noPadding') ?? false,
  );
  static int get folderColumns => ContentPreferences.defaults.integer('video.folder_columns').clamp(0, 5);
}

/// A list of the website's videos in the shared grid, with what it shows while loading, empty or unreachable.
List<Widget> videoFeedSlivers(
  BuildContext context, {
  required VideoFeedLoader loader,
  bool showsUploader = true,
  bool opensUploader = true,
  Set<String> hidden = const {},
  required VoidCallback retry,
}) {
  final source = VideoRouter.shared.source;
  switch (loader.phase) {
    case VideoPhaseKind.idle || VideoPhaseKind.loading:
      return [
        ArtworkGridSliver(
          wide: true,
          topMarginScale: 0.5,
          preferences: VideoGrid.preferences,
          itemCount: 8,
          itemBuilder: (context, index, style) => VideoCardPlaceholder(style: style),
        ),
      ];
    case VideoPhaseKind.failed:
      return [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(top: 40),
            child: VideoFailureView(error: loader.failure ?? VideoError.blocked, retry: retry),
          ),
        ),
      ];
    case VideoPhaseKind.ready:
      final items = hidden.isEmpty ? loader.items : loader.items.where((item) => !hidden.contains(item.id)).toList();
      if (items.isEmpty) {
        return [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: 40),
              child: ContentUnavailable(
                icon: CupertinoIcons.play_rectangle,
                title: L10n.text('No Videos'),
                description: L10n.text('Nothing matched. Try other words or fewer filters.'),
              ),
            ),
          ),
        ];
      }
      return [
        ArtworkGridSliver(
          wide: true,
          topMarginScale: 0.5,
          preferences: VideoGrid.preferences,
          itemCount: items.length,
          itemBuilder: (context, index, style) {
            loader.loadMoreIfNeeded(items[index], source);
            return VideoFeedCell(item: items[index], style: style, showsUploader: showsUploader, opensUploader: opensUploader);
          },
        ),
        if (loader.hasMore)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                children: [
                  const OnScreenSpinner(),
                  const SizedBox(height: 8),
                  Text(L10n.text('Loading'), style: TegnalType.style(15, color: TegnalColors.secondaryLabel.resolveFrom(context))),
                ],
              ),
            ),
          ),
      ];
  }
}

/// A list of the website's videos as a screen, laid out as the other libraries lay out Explore: the
/// search field on top, the filters and the order under it, then the grid. Explore's root is one;
/// so is a search, a category and a person's page.
class VideoFeedView extends StatefulWidget {
  const VideoFeedView({super.key, this.title, required this.request, required this.isActive});

  /// Nil at Explore's root, which wears the mode's own header.
  final String? title;
  final VideoFeedRequest request;
  final bool Function() isActive;

  /// Explore's root, in the order last chosen there.
  static VideoFeedRequest exploring() {
    final defaults = ContentPreferences.defaults;
    // Explore opens on the website's own main feed (its default order). An order kept from before
    // that was the rule, when Explore opened on Hot, is let go once.
    if (defaults.boolean('video.explore.mainFeed') != true) {
      defaults.remove('video.explore.sort');
      defaults.set('video.explore.mainFeed', true);
    }
    return VideoFeedRequest(
      sort: VideoSort.values.where((sort) => sort.name == defaults.string('video.explore.sort')).firstOrNull ?? VideoSort.featured,
      period: VideoPeriod.values.where((period) => period.name == defaults.string('video.explore.period')).firstOrNull ?? VideoPeriod.week,
    );
  }

  @override
  State<VideoFeedView> createState() => _VideoFeedViewState();
}

class _VideoFeedViewState extends State<VideoFeedView> {
  late VideoFeedRequest _request = widget.request;

  /// What an emptied search field goes back to.
  late final VideoFeedRequest _home = widget.request.scope is VideoSearchScope
      ? widget.request.copyWith(scope: const VideoBrowseScope(), sort: VideoSort.featured)
      : widget.request;
  final _loader = VideoFeedLoader();
  late final _search = TextEditingController(
    text: switch (widget.request.scope) {
      VideoSearchScope(:final text) => text,
      _ => '',
    },
  );
  final _searchFocus = FocusNode();

  /// Ctrl+F puts the keyboard in the search field while this Explore shows.
  late final VoidCallback _stopWatchingSearch;
  final _scroll = ScrollController();

  /// The page a jump went to, kept for the list it was made in; any other list starts on page 1.
  ({VideoFeedRequest request, int page})? _jumped;
  VideoPerson? _person;
  VideoSuggestions _suggestions = VideoSuggestions();
  Timer? _suggestionTimer;
  int _suggestionGeneration = 0;

  VideoStore get _store => VideoStore.shared;
  VideoProviding get _source => VideoRouter.shared.source;
  bool get _isRoot => widget.title == null;
  String? get _query => switch (_request.scope) {
    VideoSearchScope(:final text) => text,
    _ => null,
  };
  bool get _isPerson => _request.scope is VideoPersonScope;
  VideoCategory? get _category => switch (_request.scope) {
    VideoCategoryScope(:final category) => category,
    _ => null,
  };

  /// A category and a person's page list what they are; only the website's own lists can be searched.
  bool get _showsSearch => !_isPerson && _category == null;

  /// What the star in the title bar keeps in the Tags tab.
  VideoTopic? get _topic {
    final category = _category, query = _query;
    if (category != null) return VideoTopic(kind: VideoTopicKind.category, name: category.name, ref: category.id);
    if (query != null && !_isRoot) return VideoTopic(kind: VideoTopicKind.search, name: query);
    return null;
  }

  @override
  void initState() {
    super.initState();
    _stopWatchingSearch = watchSearchCommand(this, _searchFocus);
    _loader.addListener(_changed);
    _store.addListener(_changed);
    _search.addListener(_textChanged);
    _searchFocus.addListener(_textChanged);
    _scroll.addListener(_onScroll);
    GridColumnsButton.changes.addListener(_changed);
    if (_request.scope case VideoPersonScope(:final person)) {
      _person = _store.follows.where((other) => other.id == person.id).firstOrNull ?? person;
      () async {
        try {
          final fresh = await _source.profile(person);
          if (!mounted) return;
          setState(() => _person = fresh);
          _store.refresh(fresh);
        } on Object {
          // The page's header stays as the list named it.
        }
      }();
    }
    _request = _settled(_request);
    _load();
  }

  @override
  void dispose() {
    GridColumnsButton.changes.removeListener(_changed);
    _loader.removeListener(_changed);
    _store.removeListener(_changed);
    _suggestionTimer?.cancel();
    _search.dispose();
    _stopWatchingSearch();
    _searchFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    // Another website chosen: a sort or filter it does not offer becomes one it does.
    final settled = _settled(_request);
    if (settled != _request) {
      setState(() => _request = settled);
      _load();
      return;
    }
    setState(() {});
  }

  void _load({bool keeps = false}) {
    if (_isRoot && _query == null) {
      ContentPreferences.defaults.set('video.explore.sort', _request.sort.name);
      ContentPreferences.defaults.set('video.explore.period', _request.period.name);
    }
    // Returning to the tab keeps the list and its place.
    if (!keeps && _loader.request == _request && _loader.loaded) return;
    unawaited(_loader.load(_request, _source, keeps: keeps, startPage: _startPage));
  }

  // MARK: Pages

  /// The page a jump went to, for the list it was made in; any other list starts on page 1.
  int get _startPage => _jumped?.request == _request ? _jumped?.page ?? 1 : 1;

  /// Goes straight to a page with the one request the website's own pager makes for it.
  void _jump(int page) {
    final target = videoPageJump(_request.scope).page(page);
    if (target == null) return;
    setState(() => _jumped = (request: _request, page: target));
    unawaited(_loader.load(_request, _source, startPage: target));
    if (_scroll.hasClients) _scroll.jumpTo(SearchScrollView.contentOffset(showsField: _showsSearch).clamp(0.0, _scroll.position.maxScrollExtent));
  }

  Future<void> _choosePage() async {
    _searchFocus.unfocus();
    final page = await showPageJumpPrompt(context, jump: videoPageJump(_request.scope), suggested: _loader.page + 1);
    if (page != null && mounted) _jump(page);
  }

  void _setRequest(VideoFeedRequest wanted) {
    final next = _settled(wanted);
    if (next == _request) return;
    HapticFeedback.selectionClick();
    setState(() => _request = next);
    _load();
  }

  void _onScroll() => VideoPreviewer.shared.moved();

  String get _trimmed => _search.text.trim();

  void _textChanged() {
    // Emptying the field goes back to the list it started from.
    if (_search.text.isEmpty && _query != null && _isRoot) _setRequest(_home);
    _suggestionTimer?.cancel();
    final generation = ++_suggestionGeneration;
    final text = _trimmed;
    if (!_searchFocus.hasFocus || text.isEmpty || text == _query) {
      if (_suggestions.queries.isNotEmpty || _suggestions.people.isNotEmpty) setState(() => _suggestions = VideoSuggestions());
      setState(() {});
      return;
    }
    // Wait for a pause in typing before asking the website.
    _suggestionTimer = Timer(const Duration(milliseconds: 250), () async {
      try {
        final found = await _source.suggestions(text);
        if (mounted && generation == _suggestionGeneration) setState(() => _suggestions = found);
      } on Object {
        // Suggestions are a help, not a need.
      }
    });
    setState(() {});
  }

  void _submit(String raw) {
    _searchFocus.unfocus();
    _suggestions = VideoSuggestions();
    final text = raw.trim();
    if (text.isEmpty) {
      if (_query != null) _setRequest(_home);
      return;
    }
    _store.recordSearch(text);
    UsageRecorder.shared.add(UsageKind.searches, UsageArea.video);
    var next = _request;
    if (_query == null) next = next.copyWith(sort: VideoSort.featured);
    _setRequest(next.copyWith(scope: VideoSearchScope(text)));
  }

  // MARK: Filters

  /// What the chosen kind of website offers its lists.
  VideoCapabilities get _capabilities => (_store.selectedSite?.engine ?? VideoEngine.tube).capabilities;

  List<VideoSort> get _sorts => _sortsFor(_request);

  List<VideoSort> _sortsFor(VideoFeedRequest request) {
    if (request.scope is VideoSearchScope) return _capabilities.searchSorts;
    if (request.scope is VideoPersonScope) return _capabilities.personSorts;
    return _capabilities.browseSorts;
  }

  /// Filters apply where the website takes them: some take them on searches only.
  bool get _filtersApply => !_isPerson && (_query != null || !_capabilities.filtersOnlySearch);

  bool _periodApplies(VideoFeedRequest request) =>
      _capabilities.periodSorts.contains(request.sort) &&
      (request.scope is VideoSearchScope || !_capabilities.filtersOnlySearch || request.sort != VideoSort.featured);

  /// A sort, period or filter the chosen website does not offer becomes one it does (the first offered).
  VideoFeedRequest _settled(VideoFeedRequest request) {
    final capabilities = _capabilities;
    final sorts = _sortsFor(request);
    var settled = request;
    if (sorts.isNotEmpty && !sorts.contains(settled.sort)) settled = settled.copyWith(sort: sorts.first);
    if (_periodApplies(settled) && !capabilities.periods.contains(settled.period)) {
      settled = settled.copyWith(period: capabilities.periods.lastOrNull ?? VideoPeriod.all);
    }
    if (!capabilities.productions && settled.production != VideoProduction.any) settled = settled.copyWith(production: VideoProduction.any);
    return settled;
  }

  String _sortTitle(VideoSort sort) => sort == VideoSort.featured && _query != null ? L10n.text('Most Relevant') : VideoText.sort(sort);
  int get _activeFilters => (_request.length != VideoLength.any ? 1 : 0) + (_request.production != VideoProduction.any ? 1 : 0) + (_request.hdOnly ? 1 : 0);
  bool get _usesPeriod => _periodApplies(_request);

  void _filtersMenu(BuildContext context) => showActionMenu(
    context,
    anchor: anchorOf(context),
    actions: [
      if (_capabilities.lengths)
        ContextMenuAction(
          title: L10n.text('Length'),
          subtitle: VideoText.length(_request.length),
          children: [
            for (final length in VideoLength.values)
              ContextMenuAction(
                title: VideoText.length(length),
                checked: length == _request.length,
                onSelected: () => _setRequest(_request.copyWith(length: length)),
              ),
          ],
        ),
      if (_capabilities.productions)
        ContextMenuAction(
          title: L10n.text('Production'),
          subtitle: VideoText.production(_request.production),
          children: [
            for (final production in VideoProduction.values)
              ContextMenuAction(
                title: VideoText.production(production),
                checked: production == _request.production,
                onSelected: () => _setRequest(_request.copyWith(production: production)),
              ),
          ],
        ),
      if (_capabilities.hdOnly)
        ContextMenuAction(
          title: L10n.text('HD Only'),
          checked: _request.hdOnly,
          onSelected: () => _setRequest(_request.copyWith(hdOnly: !_request.hdOnly)),
        ),
    ],
  );

  void _sortMenu(BuildContext context) => showActionMenu(
    context,
    anchor: anchorOf(context),
    actions: [
      for (final sort in _sorts)
        ContextMenuAction(
          title: _sortTitle(sort),
          checked: sort == _request.sort,
          onSelected: () => _setRequest(_request.copyWith(sort: sort)),
        ),
      if (_usesPeriod)
        ContextMenuAction(
          title: L10n.text('Period'),
          subtitle: VideoText.period(_request.period),
          startsSection: true,
          children: [
            for (final period in _capabilities.periods)
              ContextMenuAction(
                title: VideoText.period(period),
                checked: period == _request.period,
                onSelected: () => _setRequest(_request.copyWith(period: period)),
              ),
          ],
        ),
    ],
  );

  Widget _pill(String title, IconData icon, void Function(BuildContext context) onTap, {Color? color}) {
    final tint = color ?? TegnalColors.tint.resolveFrom(context);
    return Semantics(
      button: true,
      label: title,
      excludeSemantics: true,
      child: Builder(
        builder: (context) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => onTap(context),
          child: Container(
            constraints: const BoxConstraints(minHeight: 40),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: ShapeDecoration(color: selectorFill(context), shape: const StadiumBorder()),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 19, color: tint),
                const SizedBox(width: 6),
                Text(
                  title,
                  style: TegnalType.style(15, weight: FontWeight.w500, color: tint),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _filters() {
    final sortTitle = _usesPeriod && _request.period != VideoPeriod.all
        ? '${_sortTitle(_request.sort)} · ${VideoText.period(_request.period)}'
        : _sortTitle(_request.sort);
    // A narrow window or long wording scrolls the leading pills rather than overflowing.
    return Row(
      children: [
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                if (_filtersApply)
                  _pill(
                    _activeFilters == 0 ? L10n.text('Filters') : '${L10n.text('Filters')} $_activeFilters',
                    CupertinoIcons.line_horizontal_3_decrease,
                    _filtersMenu,
                  ),
                if (_isRoot && _query == null) ...[
                  const SizedBox(width: 8),
                  _pill(L10n.text('Categories'), CupertinoIcons.square_grid_2x2, (_) => VideoCategoriesRoute.push(context)),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(width: 8),
        _pill(sortTitle, Symbols.arrowUpArrowDown, _sortMenu),
        const SizedBox(width: 8),
        GridColumnsButton.video(preferences: ContentPreferences.defaults),
      ],
    );
  }

  // MARK: Search

  /// What shows under the search field while it has focus: history, or what the website suggests.
  Widget? _searchPanel(MediaQueryData media) {
    final available = media.size.height - media.padding.top - rootBarHeight - media.viewInsets.bottom;
    final focused = _searchFocus.hasFocus;
    final empty = _trimmed.isEmpty;
    final saved = [for (final topic in _store.topicsOf(VideoTopicKind.search)) topic.name];
    final people = _suggestions.people.take(3).toList(), queries = _suggestions.queries.take(8).toList();
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final label = TegnalColors.label.resolveFrom(context);
    Widget row({required IconData icon, required String text, String? detail, required VoidCallback onTap}) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 46),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: [
            Icon(icon, size: 17, color: secondary),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TegnalType.style(15, color: label),
              ),
            ),
            if (detail != null) ...[const SizedBox(width: 8), Text(detail, style: TegnalType.style(12, color: secondary))],
            const Spacer(),
          ],
        ),
      ),
    );
    final rows = [
      for (final person in people)
        row(
          icon: person.kind == VideoPersonKind.channel ? CupertinoIcons.tv : CupertinoIcons.person,
          text: person.name,
          detail: VideoText.kind(person.kind),
          onTap: () {
            _searchFocus.unfocus();
            VideoRouter.shared.openPerson(person);
          },
        ),
      for (final query in queries)
        row(
          icon: Symbols.magnifyingglass,
          text: query,
          onTap: () {
            _search.text = query;
            _submit(query);
          },
        ),
    ];
    if (focused && empty && (_store.searches.isNotEmpty || saved.isNotEmpty)) {
      return SearchResultsPanel(
        height: SearchHistoryPanel.height(available),
        child: SearchHistoryPanel(
          history: _store.searches,
          saved: saved,
          open: (query) {
            _search.text = query;
            _submit(query);
          },
          star: (query) => _store.toggleTopic(VideoTopic(kind: VideoTopicKind.search, name: query)),
          remove: _store.removeSearch,
          clear: _store.clearSearches,
        ),
      );
    }
    if (focused && !empty && rows.isNotEmpty) {
      return SearchResultsPanel(
        height: (rows.length * 47.0).clamp(60, 280),
        child: ListView(
          padding: EdgeInsets.zero,
          children: [
            for (final (index, row) in rows.indexed) ...[if (index > 0) Container(height: 0.5, color: TegnalColors.separator.resolveFrom(context)), row],
          ],
        ),
      );
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final barBottom = rootContentTop(context, pushed: !_isRoot);
    final topic = _topic;
    final person = _person;
    return ColoredBox(
      color: TegnalColors.background.resolveFrom(context),
      child: Stack(
        children: [
          NotificationListener<ScrollNotification>(
            onNotification: (_) {
              VideoPreviewer.shared.moved();
              return false;
            },
            child: SearchScrollView(
              controller: _scroll,
              top: barBottom,
              text: _search,
              focusNode: _searchFocus,
              prompt: L10n.text('Search videos'),
              showsField: _showsSearch,
              onSubmitted: _submit,
              onRefresh: () => _loader.refresh(_request, _source, startPage: _startPage),
              physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
              panel: _searchPanel(media),
              // Under the field, hiding and showing with it; a person's page keeps its sort under the person.
              controls: person == null ? Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0), child: _filters()) : null,
              slivers: [
                if (person != null || _loader.firstPage > 1)
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                    sliver: SliverToBoxAdapter(
                      child: Column(
                        children: [
                          if (person != null) ...[VideoPersonHeader(person: person), const SizedBox(height: 12), _filters()],
                          if (_loader.firstPage > 1) ...[
                            if (person != null) const SizedBox(height: 8),
                            ExplorePageHeader(page: _loader.firstPage, previous: () => _jump(_loader.firstPage - 1), first: () => _jump(1)),
                          ],
                        ],
                      ),
                    ),
                  ),
                const SliverToBoxAdapter(child: SizedBox(height: 8)),
                ...videoFeedSlivers(
                  context,
                  loader: _loader,
                  showsUploader: person == null,
                  opensUploader: person == null,
                  retry: () => unawaited(_loader.load(_request, _source, startPage: _startPage)),
                ),
                SliverToBoxAdapter(child: SizedBox(height: VideoClearance.bottom(context))),
              ],
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: RootHeader(
              title: widget.title ?? L10n.text('Explore'),
              state: VideoRouter.shared.state!,
              onBack: _isRoot ? null : () => Navigator.of(context).pop(),
              // Quick Jump, then the site menu, on every list of the website; a pushed list's star comes first.
              trailing: ToolbarGroup(
                children: [
                  if (topic != null) _TopicStar(topic: topic),
                  ExploreJumpMenu(
                    jump: videoPageJump(_request.scope),
                    firstPage: _loader.firstPage,
                    top: () {
                      _searchFocus.unfocus();
                      SearchScrollView.scrollToContent(_scroll, showsField: _showsSearch);
                    },
                    choosePage: _choosePage,
                    first: () => _jump(1),
                  ),
                  const VideoSiteMenuButton(grouped: true),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The room a video list leaves at its end: the tabs, and the bar above them.
abstract final class VideoClearance {
  static double bottom(BuildContext context) => rootAccessoryBottom(context) + 16 + VideoBar.inset;
}

/// The star that keeps a pushed list in the Tags tab.
class _TopicStar extends StatelessWidget {
  const _TopicStar({required this.topic});
  final VideoTopic topic;

  @override
  Widget build(BuildContext context) {
    final store = VideoStore.shared;
    final saved = store.isTopicSaved(topic);
    return ToolbarIconButton(
      label: L10n.text(saved ? 'Remove Saved Tag' : 'Save Tag'),
      symbol: (color) => Icon(saved ? Symbols.starFill : Symbols.star, size: 22, color: saved ? SystemColors.yellow.resolveFrom(context) : color),
      onPressed: () {
        HapticFeedback.selectionClick();
        store.toggleTopic(topic);
      },
    );
  }
}

/// A person's page top: who they are, their counts, and following them.
class VideoPersonHeader extends StatelessWidget {
  const VideoPersonHeader({super.key, required this.person});
  final VideoPerson person;

  @override
  Widget build(BuildContext context) {
    final store = VideoStore.shared;
    final following = store.isFollowing(person);
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: ShapeDecoration(
        color: TegnalColors.secondaryBackground.resolveFrom(context),
        shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(16)),
      ),
      child: Row(
        children: [
          VideoAvatar(person: person, size: 64),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        person.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TegnalType.style(20, weight: FontWeight.w700),
                      ),
                    ),
                    if (person.verified) ...[
                      const SizedBox(width: 5),
                      Icon(CupertinoIcons.checkmark_seal_fill, size: 15, color: SystemColors.blue.resolveFrom(context)),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  [
                    VideoText.kind(person.kind),
                    if (person.subscribers case final value?) L10n.text('%@ subscribers', [value]),
                    if (person.videoCount case final value?) L10n.text('%@ videos', [value]),
                  ].join(' · '),
                  maxLines: 2,
                  style: TegnalType.style(13, color: secondary),
                ),
              ],
            ),
          ),
          VideoFollowButton(person: person, following: following),
        ],
      ),
    );
  }
}

/// `.bordered` capsule: Follow, or Following once followed.
class VideoFollowButton extends StatelessWidget {
  const VideoFollowButton({super.key, required this.person, required this.following, this.showsIcon = true});
  final VideoPerson person;
  final bool following;
  final bool showsIcon;

  @override
  Widget build(BuildContext context) {
    final color = following ? TegnalColors.secondaryLabel.resolveFrom(context) : TegnalColors.tint.resolveFrom(context);
    return VideoPress(
      label: L10n.text(following ? 'Following' : 'Follow'),
      onTap: () {
        HapticFeedback.selectionClick();
        VideoStore.shared.toggleFollow(person);
      },
      child: Container(
        height: 34,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: ShapeDecoration(color: color.withValues(alpha: 0.15), shape: const StadiumBorder()),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showsIcon) ...[Icon(following ? Symbols.checkmark : CupertinoIcons.plus, size: 15, color: color), const SizedBox(width: 4)],
            Text(
              L10n.text(following ? 'Following' : 'Follow'),
              style: TegnalType.style(15, weight: FontWeight.w600, color: color),
            ),
          ],
        ),
      ),
    );
  }
}

/// Opens every category, from Explore's pill and the Tags tab; set by the root.
abstract final class VideoCategoriesRoute {
  static Widget Function()? builder;
  static void push(BuildContext context) {
    final build = builder;
    if (build != null) Navigator.of(context).push(CupertinoPageRoute<void>(builder: (_) => build()));
  }
}
