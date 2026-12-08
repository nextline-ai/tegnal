import '../../core/addons/addon_models.dart';

import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart';

import '../../core/content/site_fallback_content.dart';
import '../../core/content/site_favorites_sync.dart';
import '../../core/downloads/download_store.dart';
import '../../core/content/gallery_content.dart';
import '../../core/storage/folder_arrangement.dart';
import '../../core/storage/folder_rules.dart';
import '../../core/support/l10n.dart';
import '../../domain/models.dart';
import '../content/explore_view.dart' show ComicSiteMenu;
import '../content/gallery_preview_models.dart';
import '../design/context_menu.dart';
import '../design/symbols.dart';
import '../design/tegnal_theme.dart';
import '../navigation/app_header.dart';
import '../navigation/root_tab_view.dart';
import '../works/artwork_grid.dart';
import '../works/comics_tag_row.dart';
import '../../core/content/content_environment.dart';
import '../../core/storage/app_database.dart';
import '../works/search_controls.dart';
import '../works/saved_date_view.dart';
import '../works/saved_fast_scroll.dart';
import '../works/works_models.dart';
import 'folder_arrangement_views.dart';
import 'folder_name_prompt.dart';
import 'folders_view.dart';
import 'library_routes.dart';
import 'local_thumbnail.dart';
import '../design/alert_dialog.dart';
import '../content/reading_queue_views.dart';
import '../../core/content/reading_queue.dart';

import 'dart:io';
import '../design/pointer_hover.dart';

/// `WorksGridView`: a folder's saved works, every saved work, or a saved-works search,
/// with the category filter, the folder's sort and grouping, selection, quick jumps and each work's menu.
class WorksGridView extends StatefulWidget {
  const WorksGridView({super.key, required this.routes, this.folder, this.search, this.group});
  final LibraryRoutes routes;
  final Folder? folder;

  /// Opened from the folders' search with this text.
  final String? search;

  /// One group of a grouped folder, opened from its strip.
  final GroupPage? group;

  @override
  State<WorksGridView> createState() => _WorksGridViewState();
}

class _WorksGridViewState extends State<WorksGridView> with ComicsListLayout {
  @override
  ContentEnvironment get layoutContent => widget.routes.content;
  @override
  AppDatabase get layoutDatabase => widget.routes.database;

  late final _search = TextEditingController(text: widget.search ?? '');
  final _searchFocus = FocusNode();
  final _scroll = ScrollController();
  final _keys = <int, GlobalKey>{};

  /// Each group strip's key, so Go to Group… lands on the strip itself once it is built.
  final _groupKeys = <String, GlobalKey>{};

  /// The columns the grid laid out last, which the fast scroller's lines follow.
  final _columns = GridColumnsMemo();
  StreamSubscription<int>? _changes;
  Timer? _debounce;
  Timer? _settle;

  List<Work> _scopeWorks = [];
  List<Work> _works = [];
  List<({String key, int count})> _categories = [];
  String _category = '';
  List<Folder> _folders = [];
  bool _selecting = false;
  Set<int> _selection = {};
  FolderArrangement _arrangement = const FolderArrangement();

  /// What a grouped folder shows, in order; empty when it is not grouped.
  List<ArrangementLine> _lines = const [];

  /// Counts layouts, so the grouped grid cuts its rows once per layout and column count.
  int _layoutVersion = 0;
  int _layoutGeneration = 0;
  ({int version, int columns, List<WorkRow> rows})? _rowCache;

  /// False until the works are first read; a skeleton stands in until then.
  bool _loaded = false;

  bool get _opensSearch => widget.search != null;

  /// A folder and All are arranged; search results and a group's page are not.
  bool get _showsArrangement => !_opensSearch && widget.group == null;

  /// Names this screen in the cache of what screens last showed; a search is not kept.
  String get _screenKey => '${widget.folder?.id ?? -1}|${widget.group?.id ?? ''}|${_opensSearch ? 'search' : ''}';

  /// Folders this small are laid out at once; larger ones on another isolate.
  static const _isolateThreshold = 500;

  @override
  void initState() {
    super.initState();
    // Coming back into a folder shows what it showed last while it is read again.
    if (_search.text.isEmpty) {
      if (WorksScreenCache.entry(_screenKey) case final entry?) {
        _scopeWorks = entry.scope;
        _folders = entry.folders;
        _arrangement = entry.arrangement;
        _show(entry.layout);
      }
    }
    // Read after the first frame, so the skeleton or the last contents show at once.
    WidgetsBinding.instance.addPostFrameCallback((_) => _reload());
    _changes = widget.routes.database.changes.listen((_) => _changed());
    widget.routes.changes.addListener(_changed);
    _search.addListener(_searchChanged);
  }

  @override
  void dispose() {
    _changes?.cancel();
    _debounce?.cancel();
    _settle?.cancel();
    widget.routes.changes.removeListener(_changed);
    _search.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  String _lastQuery = '';

  /// Superseded searches are dropped before scanning a large library.
  void _searchChanged() {
    if (_search.text == _lastQuery) return;
    _lastQuery = _search.text;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 150), _reload);
  }

  /// Covers and saves arrive in bursts that each touch the library, so a change waits a moment
  /// and one read covers the burst: a folder of thousands is not read again for every cover.
  void _changed() {
    if (_settle?.isActive ?? false) return;
    _settle = Timer(const Duration(milliseconds: 400), _reload);
  }

  void _reload() {
    if (!mounted) return;
    _settle?.cancel();
    final database = widget.routes.database;
    final query = _search.text;
    final folderID = widget.folder?.id;
    // A grid never shows a work's folders, so they are not read.
    _scopeWorks = database.listWorks(folderId: folderID, query: query.isEmpty ? null : query, withFolders: false);
    _folders = database.listFolders();
    if (_showsArrangement || widget.group != null) _arrangement = database.arrangement(folderID);
    _relayout();
  }

  /// Lays out what was read, off the UI isolate for a large folder; a newer layout started
  /// meanwhile wins.
  Future<void> _relayout() async {
    final generation = ++_layoutGeneration;
    final scope = _scopeWorks, category = _category, page = widget.group;
    final arranged = _showsArrangement || page != null ? _arrangement : null;
    final arrangement = _arrangement;
    final layout = scope.length < _isolateThreshold
        ? WorksLayout.make(scope: scope, category: category, arrangement: arranged, page: page)
        : await WorksLayout.compute(scope: scope, category: category, arrangement: arranged, page: page);
    if (!mounted || generation != _layoutGeneration) return;
    setState(() => _show(layout));
    if (_search.text.isEmpty && category.isEmpty) {
      WorksScreenCache.store(_screenKey, (scope: scope, folders: _folders, arrangement: arrangement, layout: layout));
    }
  }

  void _show(WorksLayout layout) {
    _categories = layout.categories;
    _works = layout.works;
    _lines = layout.lines;
    _layoutVersion++;
    _loaded = true;
  }

  void _setCategory(String value) {
    setState(() => _category = value);
    _relayout();
  }

  void _arrange(FolderArrangement next) {
    setState(() => _arrangement = next);
    _relayout();
    try {
      widget.routes.database.setArrangement(next, widget.folder?.id);
    } on Object catch (error) {
      _toast('$error');
    }
  }

  List<WorkRow> _rows(int columns) {
    final cached = _rowCache;
    if (cached != null && cached.version == _layoutVersion && cached.columns == columns) return cached.rows;
    final rows = WorkRow.rows(_lines, columns);
    _rowCache = (version: _layoutVersion, columns: columns, rows: rows);
    return rows;
  }

  /// The order the works are shown in: the folder's sort, a story's parts by title, and the
  /// library's own newest-first order for search results.
  FolderSort get _labelSort {
    if (widget.group case final group?) return group.grouping == FolderGrouping.story ? FolderSort.title : _arrangement.sort;
    return _showsArrangement ? _arrangement.sort : FolderSort.saved;
  }

  /// The lines the fast scroller moves through: a grouped folder's rows (a group's strip is one),
  /// or the grid's rows. Labelled by group, else by what the works are sorted by.
  FastScrollSource _fastScroll(BuildContext context) => FastScrollSource(
    key: () => Object.hash(_layoutVersion, _columns.value, _labelSort, _works.length, _lines.isEmpty),
    entries: () => _lines.isEmpty
        ? FastScrollEntries.works(_works, _labelSort, columns: _columns.value)
        : FastScrollEntries.workRows(_rows(_columns.value), _labelSort),
    bottom: tabBarClearance(context),
  );

  bool get _grouped => _lines.any((line) => line.group != null);

  Future<void> _showGroups() async {
    final rows = _rows(_columns.value);
    final chosen = await SavedGroupJumpView.show(
      context,
      groups: SavedGroupDestination.workRows(rows),
      countText: (count) => L10n.text('%@ works', [groupedNumber(count)]),
    );
    if (chosen == null || !mounted) return;
    await jumpToLine(_scroll, line: chosen.line, count: rows.length, key: _groupKeys[chosen.id]);
  }

  void _openGroup(WorkGroup group) => Navigator.of(context).push(
    CupertinoPageRoute<void>(
      builder: (_) => WorksGridView(routes: widget.routes, folder: widget.folder, group: group.page),
    ),
  );

  void _open(Work work) {
    // Opens where it still is: the website it came from comes right after the checked one.
    SiteFallbackContent.shared.prefer(work.site, work.galleryId);
    if (_selecting) {
      setState(() => _selection.contains(work.galleryId) ? _selection.remove(work.galleryId) : _selection.add(work.galleryId));
    } else {
      widget.routes.openWork(context, work.galleryId);
    }
  }

  void _toast(String message) => widget.routes.showMessage(context, message);

  void _move(Work work, Folder target) {
    final id = target.id;
    if (id == null) return;
    try {
      widget.routes.database.moveWorkToFolder(work.galleryId, id, currentFolderId: widget.folder?.id);
      _toast(L10n.text("Moved to folder '%@'", [target.displayName]));
    } on Object catch (error) {
      _toast('$error');
    }
  }

  Future<void> _moveToNewFolder(Work work) async {
    try {
      final database = widget.routes.database;
      final identity = await createFolderWithPrompt(
        context,
        library: database,
        title: 'Create Folder and Move',
        actionTitle: 'Create and Move',
        placeholder: L10n.text('New Folder Name'),
      );
      final id = identity == null ? null : database.folderIDForIdentity(identity);
      final folder = id == null ? null : database.listFolders().where((folder) => folder.id == id).firstOrNull;
      if (!mounted || folder == null) return;
      _move(work, folder);
    } on Object catch (error) {
      _toast('$error');
    }
  }

  Future<void> _confirmDelete(Work work) async {
    final delete = await showCupertinoDialog<bool>(
      context: context,
      builder: (context) => TegnalAlertDialog(
        title: Text(L10n.text('Delete Work')),
        content: Text(
          [
            L10n.text('Delete this work (number: %@)?', ['${work.galleryId}']),
            if (_deletesDownloads({work.galleryId})) L10n.text('Works in Downloads are deleted with their downloaded files.'),
            if (_syncsAny({work.galleryId})) L10n.text('It is also a favorite on a website synced with your folders.'),
          ].join('\n'),
        ),
        actions: [
          ..._deleteActions(context, {work.galleryId}),
          CupertinoDialogAction(isDefaultAction: true, onPressed: () => Navigator.pop(context), child: Text(L10n.text('Cancel'))),
        ],
      ),
    );
    if (delete != null) _delete({work.galleryId}, keepOnWebsite: delete);
  }

  /// Delete, or with favorites a website keeps in step, a choice of taking them off the website too.
  /// The dialog answers whether to keep them on the website; null cancels.
  List<Widget> _deleteActions(BuildContext context, Set<int> ids) => [
    if (_syncsAny(ids)) ...[
      CupertinoDialogAction(isDestructiveAction: true, onPressed: () => Navigator.pop(context, false), child: Text(L10n.text('Delete Here and on Website'))),
      CupertinoDialogAction(isDestructiveAction: true, onPressed: () => Navigator.pop(context, true), child: Text(L10n.text('Delete in App Only'))),
    ] else
      CupertinoDialogAction(isDestructiveAction: true, onPressed: () => Navigator.pop(context, false), child: Text(L10n.text('Delete'))),
  ];

  bool _syncsAny(Set<int> ids) => SiteFavoritesSync.shared?.syncsAny(ids) ?? false;

  /// Deleting from Downloads deletes the downloaded files as well.
  bool _deletesDownloads(Set<int> ids) {
    final downloads = DownloadStore.shared;
    if (downloads == null) return false;
    return ids.any((id) => downloads.isDownloaded(id) && widget.routes.database.isOnlyInDownloads(id));
  }

  void _delete(Set<int> ids, {required bool keepOnWebsite}) {
    final sync = SiteFavoritesSync.shared;
    if (sync != null) {
      sync.deleteSavedWorks(ids, keepOnWebsite: keepOnWebsite);
    } else {
      widget.routes.database.deleteSelectedWorks(ids);
    }
  }

  Future<void> _confirmDeleteSelection() async {
    final ids = {..._selection};
    final synced = _syncsAny(ids);
    final keepOnWebsite = await showCupertinoDialog<bool>(
      context: context,
      builder: (context) => TegnalAlertDialog(
        title: Text(L10n.text('Delete Selected Items?')),
        content: Text(
          [
            L10n.text('%@ works will be deleted.', ['${ids.length}']),
            if (_deletesDownloads(ids)) L10n.text('Works in Downloads are deleted with their downloaded files.'),
            if (synced) L10n.text('Some of them are favorites on a website synced with your folders.'),
          ].join('\n'),
        ),
        actions: [
          ..._deleteActions(context, ids),
          CupertinoDialogAction(isDefaultAction: true, onPressed: () => Navigator.pop(context), child: Text(L10n.text('Cancel'))),
        ],
      ),
    );
    if (keepOnWebsite == null) return;
    try {
      _delete(ids, keepOnWebsite: keepOnWebsite);
      setState(() {
        _selection = {};
        _selecting = false;
      });
    } on Object catch (error) {
      _toast('$error');
    }
  }

  void _moveSelection(Folder target) {
    final id = target.id;
    if (id == null) return;
    try {
      widget.routes.database.moveSelectedWorks(_selection, id, from: widget.folder?.id);
      setState(() {
        _selection = {};
        _selecting = false;
      });
    } on Object catch (error) {
      _toast('$error');
    }
  }

  /// The hold menu's choices TalkBack offers on a card: Up Next, details, moving (through the menu, which lists the
  /// folders) and delete.
  Map<CustomSemanticsAction, VoidCallback> _workActions(BuildContext cardContext, Work work) {
    final id = work.galleryId;
    final queue = ReadingQueueScope.read(context);
    return {
      if (queue != null && queue.contains(id)) CustomSemanticsAction(label: L10n.text('Remove from Up Next')): () => queue.remove(id),
      if (queue != null && !queue.contains(id))
        CustomSemanticsAction(label: L10n.text('Add to Up Next')): () => queue.add(
          ReadingQueueItem.fromGallery(
            id: id,
            title: work.hasTitle ? work.title : null,
            artists: work.artists,
            language: work.language,
            type: work.type,
            site: work.site,
            pages: work.pageCount,
          ),
        ),
      CustomSemanticsAction(label: L10n.text('Work Details')): () => widget.routes.openDetails(context, id),
      CustomSemanticsAction(label: L10n.text('Move to Another Folder')): () => _workMenu(cardContext, work),
      CustomSemanticsAction(label: L10n.text('Delete')): () => _confirmDelete(work),
    };
  }

  void _workMenu(BuildContext cardContext, Work work) {
    final id = work.galleryId;
    showContextMenu(
      cardContext,
      anchor: anchorOf(cardContext),
      child: const SizedBox.shrink(),
      preview: WorkContextPreview(work: work),
      previewSize: Size(340, WorkContextPreview.height(context, work)),
      actions: [
        if (ReadingQueueScope.read(context) case final queue?)
          queue.contains(id)
              ? ContextMenuAction(title: L10n.text('Remove from Up Next'), icon: CupertinoIcons.minus_circle, onSelected: () => queue.remove(id))
              : ContextMenuAction(
                  title: L10n.text('Add to Up Next'),
                  icon: CupertinoIcons.text_badge_plus,
                  onSelected: () {
                    final path = work.thumbStatus == 'ready' ? work.thumbPath : null;
                    final added = queue.add(
                      ReadingQueueItem.fromGallery(
                        id: id,
                        title: work.hasTitle ? work.title : null,
                        artists: work.artists,
                        language: work.language,
                        type: work.type,
                        site: work.site,
                        pages: work.pageCount,
                      ),
                      cover: path == null ? null : File(path).readAsBytes().then<Uint8List?>((data) => data, onError: (_) => null),
                    );
                    if (added) HapticFeedback.heavyImpact();
                  },
                ),
        ContextMenuAction(
          title: L10n.text('Move to Another Folder'),
          icon: CupertinoIcons.folder,
          children: [
            ContextMenuAction(title: L10n.text('Create New Folder…'), icon: CupertinoIcons.folder_badge_plus, onSelected: () => _moveToNewFolder(work)),
            for (final target in _folders)
              ContextMenuAction(title: target.displayName, checked: target.id == widget.folder?.id, onSelected: () => _move(work, target)),
          ],
        ),
        ContextMenuAction(title: L10n.text('Work Details'), icon: CupertinoIcons.info_circle, onSelected: () => widget.routes.openDetails(context, id)),
        ContextMenuAction(
          title: L10n.text('Copy Work Number (%@)', ['$id']),
          icon: CupertinoIcons.doc_on_doc,
          onSelected: () {
            Clipboard.setData(ClipboardData(text: '$id'));
            _toast(L10n.text('Copied work number %@', ['$id']));
          },
        ),
        ContextMenuAction(title: L10n.text('Delete'), icon: CupertinoIcons.trash, destructive: true, onSelected: () => _confirmDelete(work)),
      ],
    );
  }

  void _jumpTo(int galleryID) {
    final target = _keys[galleryID]?.currentContext;
    if (target != null) {
      Scrollable.ensureVisible(target, duration: const Duration(milliseconds: 350), curve: Curves.easeInOut);
      return;
    }
    // A row that was never built is reached by its estimated offset first.
    final index = _works.indexWhere((work) => work.galleryId == galleryID);
    if (index < 0 || !_scroll.hasClients) return;
    final fraction = index / _works.length;
    _scroll.jumpTo((_scroll.position.maxScrollExtent * fraction).clamp(0, _scroll.position.maxScrollExtent));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final context = _keys[galleryID]?.currentContext;
      if (context != null) Scrollable.ensureVisible(context, duration: const Duration(milliseconds: 250));
    });
  }

  Future<void> _showMonths() async {
    final months = WorkMonthDestination.make(_works);
    final batches = WorkSaveBatch.make(_works);
    final chosen = await SavedDateView.show(
      context,
      months: months,
      runs: batches,
      broughtIn: SiteFavoritesSync.shared?.setUpTimes ?? const [],
      identifier: 'works',
    );
    if (chosen == null || !mounted) return;
    if (chosen.select) {
      setState(() {
        _selection = {...chosen.ids};
        _selecting = true;
      });
    }
    final first = chosen.select ? _works.where((work) => _selection.contains(work.galleryId)).firstOrNull?.galleryId : chosen.ids.firstOrNull;
    if (first != null) WidgetsBinding.instance.addPostFrameCallback((_) => _jumpTo(first));
  }

  void _selectionMenu(BuildContext buttonContext) => showActionMenu(
    buttonContext,
    anchor: anchorOf(buttonContext),
    actions: [
      ContextMenuAction(title: L10n.text('Select All'), onSelected: () => setState(() => _selection = {for (final work in _works) work.galleryId})),
      for (final target in _folders) ContextMenuAction(title: target.displayName, onSelected: () => _moveSelection(target)),
    ],
  );

  Widget _toolbar() {
    if (_selecting) {
      return ToolbarGroup(
        children: [
          ToolbarIconButton(
            label: L10n.text('Done'),
            icon: CupertinoIcons.xmark,
            onPressed: () => setState(() {
              _selecting = false;
              _selection = {};
            }),
          ),
          Builder(
            builder: (context) =>
                ToolbarIconButton(label: L10n.text('Move to Another Folder'), icon: CupertinoIcons.folder, onPressed: () => _selectionMenu(context)),
          ),
          ToolbarIconButton(label: L10n.text('Delete'), icon: CupertinoIcons.trash, onPressed: _selection.isEmpty ? null : _confirmDeleteSelection),
        ],
      );
    }
    return ToolbarGroup(
      children: [
        ToolbarIconButton(
          label: L10n.text('Select'),
          icon: CupertinoIcons.checkmark_circle,
          size: 24,
          onPressed: () => setState(() {
            _selecting = true;
            _selection = {};
          }),
        ),
        if (_opensSearch)
          ToolbarIconButton(
            label: L10n.text('Create Folder from Results'),
            icon: CupertinoIcons.folder_badge_plus,
            size: 24,
            onPressed: _works.isEmpty ? null : () => widget.routes.composeSmartFolder(context, tag: _search.text),
          ),
        SavedJumpMenu(
          enabled: _works.isNotEmpty,
          size: 24,
          top: () {
            _searchFocus.unfocus();
            SearchScrollView.scrollToContent(_scroll);
          },
          bottom: () {
            _searchFocus.unfocus();
            _scroll.animateTo(_scroll.position.maxScrollExtent, duration: const Duration(milliseconds: 350), curve: Curves.easeInOut);
          },
          groups: _grouped
              ? () {
                  _searchFocus.unfocus();
                  _showGroups();
                }
              : null,
          savedDate: () {
            _searchFocus.unfocus();
            _showMonths();
          },
        ),
        // The site menu ends the bar here as on every library screen; adding a work by its number
        // is in it, as on Saved.
        ComicSiteMenu(content: widget.routes.content, grouped: true, addWork: () => widget.routes.addWork(context)),
      ],
    );
  }

  Widget _empty() {
    if (_works.isEmpty && _category.isNotEmpty && _scopeWorks.isNotEmpty) {
      return ContentUnavailable(
        icon: CupertinoIcons.square_stack,
        title: L10n.text('No Works in This Category'),
        action: CupertinoButton(onPressed: () => _setCategory(''), child: Text(L10n.text('Show All Categories'))),
      );
    }
    return ContentUnavailable(
      icon: CupertinoIcons.square_grid_2x2,
      title: L10n.text('No Works'),
      description: _search.text.isEmpty ? L10n.text('Add a work number to get started.') : L10n.text("No results for '%@'", [_search.text]),
    );
  }

  /// A work's card: opens it, or while selecting chooses it; held, its menu.
  Widget _card(Work work, ArtworkCellStyle style) {
    final key = _keys.putIfAbsent(work.galleryId, GlobalKey.new);
    return Builder(
      key: key,
      builder: (cardContext) => MergeSemantics(
        // One element per work: its card's words, a button, chosen or not while selecting, and the
        // hold menu's main choices as actions.
        child: Semantics(
          button: true,
          selected: _selecting ? _selection.contains(work.galleryId) : null,
          customSemanticsActions: _selecting ? null : _workActions(cardContext, work),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _open(work),
            onLongPress: _selecting ? null : () => _workMenu(cardContext, work),
            child: Stack(
              children: [
                HoverHighlight(radius: style.radius(12), child: WorkCard(work: work, style: style, marked: _selecting)),
                if (_selecting)
                  Positioned(
                    top: style.inset(10),
                    right: style.inset(10),
                    child: SelectionMark(selected: _selection.contains(work.galleryId), size: style.fontSize(22, minimum: 12)),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final barBottom = media.padding.top + rootBarHeight;
    final title = widget.group?.title ?? widget.folder?.displayName ?? L10n.text(_opensSearch ? 'Search Results' : 'All');
    final showsCategory = _categories.length > 1 || _category.isNotEmpty;
    final pushed = Navigator.of(context).canPop();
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
              prompt: L10n.text('Search works'),
              // Reads the signed-in websites' favorites and the synced library again now.
              onRefresh: widget.routes.refresh,
              fastScroll: _loaded && _works.isNotEmpty ? _fastScroll(context) : null,
              // Under the field, hiding and showing with it.
              controls: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            if (showsCategory)
                              BrowseFilterMenu<String>(
                                title: _category.isEmpty ? L10n.text('Category') : GalleryCategory.title(_category),
                                icon: Symbols.squareStack,
                                options: [
                                  ('', L10n.text('All Categories')),
                                  for (final item in _categories) (item.key, L10n.text('%@ (%@)', [GalleryCategory.title(item.key), '${item.count}'])),
                                ],
                                selected: _category,
                                onSelected: _setCategory,
                              ),
                            if (showsCategory && _showsArrangement) const SizedBox(width: 8),
                            if (_showsArrangement) FolderArrangementMenus(arrangement: _arrangement, change: _arrange),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    GridColumnsButton.comics(content: widget.routes.content),
                  ],
                ),
              ),
              slivers: [
                if (!_loaded)
                  WorksSkeletonSliver(preferences: widget.routes.worksGrid.tagList(listsTags, savedTagKeys))
                else if (_works.isEmpty)
                  SliverToBoxAdapter(
                    child: Padding(padding: const EdgeInsets.only(top: 40), child: _empty()),
                  )
                else if (_lines.isNotEmpty)
                  ArtworkGridSliver.lines(
                    preferences: widget.routes.worksGrid.tagList(listsTags, savedTagKeys),
                    lineCount: (style) {
                      _columns.value = style.columns;
                      return _rows(style.columns).length;
                    },
                    lineBuilder: (context, index, style) {
                      final row = _rows(style.columns)[index];
                      if (row.group case final group?) {
                        return Semantics(
                          key: ValueKey(('group', group.id)),
                          container: true,
                          identifier: 'works.group.${group.id}',
                          child: KeyedSubtree(
                            key: _groupKeys.putIfAbsent(group.id, GlobalKey.new),
                            child: WorkGroupStrip(group: group, style: style, open: () => _openGroup(group), card: _card),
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
                            Expanded(child: column < cards.length ? _card(cards[column], style) : const SizedBox.shrink()),
                          ],
                        ],
                      );
                    },
                  )
                else
                  ArtworkGridSliver(
                    itemCount: _works.length,
                    preferences: widget.routes.worksGrid.tagList(listsTags, savedTagKeys),
                    itemBuilder: (context, index, style) {
                      _columns.value = style.columns;
                      return _card(_works[index], style);
                    },
                  ),
                SliverToBoxAdapter(child: SizedBox(height: tabBarClearance(context))),
              ],
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: RootHeader(
              title: title,
              state: widget.routes.state,
              onBack: pushed ? () => Navigator.of(context).pop() : null,
              backInTitle: true,
              showsModeSwitch: false,
              trailing: _toolbar(),
            ),
          ),
        ],
      ),
    );
  }
}

class SelectionMark extends StatelessWidget {
  const SelectionMark({super.key, required this.selected, required this.size});
  final bool selected;
  final double size;

  @override
  Widget build(BuildContext context) => Stack(
    alignment: Alignment.center,
    children: [
      if (selected)
        Container(
          width: size * 0.8,
          height: size * 0.8,
          decoration: const BoxDecoration(color: Color(0xFFFFFFFF), shape: BoxShape.circle),
        ),
      Icon(
        selected ? CupertinoIcons.checkmark_circle_fill : CupertinoIcons.circle,
        size: size,
        color: selected ? TegnalColors.tint.resolveFrom(context) : const Color(0xFFFFFFFF),
      ),
    ],
  );
}

/// `WorkCardView`: a saved work's local cover, or its number over a placeholder.
class WorkCard extends StatelessWidget {
  const WorkCard({super.key, required this.work, required this.style, this.marked = false});
  final Work work;
  final bool marked;
  final ArtworkCellStyle style;

  @override
  Widget build(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final placeholder = ColoredBox(
      color: TegnalColors.coverPlaceholder.resolveFrom(context),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(work.thumbStatus == 'gone' ? CupertinoIcons.slash_circle : CupertinoIcons.photo, size: style.fontSize(22), color: secondary),
            if (style.showsTitle) ...[
              SizedBox(height: style.inset(6)),
              Text(
                '${work.galleryId}',
                style: TegnalType.style(style.fontSize(11), color: secondary),
                textScaler: TextScaler.noScaling,
              ),
            ],
          ],
        ),
      ),
    );
    final type = work.type ?? '';
    final card = GalleryCardLayout(
      style: style,
      title: work.hasTitle ? work.title ?? '' : '${work.galleryId}',
      artists: work.artists ?? '',
      language: work.language ?? '',
      pages: work.pageCount,
      tags: work.tags?.split(', ') ?? const [],
      marked: marked,
      category: type.isEmpty ? '' : GalleryCategory.title(type),
      categoryColor: galleryCategoryColor(type),
      cover: LocalThumbnail(path: work.thumbStatus == 'ready' ? work.thumbPath : null, revision: '${work.thumbPage ?? 1}', placeholder: placeholder),
    );
    final downloads = DownloadStore.shared;
    if (downloads == null) return card;
    return ListenableBuilder(
      listenable: downloads,
      builder: (context, card) {
        if (!downloads.isDownloaded(work.galleryId)) return card!;
        // A work downloaded to this device opens from it; the mark says so before it is opened.
        // A black check on white, shaped and spaced like the page and language badge at the bottom so it
        // follows the cover's corner; the corner selection mode's check does not use.
        const black = Color(0xFF000000);
        final text = GalleryCardLayout.badgeTextStyle(context, style, color: black);
        final size = text.fontSize ?? 11;
        return Semantics(
          value: L10n.text('Downloaded'),
          child: Stack(
            children: [
              card!,
              Positioned(
                top: style.inset(6),
                left: style.inset(6),
                child: ExcludeSemantics(
                  child: DecoratedBox(
                    decoration: const ShapeDecoration(color: Color(0xFFFFFFFF), shape: StadiumBorder()),
                    child: Padding(
                      padding: EdgeInsets.symmetric(horizontal: style.inset(5), vertical: style.inset(2)),
                      // As tall as a line of the badge's lettering, so both capsules are the same height.
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          Opacity(
                            opacity: 0,
                            child: Text('0', maxLines: 1, style: text, textScaler: TextScaler.noScaling),
                          ),
                          Icon(CupertinoIcons.checkmark_alt, size: size, color: black),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
      child: card,
    );
  }
}

/// `WorkContextPreview`: shown while a card is held, so reading a work's details takes no second tap.
class WorkContextPreview extends StatelessWidget {
  const WorkContextPreview({super.key, required this.work});
  final Work work;

  static double height(BuildContext context, Work work) => 148 + 28;

  @override
  Widget build(BuildContext context) {
    final label = TegnalColors.label.resolveFrom(context);
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final details = [work.language, work.type].whereType<String>().where((value) => value.isNotEmpty).join(' · ');
    final tags = ArtworkTagGroup.make(tags: (work.tags ?? '').split(', '), mode: AddonMode.comics)
        .expand((group) => group.tags)
        .where((tag) => tag.category != ArtworkTagCategory.language && tag.category != ArtworkTagCategory.artist)
        .take(6)
        .map((tag) => tag.name)
        .join(' · ');
    final artists = work.artists ?? '';
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: TegnalColors.secondaryBackground.resolveFrom(context),
        shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(26)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: SizedBox(
                width: 104,
                height: 148,
                child: LocalThumbnail(
                  path: work.thumbStatus == 'ready' ? work.thumbPath : null,
                  revision: '${work.thumbPage ?? 1}',
                  placeholder: ColoredBox(color: TegnalColors.coverPlaceholder.resolveFrom(context)),
                ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    work.hasTitle ? work.title ?? '' : '${work.galleryId}',
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TegnalType.style(17, weight: FontWeight.w600, color: label),
                  ),
                  if (artists.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      artists,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TegnalType.style(15, color: secondary),
                    ),
                  ],
                  if (details.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      details,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TegnalType.style(13, color: secondary),
                    ),
                  ],
                  if (tags.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      tags,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TegnalType.style(12, color: secondary),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
