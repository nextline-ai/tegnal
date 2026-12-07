import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';

import '../works/comics_tag_row.dart' show GridColumnsButton;
import '../../core/content/manga_urls.dart' show ContentPreferences;
import '../../core/storage/media_arrangement.dart';
import '../../core/support/app_platform.dart';
import '../../core/support/l10n.dart';
import '../../core/video/video_sources.dart';
import '../../core/video/video_account.dart';
import '../../core/video/video_downloads.dart';
import '../../core/video/video_models.dart';
import '../../core/video/video_playback.dart';
import '../../core/video/video_store.dart';
import '../../core/video/video_thumbnail_cache.dart';
import '../design/alert_dialog.dart';
import '../design/app_sheet.dart';
import '../design/context_menu.dart';
import '../design/grouped_form.dart';
import '../design/symbols.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import '../library/folder_arrangement_views.dart' show MediaArrangementMenus, MediaGroupStrip;
import '../library/folder_color_sheet.dart';
import '../library/folder_name_prompt.dart';
import '../library/folder_order_view.dart';
import '../library/folders_view.dart' show ContentUnavailable, FolderBentoFrame, PressableCard, anchorOf, recentFolderColor;
import '../navigation/app_header.dart';
import '../settings/settings_page.dart';
import '../settings/settings_rows.dart';
import '../works/artwork_grid.dart';
import '../works/saved_fast_scroll.dart';
import '../works/search_controls.dart';
import 'video_feed.dart';
import 'video_kit.dart';

/// A video as a row: picture on the left, words on the right. Used wherever many are listed tightly.
class VideoRow extends StatelessWidget {
  const VideoRow({super.key, required this.item, this.subtitle, this.playing = false});
  final VideoItem item;
  final String? subtitle;
  final bool playing;

  @override
  Widget build(BuildContext context) {
    final store = VideoStore.shared;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 150,
          child: ClipRSuperellipse(
            borderRadius: BorderRadius.circular(10),
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  VideoThumbnail(item: item),
                  if (item.duration > 0) Positioned(right: 5, bottom: 5, child: VideoBadge(parts: [VideoFormat.duration(item.duration)])),
                  if (VideoDownloads.shared.isDownloaded(item)) const Positioned(left: 5, top: 5, child: VideoDownloadedBadge()),
                  if (playing)
                    const ColoredBox(
                      color: Color(0x80000000),
                      child: Center(child: Icon(CupertinoIcons.waveform, color: VideoStyle.accent)),
                    ),
                  Positioned(left: 0, right: 0, bottom: 0, child: VideoWatchedBar(watch: store.watch(item))),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                item.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TegnalType.style(15, weight: FontWeight.w500, color: (playing ? VideoStyle.accentText : TegnalColors.label).resolveFrom(context)),
              ),
              const SizedBox(height: 4),
              Text(
                subtitle ?? VideoText.byline(item),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TegnalType.style(12, color: TegnalColors.secondaryLabel.resolveFrom(context)),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// A folder of videos as the other libraries draw a folder: four pictures over its name and count, on its color.
class VideoFolderCard extends StatelessWidget {
  const VideoFolderCard({
    super.key,
    required this.title,
    required this.color,
    required this.items,
    required this.count,
    required this.style,
    this.isGlobal = false,
  });
  final String title;
  final int color;
  final List<VideoItem> items;
  final int count;
  final ArtworkCellStyle style;
  final bool isGlobal;

  @override
  Widget build(BuildContext context) => FolderBentoFrame(
    color: color,
    title: title,
    count: count,
    style: style,
    isGlobal: isGlobal,
    cell: (index, text) => FolderBentoFrame.clip(
      style,
      ColoredBox(
        color: text.withValues(alpha: 0.12),
        child: index < items.length
            ? VideoThumbnail(item: items[index])
            : Center(
                child: Icon(CupertinoIcons.play_rectangle, size: style.fontSize(20), color: text.withValues(alpha: 0.3)),
              ),
      ),
    ),
  );
}

/// Saved in video mode, laid out as the other libraries lay theirs out: a search of everything
/// saved, then the folders as cards, with what was watched lately as the first of them. Videos left
/// part-way sit above the folders, since carrying on with one is what a person most often comes for.
class VideoSavedView extends StatefulWidget {
  const VideoSavedView({super.key});

  /// Syncs the library with the person's cloud copy, where the app has one; pull to refresh runs it.
  static Future<void> Function()? syncLibrary;

  @override
  State<VideoSavedView> createState() => _VideoSavedViewState();
}

class _VideoSavedViewState extends State<VideoSavedView> {
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _scroll = ScrollController();
  VideoStore get _store => VideoStore.shared;

  @override
  void initState() {
    super.initState();
    _store.addListener(_changed);
    VideoDownloads.shared.addListener(_changed);
  }

  @override
  void dispose() {
    _store.removeListener(_changed);
    VideoDownloads.shared.removeListener(_changed);
    _search.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _push(Widget Function() builder) => Navigator.of(context).push(CupertinoPageRoute<void>(builder: (_) => builder()));

  Widget _card(VideoFolder folder, ArtworkCellStyle style) {
    final items = folder.isDownloads ? VideoDownloadsFolder.items(_store) : [for (final entry in _store.savedIn(folder.id)) entry.item];
    return VideoFolderCard(
      title: folder.name,
      color: folder.color,
      items: items.take(4).toList(),
      count: items.length,
      style: style,
      // The globe tells folders apart only when there is more than one website to tell them apart from.
      isGlobal: !folder.isUnfiled && !folder.isDownloads && folder.isGlobal && _store.sites.length > 1,
    );
  }

  /// Pull to refresh: the signed-in website's favorites read again for what is new, and the library
  /// synced again, as comics' Saved does.
  Future<void> _refresh() async {
    final client = VideoRouter.shared.source;
    await Future.wait([
      if (client is VideoSiteClient)
        VideoLibraryRefresh.shared.refreshFavorites(store: _store, folderName: L10n.text('video.account.favoritesFolder'), client: client),
      if (VideoSavedView.syncLibrary case final sync?) sync(),
    ]);
  }

  Future<void> _create() async {
    final result = await showFolderNamePrompt(context);
    if (result != null && result.name.isNotEmpty) _store.addFolder(result.name);
  }

  void _menu(BuildContext cardContext, VideoFolder folder) => showContextMenu(
    cardContext,
    anchor: anchorOf(cardContext),
    child: _card(folder, ArtworkCellStyle(width: anchorOf(cardContext).width)),
    actions: [
      // Downloads keeps its name and color, and goes away by itself once empty, as comics' does.
      if (!folder.isDownloads)
        ContextMenuAction(
          title: L10n.text('Change Color'),
          symbol: (color) => PaletteSymbol(color: color),
          onSelected: () => showAppSheet<void>(
            context,
            medium: true,
            builder: (context, controller) => FolderColorSheet(
              title: folder.name,
              color: folder.color,
              onSelected: (color) => _store.recolor(folder, color),
              preview: (color) => _card(folder.recolored(color), const ArtworkCellStyle(width: 132)),
            ),
          ),
        ),
      if (_store.folders.length > 1)
        ContextMenuAction(
          title: L10n.text('Reorder Folders'),
          icon: CupertinoIcons.arrow_up_arrow_down,
          onSelected: () => showAppSheet<void>(
            context,
            builder: (context, controller) =>
                FolderOrderView<String>(folders: [for (final folder in _store.folders) (id: folder.id, name: folder.name)], save: _store.reorderFolders),
          ),
        ),
      if (!folder.isUnfiled && !folder.isDownloads) ...[
        ContextMenuAction(title: L10n.text('Rename Folder'), icon: CupertinoIcons.pencil, onSelected: () => _rename(folder)),
        // As image mode's: a global folder shows under every website, holding each one's own videos there.
        ContextMenuAction(
          title: L10n.text('Global Folder'),
          icon: CupertinoIcons.globe,
          checked: folder.isGlobal,
          onSelected: () => _store.setGlobal(folder, !folder.isGlobal),
        ),
        ContextMenuAction(title: L10n.text('Delete Folder'), icon: CupertinoIcons.trash, destructive: true, onSelected: () => _confirmDelete(folder)),
      ],
    ],
  );

  Future<void> _rename(VideoFolder folder) async {
    final result = await showFolderNamePrompt(context, title: 'Rename Folder', actionTitle: 'Save', initialName: folder.name);
    if (result != null && result.name.isNotEmpty) _store.rename(folder, result.name);
  }

  Future<void> _confirmDelete(VideoFolder folder) async {
    final delete = await showCupertinoModalPopup<bool>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        title: Text(L10n.text('Delete Folder?')),
        message: Text(L10n.text('Videos in this folder will move to Uncategorized.')),
        actions: [CupertinoActionSheetAction(isDestructiveAction: true, onPressed: () => Navigator.pop(context, true), child: Text(L10n.text('Delete')))],
        cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(context, false), child: Text(L10n.text('Cancel'))),
      ),
    );
    if (delete == true) _store.removeFolder(folder);
  }

  @override
  Widget build(BuildContext context) {
    final top = rootContentTop(context);
    final folders = VideoDownloadsFolder.shownFolders(_store);
    final recent = VideoPreferences.showsRecentInSaved;
    final extra = videoLibraryExtraFolders(context, _push);
    final leading = (recent ? 1 : 0) + extra.length;
    return ColoredBox(
      color: TegnalColors.background.resolveFrom(context),
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: () => _searchFocus.unfocus(),
              child: TuckedSearchScrollView(
                controller: _scroll,
                top: top,
                text: _search,
                focusNode: _searchFocus,
                prompt: L10n.text('Search saved videos'),
                onRefresh: _refresh,
                onSubmitted: (text) {
                  final query = text.trim();
                  if (query.isNotEmpty) _push(() => VideoFolderContentsView(kind: VideoContentsKind.search, query: query));
                },
                slivers: [
                  if (_store.continuing.isNotEmpty)
                    SliverLayoutBuilder(
                      builder: (context, constraints) {
                        // The strip's videos are as wide as the folder tiles under it.
                        final geometry = ArtworkGridGeometry.folders(
                          width: constraints.crossAxisExtent,
                          chosen: VideoGrid.folderColumns,
                          accessibility: ArtworkGridGeometry.accessibilityText(MediaQuery.textScalerOf(context).scale(1)),
                          removesPadding: VideoGrid.preferences.removesPadding,
                        );
                        return SliverPadding(
                          padding: EdgeInsets.fromLTRB(geometry.margin, 8, geometry.margin, 0),
                          sliver: SliverToBoxAdapter(
                            child: _ContinueCard(
                              geometry: geometry,
                              removesPadding: VideoGrid.preferences.removesPadding,
                              openHistory: () => _push(() => const VideoFolderContentsView(kind: VideoContentsKind.history)),
                            ),
                          ),
                        );
                      },
                    ),
                  ArtworkGridSliver(
                    folders: true,
                    itemCount: folders.length + leading,
                    preferences: ArtworkGridPreferences(columns: VideoGrid.folderColumns, removesPadding: VideoGrid.preferences.removesPadding),
                    itemBuilder: (context, index, style) {
                      if (recent && index == 0) {
                        return Builder(
                          builder: (cardContext) => PressableCard(
                            onTap: () => _push(() => const VideoFolderContentsView(kind: VideoContentsKind.history)),
                            onLongPress: () => showContextMenu(
                              cardContext,
                              anchor: anchorOf(cardContext),
                              child: _recentCard(ArtworkCellStyle(width: anchorOf(cardContext).width)),
                              actions: [
                                ContextMenuAction(
                                  title: L10n.text('Hide from Saved'),
                                  icon: CupertinoIcons.eye_slash,
                                  onSelected: () => setState(() => VideoPreferences.showsRecentInSaved = false),
                                ),
                              ],
                            ),
                            child: _recentCard(style),
                          ),
                        );
                      }
                      final shifted = index - (recent ? 1 : 0);
                      if (shifted < extra.length) return extra[shifted](style);
                      final folder = folders[shifted - extra.length];
                      return Builder(
                        builder: (cardContext) => PressableCard(
                          // Downloads is a folder like the others, listing the downloads still coming too.
                          onTap: () => _push(
                            () => folder.isDownloads
                                ? const VideoFolderContentsView(kind: VideoContentsKind.downloads)
                                : VideoFolderContentsView(kind: VideoContentsKind.folder, folder: folder),
                          ),
                          onLongPress: () {
                            if (!folder.isDownloads || _store.folders.length > 1) _menu(cardContext, folder);
                          },
                          child: _card(folder, style),
                        ),
                      );
                    },
                  ),
                  SliverToBoxAdapter(child: SizedBox(height: VideoClearance.bottom(context))),
                ],
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: RootHeader(
              title: L10n.text('Saved'),
              state: VideoRouter.shared.state!,
              trailing: ToolbarGroup(
                children: [
                  ToolbarIconButton(label: L10n.text('Create Folder'), icon: CupertinoIcons.folder_badge_plus, size: 24, onPressed: _create),
                  const VideoSiteMenuButton(grouped: true),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _recentCard(ArtworkCellStyle style) => VideoFolderCard(
    title: L10n.text('Recent Videos'),
    color: recentFolderColor,
    items: [for (final watch in _store.history.take(4)) watch.item],
    count: _store.history.length,
    style: style,
  );
}

/// Saved's Downloads folder: downloaded videos saved nowhere else, after the downloads still coming of
/// videos saved nowhere (which land there once whole).
abstract final class VideoDownloadsFolder {
  static List<VideoItem> coming(VideoStore store, [VideoDownloads? downloads]) => [
    for (final entry in (downloads ?? VideoDownloads.shared).shown)
      if (entry.state != VideoDownloadState.done && !store.isKept(entry.item)) entry.item,
  ];
  static List<VideoItem> items(VideoStore store, [VideoDownloads? downloads]) => [
    ...coming(store, downloads),
    for (final entry in store.savedIn(VideoFolder.downloadsID)) entry.item,
  ];

  /// Saved's folders, with Downloads after Uncategorized while it holds anything.
  static List<VideoFolder> shownFolders(VideoStore store) =>
      store.shownFolders(L10n.text('Uncategorized'), downloadsName: L10n.text('Downloads'), downloads: coming(store).length);
}

/// Folder cards Saved shows before the person's own, besides Recent Videos.
List<Widget Function(ArtworkCellStyle style)> Function(BuildContext context, void Function(Widget Function() builder) push) videoLibraryExtraFolders = (
  context,
  push,
) => const [];

/// Videos left part-way, in a strip above the folders, drawn as Explore draws an artist's run of works.
/// Its videos are as wide as a folder tile, so the strip and the folders read as one grid.
class _ContinueCard extends StatelessWidget {
  const _ContinueCard({required this.geometry, required this.removesPadding, required this.openHistory});

  /// The folder grid's geometry: the width of each video and the gap between them.
  final ArtworkGridGeometry geometry;
  final bool removesPadding;
  final VoidCallback openHistory;

  @override
  Widget build(BuildContext context) {
    final store = VideoStore.shared;
    final watches = store.continuing.take(12).toList();
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: ShapeDecoration(
        color: TegnalColors.secondaryBackground.resolveFrom(context),
        shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(14)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            button: true,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: openHistory,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    Icon(CupertinoIcons.play_circle, size: 20, color: TegnalColors.tint.resolveFrom(context)),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(L10n.text('Continue Watching'), maxLines: 1, style: TegnalType.style(15, weight: FontWeight.w600)),
                          Text(L10n.text('%@ videos', ['${store.continuing.length}']), maxLines: 1, style: TegnalType.style(12, color: secondary)),
                        ],
                      ),
                    ),
                    Icon(CupertinoIcons.chevron_right, size: 13, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final (index, watch) in watches.indexed) ...[
                  if (index > 0) SizedBox(width: geometry.spacing < 8 ? 8 : geometry.spacing),
                  SizedBox(
                    width: geometry.folderTile.width,
                    child: VideoLibraryCell(
                      item: watch.item,
                      style: ArtworkCellStyle(width: geometry.cellWidth, removesPadding: removesPadding, spacing: geometry.spacing),
                      showsSaved: true,
                      caption: L10n.text('%@ left', [VideoFormat.duration((watch.duration - watch.position).clamp(0, double.infinity).toInt())]),
                      menu: (context) => videoItemMenu(
                        context,
                        watch.item,
                        extra: [
                          ContextMenuAction(
                            title: L10n.text('Remove from History'),
                            icon: CupertinoIcons.clock,
                            destructive: true,
                            onSelected: () => store.forget(watch.item),
                          ),
                        ],
                      ),
                    ),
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

enum VideoContentsKind { folder, history, search, downloads }

/// A folder's videos, what was watched lately, or a search of everything saved: the same screen
/// the other libraries show for a folder, with its search field, Select and the grid.
class VideoFolderContentsView extends StatefulWidget {
  const VideoFolderContentsView({super.key, required this.kind, this.folder, this.query = '', this.groupPage});
  final VideoContentsKind kind;
  final VideoFolder? folder;
  final String query;

  /// One group of the folder, opened from its strip.
  final MediaGroupPage? groupPage;

  /// The Downloads folder's entries, set where downloads are kept.
  static List<({VideoItem item, String? caption})> Function(String query)? downloads;
  static void Function(List<VideoItem> items)? removeDownloads;

  @override
  State<VideoFolderContentsView> createState() => _VideoFolderContentsViewState();
}

class _VideoFolderContentsViewState extends State<VideoFolderContentsView> {
  late final _search = TextEditingController(text: widget.query);
  final _searchFocus = FocusNode();
  final _scroll = ScrollController();
  bool _selecting = false;
  Set<String> _selection = {};

  /// Each group strip's key, so Go to Group… lands on the strip itself once it is built.
  final _groupKeys = <String, GlobalKey>{};

  /// The columns the grid laid out last, which the fast scroller's lines follow.
  final _columns = GridColumnsMemo();

  VideoStore get _store => VideoStore.shared;
  bool get _isHistory => widget.kind == VideoContentsKind.history;
  bool get _isDownloads => widget.kind == VideoContentsKind.downloads;

  /// A folder's videos, Downloads included, can be ordered and grouped; Recent Videos and search cannot.
  bool get _showsArrangement => widget.groupPage == null && (widget.kind == VideoContentsKind.folder || widget.kind == VideoContentsKind.downloads);

  /// The folder the choice is kept for.
  String? get _arrangementFolder => switch (widget.kind) {
    VideoContentsKind.folder => widget.folder?.id,
    VideoContentsKind.downloads => VideoFolder.downloadsID,
    VideoContentsKind.history || VideoContentsKind.search => null,
  };

  late MediaArrangement _arrangement = _showsArrangement || widget.groupPage != null
      ? MediaArrangement.stored(ContentPreferences.defaults, MediaLibrary.videos, _arrangementFolder)
      : const MediaArrangement();
  final _arranged = MediaArrangedCache<({VideoItem item, String? caption})>();

  ({List<({VideoItem item, String? caption})> items, List<MediaLine<({VideoItem item, String? caption})>> lines}) get _layout {
    final base = _listedEntries;
    if (!_showsArrangement && widget.groupPage == null) return (items: base, lines: const []);
    return _arranged.value(base, arrangement: _arrangement, page: widget.groupPage, facts: (entry) => entry.item.arrangementFacts, id: _entryID);
  }

  static String _entryID(({VideoItem item, String? caption}) entry) => entry.item.id;

  /// What the folder is sorted by, for the fast scroller's label; Recent Videos and Saved's
  /// search are only counted.
  MediaSort? get _labelSort {
    if (widget.groupPage?.grouping == MediaGrouping.story) return MediaSort.title;
    return _showsArrangement || widget.groupPage != null ? _arrangement.sort : null;
  }

  /// The lines the fast scroller moves through: a grouped folder's rows, or the grid's rows,
  /// labelled by group, else by the folder's sort.
  FastScrollSource _fastScroll(BuildContext context, ({List<({VideoItem item, String? caption})> items, List<MediaLine<({VideoItem item, String? caption})>> lines}) layout) =>
      FastScrollSource(
        key: () => Object.hash(layout.items.length, layout.items.firstOrNull?.item.id, layout.items.lastOrNull?.item.id, layout.lines.length, _columns.value, _labelSort),
        entries: () {
          final sort = _labelSort;
          final saved = <String, double>{
            if (widget.kind == VideoContentsKind.folder && (sort == MediaSort.saved || sort == MediaSort.savedOldest))
              for (final entry in _store.savedMatching(widget.folder?.id, _search.text)) entry.item.id: entry.savedAt,
          };
          final heading = FastScrollEntries.mediaHeading<({VideoItem item, String? caption})>(
            layout.items,
            sort,
            facts: (entry) => entry.item.arrangementFacts,
            id: _entryID,
            saved: (entry) => saved[entry.item.id] == null ? null : DateTime.fromMillisecondsSinceEpoch((saved[entry.item.id]! * 1000).round()),
          );
          return layout.lines.isEmpty
              ? FastScrollEntries.mediaItems(layout.items, heading, columns: _columns.value)
              : FastScrollEntries.mediaRows(MediaRow.rows(layout.lines, _columns.value, id: _entryID), heading);
        },
        bottom: VideoClearance.bottom(context),
      );

  Future<void> _showGroups(List<MediaLine<({VideoItem item, String? caption})>> lines) async {
    final rows = MediaRow.rows(lines, _columns.value, id: _entryID);
    final chosen = await SavedGroupJumpView.show(
      context,
      groups: SavedGroupDestination.mediaRows(rows),
      countText: (count) => L10n.text('%@ videos', [groupedNumber(count)]),
    );
    if (chosen == null || !mounted) return;
    await jumpToLine(_scroll, line: chosen.line, count: rows.length, key: _groupKeys[chosen.id]);
  }

  void _arrange(MediaArrangement next) {
    setState(() => _arrangement = next);
    MediaArrangement.store(ContentPreferences.defaults, next, MediaLibrary.videos, _arrangementFolder);
  }

  void _openGroup(MediaGroupPage page) => Navigator.of(context).push(
    CupertinoPageRoute<void>(
      builder: (context) => VideoFolderContentsView(kind: widget.kind, folder: widget.folder, groupPage: page),
    ),
  );

  @override
  void initState() {
    super.initState();
    _store.addListener(_changed);
    if (_isDownloads) VideoDownloads.shared.addListener(_changed);
    _search.addListener(_changed);
    GridColumnsButton.changes.addListener(_changed);
  }

  @override
  void dispose() {
    GridColumnsButton.changes.removeListener(_changed);
    _store.removeListener(_changed);
    VideoDownloads.shared.removeListener(_changed);
    _search.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  List<({VideoItem item, String? caption})> get _listedEntries {
    final query = _search.text;
    if (_isDownloads) return VideoFolderContentsView.downloads?.call(query) ?? const [];
    if (_isHistory) {
      final words = query.toLowerCase().split(RegExp(r'\s+')).where((word) => word.isNotEmpty);
      return [
        for (final watch in _store.history)
          if (words.every('${watch.item.title} ${watch.item.uploader?.name ?? ''}'.toLowerCase().contains))
            (item: watch.item, caption: [VideoText.relative(watch.watchedAt), ?watch.item.uploader?.name].join(' · ')),
      ];
    }
    return [for (final entry in _store.savedMatching(widget.folder?.id, query)) (item: entry.item, caption: null)];
  }

  String get _title => switch (widget.kind) {
    VideoContentsKind.folder || VideoContentsKind.downloads when widget.groupPage != null => widget.groupPage!.title,
    VideoContentsKind.folder => _store.folders.where((folder) => folder.id == widget.folder?.id).firstOrNull?.name ?? widget.folder?.name ?? '',
    VideoContentsKind.history => L10n.text('Recent Videos'),
    VideoContentsKind.search => L10n.text('Saved'),
    VideoContentsKind.downloads => L10n.text('Downloads'),
  };

  List<VideoItem> _chosen(List<({VideoItem item, String? caption})> entries) => [
    for (final entry in entries)
      if (_selection.contains(entry.item.id)) entry.item,
  ];

  void _done() => setState(() {
    _selection = {};
    _selecting = false;
  });

  Future<void> _confirmDelete(List<({VideoItem item, String? caption})> entries) async {
    final delete = await showCupertinoDialog<bool>(
      context: context,
      builder: (context) => TegnalAlertDialog(
        title: Text(L10n.text('Delete Selected Items?')),
        content: Text(
          _isHistory
              ? L10n.text('They leave Recent Videos, and the place you left each one is forgotten. Saved videos stay saved.')
              : _isDownloads
              ? L10n.text('Videos in Downloads are deleted with their downloaded files.')
              : L10n.text('%@ videos will be removed from Saved.', ['${_selection.length}']),
        ),
        actions: [
          CupertinoDialogAction(isDestructiveAction: true, onPressed: () => Navigator.pop(context, true), child: Text(L10n.text('Delete'))),
          CupertinoDialogAction(isDefaultAction: true, onPressed: () => Navigator.pop(context, false), child: Text(L10n.text('Cancel'))),
        ],
      ),
    );
    if (delete != true) return;
    final items = _chosen(entries);
    if (_isHistory) {
      items.forEach(_store.forget);
    } else if (_isDownloads) {
      VideoFolderContentsView.removeDownloads?.call(items);
    } else {
      _store.unsaveAll(items);
    }
    _done();
  }

  // As comics' folders lay out their bar: Select, Quick Jump, then the site menu last.
  Widget _toolbar(List<({VideoItem item, String? caption})> entries, List<MediaLine<({VideoItem item, String? caption})>> lines) => ToolbarGroup(
    children: [
      ToolbarIconButton(
        label: L10n.text(_selecting ? 'Done' : 'Select'),
        icon: _selecting ? CupertinoIcons.xmark : CupertinoIcons.checkmark_circle,
        onPressed: entries.isEmpty && !_selecting
            ? null
            : () => setState(() {
                _selecting = !_selecting;
                _selection = {};
              }),
      ),
      if (_selecting) ...[
        ToolbarIconButton(
          label: L10n.text('Select All'),
          icon: CupertinoIcons.checkmark_circle_fill,
          onPressed: () => setState(() => _selection = {for (final entry in entries) entry.item.id}),
        ),
        if (!_isHistory)
          Builder(
            builder: (buttonContext) => ToolbarIconButton(
              label: L10n.text('Move to Another Folder'),
              icon: CupertinoIcons.folder,
              onPressed: _selection.isEmpty
                  ? null
                  : () => showActionMenu(
                      buttonContext,
                      anchor: anchorOf(buttonContext),
                      actions: [
                        for (final target in _store.shownFolders(L10n.text('Uncategorized')))
                          ContextMenuAction(
                            title: target.name,
                            onSelected: () {
                              _store.moveAll(_chosen(entries), target.id);
                              _done();
                            },
                          ),
                      ],
                    ),
            ),
          ),
        ToolbarIconButton(label: L10n.text('Delete'), icon: CupertinoIcons.trash, onPressed: _selection.isEmpty ? null : () => _confirmDelete(entries)),
      ] else ...[
        SavedJumpMenu(
          enabled: entries.isNotEmpty,
          top: () {
            _searchFocus.unfocus();
            SearchScrollView.scrollToContent(_scroll);
          },
          bottom: () {
            _searchFocus.unfocus();
            _scroll.animateTo(_scroll.position.maxScrollExtent, duration: const Duration(milliseconds: 350), curve: Curves.easeInOut);
          },
          groups: lines.any((line) => line.group != null)
              ? () {
                  _searchFocus.unfocus();
                  _showGroups(lines);
                }
              : null,
        ),
        const VideoSiteMenuButton(grouped: true),
      ],
    ],
  );

  Widget _cell(({VideoItem item, String? caption}) entry, ArtworkCellStyle style) => VideoLibraryCell(
    item: entry.item,
    style: style,
    caption: entry.caption,
    showsSaved: _isHistory,
    selected: _selecting ? _selection.contains(entry.item.id) : null,
    toggle: () => setState(() => _selection.contains(entry.item.id) ? _selection.remove(entry.item.id) : _selection.add(entry.item.id)),
    menu: (context) => videoItemMenu(
      context,
      entry.item,
      extra: [
        if (_isHistory)
          ContextMenuAction(
            title: L10n.text('Remove from History'),
            icon: CupertinoIcons.clock,
            destructive: true,
            onSelected: () => _store.forget(entry.item),
          ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final barBottom = MediaQuery.paddingOf(context).top + rootBarHeight;
    final layout = _layout;
    final entries = layout.items;
    final query = _search.text;
    final rowsByColumns = <int, List<MediaRow<({VideoItem item, String? caption})>>>{};
    List<MediaRow<({VideoItem item, String? caption})>> rows(int columns) =>
        rowsByColumns.putIfAbsent(columns, () => MediaRow.rows(layout.lines, columns, id: _entryID));
    Widget empty() {
      if (query.isNotEmpty) {
        return ContentUnavailable(icon: CupertinoIcons.search, title: L10n.text('No Results'), description: L10n.text("No results for '%@'", [query]));
      }
      if (_isHistory) {
        return ContentUnavailable(
          icon: CupertinoIcons.clock,
          title: L10n.text('No Recent Videos'),
          description: L10n.text('Videos you watch are listed here. Nothing is recorded in Incognito Mode.'),
        );
      }
      if (_isDownloads) {
        return ContentUnavailable(
          icon: CupertinoIcons.arrow_down_circle,
          title: L10n.text('video.downloads.empty'),
          description: L10n.text('video.downloads.emptyHint'),
        );
      }
      return ContentUnavailable(
        icon: CupertinoIcons.bookmark,
        title: L10n.text('No Videos'),
        description: L10n.text('Hold a video to save it, or choose Save to Folder from its menu.'),
      );
    }

    return ColoredBox(
      color: TegnalColors.background.resolveFrom(context),
      child: Stack(
        children: [
          Positioned.fill(
            child: SearchScrollView(
              controller: _scroll,
              top: barBottom,
              text: _search,
              focusNode: _searchFocus,
              prompt: L10n.text(_isHistory || _isDownloads ? 'Search videos' : 'Search saved videos'),
              fastScroll: entries.isEmpty ? null : _fastScroll(context, layout),
              controls: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: _showsArrangement
                          ? SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: MediaArrangementMenus(library: MediaLibrary.videos, arrangement: _arrangement, change: _arrange),
                            )
                          : const SizedBox.shrink(),
                    ),
                    const SizedBox(width: 8),
                    GridColumnsButton.video(preferences: ContentPreferences.defaults),
                  ],
                ),
              ),
              slivers: [
                if (entries.isEmpty)
                  SliverToBoxAdapter(
                    child: Padding(padding: const EdgeInsets.only(top: 48), child: empty()),
                  )
                else if (layout.lines.isNotEmpty)
                  ArtworkGridSliver.lines(
                    wide: true,
                    preferences: VideoGrid.preferences,
                    lineCount: (style) {
                      _columns.value = style.columns;
                      return rows(style.columns).length;
                    },
                    lineBuilder: (context, index, style) {
                      final row = rows(style.columns)[index];
                      if (row.group case final group?) {
                        return KeyedSubtree(
                          key: ValueKey(('group', group.id)),
                          child: KeyedSubtree(
                            key: _groupKeys.putIfAbsent(group.id, GlobalKey.new),
                            child: MediaGroupStrip<({VideoItem item, String? caption})>(
                              group: group,
                              library: MediaLibrary.videos,
                              ratio: 16 / 9,
                              style: style,
                              open: () => _openGroup(group.page),
                              card: _cell,
                            ),
                          ),
                        );
                      }
                      final cards = row.cards!;
                      return Row(
                        key: ValueKey(row.id),
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (var column = 0; column < style.columns; column++) ...[
                            if (column > 0) SizedBox(width: style.spacing),
                            Expanded(child: column < cards.length ? _cell(cards[column], style) : const SizedBox.shrink()),
                          ],
                        ],
                      );
                    },
                  )
                else
                  ArtworkGridSliver(
                    wide: true,
                    preferences: VideoGrid.preferences,
                    itemCount: entries.length,
                    itemBuilder: (context, index, style) {
                      _columns.value = style.columns;
                      return _cell(entries[index], style);
                    },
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
              title: _title,
              state: VideoRouter.shared.state!,
              onBack: () => Navigator.of(context).pop(),
              backInTitle: true,
              trailing: _toolbar(entries, layout.lines),
            ),
          ),
        ],
      ),
    );
  }
}

/// The whole of Up Next, as comics mode lists its own: reorder, swipe away, save, or tap a video to play it.
class VideoQueueView extends StatelessWidget {
  const VideoQueueView({super.key, this.scrollController});
  final ScrollController? scrollController;

  Future<void> _confirmClear(BuildContext context) async {
    final clear = await showCupertinoModalPopup<bool>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        actions: [CupertinoActionSheetAction(isDestructiveAction: true, onPressed: () => Navigator.pop(context, true), child: Text(L10n.text('Delete All')))],
        cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(context, false), child: Text(L10n.text('Cancel'))),
      ),
    );
    if (clear == true) VideoStore.shared.clearQueue();
  }

  @override
  Widget build(BuildContext context) {
    final store = VideoStore.shared;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final items = store.queue;
        final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
        final fill = const CupertinoDynamicColor.withBrightness(color: Color(0xFFFFFFFF), darkColor: Color(0xFF1C1C1E)).resolveFrom(context);
        return ScrollEdgeSheet(
          bar: SheetNavigationBar(
            title: L10n.text('video.upNext'),
            leading: GlassTextButton(label: L10n.text('Done'), onPressed: () => Navigator.of(context).pop()),
            trailing: items.isEmpty
                ? null
                : GlassTextButton(
                    label: L10n.text('Delete All'),
                    tint: CupertinoColors.systemRed.resolveFrom(context),
                    onPressed: () => _confirmClear(context),
                  ),
          ),
          child: items.isEmpty
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(32, 120, 32, 32),
                  child: Column(
                    children: [
                      Icon(CupertinoIcons.text_badge_plus, size: 44, color: secondary),
                      const SizedBox(height: 12),
                      Text(L10n.text('video.upNextEmpty'), style: TegnalType.style(22, weight: FontWeight.w700)),
                      const SizedBox(height: 8),
                      Text(
                        L10n.text('video.upNextHint'),
                        textAlign: TextAlign.center,
                        style: TegnalType.style(15, color: secondary),
                      ),
                    ],
                  ),
                )
              : CustomScrollView(
                  controller: scrollController,
                  slivers: [
                    const SliverToBoxAdapter(child: SizedBox(height: 76 + 20)),
                    SliverPadding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      sliver: SliverReorderableList(
                        itemCount: items.length,
                        onReorderItem: store.moveQueue,
                        itemBuilder: (context, index) {
                          final item = items[index];
                          const radius = Radius.circular(26);
                          final saved = store.isSaved(item);
                          final byline = [?item.uploader?.name, if (item.duration > 0) VideoFormat.duration(item.duration)].join(' · ');
                          return ReorderableDelayedDragStartListener(
                            key: ValueKey(item.id),
                            index: index,
                            child: Dismissible(
                              key: ValueKey('dismiss:${item.id}'),
                              direction: DismissDirection.endToStart,
                              onDismissed: (_) => store.dequeue(item),
                              background: Container(
                                alignment: Alignment.centerRight,
                                padding: const EdgeInsets.only(right: 24),
                                color: CupertinoColors.systemRed.resolveFrom(context),
                                child: const Icon(CupertinoIcons.trash, color: Color(0xFFFFFFFF)),
                              ),
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () {
                                  store.dequeue(item);
                                  Navigator.of(context).pop();
                                  VideoPlayback.shared.open(item);
                                },
                                child: Container(
                                  decoration: ShapeDecoration(
                                    color: fill,
                                    shape: RoundedSuperellipseBorder(
                                      borderRadius: BorderRadius.vertical(
                                        top: index == 0 ? radius : Radius.zero,
                                        bottom: index == items.length - 1 ? radius : Radius.zero,
                                      ),
                                    ),
                                  ),
                                  padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
                                  child: Row(
                                    children: [
                                      ClipRSuperellipse(
                                        borderRadius: BorderRadius.circular(8),
                                        child: SizedBox(width: 82, height: 46, child: VideoThumbnail(item: item)),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              item.title,
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: TegnalType.style(17, weight: FontWeight.w500),
                                            ),
                                            if (byline.isNotEmpty) ...[
                                              const SizedBox(height: 3),
                                              Text(
                                                byline,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TegnalType.style(15, color: secondary),
                                              ),
                                            ],
                                          ],
                                        ),
                                      ),
                                      // Saves the video or takes it out of the library, as holding it does in a list.
                                      Semantics(
                                        button: true,
                                        label: L10n.text(saved ? 'Remove from Saved' : 'Save'),
                                        child: GestureDetector(
                                          behavior: HitTestBehavior.opaque,
                                          onTap: () {
                                            HapticFeedback.selectionClick();
                                            store.toggleSaved(item);
                                          },
                                          child: SizedBox(
                                            width: 40,
                                            height: 44,
                                            child: Icon(
                                              saved ? CupertinoIcons.bookmark_fill : CupertinoIcons.bookmark,
                                              size: 21,
                                              color: saved ? SystemColors.yellow.resolveFrom(context) : secondary,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(36, 8, 36, 40),
                        child: Text(L10n.text('video.upNextFooter'), style: TegnalType.style(13, color: secondary)),
                      ),
                    ),
                  ],
                ),
        );
      },
    );
  }
}

/// Video mode's own settings.
class VideoSettingsView extends StatefulWidget {
  const VideoSettingsView({super.key});

  /// Sections added above and below Playback (Website Account, Downloads).
  static List<Widget> Function(BuildContext context, VoidCallback changed) top = (context, changed) => const [];
  static List<Widget> Function(BuildContext context, VoidCallback changed) bottom = (context, changed) => const [];

  @override
  State<VideoSettingsView> createState() => _VideoSettingsViewState();
}

class _VideoSettingsViewState extends State<VideoSettingsView> {
  bool _cleared = false;

  void _set(void Function() change) => setState(change);

  @override
  Widget build(BuildContext context) {
    final row = FormColors.listRow.resolveFrom(context);
    final defaults = ContentPreferences.defaults;
    Widget section({String? header, String? footer, required List<Widget> children}) => FormSection(
      prominentHeader: true,
      rowColor: row,
      header: header == null ? null : Text(header),
      footer: footer == null ? null : Text(footer),
      children: children,
    );
    const gap = SizedBox(height: 28);
    return SettingsPage(
      title: L10n.text('Video Playback'),
      children: [
        for (final widget in VideoSettingsView.top(context, () => setState(() {}))) ...[widget, gap],
        section(
          header: L10n.text('Playback'),
          footer: L10n.text(
            'Automatic chooses a smaller picture on mobile data and in Low Data Mode. Picture in Picture keeps a video playing in a small window when you leave the app.',
          ),
          children: [
            SettingsToggleRow(
              title: L10n.text('Start Without Sound'),
              value: VideoPlayback.shared.isMuted,
              onChanged: (value) => _set(() => VideoPlayback.shared.isMuted = value),
            ),
            SettingsPickerRow<int>(
              title: L10n.text('Picture Quality'),
              options: [
                (0, L10n.text('Automatic')),
                for (final height in [1080, 720, 480, 240]) (height, '${height}p'),
              ],
              selected: VideoPreferences.quality,
              onSelected: (value) => _set(() => VideoPreferences.quality = value),
            ),
            SettingsPickerRow<int>(
              title: L10n.text('Double-Tap Skips'),
              options: [
                for (final seconds in [5, 10, 15, 30]) (seconds, L10n.text('%@ seconds', ['$seconds'])),
              ],
              selected: VideoPreferences.skipSeconds,
              onSelected: (value) => _set(() => VideoPreferences.skipSeconds = value),
            ),
            SettingsToggleRow(
              title: L10n.text('Play the Next Video'),
              value: VideoPreferences.autoplaysNext,
              onChanged: (value) => _set(() => VideoPreferences.autoplaysNext = value),
            ),
            if (AppPlatform.hasPictureInPicture)
              SettingsToggleRow(
                title: L10n.text('Picture in Picture'),
                value: VideoPreferences.pictureInPicture,
                onChanged: (value) => _set(() => VideoPreferences.pictureInPicture = value),
              ),
          ],
        ),
        gap,
        section(
          header: L10n.text('Lists'),
          footer: L10n.text(
            'A preview clip plays, without sound, in the card resting in the middle of the screen. Columns and spacing are set in Settings > Appearance.',
          ),
          children: [
            SettingsPickerRow<VideoPreviews>(
              title: L10n.text('Preview Clips'),
              options: [
                (VideoPreviews.always, L10n.text('video.always')),
                (VideoPreviews.wifi, L10n.text('Wi-Fi Only')),
                (VideoPreviews.never, L10n.text('Never')),
              ],
              selected: VideoPreferences.previews,
              onSelected: (value) => _set(() => VideoPreferences.previews = value),
            ),
            SettingsToggleRow(
              title: L10n.text('Show Recent Videos in Saved'),
              value: VideoPreferences.showsRecentInSaved,
              onChanged: (value) => _set(() => VideoPreferences.showsRecentInSaved = value),
            ),
          ],
        ),
        gap,
        section(
          header: L10n.text('Thumbnail Gestures'),
          footer: L10n.text('A tap plays the video. With No Action for a double tap, a tap plays at once.'),
          children: [
            SettingsPickerRow<VideoCardAction>(
              title: L10n.text('Double Tap'),
              options: [for (final action in VideoCardAction.doubleTapChoices) (action, action.title)],
              selected: VideoCardAction.doubleTap,
              onSelected: (value) => _set(() => defaults.set(VideoCardAction.doubleTapKey, value.name)),
            ),
            SettingsPickerRow<VideoCardAction>(
              title: L10n.text('Touch and Hold'),
              options: [for (final action in VideoCardAction.holdChoices) (action, action.title)],
              selected: VideoCardAction.hold,
              onSelected: (value) => _set(() => defaults.set(VideoCardAction.holdKey, value.name)),
            ),
          ],
        ),
        for (final widget in VideoSettingsView.bottom(context, () => setState(() {}))) ...[gap, widget],
        gap,
        section(
          footer: L10n.text('Pictures of videos in your library are kept.'),
          children: [
            SettingsLinkRow(
              title: L10n.text(_cleared ? 'Cleared' : 'Clear Picture Cache'),
              tinted: true,
              chevron: false,
              onTap: _cleared
                  ? null
                  : () async {
                      await VideoThumbnailCache.shared?.clear();
                      if (mounted) setState(() => _cleared = true);
                    },
            ),
          ],
        ),
      ],
    );
  }
}
