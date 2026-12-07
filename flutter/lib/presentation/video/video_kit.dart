import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';

import '../../core/support/app_share.dart';
import '../../core/support/load_gate.dart';
import '../../core/support/network_bypass.dart' show SiteCooldown;
import '../../core/content/manga_urls.dart' show ContentPreferences;
import '../../core/support/l10n.dart';
import '../../core/video/video_sources.dart';
import '../../core/video/video_downloads.dart';
import '../../core/video/video_models.dart';
import '../../core/video/video_playback.dart';
import '../../core/video/video_store.dart';
import '../../core/video/video_thumbnail_cache.dart';
import '../content/reading_queue_views.dart' show readingQueueBarHeight;
import '../content/work_save_feedback.dart';
import '../design/app_sheet.dart';
import '../design/context_menu.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import '../library/folder_picker_sheet.dart';
import '../library/library_routes.dart' show showTransientMessage;
import '../library/folders_view.dart' show ContentUnavailable;
import '../navigation/app_state.dart';
import '../navigation/root_tab_view.dart';
import '../works/library_site_menu.dart';
import '../booru/censor_settings_view.dart';

/// Words and numbers as video mode writes them (`VideoText`).
abstract final class VideoText {
  /// 2_800_000 → "2.8M" ("280만" in Korean, "280万" in Japanese).
  static String compact(int value) {
    String trimmed(double number) {
      final text = number >= 100 ? number.toStringAsFixed(0) : number.toStringAsFixed(1);
      return text.endsWith('.0') ? text.substring(0, text.length - 2) : text;
    }

    if (L10n.language == 'ko' || L10n.language == 'ja') {
      final (ten, hundredMillion) = L10n.language == 'ko' ? ('만', '억') : ('万', '億');
      if (value >= 100000000) return '${trimmed(value / 100000000)}$hundredMillion';
      if (value >= 10000) return '${trimmed(value / 10000)}$ten';
      return '$value';
    }
    if (value >= 1000000000) return '${trimmed(value / 1e9)}B';
    if (value >= 1000000) return '${trimmed(value / 1e6)}M';
    if (value >= 1000) return '${trimmed(value / 1e3)}K';
    return '$value';
  }

  static String views(int value) => L10n.text('%@ views', [compact(value)]);

  /// Who uploaded it, how many watched and how well it was liked, on one line.
  static String byline(VideoItem item, {bool showsUploader = true}) => [
    if (showsUploader && (item.uploader?.name.isNotEmpty ?? false)) item.uploader!.name,
    if (item.views case final views?) VideoText.views(views),
    if (item.rating case final rating?) '$rating%',
  ].join(' · ');

  static String sort(VideoSort sort) => L10n.text(switch (sort) {
    VideoSort.featured => 'Featured',
    VideoSort.hot => 'Hot',
    VideoSort.mostViewed => 'Most Viewed',
    VideoSort.topRated => 'Top Rated',
    VideoSort.newest => 'Newest',
    VideoSort.longest => 'Longest',
  });

  static String period(VideoPeriod period) => L10n.text(switch (period) {
    VideoPeriod.day => 'Today',
    VideoPeriod.week => 'This Week',
    VideoPeriod.month => 'This Month',
    VideoPeriod.year => 'This Year',
    VideoPeriod.all => 'All Time',
  });

  static String length(VideoLength length) => L10n.text(switch (length) {
    VideoLength.any => 'Any Length',
    VideoLength.short => 'Under 10 min',
    VideoLength.medium => '10–30 min',
    VideoLength.long => 'Over 30 min',
  });

  static String production(VideoProduction production) => L10n.text(switch (production) {
    VideoProduction.any => 'Any Production',
    VideoProduction.professional => 'Professional',
    VideoProduction.homemade => 'Homemade',
  });

  static String kind(VideoPersonKind kind) => L10n.text(switch (kind) {
    VideoPersonKind.model => 'Model',
    VideoPersonKind.pornstar => 'Performer',
    VideoPersonKind.channel => 'Channel',
    VideoPersonKind.user => 'Uploader',
  });

  static ({String title, String detail, IconData icon}) message(VideoError error) => switch (error.kind) {
    VideoErrorKind.removed => (
      title: L10n.text('Video Unavailable'),
      detail: L10n.text('This video was removed or turned off by its uploader.'),
      icon: CupertinoIcons.film,
    ),
    VideoErrorKind.regionBlocked => (
      title: L10n.text('Not Available Here'),
      detail: L10n.text('The website does not show this video in your country.'),
      icon: CupertinoIcons.globe,
    ),
    VideoErrorKind.membersOnly => (
      title: L10n.text('Members Only'),
      detail: L10n.text('The website plays this video for paying members only.'),
      icon: CupertinoIcons.lock,
    ),
    VideoErrorKind.blocked => (
      title: L10n.text('Can’t Reach the Website'),
      detail: L10n.text('network.secure.videoBlocked'),
      icon: CupertinoIcons.wifi_exclamationmark,
    ),
    _ => (
      title: L10n.text('Couldn’t Load'),
      detail: L10n.text('The website answered in a way this app could not read. Try again in a moment.'),
      icon: CupertinoIcons.exclamationmark_triangle,
    ),
  };

  /// How a download stands, in a few words; null for a video not being kept.
  static String? downloadState(VideoDownload? entry, double progress) {
    if (entry == null) return null;
    return switch (entry.state) {
      VideoDownloadState.waiting => L10n.text('video.download.waiting'),
      VideoDownloadState.loading => L10n.text('video.download.loading', ['${(progress * 100).toInt()}']),
      VideoDownloadState.failed => L10n.text('video.download.failed'),
      VideoDownloadState.done => '${bytes(entry.bytes)}${entry.height > 0 ? ' · ${entry.height}p' : ''}',
    };
  }

  /// A file size as the system writes one: "1.2 GB", "340 MB".
  static String bytes(int count) {
    const units = ['bytes', 'KB', 'MB', 'GB', 'TB'];
    var value = count.toDouble();
    var unit = 0;
    while (value >= 1000 && unit < units.length - 1) {
      value /= 1000;
      unit++;
    }
    if (unit == 0) return '$count ${units[0]}';
    return '${value >= 100 || unit == 1 ? value.toStringAsFixed(0) : value.toStringAsFixed(1)} ${units[unit]}';
  }

  /// "3 days ago", in the app's language, for a time in seconds since 1970.
  static String relative(double seconds) {
    final date = DateTime.fromMillisecondsSinceEpoch((seconds * 1000).round());
    final days = DateTime.now().difference(date).inDays;
    if (days <= 0) return L10n.text('Today');
    return L10n.text('%@ days ago', ['$days']);
  }
}

/// The accent video mode uses for progress, the playing mark and selected chips.
abstract final class VideoStyle {
  static const accent = Color(0xFFFF8F00);

  /// The accent as text on the list's own background: a deeper orange in light appearance, where `FF8F00` is 2.3:1
  /// on white; bars, dots and marks on pictures keep [accent].
  static const accentText = CupertinoDynamicColor.withBrightness(color: Color(0xFFC2410C), darkColor: Color(0xFFFF8F00));
}

/// What a video's card does on a double tap and on a hold, as Settings has them. The defaults are
/// comics mode's: a double tap adds it to Up Next and a hold saves it.
enum VideoCardAction {
  none,
  save,
  upNext,
  folder,
  menu;

  String get title => L10n.text(switch (this) {
    VideoCardAction.none => 'No Action',
    VideoCardAction.save => 'Save',
    VideoCardAction.upNext => 'video.addToUpNext',
    VideoCardAction.folder => 'Save to Folder',
    VideoCardAction.menu => 'Show Menu',
  });

  static const doubleTapKey = 'video.gesture.doubleTap';
  static const holdKey = 'video.gesture.hold';
  static const doubleTapChoices = [none, upNext, save, folder];
  static const holdChoices = [save, upNext, folder, menu];

  static VideoCardAction _stored(String key, List<VideoCardAction> choices, VideoCardAction fallback) {
    final found = VideoCardAction.values.where((action) => action.name == ContentPreferences.defaults.string(key)).firstOrNull;
    return found != null && choices.contains(found) ? found : fallback;
  }

  static VideoCardAction get doubleTap => _stored(doubleTapKey, doubleTapChoices, upNext);
  static VideoCardAction get hold => _stored(holdKey, holdChoices, save);
}

/// Where video mode's screens lead (`VideoRouter`). The player, which sits over every tab, sends the
/// person to a list (a tag, a performer) by way of Explore.
class VideoRouter extends ChangeNotifier {
  static final shared = VideoRouter();

  /// The chosen website's reader, asked for each time: the player keeps the reader of a video still playing
  /// from another screen, and a list must never read with the website chosen before. A made-up source
  /// (fixtures, tests) is no website's reader and is used as it is.
  VideoProviding get source {
    final given = VideoPlayback.shared.source;
    return given is VideoSiteClient ? VideoSources.current : given;
  }

  AppState? state;
  final explore = GlobalKey<NavigatorState>();
  final library = GlobalKey<NavigatorState>();
  final tags = GlobalKey<NavigatorState>();
  final smart = GlobalKey<NavigatorState>();

  /// Builds the screen of a list; set by the root, which knows the feed screen.
  Widget Function(String title, VideoFeedRequest request)? feedBuilder;

  VideoStore get store => VideoStore.shared;

  /// Opens a list over Explore, putting the player away first.
  void openFeed(String title, VideoFeedRequest request) {
    final builder = feedBuilder;
    if (builder == null) return;
    VideoPlayback.shared.minimize();
    state?.tab = AppTab.works;
    explore.currentState?.push(CupertinoPageRoute<void>(builder: (_) => builder(title, request)));
  }

  void openPerson(VideoPerson person) => openFeed(person.name, personRequest(person));
  void openCategory(VideoCategory category) => openFeed(category.name, categoryRequest(category));
  void search(String text) => openFeed(text, searchRequest(text));

  static VideoFeedRequest personRequest(VideoPerson person) => VideoFeedRequest(scope: VideoPersonScope(person), sort: VideoSort.newest);
  static VideoFeedRequest categoryRequest(VideoCategory category) => VideoFeedRequest(scope: VideoCategoryScope(category), sort: VideoSort.hot);
  static VideoFeedRequest searchRequest(String text) => VideoFeedRequest(scope: VideoSearchScope(text));

  /// The Up Next list, opened from the bar, the small player or the details.
  VoidCallback? showQueue;

  /// Opens the Connect a Website sheet; set by the root, which knows the other libraries.
  void Function(BuildContext context)? connect;
}

/// Chooses which connected video website is browsed, where image mode keeps its server menu.
class VideoSiteMenuButton extends StatelessWidget {
  const VideoSiteMenuButton({super.key, this.grouped = false});

  /// Inside a capsule beside other buttons, rather than in one of its own.
  final bool grouped;

  @override
  Widget build(BuildContext context) {
    final store = VideoStore.shared;
    // Image mode's server menu; one video website is browsed at a time.
    return LibrarySiteMenu(
      sites: [for (final site in store.sites) LibrarySite(id: site.id, name: site.name)],
      picking: LibrarySitesOne(
        selected: store.selectedSite?.id,
        select: (id) {
          final site = store.sites.where((site) => site.id == id).firstOrNull;
          if (site != null) store.select(site);
        },
      ),
      label: '${L10n.text('Servers')}: ${store.selectedSite?.name ?? L10n.text('None')}',
      style: grouped ? LibrarySiteMenuStyle.grouped : LibrarySiteMenuStyle.alone,
      connect: (context) => VideoRouter.shared.connect?.call(context),
    );
  }
}

/// Whether a bar sits above the tabs: the small player, or Up Next while nothing plays.
abstract final class VideoBar {
  static bool get visible {
    final stage = VideoPlayback.shared.stage;
    return stage == VideoStage.mini || (stage == VideoStage.hidden && VideoStore.shared.queue.isNotEmpty);
  }

  static double get inset => visible ? readingQueueBarHeight + 8 : 0;

  /// Where notices sit: above the tabs and whichever bar sits over them.
  static double noticeBottom(BuildContext context) => rootAccessoryBottom(context) + inset;
}

/// Saving, queuing and filing a video, with the notice the other libraries show.
abstract final class VideoActions {
  static VideoStore get _store => VideoStore.shared;

  static void toggleSaved(BuildContext context, VideoItem item) {
    if (_store.toggleSaved(item)) {
      showCapsuleNotice(
        context,
        icon: CupertinoIcons.bookmark_fill,
        color: SystemColors.yellow.resolveFrom(context),
        message: L10n.text('video.savedNotice'),
        bottom: VideoBar.noticeBottom(context),
        changeFolder: () => pickFolder(context, item),
      );
    } else {
      showCapsuleNotice(
        context,
        icon: CupertinoIcons.bookmark,
        color: TegnalColors.secondaryLabel.resolveFrom(context),
        message: L10n.text('video.unsavedNotice'),
        bottom: VideoBar.noticeBottom(context),
        haptic: HapticFeedbackKind.selection,
      );
    }
  }

  static void enqueue(BuildContext context, VideoItem item, {bool next = false}) {
    _store.enqueue(item, next: next);
    showCapsuleNotice(
      context,
      icon: CupertinoIcons.text_badge_plus,
      color: VideoStyle.accent,
      message: L10n.text('video.queuedNotice'),
      bottom: VideoBar.noticeBottom(context),
    );
  }

  static void filed(BuildContext context, VideoItem item, String folder) => showCapsuleNotice(
    context,
    icon: CupertinoIcons.bookmark_fill,
    color: SystemColors.yellow.resolveFrom(context),
    message: L10n.text("Saved to folder '%@'", [folder]),
    bottom: VideoBar.noticeBottom(context),
    changeFolder: () => pickFolder(context, item),
  );

  static void perform(BuildContext context, VideoCardAction action, VideoItem item) {
    switch (action) {
      case VideoCardAction.save:
        toggleSaved(context, item);
      case VideoCardAction.upNext:
        enqueue(context, item);
      case VideoCardAction.folder:
        pickFolder(context, item);
      case VideoCardAction.none || VideoCardAction.menu:
        break;
    }
  }

  /// The folder list a saved video is filed from, the same sheet the other libraries show.
  static Future<void> pickFolder(BuildContext context, VideoItem item) async {
    String? filed;
    final navigator = Navigator.of(context, rootNavigator: true);
    await showAppSheet<void>(
      context,
      grabber: true,
      medium: true,
      builder: (sheetContext, controller) {
        final current = _store.folderID(item);
        void file(String id, String name) {
          _store.move(item, id);
          filed = name;
          Navigator.of(sheetContext).pop();
        }

        return FolderPickerSheet(
          scrollController: controller,
          rows: [
            for (final folder in _store.shownFolders(L10n.text('Uncategorized')))
              FolderPickerRow(id: folder.id, name: folder.name, color: folder.color, isCurrent: folder.id == current),
          ],
          pick: (row) => file(row.id, row.name),
          create: (_) {},
          named: (name) {
            final folder = _store.addFolder(name);
            if (folder != null) file(folder.id, folder.name);
          },
        );
      },
    );
    if (filed != null && navigator.context.mounted && context.mounted) VideoActions.filed(context, item, filed!);
  }

  /// The system share sheet; a computer copies the address and says so.
  static Future<void> share(BuildContext context, String key) async {
    final copied = await AppShare.text(VideoSources.current.shareURL(key));
    if (copied && context.mounted) showTransientMessage(context, L10n.text('Copied'));
  }
}

/// The actions a video offers wherever it is listed (`VideoItemMenu`).
List<ContextMenuAction> videoItemMenu(BuildContext context, VideoItem item, {bool opensUploader = true, List<ContextMenuAction> extra = const []}) {
  final store = VideoStore.shared;
  final saved = store.isSaved(item);
  final uploader = item.uploader;
  return [
    ContextMenuAction(title: L10n.text('video.play'), icon: CupertinoIcons.play_fill, onSelected: () => VideoPlayback.shared.open(item)),
    ContextMenuAction(title: L10n.text('Play Next'), icon: CupertinoIcons.text_insert, onSelected: () => VideoActions.enqueue(context, item, next: true)),
    ContextMenuAction(title: L10n.text('video.addToUpNext'), icon: CupertinoIcons.text_badge_plus, onSelected: () => VideoActions.enqueue(context, item)),
    ContextMenuAction(
      title: L10n.text(saved ? 'Remove from Saved' : 'Save'),
      icon: saved ? CupertinoIcons.bookmark_fill : CupertinoIcons.bookmark,
      startsSection: true,
      onSelected: () => VideoActions.toggleSaved(context, item),
    ),
    ContextMenuAction(title: L10n.text('Save to Folder'), icon: CupertinoIcons.folder, onSelected: () => VideoActions.pickFolder(context, item)),
    if (VideoDownloads.shared.download(item) == null)
      ContextMenuAction(title: L10n.text('video.download'), icon: CupertinoIcons.arrow_down_circle, onSelected: () => VideoDownloads.shared.add(item))
    else
      ContextMenuAction(
        title: L10n.text('video.removeDownload'),
        icon: CupertinoIcons.trash,
        destructive: true,
        onSelected: () => VideoDownloads.shared.remove(item),
      ),
    if (uploader != null && opensUploader)
      ContextMenuAction(title: uploader.name, icon: CupertinoIcons.person_crop_circle, onSelected: () => VideoRouter.shared.openPerson(uploader)),
    ContextMenuAction(title: L10n.text('Share'), icon: CupertinoIcons.square_arrow_up, onSelected: () => VideoActions.share(context, item.key)),
    ...extra,
  ];
}

/// A video's picture from the cache, with a quiet placeholder while it loads.
class VideoThumbnail extends StatefulWidget {
  const VideoThumbnail({super.key, required this.item});
  final VideoItem item;

  @override
  State<VideoThumbnail> createState() => _VideoThumbnailState();
}

class _VideoThumbnailState extends State<VideoThumbnail> {
  Uint8List? _image;

  /// What this cell asked for; called off when it leaves or shows another video.
  LoadCancel? _cancel;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _load();
    SiteCooldown.shared.addListener(_cooldownChanged);
  }

  /// A website that paused pictures answers again: a missing one is asked for once more.
  void _cooldownChanged() {
    final url = widget.item.thumbnailURL;
    if (_image != null || _loading || url == null || !mounted) return;
    if (SiteCooldown.shared.cooling(Uri.tryParse(url)?.host) == null) _load();
  }

  @override
  void didUpdateWidget(VideoThumbnail old) {
    super.didUpdateWidget(old);
    if (old.item.id != widget.item.id) _load();
  }

  @override
  void dispose() {
    SiteCooldown.shared.removeListener(_cooldownChanged);
    _cancel?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    _cancel?.cancel();
    _cancel = null;
    final cache = VideoThumbnailCache.shared;
    final id = widget.item.id;
    _image = cache?.cachedItem(widget.item);
    if (_image != null || cache == null) return;
    final cancel = _cancel = LoadCancel();
    _loading = true;
    final loaded = await cache.image(widget.item, cancel: cancel);
    if (identical(_cancel, cancel)) _loading = false;
    if (mounted && widget.item.id == id && !cancel.isCancelled) setState(() => _image = loaded);
  }

  @override
  Widget build(BuildContext context) {
    final image = _image;
    return ColoredBox(
      color: TegnalColors.coverPlaceholder.resolveFrom(context),
      child: image != null
          // With Censor on, only a strong blur of the picture.
          ? CensorVeiled(Image.memory(image, fit: BoxFit.cover, width: double.infinity, height: double.infinity, gaplessPlayback: true))
          : Center(child: Icon(CupertinoIcons.play_rectangle_fill, size: 28, color: TegnalColors.tertiaryLabel.resolveFrom(context))),
    );
  }
}

/// A picture by its address: a person's face, a category's tile.
class VideoRemoteImage extends StatefulWidget {
  const VideoRemoteImage({super.key, required this.url, this.icon = CupertinoIcons.person_fill});
  final String? url;
  final IconData icon;

  @override
  State<VideoRemoteImage> createState() => _VideoRemoteImageState();
}

class _VideoRemoteImageState extends State<VideoRemoteImage> {
  Uint8List? _image;
  LoadCancel? _cancel;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(VideoRemoteImage old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url) _load();
  }

  @override
  void dispose() {
    _cancel?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    _cancel?.cancel();
    _cancel = null;
    final url = widget.url, cache = VideoThumbnailCache.shared;
    _image = url == null ? null : cache?.cachedURL(url);
    if (url == null || cache == null || _image != null) return;
    final cancel = _cancel = LoadCancel();
    final loaded = await cache.imageAt(url, cancel: cancel);
    if (mounted && widget.url == url && !cancel.isCancelled) setState(() => _image = loaded);
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: TegnalColors.coverPlaceholder.resolveFrom(context),
    child: _image != null
        ? CensorVeiled(Image.memory(_image!, fit: BoxFit.cover, width: double.infinity, height: double.infinity, gaplessPlayback: true))
        : Center(child: Icon(widget.icon, color: TegnalColors.tertiaryLabel.resolveFrom(context))),
  );
}

class VideoAvatar extends StatelessWidget {
  const VideoAvatar({super.key, required this.person, this.size = 40});
  final VideoPerson person;
  final double size;

  static const _palette = [
    [Color(0xFFFF9500), Color(0xFFFF2D55)],
    [Color(0xFFAF52DE), Color(0xFF007AFF)],
    [Color(0xFF30B0C7), Color(0xFF34C759)],
    [Color(0xFF5856D6), Color(0xFFAF52DE)],
    [Color(0xFFFF2D55), Color(0xFFFF3B30)],
    [Color(0xFF007AFF), Color(0xFF32ADE6)],
  ];

  static List<Color> colors(String key) {
    var sum = 0;
    for (final unit in key.runes) {
      sum = (sum * 31 + unit) % 9973;
    }
    return _palette[sum % _palette.length];
  }

  @override
  Widget build(BuildContext context) {
    final picture = person.avatarURL != null
        ? VideoRemoteImage(url: person.avatarURL)
        // Lists name the uploader without a picture; their initial stands in.
        : DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(colors: colors(person.id), begin: Alignment.topLeft, end: Alignment.bottomRight),
            ),
            child: Center(
              child: Text(
                person.name.isEmpty ? '' : person.name.characters.first.toUpperCase(),
                style: TegnalType.style(size * 0.42, weight: FontWeight.w700, color: const Color(0xFFFFFFFF)),
              ),
            ),
          );
    return SizedBox.square(
      dimension: size,
      child: person.kind == VideoPersonKind.channel
          ? ClipRSuperellipse(borderRadius: BorderRadius.circular(size * 0.26), child: picture)
          : ClipOval(child: picture),
    );
  }
}

/// A small label over a picture, drawn as the other libraries draw a work's page count and language.
class VideoBadge extends StatelessWidget {
  const VideoBadge({super.key, required this.parts, this.scale = 1});
  final List<String> parts;
  final double scale;

  @override
  Widget build(BuildContext context) {
    final label = TegnalColors.label.resolveFrom(context);
    final style = TegnalType.style(11 * scale, weight: FontWeight.w700, color: label).copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
    return ClipPath(
      clipper: const ShapeBorderClipper(shape: StadiumBorder()),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: CupertinoTheme.brightnessOf(context) == Brightness.dark ? const Color(0x99606060) : const Color(0x99FFFFFF),
          shape: const StadiumBorder(),
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: 6 * scale < 4 ? 4 : 6 * scale, vertical: 2 * scale < 2 ? 2 : 2 * scale),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (index, part) in parts.indexed) ...[
                if (index > 0) ...[
                  SizedBox(width: 4 * scale),
                  Container(width: 1, height: 11 * scale * 0.85, color: label.withValues(alpha: 0.55)),
                  SizedBox(width: 4 * scale),
                ],
                Text(part, maxLines: 1, style: style, textScaler: TextScaler.noScaling),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// A video kept on this device: a black check on white at the picture's top left, shaped and spaced like
/// the length badge at the bottom (same type size, padding and inset from the corner), so it follows the
/// picture's rounded corner, as comics' downloaded mark follows the page badge.
class VideoDownloadedBadge extends StatelessWidget {
  const VideoDownloadedBadge({super.key, this.scale = 1});
  final double scale;

  @override
  Widget build(BuildContext context) {
    const black = Color(0xFF000000);
    final style = TegnalType.style(11 * scale, weight: FontWeight.w700, color: black);
    return ExcludeSemantics(
      child: DecoratedBox(
        decoration: const ShapeDecoration(color: Color(0xFFFFFFFF), shape: StadiumBorder()),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: 6 * scale < 4 ? 4 : 6 * scale, vertical: 2 * scale < 2 ? 2 : 2 * scale),
          // As tall as a line of the length badge's lettering, so both capsules are the same height.
          child: Stack(
            alignment: Alignment.center,
            children: [
              Opacity(
                opacity: 0,
                child: Text('0', maxLines: 1, style: style, textScaler: TextScaler.noScaling),
              ),
              Icon(CupertinoIcons.checkmark_alt, size: 11 * scale, color: black),
            ],
          ),
        ),
      ),
    );
  }
}

/// How far a video was watched, along the bottom edge of its picture.
class VideoWatchedBar extends StatelessWidget {
  const VideoWatchedBar({super.key, required this.watch});
  final VideoWatch? watch;

  @override
  Widget build(BuildContext context) {
    final watch = this.watch;
    if (watch == null || watch.position <= 5) return const SizedBox.shrink();
    return SizedBox(
      height: 3,
      child: Stack(
        children: [
          const Positioned.fill(child: ColoredBox(color: Color(0x4DFFFFFF))),
          FractionallySizedBox(
            widthFactor: watch.finished ? 1 : watch.fraction,
            child: const ColoredBox(color: VideoStyle.accent),
          ),
        ],
      ),
    );
  }
}

/// What a list shows when it could not be read.
class VideoFailureView extends StatelessWidget {
  const VideoFailureView({super.key, required this.error, required this.retry});
  final VideoError error;
  final VoidCallback retry;

  @override
  Widget build(BuildContext context) {
    final message = VideoText.message(error);
    return ContentUnavailable(
      icon: message.icon,
      title: message.title,
      description: message.detail,
      action: CupertinoButton.filled(onPressed: retry, child: Text(L10n.text('Try Again'))),
    );
  }
}

/// A press that gives a little, as a physical key does.
class VideoPress extends StatefulWidget {
  const VideoPress({super.key, required this.child, required this.onTap, this.scale = 0.96, this.label});
  final Widget child;
  final VoidCallback? onTap;
  final double scale;
  final String? label;

  @override
  State<VideoPress> createState() => _VideoPressState();
}

class _VideoPressState extends State<VideoPress> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: widget.label,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      onTapDown: (_) => setState(() => _pressed = true),
      onTapUp: (_) => setState(() => _pressed = false),
      onTapCancel: () => setState(() => _pressed = false),
      child: AnimatedScale(
        scale: _pressed ? widget.scale : 1,
        duration: const Duration(milliseconds: 180),
        child: AnimatedOpacity(opacity: _pressed ? 0.85 : 1, duration: const Duration(milliseconds: 180), child: widget.child),
      ),
    ),
  );
}
