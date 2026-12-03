import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';

import '../../core/content/content_environment.dart';
import '../../core/content/gallery_content.dart';
import '../../core/downloads/download_store.dart';
import '../../core/storage/app_database.dart';
import '../../core/support/l10n.dart';
import '../../core/support/preferences.dart';
import '../content/page_image_store.dart';
import '../content/reader_view.dart';
import '../design/announce.dart';
import '../design/context_menu.dart';
import '../design/grouped_form.dart';
import '../design/tegnal_theme.dart';
import '../library/folders_view.dart' show ContentUnavailable, anchorOf;
import '../library/local_thumbnail.dart';
import '../navigation/app_header.dart';
import '../navigation/root_tab_view.dart';
import '../works/artwork_grid.dart';
import '../works/comics_tag_row.dart';
import '../works/search_controls.dart';
import 'download_location_view.dart';
import 'download_preview.dart';
import 'settings_page.dart';
import '../booru/censor_settings_view.dart';

/// What opening a download offline needs.
class DownloadsContext {
  const DownloadsContext({required this.store, required this.content, required this.database, required this.preferences});
  final DownloadStore store;
  final ContentEnvironment content;
  final AppDatabase database;
  final Preferences preferences;
}

/// `DownloadsView`: a mode's downloads in a searchable grid with their progress and actions.
class DownloadsView extends StatefulWidget {
  const DownloadsView({super.key, required this.downloads, this.booru = false, this.inSheet = false});
  final DownloadsContext downloads;

  /// Image mode's downloads, in its own grid density, instead of comics'.
  final bool booru;

  /// From the reader the list is a sheet with Done instead of a pushed screen.
  final bool inSheet;

  @override
  State<DownloadsView> createState() => _DownloadsViewState();
}

class _DownloadsViewState extends State<DownloadsView> with ComicsListLayout {
  @override
  ContentEnvironment get layoutContent => widget.downloads.content;
  @override
  AppDatabase get layoutDatabase => widget.downloads.database;

  final _query = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();

  DownloadStore get _store => widget.downloads.store;

  /// Each download's status when last drawn, so a download that finishes or fails is said once.
  late Map<String, WorkDownloadStatus> _statuses = _currentStatuses();

  Map<String, WorkDownloadStatus> _currentStatuses() => {for (final item in _store.items) item.id: item.status};

  @override
  void initState() {
    super.initState();
    _store.addListener(_storeChanged);
    _query.addListener(_changed);
  }

  /// TalkBack hears when a download finishes or fails, as the list shows it.
  void _storeChanged() {
    final now = _currentStatuses();
    if (mounted) {
      for (final item in _store.items) {
        final before = _statuses[item.id];
        if (before == null || before == item.status) continue;
        if (item.status == WorkDownloadStatus.completed || item.status == WorkDownloadStatus.failed) {
          announce(context, '${item.title}: ${L10n.text(item.status.title)}');
        }
      }
    }
    _statuses = now;
    _changed();
  }

  @override
  void dispose() {
    _store.removeListener(_storeChanged);
    _query.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  List<ContextMenuAction> _actions(WorkDownload item) => [
    if (item.status.canPause) ContextMenuAction(title: L10n.text('Pause'), icon: CupertinoIcons.pause, onSelected: () => _store.pause(item.id)),
    if (item.status.canResume)
      ContextMenuAction(title: L10n.text(item.status.resumeTitle), icon: CupertinoIcons.arrow_clockwise, onSelected: () => _store.resume(item.id)),
    ContextMenuAction(title: L10n.text('Delete Download'), icon: CupertinoIcons.trash, destructive: true, onSelected: () => _confirmDelete(item)),
  ];

  Future<void> _confirmDelete(WorkDownload item) async {
    final delete = await showCupertinoModalPopup<bool>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        title: Text(L10n.text('Delete Download?')),
        message: Text(L10n.text('This removes the downloaded files from this device.')),
        actions: [CupertinoActionSheetAction(isDestructiveAction: true, onPressed: () => Navigator.pop(context, true), child: Text(L10n.text('Delete')))],
        cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(context, false), child: Text(L10n.text('Cancel'))),
      ),
    );
    if (delete == true) _store.remove(item.id);
  }

  void _openLocation() => Navigator.of(context).push(CupertinoPageRoute<void>(builder: (_) => DownloadLocationView(store: _store)));

  void _open(WorkDownload item) => Navigator.of(context).push(
    CupertinoPageRoute<void>(
      builder: (_) => DownloadFilesPage(item: item, downloads: widget.downloads),
    ),
  );

  Widget _card(WorkDownload item, ArtworkCellStyle style) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final cover = _store.urls(item).firstOrNull;
    final gallery = item.gallery;
    final placeholder = ColoredBox(
      color: TegnalColors.coverPlaceholder.resolveFrom(context),
      child: Center(child: Icon(CupertinoIcons.photo, size: 22, color: secondary)),
    );
    final caption = TegnalType.style(style.fontSize(12, minimum: 9), color: secondary);
    final progress = item.status == WorkDownloadStatus.downloading && item.total == 1
        ? _store.transferProgress[item.id]
        : item.files.length / (item.total < 1 ? 1 : item.total);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: item.status == WorkDownloadStatus.completed ? () => _open(item) : null,
          child: GalleryCardLayout(
            style: style,
            title: item.title,
            artists: item.artists.join(', '),
            language: gallery?.language ?? '',
            pages: gallery?.displayedPageCount,
            tags: item.tags,
            category: gallery == null || gallery.type.isEmpty ? '' : GalleryCategory.title(gallery.type),
            categoryColor: galleryCategoryColor(gallery?.type ?? ''),
            cover: LocalThumbnail(path: cover?.path, placeholder: placeholder),
          ),
        ),
        // The tag list's rows already show a work's tags.
        if (item.tags.isNotEmpty && !(style.listsTags && gallery != null)) ...[
          SizedBox(height: style.inset(4)),
          Text(item.tags.take(4).join(' · '), maxLines: 1, overflow: TextOverflow.ellipsis, style: caption),
        ],
        if (item.status != WorkDownloadStatus.completed) ...[SizedBox(height: style.inset(4)), _ProgressBar(value: progress)],
        Row(
          children: [
            Expanded(
              child: Text(
                item.status == WorkDownloadStatus.completed
                    ? L10n.text(item.status.title)
                    : '${L10n.text(item.status.title)} ${item.files.length}/${item.total}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: caption,
              ),
            ),
            Builder(
              builder: (buttonContext) => Semantics(
                button: true,
                label: L10n.text('Download Actions'),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => showActionMenu(buttonContext, anchor: anchorOf(buttonContext), actions: _actions(item)),
                  child: SizedBox.square(
                    dimension: 36 * style.scale < 24 ? 24 : 36 * style.scale,
                    child: Icon(CupertinoIcons.ellipsis, size: 17, color: secondary),
                  ),
                ),
              ),
            ),
          ],
        ),
        if (item.error != null)
          Text(
            item.error!,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: caption.copyWith(color: CupertinoColors.systemRed.resolveFrom(context)),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final barBottom = media.padding.top + rootBarHeight;
    final items = _store.items.where((item) => item.mode == (widget.booru ? WorkDownloadMode.booru : WorkDownloadMode.manga)).toList();
    final results = items.where((item) => item.matches(_query.text)).toList();
    final bytes = items.fold<int>(0, (sum, item) => sum + item.bytes);
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final preferences = widget.downloads.preferences;
    final grid = widget.booru
        ? ArtworkGridPreferences(
            columns: preferences.integer('booru.grid_columns').clamp(0, 5),
            removesPadding: preferences.boolean('booru.grid.noPadding') ?? false,
            showsTitles: false,
            showsArtists: false,
          )
        : ArtworkGridPreferences(
            columns: widget.downloads.content.mangaColumns,
            removesPadding: widget.downloads.content.mangaRemovesGridPadding,
            showsTitles: widget.downloads.content.showsMangaTitles,
            showsArtists: widget.downloads.content.showsMangaArtists,
            showsCategories: widget.downloads.content.showsMangaCategories,
            listsTags: listsTags,
            savedTags: savedTagKeys,
          );
    return ColoredBox(
      color: TegnalColors.background.resolveFrom(context),
      child: Stack(
        children: [
          Positioned.fill(
            child: SearchScrollView(
              controller: _scroll,
              top: barBottom,
              text: _query,
              focusNode: _focus,
              prompt: L10n.text('Search Downloads'),
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(18, 12, 18, 0),
                  sliver: SliverToBoxAdapter(
                    child: Row(
                      children: [
                        Text(L10n.text('%@ items', ['${results.length}']), style: TegnalType.style(12, color: secondary)),
                        const Spacer(),
                        Text(
                          FileByteCount.format(bytes, language: L10n.language),
                          style: TegnalType.style(12, color: secondary),
                        ),
                      ],
                    ),
                  ),
                ),
                if ([
                      for (final item in _store.movable)
                        if (item.mode == (widget.booru ? WorkDownloadMode.booru : WorkDownloadMode.manga)) item,
                    ]
                    case final movable when movable.isNotEmpty)
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                    sliver: SliverToBoxAdapter(child: _moveHint(movable)),
                  ),
                if (_store.storageError != null)
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    sliver: SliverToBoxAdapter(
                      child: Text(_store.storageError!, style: TegnalType.style(15, color: CupertinoColors.systemRed.resolveFrom(context))),
                    ),
                  ),
                if (results.isEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 40),
                      child: ContentUnavailable(
                        icon: items.isEmpty ? CupertinoIcons.arrow_down_circle : CupertinoIcons.search,
                        title: L10n.text(items.isEmpty ? 'No Downloads' : 'No Works'),
                        description: items.isEmpty ? L10n.text('Download a work from the viewer quick menu.') : L10n.text("No results for '%@'", [_query.text]),
                      ),
                    ),
                  )
                else
                  ArtworkGridSliver(itemCount: results.length, preferences: grid, itemBuilder: (context, index, style) => _card(results[index], style)),
                SliverToBoxAdapter(child: SizedBox(height: widget.inSheet ? 32 : tabBarClearance(context))),
              ],
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: InlineTitleHeader(
              title: L10n.text('Downloads'),
              back: !widget.inSheet,
              trailing: widget.inSheet
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ToolbarGroup(
                          children: [ToolbarIconButton(label: L10n.text('Download Location'), icon: CupertinoIcons.folder, size: 22, onPressed: _openLocation)],
                        ),
                        const SizedBox(width: 8),
                        GlassTextButton(label: L10n.text('Done'), prominent: true, elevated: false, onPressed: () => Navigator.of(context).pop()),
                      ],
                    )
                  : ToolbarGroup(
                      children: [ToolbarIconButton(label: L10n.text('Download Location'), icon: CupertinoIcons.folder, size: 22, onPressed: _openLocation)],
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

extension on _DownloadsViewState {
  /// Downloads outside the current location, most often from versions that kept them where
  /// the Files app can't open them, with a way to move them.
  Widget _moveHint(List<WorkDownload> movable) {
    final tint = TegnalColors.tint.resolveFrom(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _openLocation,
      child: Semantics(
        button: true,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: FormColors.listRow.resolveFrom(context),
            shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(18)),
          ),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                Icon(CupertinoIcons.folder_badge_minus, size: 22, color: tint),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    movable.any((item) => item.location == null)
                        ? L10n.text("%@ downloads are in the app's own storage, where the Files app can't open them.", ['${movable.length}'])
                        : L10n.text('%@ downloads are saved in another folder.', ['${movable.length}']),
                    style: TegnalType.style(15, color: TegnalColors.label.resolveFrom(context)),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  L10n.text('Move'),
                  style: TegnalType.style(15, weight: FontWeight.w600, color: tint),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ProgressBar extends StatelessWidget {
  const _ProgressBar({required this.value});
  final double? value;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 4,
    child: value == null
        ? const CupertinoActivityIndicator(radius: 6)
        : ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: Stack(
              children: [
                Container(color: TegnalColors.tertiaryLabel.resolveFrom(context)),
                FractionallySizedBox(
                  widthFactor: value!.clamp(0, 1),
                  child: Container(color: TegnalColors.tint.resolveFrom(context)),
                ),
              ],
            ),
          ),
  );
}

/// `DownloadFilesView`: a completed download's information, offline reading and its files.
class DownloadFilesPage extends StatefulWidget {
  const DownloadFilesPage({super.key, required this.item, required this.downloads});
  final WorkDownload item;
  final DownloadsContext downloads;

  @override
  State<DownloadFilesPage> createState() => _DownloadFilesPageState();
}

class _DownloadFilesPageState extends State<DownloadFilesPage> {
  bool _showsTags = false;

  @override
  void initState() {
    super.initState();
    // A comic opens straight in the reader, and an image or video in its preview, as the native
    // screen does on appear.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (widget.item.gallery != null) return _read();
      // With Censor on, files do not open in the preview, which would show them uncovered; the reader covers its pages.
      if (CensorVeiled.on) return;
      final first = widget.downloads.store.urls(widget.item).firstOrNull;
      if (first != null && mounted) DownloadPreviewPage.open(context, first);
    });
  }

  void _read() {
    final gallery = widget.item.gallery;
    if (gallery == null || !mounted) return;
    final downloads = widget.downloads;
    final source = DownloadedContentSource(item: widget.item, folder: downloads.store.folder(widget.item));
    openReader(
      context,
      galleryID: gallery.id,
      initialPage: 1,
      source: source,
      images: PageImageStore(source: source, diskCapacity: 0),
      content: downloads.content,
      database: downloads.database,
      preferences: downloads.preferences,
      bookmark: (_) async {},
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final tint = TegnalColors.tint.resolveFrom(context);
    final row = FormColors.listRow.resolveFrom(context);
    return SettingsPage(
      title: item.title,
      children: [
        FormSection(
          rowColor: row,
          children: [
            FormRow(
              child: Text(
                item.title,
                style: TegnalType.style(17, weight: FontWeight.w600, color: TegnalColors.label.resolveFrom(context)),
              ),
            ),
            if (item.artists.isNotEmpty)
              FormRow(
                child: Text(item.artists.join(', '), style: TegnalType.style(17, color: secondary)),
              ),
            if (item.tags.isNotEmpty)
              FormRow(
                onTap: () => setState(() => _showsTags = !_showsTags),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(child: Text(L10n.text('Tags'))),
                        Icon(_showsTags ? CupertinoIcons.chevron_down : CupertinoIcons.chevron_right, size: 15, color: tint),
                      ],
                    ),
                    if (_showsTags) ...[
                      const SizedBox(height: 8),
                      Text(item.tags.join(' · '), style: TegnalType.style(15, color: TegnalColors.label.resolveFrom(context))),
                    ],
                  ],
                ),
              ),
          ],
        ),
        settingsSectionGap,
        FormSection(
          rowColor: row,
          children: [
            if (item.gallery != null)
              FormRow(
                onTap: _read,
                child: Row(
                  children: [
                    Icon(CupertinoIcons.book_fill, size: 20, color: tint),
                    const SizedBox(width: 12),
                    Text(L10n.text('Read Offline'), style: TegnalType.style(17, color: tint)),
                  ],
                ),
              ),
            for (final File file in widget.downloads.store.urls(item))
              FormRow(
                onTap: CensorVeiled.on ? null : () => DownloadPreviewPage.open(context, file),
                child: Text(
                  file.uri.pathSegments.last,
                  style: TegnalType.style(17, color: CensorVeiled.on ? TegnalColors.tertiaryLabel.resolveFrom(context) : tint),
                ),
              ),
          ],
        ),
      ],
    );
  }
}
