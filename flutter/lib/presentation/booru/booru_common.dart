import '../local_folders/local_folder_views.dart' show LocalFolderConnect;
import '../works/saved_fast_scroll.dart' show GridColumnsMemo;
import 'censor_settings_view.dart';
import '../../core/support/load_gate.dart';
import '../../core/support/network_bypass.dart' show SiteCooldown;
import '../../core/censor/censor_settings.dart';

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';

import '../../core/booru/booru_client.dart';
import '../../core/booru/booru_models.dart';
import '../../core/booru/booru_store.dart';
import '../../core/booru/booru_image_cache.dart';
import '../../core/storage/app_database.dart';
import '../../core/storage/folder_rules.dart' show DownloadedPosts;
import '../../core/storage/media_arrangement.dart';
import '../../core/taste/taste_models.dart';
import '../../core/support/l10n.dart';
import '../../core/support/preferences.dart';
import '../content/author_runs.dart';
import '../content/content_bookmark.dart';
import '../content/explore_view.dart' show ContentUnavailable;
import '../content/reader_models.dart' show ThumbnailAction, ThumbnailGesture;
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import '../navigation/app_header.dart';
import '../navigation/app_state.dart';
import '../settings/downloads_view.dart';
import '../works/artwork_grid.dart';
import '../works/library_site_menu.dart';
import '../library/folder_arrangement_views.dart' show MediaGroupStrip;
import '../content/reading_queue_views.dart';
import '../../core/support/app_platform.dart';
import '../design/pointer_hover.dart';
export '../works/saved_fast_scroll.dart' show GridColumnsMemo;

/// What every image-mode screen shares, created once with the root.
class BooruContext {
  BooruContext({
    required this.state,
    required this.store,
    required this.source,
    required this.thumbnails,
    required this.viewerImages,
    required this.database,
    required this.preferences,
    required this.booruDefaults,
    required this.downloads,
    this.fixture = false,
    this.refreshSaved,
  });

  /// Pull to refresh in image Saved: reads the signed-in servers' favorites and the synced library
  /// again. Null where there is nothing to refresh, as in tests.
  final Future<void> Function()? refreshSaved;

  final AppState state;
  final BooruStore store;
  final BooruProviding source;
  final BooruImageCache thumbnails;
  final BooruImageCache viewerImages;

  /// The comics database, for the shared search retention and taste settings.
  final AppDatabase database;

  /// `browserPreferences`, which hold both libraries' grid settings.
  final Preferences preferences;

  /// `ReaderPreferences.booruDefaults`: the image viewer's own settings.
  final Preferences booruDefaults;
  final DownloadsContext downloads;

  /// Offline fixture runs draw generated thumbnails, as the native UI tests do.
  final bool fixture;

  ArtworkGridPreferences get gridPreferences => ArtworkGridPreferences(
    columns: preferences.integer('booru.grid_columns').clamp(0, 5),
    removesPadding: preferences.boolean('booru.grid.noPadding') ?? false,
  );

  int get folderColumns => preferences.integer('booru.folder_columns').clamp(0, 5);

  bool get fitsThumbnails => booruDefaults.boolean('booru.fitThumbnails') ?? false;

  /// Settings → Appearance → Thumbnail Quality: which of a site's sizes grid cells load.
  BooruImageQuality get thumbnailQuality => BooruImageQuality.stored(booruDefaults, BooruImageQuality.thumbnailKey);

  /// Settings → Viewer → Image Quality: which of a site's sizes the viewer loads.
  BooruImageQuality get imageQuality => BooruImageQuality.stored(booruDefaults, BooruImageQuality.viewerKey);

  bool get remembersHistory => booruDefaults.boolean('booru.rememberHistory') ?? true;

  /// `booru.useEmbeddedBrowser`: Explore shows the website instead of the image grid.
  static const embeddedBrowserKey = 'booru.useEmbeddedBrowser';
  bool get useEmbeddedBrowser => AppPlatform.hasWebView && (booruDefaults.boolean(embeddedBrowserKey) ?? false);
  set useEmbeddedBrowser(bool value) {
    booruDefaults.set(embeddedBrowserKey, value);
    embeddedBrowserChanges.value++;
  }

  /// Counts changes to [useEmbeddedBrowser], so open feeds switch between the grid and the website.
  final embeddedBrowserChanges = ValueNotifier<int>(0);

  /// Settings › Explore & Search › Group Works by Artist: off, Explore is rows of images only.
  bool get groupsArtists => booruDefaults.boolean(AuthorRuns.booruPreferenceKey) ?? true;
  set groupsArtists(bool value) {
    booruDefaults.set(AuthorRuns.booruPreferenceKey, value);
    groupsArtistsChanges.value++;
  }

  /// Settings › Explore & Search › Group Unknown Artists Together: off, images naming no artist stay cards.
  bool get groupsUnknownArtists => booruDefaults.boolean(AuthorRuns.booruUnknownPreferenceKey) ?? false;
  set groupsUnknownArtists(bool value) {
    booruDefaults.set(AuthorRuns.booruUnknownPreferenceKey, value);
    groupsArtistsChanges.value++;
  }

  /// Counts changes to [groupsArtists] and [groupsUnknownArtists], so an open Explore lays out its lines again.
  final groupsArtistsChanges = ValueNotifier<int>(0);

  bool get safeMode => preferences.boolean('booru.safeMode') ?? false;

  /// Censor is on (`CensorState`): every mode stays open and covers its pictures instead.
  bool get censorEnabled => CensorState.shared?.enabled ?? false;

  /// Comics Mode and Video Mode are closed: only Safe Mode closes them. Censor covers their pictures instead.
  bool get adultModesClosed => safeMode;

  /// `booruSafeMode`'s switch: Saved and Explore keep to Safebooru, whose images are all ages,
  /// in both modes, and Comics Mode browses its pools. Turning it off chooses the servers chosen
  /// before again.
  set safeMode(bool value) {
    if (value == safeMode) return;
    preferences.set('booru.safeMode', value);
    if (value) {
      store.enterSafeMode();
    } else {
      store.leaveSafeMode();
    }
    // The comics tabs swap between the library and Safebooru's pools.
    state.appearanceChanged();
  }

  BooruServer? server(String id) {
    for (final server in store.servers) {
      if (server.id == id) return server;
    }
    return null;
  }

  /// `BooruFavoriteAction.toggle` as a save notice.
  WorkSaveFeedback toggleFavorite(BooruPost post, {DiscoveryContext? context}) => WorkSaveFeedback.perform(() {
    final saved = store.isFavorite(post);
    store.toggleFavorite(post, context: context);
    return saved ? const WorkSaveResult.removed(TasteMode.booru) : const WorkSaveResult.added(TasteMode.booru);
  });
}

/// `BooruThumbnail`: the preview image filling its cell, cached across screens.
class BooruThumbnail extends StatefulWidget {
  const BooruThumbnail({super.key, required this.post, required this.server, required this.booru});
  final BooruPost post;
  final BooruServer server;
  final BooruContext booru;

  @override
  State<BooruThumbnail> createState() => _BooruThumbnailState();
}

/// The decode width for a thumbnail of this size, as the native cache decodes it: the shorter
/// side keeps about 720 pixels, so a tall or wide image cropped to fill a cell stays sharp,
/// the longer side stops at 2048, and the file is never enlarged.
int booruThumbnailDecodeWidth(int width, int height) {
  const shortSide = 720, longSide = 2048;
  final long = width > height ? width : height;
  final short = (width < height ? width : height).clamp(1, 1 << 30);
  final scale = [1.0, shortSide / short, longSide / long].reduce((a, b) => a < b ? a : b);
  return (width * scale).round().clamp(1, width);
}

class _BooruThumbnailState extends State<BooruThumbnail> {
  Uint8List? _image;
  int? _decodeWidth;
  bool _failed = false;
  int _generation = 0;

  /// What this cell asked for; called off when it leaves or shows another image.
  LoadCancel? _cancel;

  /// Decode widths of recent thumbnails, so cached ones draw at once.
  static final _decodeWidths = <String, int>{};

  /// Settings → Appearance → Thumbnail Quality picks which of the site's sizes the cell loads.
  String? get _url => widget.post.thumbnailURL(widget.booru.thumbnailQuality);

  /// The address the cell last asked for, so a new one (another image or level) loads again.
  String? _requested;

  @override
  void initState() {
    super.initState();
    _load();
    SiteCooldown.shared.addListener(_cooldownChanged);
  }

  /// A website that paused this picture's download answers again: a failed cell asks once more.
  void _cooldownChanged() {
    final url = _url;
    if (!_failed || url == null || !mounted) return;
    if (SiteCooldown.shared.cooling(Uri.tryParse(url)?.host) == null) _load();
  }

  @override
  void didUpdateWidget(BooruThumbnail old) {
    super.didUpdateWidget(old);
    if (old.post.id != widget.post.id || _requested != _url) {
      _image = null;
      _decodeWidth = null;
      _load();
    }
  }

  @override
  void dispose() {
    SiteCooldown.shared.removeListener(_cooldownChanged);
    // A cell scrolled away stops waiting; a download no other cell wants is dropped.
    _cancel?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final generation = ++_generation;
    _cancel?.cancel();
    _cancel = null;
    _failed = false;
    final url = _requested = _url;
    if (widget.booru.fixture) return;
    if (url == null) {
      setState(() => _failed = true);
      return;
    }
    final cached = widget.booru.thumbnails.cached(url, widget.server);
    final known = _decodeWidths[url];
    if (cached != null && known != null) {
      _image = cached;
      _decodeWidth = known;
      return;
    }
    try {
      final cancel = _cancel = LoadCancel();
      // The post names the image, so a saved one keeps its thumbnail for good.
      final data = cached ?? await widget.booru.thumbnails.load(url, widget.server, post: widget.post, cancel: cancel);
      final width = await _measure(data);
      if (width != null) {
        if (_decodeWidths.length >= 512) _decodeWidths.remove(_decodeWidths.keys.first);
        _decodeWidths[url] = width;
      }
      if (mounted && generation == _generation) {
        setState(() {
          _image = data;
          _decodeWidth = width;
        });
      }
    } on LoadCancelled {
      // The cell left or moved on to another image.
    } on Object {
      if (mounted && generation == _generation) setState(() => _failed = true);
    }
  }

  /// Reads only the image header for its size.
  static Future<int?> _measure(Uint8List data) async {
    try {
      final buffer = await ui.ImmutableBuffer.fromUint8List(data);
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      final width = booruThumbnailDecodeWidth(descriptor.width, descriptor.height);
      descriptor.dispose();
      buffer.dispose();
      return width;
    } on Object {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = CensorState.shared;
    if (state == null) return _build(context, censorEnabled: false);
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) => _build(context, censorEnabled: state.enabled),
    );
  }

  Widget _build(BuildContext context, {required bool censorEnabled}) {
    final image = _image;
    final Widget content;
    if (widget.booru.fixture) {
      // A wide two-color image through the same fill as real thumbnails.
      content = FittedBox(
        fit: widget.booru.fitsThumbnails ? BoxFit.contain : BoxFit.cover,
        clipBehavior: Clip.hardEdge,
        child: SizedBox(
          width: 1600,
          height: 300,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: ColoredBox(color: SystemColors.indigo.resolveFrom(context))),
              Expanded(child: ColoredBox(color: SystemColors.cyan.resolveFrom(context))),
            ],
          ),
        ),
      );
    } else if (image != null && censorEnabled) {
      // With Censor on, thumbnails are never checked: they show only as a strong blur.
      content = CensorVeil(image: image, fit: widget.booru.fitsThumbnails ? BoxFit.contain : BoxFit.cover);
    } else if (image != null) {
      content = LayoutBuilder(
        builder: (context, constraints) => Image.memory(
          image,
          fit: widget.booru.fitsThumbnails ? BoxFit.contain : BoxFit.cover,
          width: constraints.maxWidth,
          height: constraints.maxHeight,
          cacheWidth: _decodeWidth,
          gaplessPlayback: true,
          filterQuality: FilterQuality.medium,
          errorBuilder: (context, _, _) => _failure(context),
        ),
      );
    } else if (_failed) {
      content = _failure(context);
    } else {
      content = const Center(child: CupertinoActivityIndicator());
    }
    return IgnorePointer(
      child: ColoredBox(color: TegnalColors.coverPlaceholder.resolveFrom(context), child: content),
    );
  }

  Widget _failure(BuildContext context) =>
      Center(child: Icon(CupertinoIcons.exclamationmark_triangle, color: TegnalColors.secondaryLabel.resolveFrom(context)));
}

/// `BooruThumbnailCardLayout`: a 0.78 card with its video or animation badge and,
/// in feeds, a heart on favorites.
class BooruThumbnailCard extends StatelessWidget {
  const BooruThumbnailCard({super.key, required this.post, required this.style, required this.cover, this.showsFavorite = false, this.isFavorite = false});
  final BooruPost post;
  final ArtworkCellStyle style;
  final Widget cover;
  final bool showsFavorite;
  final bool isFavorite;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(style.radius(16));
    final downloaded = DownloadedPosts.contains(post.id);
    final card = ClipRRect(
      borderRadius: radius,
      child: ColoredBox(
        color: TegnalColors.secondaryBackground.resolveFrom(context),
        child: AspectRatio(
          aspectRatio: 0.78,
          child: Stack(
            fit: StackFit.expand,
            children: [
              cover,
              if (post.isVideo || post.isAnimated)
                Positioned(
                  right: style.inset(8),
                  top: style.inset(8),
                  child: _Badge(
                    style: style,
                    child: Icon(
                      post.isVideo ? CupertinoIcons.play_fill : CupertinoIcons.sparkles,
                      size: style.fontSize(10) + 2,
                      color: TegnalColors.label.resolveFrom(context),
                    ),
                  ),
                ),
              if (showsFavorite && isFavorite || downloaded)
                Positioned(
                  left: style.inset(8),
                  top: style.inset(8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: style.inset(4),
                    children: [
                      if (showsFavorite && isFavorite)
                        _Badge(
                          style: style,
                          circle: true,
                          child: Icon(CupertinoIcons.heart_fill, size: style.fontSize(13), color: SystemColors.pink.resolveFrom(context)),
                        ),
                      // An image downloaded to this device opens from it; the mark says so before it
                      // is opened. A black check on white, shaped and spaced like the video badge opposite.
                      if (downloaded)
                        ExcludeSemantics(
                          child: Container(
                            padding: EdgeInsets.all(style.inset(6)),
                            decoration: const ShapeDecoration(color: Color(0xFFFFFFFF), shape: StadiumBorder()),
                            child: Icon(CupertinoIcons.checkmark, size: style.fontSize(10) + 2, color: const Color(0xFF000000)),
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    return downloaded ? Semantics(value: L10n.text('Downloaded'), child: card) : card;
  }
}

/// `.ultraThinMaterial` under a small symbol.
class _Badge extends StatelessWidget {
  const _Badge({required this.style, required this.child, this.circle = false});
  final ArtworkCellStyle style;
  final Widget child;
  final bool circle;

  @override
  Widget build(BuildContext context) => Container(
    padding: EdgeInsets.all(style.inset(circle ? 8 : 6)),
    decoration: ShapeDecoration(
      color: TegnalColors.background.resolveFrom(context).withValues(alpha: 0.55),
      shape: circle ? const CircleBorder() : const StadiumBorder(),
    ),
    child: child,
  );
}

/// `BooruPostGrid`: posts in the shared artwork grid. Feeds hold a card to favorite it;
/// a selection marks cards instead of opening them.

class BooruPostGridSliver extends StatelessWidget {
  const BooruPostGridSliver({
    super.key,
    required this.booru,
    required this.posts,
    required this.open,
    this.showsFavorite = false,
    this.selection,
    this.toggleSelection,
    this.hold,
    this.holdSaves = false,
    this.fileIntoFolder,
    this.prefetch,
    this.topMarginScale = 1,
    this.itemKey,
    this.lines,
    this.openGroup,
    this.openArtist,
    this.columnsMemo,
    this.groupKey,
  });

  final BooruContext booru;
  final List<BooruPost> posts;
  final ValueChanged<BooruPost> open;
  final bool showsFavorite;
  final Set<String>? selection;
  final ValueChanged<BooruPost>? toggleSelection;
  final void Function(BuildContext context, BooruPost post)? hold;

  /// Whether [hold] saves the image, which then presses like a held comic. Such a grid also
  /// follows the image-mode thumbnail gestures chosen in Settings.
  final bool holdSaves;

  /// Files the image into a folder, for a gesture set to do that.
  final void Function(BuildContext context, BooruPost post)? fileIntoFolder;

  /// Asks for the next page as the last rows appear.
  final VoidCallback? prefetch;
  final double topMarginScale;

  /// Lets a feed scroll back to the post a viewer ended on.
  final GlobalKey Function(String id)? itemKey;

  /// A Saved folder's groups, each one strip; null lists the images as they come.
  final List<MediaLine<BooruPost>>? lines;
  final ValueChanged<MediaGroupPage>? openGroup;

  /// Explore puts one artist's images close together into one strip, as the comics feed does;
  /// the strip's heading searches the artist. Null never groups.
  final ValueChanged<String>? openArtist;

  /// Told the columns the grid lays out, so the viewer can step through the images as shown.
  final GridColumnsMemo? columnsMemo;

  /// Each group strip's key, so Go to Group… lands on the strip itself once it is built.
  final GlobalKey Function(String id)? groupKey;

  /// The images in the order Explore shows them: a run's images together where its strip is.
  static List<BooruPost> displayOrder(List<BooruPost> posts, int columns, {bool unknown = false}) {
    final runs = AuthorRuns.runs([for (final post in posts) post.runArtists], columns: columns, unknown: unknown);
    return [
      for (final line in AuthorRuns.lines(posts.length, runs, columns))
        for (final position in line.positions) posts[position],
    ];
  }

  static String _id(BooruPost post) => post.id;

  @override
  Widget build(BuildContext context) {
    final favorites = booru.store.favoriteIDs;
    final threshold = posts.length - 8;
    Widget cell(BuildContext context, int index, ArtworkCellStyle style) {
      if (index >= threshold) prefetch?.call();
      return _cell(context, posts[index], style, favorites);
    }

    Widget row(List<int> positions, ArtworkCellStyle style, Key key) => Row(
      key: key,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var column = 0; column < style.columns; column++) ...[
          if (column > 0) SizedBox(width: style.spacing),
          Expanded(child: column < positions.length ? cell(context, positions[column], style) : const SizedBox.shrink()),
        ],
      ],
    );

    final lines = this.lines;
    if (lines != null && lines.isNotEmpty) {
      final positions = <String, int>{};
      for (var index = 0; index < posts.length; index++) {
        positions.putIfAbsent(posts[index].id, () => index);
      }
      final rowsByColumns = <int, List<MediaRow<BooruPost>>>{};
      List<MediaRow<BooruPost>> rows(int columns) => rowsByColumns.putIfAbsent(columns, () => MediaRow.rows(lines, columns, id: _id));
      return ArtworkGridSliver.lines(
        topMarginScale: topMarginScale,
        preferences: booru.gridPreferences,
        lineCount: (style) {
          columnsMemo?.value = style.columns;
          return rows(style.columns).length;
        },
        lineBuilder: (context, index, style) {
          final line = rows(style.columns)[index];
          if (line.group case final group?) {
            final strip = MediaGroupStrip<BooruPost>(
              group: group,
              library: MediaLibrary.images,
              ratio: 0.78,
              style: style,
              open: () => openGroup?.call(group.page),
              card: (post, strip) => cell(context, positions[post.id] ?? 0, strip),
            );
            return KeyedSubtree(
              key: ValueKey(('group', group.id)),
              child: groupKey == null ? strip : KeyedSubtree(key: groupKey!(group.id), child: strip),
            );
          }
          return row([for (final post in line.cards!) positions[post.id] ?? 0], style, ValueKey(line.id));
        },
      );
    }
    final openArtist = this.openArtist;
    if (openArtist != null) {
      final linesByColumns = <int, List<AuthorRunLine>>{};
      List<AuthorRunLine> runLines(int columns) => linesByColumns.putIfAbsent(columns, () {
        columnsMemo?.value = columns;
        return AuthorRuns.lines(posts.length, AuthorRuns.runs([for (final post in posts) post.runArtists], columns: columns, unknown: booru.groupsUnknownArtists), columns);
      });
      return ArtworkGridSliver.lines(
        topMarginScale: topMarginScale,
        preferences: booru.gridPreferences,
        lineCount: (style) => runLines(style.columns).length,
        lineBuilder: (context, index, style) {
          final line = runLines(style.columns)[index];
          final run = line.run;
          if (run != null) {
            return Semantics(
              key: ValueKey(('run', posts[run.members.first].id)),
              container: true,
              identifier: 'booru.authorRun.${posts[run.members.first].postID}',
              child: AuthorRunCard(
                artist: BooruPostArrangement.readableTag(run.artist),
                count: run.members.length,
                style: style,
                openArtist: run.unknown ? null : () => openArtist(run.artist),
                card: (member, strip) => cell(context, run.members[member], strip),
              ),
            );
          }
          return row(line.positions, style, ValueKey(posts[line.first].id));
        },
      );
    }
    return ArtworkGridSliver(
      itemCount: posts.length,
      topMarginScale: topMarginScale,
      preferences: booru.gridPreferences,
      itemBuilder: (context, index, style) {
        columnsMemo?.value = style.columns;
        return cell(context, index, style);
      },
    );
  }

  Widget _cell(BuildContext context, BooruPost post, ArtworkCellStyle style, Set<String> favorites) {
    final server = booru.server(post.serverID);
    if (server == null) return const SizedBox.shrink();
    final selection = this.selection;
    final card = BooruThumbnailCard(
      post: post,
      style: style,
      showsFavorite: showsFavorite,
      isFavorite: favorites.contains(post.id),
      cover: BooruThumbnail(post: post, server: server, booru: booru),
    );
    return Semantics(
      key: itemKey?.call(post.id),
      button: true,
      label: '${server.displayName} · ${post.postID}',
      value: selection != null
          ? (selection.contains(post.id) ? L10n.text('Selected') : '')
          : showsFavorite
          ? WorkSaveResult.accessibilityValue(saved: favorites.contains(post.id), mode: TasteMode.booru)
          : '',
      child: Builder(
        // A hold that saves presses the image as comics do; one that opens a menu does not.
        builder: (cardContext) => selection == null && hold != null && holdSaves
            ? ValueListenableBuilder<int>(
                valueListenable: ThumbnailGesture.changes,
                builder: (_, _, _) {
                  void perform(ThumbnailGesture gesture) => switch (gesture.action(booru: true)) {
                    ThumbnailAction.open => open(post),
                    ThumbnailAction.favorite => hold!(cardContext, post),
                    ThumbnailAction.folder => fileIntoFolder?.call(cardContext, post),
                    _ => null,
                  };
                  return WorkHold(
                    onTap: () => perform(ThumbnailGesture.tap),
                    onDoubleTap: ThumbnailGesture.doubleTap.action(booru: true) == ThumbnailAction.none ? null : () => perform(ThumbnailGesture.doubleTap),
                    bookmark: () => perform(ThumbnailGesture.hold),
                    child: HoverHighlight(radius: style.radius(12), child: card),
                  );
                },
              )
            : GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => selection != null ? toggleSelection?.call(post) : open(post),
                onLongPress: selection != null || hold == null ? null : () => hold!(cardContext, post),
                child: selection == null
                    ? HoverHighlight(radius: style.radius(12), child: card)
                    : Stack(
                        children: [
                          card,
                          Positioned(right: 10, top: 10, child: _SelectionMark(selected: selection.contains(post.id))),
                        ],
                      ),
              ),
      ),
    );
  }
}

class _SelectionMark extends StatelessWidget {
  const _SelectionMark({required this.selected});
  final bool selected;

  @override
  Widget build(BuildContext context) => selected
      ? Container(
          decoration: const ShapeDecoration(color: Color(0xFFFFFFFF), shape: CircleBorder()),
          child: Icon(CupertinoIcons.checkmark_circle_fill, size: 26, color: SystemColors.blue.resolveFrom(context)),
        )
      : const Icon(CupertinoIcons.circle, size: 26, color: Color(0xFFFFFFFF));
}

/// `BooruServerMenu`: the server button and its menu of servers to search together.
class BooruServerMenuButton extends StatelessWidget {
  const BooruServerMenuButton({super.key, required this.store, this.grouped = false});
  final BooruStore store;

  /// Inside a [ToolbarGroup] beside other buttons, rather than its own glass circle.
  final bool grouped;

  @override
  Widget build(BuildContext context) {
    final names = store.selectedServers.map((server) => server.displayName).join(', ');
    // Safe Mode offers Safebooru alone.
    return LibrarySiteMenu(
      sites: [for (final server in store.selectableServers) LibrarySite(id: server.id, name: server.displayName)],
      picking: LibrarySitesSeveral(
        isOn: store.selectedServerIDs.contains,
        toggle: (id) {
          final server = store.servers.where((server) => server.id == id).firstOrNull;
          if (server != null) store.toggleServer(server);
        },
      ),
      label: '${L10n.text('Servers')}: ${names.isEmpty ? L10n.text('None') : names}',
      connectFolder: (context) => LocalFolderConnect.images(context, store),
      // A lone toolbar button sits in a glass pill barely wider than it is tall.
      style: grouped ? LibrarySiteMenuStyle.grouped : LibrarySiteMenuStyle.pill,
    );
  }
}

/// `BooruNoSelectionView`.
class BooruNoSelectionView extends StatelessWidget {
  const BooruNoSelectionView({super.key});

  @override
  Widget build(BuildContext context) => ContentUnavailable(
    icon: CupertinoIcons.square_stack_3d_up,
    title: L10n.text('No servers selected'),
    message: L10n.text('Choose servers using the server button above. Your saved works are kept.'),
  );
}

/// Scrolls a grid back to the post a viewer ended on, when it differs from the opened one
/// (`BooruViewerReturn`).
void restoreViewerPosition({required String? openedID, required String viewedID, required Map<String, GlobalKey> keys}) {
  if (openedID == null || openedID == viewedID) return;
  final target = keys[viewedID]?.currentContext;
  if (target == null) return;
  unawaited(Scrollable.ensureVisible(target, alignment: 0.5));
}
