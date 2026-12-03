import 'dart:async';

import '../content/explore_view.dart' show ComicSiteMenu;

import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';

import '../../core/content/manga_urls.dart';
import '../../core/support/l10n.dart';
import '../../core/taste/recommendation_service.dart';
import '../../core/taste/taste_feed_state.dart';
import '../../core/taste/taste_learning.dart';
import '../../core/taste/taste_models.dart';
import '../../core/taste/taste_recap.dart';
import '../booru/booru_common.dart';
import '../design/app_sheet.dart';
import '../design/context_menu.dart';
import '../design/grouped_form.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import '../library/folders_view.dart' show anchorOf;
import '../library/library_routes.dart' show showTransientMessage;
import '../navigation/app_header.dart';
import '../navigation/app_state.dart';
import '../navigation/root_tab_view.dart';
import '../works/artwork_grid.dart';
import '../works/comics_tag_row.dart';
import '../../core/content/content_environment.dart';
import '../../core/storage/app_database.dart';
import '../study/study_home_view.dart' show StudyReviewCard;
import 'recap/recap_home_view.dart';
import 'taste_context.dart';
import 'taste_presentation.dart';
import 'taste_reports_view.dart' show TasteTagListPage;
import 'taste_settings_view.dart';
import '../content/reading_queue_views.dart';
import '../../core/content/reading_queue.dart';
import 'smart_loading_view.dart';

/// How far the feed reaches, then today's threads with the tuner at their head.
/// Sections breathe more than the works inside them, which stay close together.
abstract final class SmartSpacing {
  static const double section = 40;
  static const double heading = 16;
}

/// `TasteDashboard`: today's picks, the recap, the reach control, shelves of today's
/// threads and the endless For You grid, for the library being browsed.
class TasteDashboard extends StatefulWidget {
  const TasteDashboard({super.key, required this.taste, required this.mode, this.isRoot = false});
  final TasteContext taste;
  final TasteMode mode;
  final bool isRoot;

  @override
  State<TasteDashboard> createState() => _TasteDashboardState();
}

class _TasteDashboardState extends State<TasteDashboard> with ComicsListLayout {
  @override
  ContentEnvironment get layoutContent => widget.taste.comics.content;
  @override
  AppDatabase get layoutDatabase => widget.taste.comics.database;

  final _scroll = ScrollController();
  Set<int> _bookmarks = {};
  StreamSubscription<int>? _libraryChanges;
  TasteFeedState? _listened;

  /// Showings are written a moment after scrolling settles, and at once when the app leaves.
  late final AppLifecycleListener _lifecycle;

  TasteContext get _taste => widget.taste;
  TasteMode get _mode => widget.mode;
  bool get _isActiveMode => _taste.state.mode == (_mode == TasteMode.booru ? AppMode.booru : AppMode.manga);
  bool get _visible => !widget.isRoot || _taste.state.tab == AppTab.insights;

  List<String> get _sources =>
      _mode == TasteMode.comics ? [MangaUrls.source] : [for (final server in _taste.booru.store.selectedServers) server.canonicalAddress];
  String get _source => _sources.firstOrNull ?? '';
  TasteFeedState get _feed => _mode == TasteMode.booru ? _taste.controller.feed(_mode, sources: _sources) : _taste.controller.feed(_mode);

  @override
  void initState() {
    super.initState();
    _taste.controller.addListener(_changed);
    _taste.booru.store.addListener(_sourcesChanged);
    _taste.state.addListener(_stateChanged);
    _scroll.addListener(_onScroll);
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        if (state != AppLifecycleState.resumed) _feed.flushImpressions(_mode);
      },
    );
    if (_mode == TasteMode.comics) {
      _reloadBookmarks();
      _libraryChanges = _taste.controller.library.changes.listen((_) {
        if (mounted) setState(_reloadBookmarks);
      });
    }
    _attachFeed();
    _ensureLoaded();
  }

  @override
  void dispose() {
    _taste.controller.removeListener(_changed);
    _taste.booru.store.removeListener(_sourcesChanged);
    _taste.state.removeListener(_stateChanged);
    _listened?.removeListener(_changed);
    _libraryChanges?.cancel();
    _lifecycle.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _reloadBookmarks() => _bookmarks = _taste.controller.library.savedGalleryIDs().toSet();

  void _changed() {
    if (mounted) setState(() {});
  }

  /// A server selection is another feed.
  void _attachFeed() {
    final feed = _feed;
    if (identical(feed, _listened)) return;
    _listened?.removeListener(_changed);
    _listened = feed..addListener(_changed);
  }

  void _sourcesChanged() {
    _attachFeed();
    _ensureLoaded();
    _changed();
  }

  /// Picking works takes a while; it carries on when another tab or mode is shown and is ready
  /// on return.
  void _stateChanged() {
    if (_isActiveMode && _visible) _ensureLoaded();
  }

  void _ensureLoaded() {
    if (!_isActiveMode || !_visible || _sources.isEmpty) return;
    _feed.ensureLoaded(_mode);
  }

  void _refresh() => _feed.refresh(_mode);

  void _onScroll() {
    final feed = _feed;
    final position = _scroll.position;
    if (position.extentAfter < 600 &&
        feed.results.failures.isEmpty &&
        feed.results.cursor.hasMore &&
        !feed.loading &&
        !feed.loadingMore &&
        feed.snapshot != null) {
      feed.loadMore(_mode);
    }
  }

  void _setFocus(TasteFocus? focus) => _feed.setFocus(focus, _mode);

  void _moreLikeThis(TasteRecommendation item) {
    final names = [
      for (final factor in item.factors)
        if (factor.kind == RecommendationFactorKind.tag) factor.name,
    ];
    final fallback = (item.rankingTags ?? const <String>{}).toList()..sort();
    final chosen = <String>[];
    for (final name in [...names, ...fallback]) {
      if (!chosen.contains(name)) chosen.add(name);
      if (chosen.length == 2) break;
    }
    if (chosen.isEmpty) return;
    _setFocus(
      TasteFocus(
        seed: TasteTag(source: item.item.source, name: chosen.join(' '), general: 1),
        why: WhySimilar(chosen.first),
      ),
    );
  }

  RecommendationFeedback get _feedback => RecommendationFeedback(
    why: (item) => showAppSheet<void>(
      context,
      grabber: true,
      medium: true,
      builder: (context, controller) =>
          RecommendationWhyView(taste: _taste, item: item, mode: _mode, feed: _feed, moreLikeThis: () => _moreLikeThis(item), scrollController: controller),
    ),
    more: _moreLikeThis,
    dismiss: (item) => _feed.dismiss(item, _mode),
  );

  void _toggle(TasteRecommendation item) => toggleRecommendation(context, _taste, item, session: _feed.discoverySession);

  void _open(TasteRecommendation item) => openRecommendation(context, _taste, item, feed: _feed);

  bool _saved(TasteRecommendation item) => item.post == null ? _bookmarks.contains(item.item.id) : _taste.booru.store.favoriteIDs.contains(item.post!.id);

  ArtworkGridPreferences get _grid {
    if (_mode == TasteMode.booru) return _taste.booru.gridPreferences;
    final content = _taste.comics.content;
    return ArtworkGridPreferences(
      columns: content.mangaThumbnailColumns,
      removesPadding: content.mangaRemovesGridPadding,
      showsTitles: content.showsMangaTitles,
      showsArtists: content.showsMangaArtists,
      showsCategories: content.showsMangaCategories,
      listsTags: listsTags,
      savedTags: savedTagKeys,
    );
  }

  /// Only a personal ranking can pick. A chosen sort keeps its own order.
  List<TasteRecommendation> _picks(List<TasteRecommendation> items) {
    final feed = _feed;
    final control = _taste.controller.control;
    if (items.length < 6 ||
        feed.starter ||
        feed.focus != null ||
        !_sources.every((source) => control.preferences(source).sort == RecommendationSort.recommended)) {
      return const [];
    }
    // The day's picks are shared through the cloud: every device shows the same three.
    return feed.todayPicks(items, _mode);
  }

  /// All, then what the model knows best for the first source shown.
  List<SmartLens> get _lenses {
    final feed = _feed;
    final learning = feed.learning;
    if (learning == null || feed.starter) return const [];
    final found = learning.lenses(_source, discovery: [...?feed.snapshot?.tags.where((tag) => tag.discovery)]);
    if (found.isEmpty) return const [];
    return [
      SmartLens(focus: null, title: L10n.text('All'), icon: CupertinoIcons.square_grid_2x2),
      for (final lens in found)
        switch (lens.kind) {
          'recent' => SmartLens(focus: lens.focus, title: lens.focus.why.label, icon: CupertinoIcons.flame),
          'person' => SmartLens(focus: lens.focus, title: lens.focus.why.label, icon: CupertinoIcons.paintbrush),
          'pair' => SmartLens(focus: lens.focus, title: lens.focus.why.label, icon: CupertinoIcons.link),
          _ => SmartLens(focus: lens.focus, title: L10n.text('New artists'), icon: CupertinoIcons.compass),
        },
    ];
  }

  /// Shelves and, in a month's first week, the Recap sit between rows of the feed.
  /// Lenses, picks, shelves and the Recap all start where the feed's first card does.
  List<Widget> _inserts(TasteFeedState feed, double edge) => [
    if (feed.focus == null && DateTime.now().day <= 7) RecapEntryCard(taste: _taste, mode: _mode),
    for (final shelf in feed.visibleShelves())
      if (shelf.items.isNotEmpty) SmartShelfView(taste: _taste, shelf: shelf, open: _open, toggle: _toggle, saved: _saved, feedback: _feedback, edge: edge),
  ];

  void _openSettings() => Navigator.of(context).push(
    CupertinoPageRoute<void>(
      builder: (_) => TasteSettingsView(taste: _taste, mode: _mode),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final feed = _feed;
    final enabled = _taste.controller.control.enabled;
    final items = feed.visibleItems();
    final picks = _picks(items);
    final picked = {for (final item in picks) item.id};
    final rest = [
      for (final item in items)
        if (!picked.contains(item.id)) item,
    ];
    final media = MediaQuery.of(context);
    final top = rootContentTop(context, pushed: true);
    if (feed.sortMessage case final message?) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || feed.sortMessage != message) return;
        feed.sortMessage = null;
        showTransientMessage(context, message, bottom: tabBarClearance(context) + 8);
      });
    }
    final width = media.size.width;
    final accessibility = ArtworkGridGeometry.accessibilityText(MediaQuery.textScalerOf(context).scale(1));
    final geometry = _grid.listsTags
        ? ArtworkGridGeometry.rows(width: width, accessibility: accessibility)
        : ArtworkGridGeometry(
            width: width,
            columns: accessibility ? 1 : ArtworkGridGeometry.columnsFor(chosen: _grid.columns, width: width),
            minimum: ArtworkGridGeometry.artworkMinimum(width),
            removesPadding: _grid.removesPadding,
            maximumColumns: 12,
          );
    final lenses = _lenses;
    Widget padded(Widget child, {double bottom = SmartSpacing.section}) => Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, bottom), child: child);
    // A few rows, then a shelf (or the Recap), so the feed starts on the first screen.
    final inserts = enabled && _sources.isNotEmpty ? _inserts(feed, geometry.margin) : const <Widget>[];
    final rows = math.max(1, geometry.count * 3);
    final chunks = [for (var start = 0; start < rest.length; start += rows) rest.sublist(start, math.min(rest.length, start + rows))];
    Widget insert(int index, double vertical) => SliverToBoxAdapter(
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: vertical),
        child: inserts[index] is SmartShelfView
            ? inserts[index]
            : Padding(
                padding: EdgeInsets.symmetric(horizontal: geometry.margin),
                child: inserts[index],
              ),
      ),
    );
    final slivers = <Widget>[
      SliverToBoxAdapter(child: SizedBox(height: top + 16)),
      // Lenses first: current interest, followed artists, tag pairs and new artists narrow the
      // feed. Today's picks follow, then the feed with shelves slotted in.
      if (_sources.isNotEmpty && enabled && (lenses.length > 1 || feed.focus != null))
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 20),
            child: SmartLensBar(lenses: lenses, active: feed.focus, select: _setFocus, edge: geometry.margin),
          ),
        ),
      if (_sources.isNotEmpty && enabled && picks.isNotEmpty)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(bottom: SmartSpacing.section),
            child: SmartPicksView(taste: _taste, items: picks, open: _open, toggle: _toggle, saved: _saved, feedback: _feedback, inset: geometry.margin - 20),
          ),
        ),
      // A reminder while tags are due again; nothing at all otherwise, so the tab stays as it is for people who do not study.
      if (_mode == TasteMode.booru && feed.focus == null)
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: geometry.margin),
            child: StudyReviewCard(booru: _taste.booru),
          ),
        ),
      if (_sources.isEmpty)
        const SliverToBoxAdapter(child: BooruNoSelectionView())
      else if (!enabled)
        SliverToBoxAdapter(
          child: padded(
            _Message(
              text: L10n.text('Taste analysis is paused on your devices.'),
              icon: CupertinoIcons.pause_circle,
              action: L10n.text('Enable Taste Analysis'),
              perform: () => _taste.controller.change((control) => control.enabled = true),
            ),
          ),
        )
      else ...[
        if (feed.error case final failure?)
          SliverToBoxAdapter(
            child: padded(
              _Message(text: failure, icon: CupertinoIcons.wifi_exclamationmark, action: L10n.text('Try Again'), perform: _refresh),
              bottom: SmartSpacing.heading,
            ),
          ),
        if (feed.snapshot case final snapshot? when snapshot.tags.isEmpty)
          SliverToBoxAdapter(child: padded(_gettingStarted(context), bottom: SmartSpacing.heading)),
        if (rest.isNotEmpty || items.isNotEmpty || _sources.length > 1)
          SliverToBoxAdapter(child: padded(_feedHeader(context), bottom: SmartSpacing.heading - 8)),
        if (feed.snapshot != null && rest.isNotEmpty) ...[
          for (final (chunkIndex, chunk) in chunks.indexed) ...[
            ArtworkGridSliver(
              itemCount: chunk.length,
              topMarginScale: chunkIndex == 0 ? 0.5 : 0,
              preferences: _grid,
              itemBuilder: (context, index, style) {
                final item = chunk[index];
                // A card reaching the screen counts as a showing for the feed's memory.
                if (_isActiveMode && _visible && (WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed) == AppLifecycleState.resumed) {
                  feed.noteShown(item, _mode);
                }
                return TasteRecommendationCard(
                  key: ValueKey(item.id),
                  taste: _taste,
                  item: item,
                  style: style,
                  open: () => _open(item),
                  toggle: () => _toggle(item),
                  isBookmarked: _bookmarks.contains(item.item.id),
                  feedback: _feedback,
                );
              },
            ),
            if (chunkIndex < inserts.length) insert(chunkIndex, 24),
          ],
          for (var index = chunks.length; index < inserts.length; index++) insert(index, 12),
        ],
        SliverToBoxAdapter(child: padded(_footer(context, items), bottom: 0)),
      ],
      SliverToBoxAdapter(child: SizedBox(height: SmartSpacing.section + (widget.isRoot ? tabBarClearance(context) : media.padding.bottom))),
    ];
    return ColoredBox(
      color: FormColors.listBackground.resolveFrom(context),
      child: Stack(
        children: [
          Positioned.fill(
            child: CustomScrollView(
              controller: _scroll,
              physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
              slivers: [
                CupertinoSliverRefreshControl(
                  onRefresh: () async {
                    _refresh();
                    await feed.waitForRefresh();
                  },
                ),
                ...slivers,
              ],
            ),
          ),
          if (feed.lastDismissed case final item?)
            Positioned(
              left: 0,
              right: 0,
              bottom: widget.isRoot ? tabBarClearance(context) - 74 : 0,
              child: SmartUndoBar(key: ValueKey(item.id), undo: () => feed.undoDismiss(_mode), close: feed.clearUndo),
            ),
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: RootHeader(
              title: L10n.text(widget.isRoot ? 'Smart' : 'Taste Analysis'),
              showsBanner: false,
              state: _taste.state,
              onBack: widget.isRoot ? null : () => Navigator.of(context).pop(),
              trailing: ToolbarGroup(
                children: [
                  SmartAdjustMenu(taste: _taste, refresh: _refresh, openSettings: _openSettings),
                  // Last in every library's capsule: which websites this screen shows.
                  if (_mode == TasteMode.booru)
                    BooruServerMenuButton(store: _taste.booru.store, grouped: true)
                  else if (widget.isRoot)
                    ComicSiteMenu(content: _taste.comics.content, grouped: true),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  String get _feedDescription {
    final feed = _feed;
    if (feed.focus case final focus?) return focus.why.sentence;
    return feed.starter ? const WhyPopular().sentence : L10n.text("Chosen from what you've been saving and viewing.");
  }

  /// One title with the feed's controls beside it. Several servers keep a row each.
  Widget _feedHeader(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    header: true,
                    child: Text(
                      L10n.text(_feed.starter ? 'Popular now' : 'For you'),
                      maxLines: 1,
                      style: TegnalType.style(20, weight: FontWeight.w700, color: TegnalColors.label.resolveFrom(context)),
                    ),
                  ),
                  Text(_feedDescription, maxLines: 2, style: TegnalType.style(13, color: secondary)),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (_sources.length == 1) RecommendationFilters(taste: _taste, mode: _mode, source: _source, onChange: _refresh, compact: true),
          ],
        ),
        if (_sources.length > 1 && _mode == TasteMode.booru)
          for (final server in _taste.booru.store.selectedServers) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text(server.displayName, maxLines: 1, style: TegnalType.style(15, color: secondary)),
                ),
                const SizedBox(width: 8),
                RecommendationFilters(taste: _taste, mode: _mode, source: server.canonicalAddress, onChange: _refresh, compact: true),
              ],
            ),
          ],
      ],
    );
  }

  Widget _gettingStarted(BuildContext context) => TasteSurface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          L10n.text('Start with something you love'),
          style: TegnalType.style(20, weight: FontWeight.w700, color: TegnalColors.label.resolveFrom(context)),
        ),
        const SizedBox(height: 14),
        Text(L10n.text('Every save teaches your feed.'), style: TegnalType.style(15, color: TegnalColors.secondaryLabel.resolveFrom(context))),
        const SizedBox(height: 14),
        TasteProminentButton(title: L10n.text('Explore works'), onPressed: _taste.explore),
      ],
    ),
  );

  Widget _footer(BuildContext context, List<TasteRecommendation> items) {
    final feed = _feed;
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final children = <Widget>[];
    if (items.isEmpty && feed.loading) {
      children.add(const SmartLoadingView());
    } else if (items.isEmpty && feed.snapshot != null && feed.results.failures.isEmpty && !feed.results.cursor.hasMore) {
      children.add(
        _Message(
          text: L10n.text("You're all caught up. Explore more works or refresh for new recommendations."),
          icon: CupertinoIcons.checkmark_circle,
          action: L10n.text('Explore works'),
          perform: _taste.explore,
        ),
      );
    } else if (feed.snapshot == null && feed.loading) {
      children.add(const SmartLoadingView());
    }
    if (feed.loading && items.isNotEmpty) children.add(const Center(child: CupertinoActivityIndicator()));
    if (feed.results.cursor.hasMore && !feed.loading && feed.snapshot != null) {
      if (feed.results.failures.isEmpty) {
        children.add(
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: feed.loadingMore ? null : () => feed.loadMore(_mode),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Center(
                child: feed.loadingMore
                    ? const CupertinoActivityIndicator()
                    : Text(L10n.text('Continue browsing'), style: TegnalType.style(17, color: TastePresentation.accent(context))),
              ),
            ),
          ),
        );
      }
    } else if (!feed.loading && items.isNotEmpty) {
      children.add(
        Padding(
          padding: const EdgeInsets.all(16),
          child: Center(
            child: Text(L10n.text("You've reached the end of these recommendations."), style: TegnalType.style(13, color: secondary)),
          ),
        ),
      );
    }
    if (feed.results.failures.isNotEmpty) {
      children.add(
        _Message(
          text: L10n.text('Some sources could not be loaded: %@', [feed.results.failures.join(', ')]),
          icon: CupertinoIcons.wifi_exclamationmark,
          action: L10n.text('Try Again'),
          perform: () => feed.loadMore(_mode),
        ),
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
  }
}

/// A notice on a taste surface with one bordered action.
class _Message extends StatelessWidget {
  const _Message({required this.text, required this.icon, required this.action, required this.perform});
  final String text;
  final IconData icon;
  final String action;
  final VoidCallback perform;

  @override
  Widget build(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final accent = TastePresentation.accent(context);
    return TasteSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 18, color: secondary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(text, style: TegnalType.style(15, color: secondary)),
              ),
            ],
          ),
          const SizedBox(height: 14),
          GestureDetector(
            onTap: perform,
            child: Container(
              height: 34,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: ShapeDecoration(color: accent.withValues(alpha: 0.15), shape: const StadiumBorder()),
              child: Center(
                widthFactor: 1,
                child: Text(
                  action,
                  style: TegnalType.style(15, weight: FontWeight.w600, color: accent),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// `.borderedProminent` in the taste accent, full width.
class TasteProminentButton extends StatelessWidget {
  const TasteProminentButton({super.key, required this.title, required this.onPressed, this.icon});
  final String title;
  final IconData? icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    enabled: onPressed != null,
    child: GestureDetector(
      onTap: onPressed,
      child: Opacity(
        opacity: onPressed == null ? 0.4 : 1,
        child: Container(
          height: 46,
          decoration: ShapeDecoration(color: TastePresentation.accent(context), shape: const StadiumBorder()),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (icon != null) ...[Icon(icon, size: 18, color: const Color(0xFFFFFFFF)), const SizedBox(width: 6)],
              Text(
                title,
                style: TegnalType.style(17, weight: FontWeight.w600, color: const Color(0xFFFFFFFF)),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// `SmartArtwork`: a recommendation's picture; large cards upgrade to the sample image.
class SmartArtwork extends StatelessWidget {
  const SmartArtwork({super.key, required this.taste, required this.item});
  final TasteContext taste;
  final TasteRecommendation item;

  @override
  Widget build(BuildContext context) => item.post != null || item.gallery != null
      ? TasteArtwork(taste: taste, post: item.post, gallery: item.gallery)
      : ColoredBox(color: TegnalColors.secondaryLabel.resolveFrom(context).withValues(alpha: 0.12));
}

/// `smartHold`: holding a recommended work bookmarks it; a comic can also be carried to Up Next.
class SmartHold extends StatelessWidget {
  const SmartHold({super.key, required this.taste, required this.item, required this.onTap, required this.toggle, required this.child});
  final TasteContext taste;
  final TasteRecommendation item;
  final VoidCallback onTap;
  final VoidCallback toggle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final gallery = item.gallery;
    if (item.post != null || gallery == null) return WorkHold(onTap: onTap, bookmark: toggle, child: child);
    final page = gallery.pages.firstOrNull;
    return WorkHold(
      onTap: onTap,
      bookmark: toggle,
      queue: ReadingQueueScope.of(context),
      item: () => ReadingQueueItem.fromGallery(id: gallery.id, gallery: gallery, site: ComicSites.active),
      image: () => page == null ? null : taste.images.cachedImage(page.hash, thumbnail: true),
      cover: () async {
        if (page == null) return null;
        try {
          return await taste.images.data(page, galleryID: gallery.id, thumbnail: true);
        } on Object {
          return null;
        }
      },
      child: child,
    );
  }
}

/// A card that shrinks a little while pressed (`RecapPressStyle`).
class TastePressable extends StatefulWidget {
  const TastePressable({super.key, required this.child, required this.onTap, this.onLongPress});
  final Widget child;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  State<TastePressable> createState() => _TastePressableState();
}

class _TastePressableState extends State<TastePressable> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTapDown: (_) => setState(() => _pressed = true),
    onTapCancel: () => setState(() => _pressed = false),
    onTapUp: (_) => setState(() => _pressed = false),
    onTap: widget.onTap,
    onLongPress: widget.onLongPress == null
        ? null
        : () {
            setState(() => _pressed = false);
            widget.onLongPress!();
          },
    child: AnimatedScale(scale: _pressed ? 0.975 : 1, duration: const Duration(milliseconds: 220), curve: Curves.easeOut, child: widget.child),
  );
}

Widget _bookmarkMark(BuildContext context) => Padding(
  padding: const EdgeInsets.all(6),
  child: Icon(CupertinoIcons.bookmark_fill, size: 13, color: SystemColors.yellow.resolveFrom(context)),
);

/// `SmartPicksView`: today's three picks as one large card at a time, each saying in a
/// sentence why it is here.
class SmartPicksView extends StatefulWidget {
  const SmartPicksView({
    super.key,
    required this.taste,
    required this.items,
    required this.open,
    required this.toggle,
    required this.saved,
    required this.feedback,
    this.inset = 0,
  });
  final TasteContext taste;
  final List<TasteRecommendation> items;
  final ValueChanged<TasteRecommendation> open;
  final ValueChanged<TasteRecommendation> toggle;
  final bool Function(TasteRecommendation item) saved;
  final RecommendationFeedback feedback;

  /// Lines the cards up with the grid below, which follows the grid settings.
  final double inset;

  @override
  State<SmartPicksView> createState() => _SmartPicksViewState();
}

class _SmartPicksViewState extends State<SmartPicksView> {
  String? _page;
  ScrollController? _scroll;
  double _stride = 0;

  @override
  void dispose() {
    _scroll?.dispose();
    super.dispose();
  }

  void _scrolled() {
    final scroll = _scroll;
    if (scroll == null || !scroll.hasClients || _stride <= 0 || widget.items.isEmpty) return;
    final index = (scroll.offset / _stride).round().clamp(0, widget.items.length - 1);
    final id = widget.items[index].id;
    if (id != _page) setState(() => _page = id);
  }

  @override
  Widget build(BuildContext context) {
    final label = TegnalColors.label.resolveFrom(context);
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final current = widget.items.any((item) => item.id == _page) ? _page : widget.items.firstOrNull?.id;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    L10n.text("Today's picks"),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TegnalType.style(20, weight: FontWeight.w700, color: label),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              ExcludeSemantics(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final (index, item) in widget.items.indexed) ...[
                      if (index > 0) const SizedBox(width: 6),
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(shape: BoxShape.circle, color: current == item.id ? label : secondary.withValues(alpha: 0.35)),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, constraints) {
            // Each card is the width less both margins and a peek of the next card.
            final margin = 20.0 + math.max(0.0, widget.inset);
            final cardWidth = math.max(1.0, constraints.maxWidth - 2 * math.max(0.0, widget.inset) - 40);
            const spacing = 10.0;
            final stride = cardWidth + spacing;
            if (_stride != stride || _scroll == null) {
              final previous = _scroll;
              final page = widget.items.indexWhere((item) => item.id == current);
              _stride = stride;
              _scroll = ScrollController(initialScrollOffset: math.max(0, page).toDouble() * stride)..addListener(_scrolled);
              if (previous != null) WidgetsBinding.instance.addPostFrameCallback((_) => previous.dispose());
            }
            return SizedBox(
              height: cardWidth / 1.45,
              child: ListView.separated(
                controller: _scroll,
                scrollDirection: Axis.horizontal,
                physics: _PageSnapPhysics(stride: stride),
                padding: EdgeInsets.symmetric(horizontal: margin),
                itemCount: widget.items.length,
                separatorBuilder: (_, _) => const SizedBox(width: spacing),
                itemBuilder: (context, index) => SizedBox(width: cardWidth, child: _card(context, widget.items[index])),
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _card(BuildContext context, TasteRecommendation item) {
    final why = item.why;
    const white = Color(0xFFFFFFFF);
    return Stack(
      children: [
        // A hold can bookmark or carry the work.
        SmartHold(
          taste: widget.taste,
          item: item,
          onTap: () => widget.open(item),
          toggle: () => widget.toggle(item),
          child: Semantics(
            button: true,
            label: item.gallery?.title ?? why?.sentence ?? L10n.text('Open'),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  SmartArtwork(taste: widget.taste, item: item),
                  if (why != null)
                    Align(
                      alignment: Alignment.bottomLeft,
                      child: ExcludeSemantics(
                        child: Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(12),
                          decoration: const BoxDecoration(
                            gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0x00000000), Color(0xB8000000)]),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(TastePresentation.icon(why.icon), size: 15, color: white),
                                  const SizedBox(width: 5),
                                  Flexible(
                                    child: Text(
                                      why.label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TegnalType.style(15, weight: FontWeight.w700, color: white),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 3),
                              Text(
                                why.sentence,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TegnalType.style(13, color: white),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  if (widget.saved(item))
                    Align(
                      alignment: Alignment.topLeft,
                      child: Padding(
                        padding: const EdgeInsets.all(10),
                        child: Icon(CupertinoIcons.bookmark_fill, size: 16, color: SystemColors.yellow.resolveFrom(context)),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        Positioned(
          right: 0,
          top: 0,
          child: RecommendationMenu(item: item, feedback: widget.feedback),
        ),
      ],
    );
  }
}

/// `.scrollTargetBehavior(.viewAligned)`: a fling settles on the nearest card.
class _PageSnapPhysics extends ScrollPhysics {
  const _PageSnapPhysics({required this.stride, super.parent});
  final double stride;

  @override
  _PageSnapPhysics applyTo(ScrollPhysics? ancestor) => _PageSnapPhysics(stride: stride, parent: buildParent(ancestor));

  double _target(ScrollMetrics position, double velocity) {
    final limit = toleranceFor(position).velocity;
    var page = position.pixels / stride;
    if (velocity < -limit) {
      page -= 0.5;
    } else if (velocity > limit) {
      page += 0.5;
    }
    return (page.roundToDouble() * stride).clamp(position.minScrollExtent, position.maxScrollExtent);
  }

  @override
  Simulation? createBallisticSimulation(ScrollMetrics position, double velocity) {
    if ((velocity <= 0 && position.pixels <= position.minScrollExtent) || (velocity >= 0 && position.pixels >= position.maxScrollExtent)) {
      return super.createBallisticSimulation(position, velocity);
    }
    final target = _target(position, velocity);
    if ((target - position.pixels).abs() < toleranceFor(position).distance) return null;
    return ScrollSpringSimulation(spring, position.pixels, target, velocity, tolerance: toleranceFor(position));
  }

  @override
  bool get allowImplicitScrolling => false;
}

class _ShelfHeading extends StatelessWidget {
  const _ShelfHeading({required this.title, required this.subtitle});
  final String title;
  final String subtitle;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Semantics(
        header: true,
        child: Text(
          title,
          maxLines: 1,
          style: TegnalType.style(20, weight: FontWeight.w700, color: TegnalColors.label.resolveFrom(context)),
        ),
      ),
      Text(subtitle, maxLines: 2, style: TegnalType.style(13, color: TegnalColors.secondaryLabel.resolveFrom(context))),
    ],
  );
}

/// `SmartShelfView`: a named thread of today's feed in a horizontal row.
class SmartShelfView extends StatelessWidget {
  const SmartShelfView({
    super.key,
    required this.taste,
    required this.shelf,
    required this.open,
    required this.toggle,
    required this.saved,
    required this.feedback,
    this.edge = 20,
  });
  final TasteContext taste;
  final TasteShelf shelf;

  /// The feed grid's left margin, so the first card lines up with the cards below.
  final double edge;
  final ValueChanged<TasteRecommendation> open;
  final ValueChanged<TasteRecommendation> toggle;
  final bool Function(TasteRecommendation item) saved;
  final RecommendationFeedback feedback;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: _ShelfHeading(title: shelf.plan.title, subtitle: shelf.plan.why.sentence),
      ),
      const SizedBox(height: SmartSpacing.heading),
      SizedBox(
        height: 176,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.symmetric(horizontal: edge),
          itemCount: shelf.items.length,
          separatorBuilder: (_, _) => const SizedBox(width: 8),
          itemBuilder: (context, index) {
            final item = shelf.items[index];
            return SizedBox(
              width: 132,
              child: Stack(
                children: [
                  SmartHold(
                    taste: taste,
                    item: item,
                    onTap: () => open(item),
                    toggle: () => toggle(item),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          SmartArtwork(taste: taste, item: item),
                          if (item.post == null && saved(item)) Align(alignment: Alignment.topLeft, child: _bookmarkMark(context)),
                        ],
                      ),
                    ),
                  ),
                  Positioned(
                    right: 0,
                    top: 0,
                    child: RecommendationMenu(item: item, feedback: feedback, compact: true),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    ],
  );
}

/// `SmartLens`: one way to look at the feed: everything, current interest, an artist the
/// person keeps saving, a pair of tags they keep together, or artists they have never met.
class SmartLens {
  const SmartLens({required this.focus, required this.title, required this.icon});
  final TasteFocus? focus;
  final String title;
  final IconData icon;
  String get id => focus == null ? 'all' : '${focus!.seed.id}\n${focus!.why.label}';
}

/// `SmartLensBar`: the lenses across the top of Smart. Choosing one narrows the feed; All
/// returns to it.
class SmartLensBar extends StatelessWidget {
  const SmartLensBar({super.key, required this.lenses, required this.active, required this.select, this.edge = 20});
  final List<SmartLens> lenses;
  final TasteFocus? active;
  final ValueChanged<TasteFocus?> select;

  /// The feed grid's left margin, so the first chip lines up with the first card.
  final double edge;

  @override
  Widget build(BuildContext context) {
    final active = this.active;
    return Semantics(
      container: true,
      label: L10n.text('Taste lenses'),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: edge),
        child: Row(
          children: [
            // A focus that is not one of the lenses ("More like this") shows first, to clear.
            if (active != null && !lenses.any((lens) => lens.focus == active)) ...[
              _chip(context, title: active.why.label, icon: CupertinoIcons.xmark, selected: true, onTap: () => select(null)),
              const SizedBox(width: 8),
            ],
            for (final (index, lens) in lenses.indexed) ...[
              if (index > 0) const SizedBox(width: 8),
              _chip(context, title: lens.title, icon: lens.icon, selected: lens.focus == active, onTap: () => select(lens.focus == active ? null : lens.focus)),
            ],
          ],
        ),
      ),
    );
  }

  Widget _chip(BuildContext context, {required String title, required IconData icon, required bool selected, required VoidCallback onTap}) {
    final foreground = selected ? const Color(0xFFFFFFFF) : TegnalColors.label.resolveFrom(context);
    return Semantics(
      button: true,
      selected: selected,
      label: title,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 36),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: ShapeDecoration(
            color: selected ? TastePresentation.accent(context) : TegnalColors.secondaryLabel.resolveFrom(context).withValues(alpha: 0.14),
            shape: const StadiumBorder(),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 13, color: foreground),
              const SizedBox(width: 5),
              Text(
                title,
                maxLines: 1,
                style: TegnalType.style(15, weight: FontWeight.w600, color: foreground),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// `SmartAdjustMenu`: the discovery dial and the way to Settings, behind the toolbar's
/// adjust button.
class SmartAdjustMenu extends StatelessWidget {
  const SmartAdjustMenu({super.key, required this.taste, required this.refresh, required this.openSettings});
  final TasteContext taste;
  final VoidCallback refresh;
  final VoidCallback openSettings;

  @override
  Widget build(BuildContext context) => Builder(
    builder: (buttonContext) => ToolbarIconButton(
      label: L10n.text('Settings'),
      icon: CupertinoIcons.slider_horizontal_3,
      onPressed: () {
        final level = taste.controller.control.discoveryLevel ?? 1;
        void choose(int value) {
          taste.controller.change((control) => control.discoveryLevel = value);
          refresh();
        }

        showActionMenu(
          buttonContext,
          anchor: anchorOf(buttonContext),
          actions: [
            for (final (value, title) in [(0, L10n.text('Familiar')), (1, L10n.text('Balanced')), (2, L10n.text('Adventurous'))])
              ContextMenuAction(title: title, checked: value == level, onSelected: () => choose(value)),
            ContextMenuAction(title: L10n.text('Settings'), icon: CupertinoIcons.gear, startsSection: true, onSelected: openSettings),
          ],
        );
      },
    ),
  );
}

/// `SmartUndoBar`: Hidden, with Undo, for six seconds.
class SmartUndoBar extends StatefulWidget {
  const SmartUndoBar({super.key, required this.undo, required this.close});
  final VoidCallback undo;
  final VoidCallback close;

  @override
  State<SmartUndoBar> createState() => _SmartUndoBarState();
}

class _SmartUndoBarState extends State<SmartUndoBar> {
  late final Timer _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(const Duration(seconds: 6), widget.close);
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 74),
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: ShapeDecoration(
        color: TegnalColors.elevatedGlassFill.resolveFrom(context),
        shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(16)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(L10n.text('Hidden'), maxLines: 1, style: TegnalType.style(15, color: TegnalColors.label.resolveFrom(context))),
          ),
          GestureDetector(
            onTap: widget.undo,
            child: Text(
              L10n.text('Undo'),
              style: TegnalType.style(15, weight: FontWeight.w700, color: TastePresentation.accent(context)),
            ),
          ),
        ],
      ),
    ),
  );
}

/// `RecommendationWhyView`: every reason behind one recommendation, with control over each.
class RecommendationWhyView extends StatelessWidget {
  const RecommendationWhyView({
    super.key,
    required this.taste,
    required this.item,
    required this.mode,
    required this.feed,
    required this.moreLikeThis,
    this.scrollController,
  });
  final TasteContext taste;
  final TasteRecommendation item;
  final TasteMode mode;
  final TasteFeedState feed;
  final VoidCallback moreLikeThis;
  final ScrollController? scrollController;

  @override
  Widget build(BuildContext context) {
    final accent = TastePresentation.accent(context);
    final red = SystemColors.red.resolveFrom(context);
    final why = item.why;
    return ListenableBuilder(
      listenable: taste.controller,
      builder: (context, _) => ScrollEdgeSheet(
        background: FormColors.background.resolveFrom(context),
        bar: SheetNavigationBar(
          title: L10n.text('Why this recommendation?'),
          trailing: GlassTextButton(label: L10n.text('Done'), prominent: true, onPressed: () => Navigator.of(context).pop()),
        ),
        child: ListView(
          controller: scrollController,
          padding: EdgeInsets.only(top: 69 + 35, bottom: 32 + MediaQuery.paddingOf(context).bottom),
          children: [
            FormSection(
              children: [
                FormRow(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: SizedBox(
                            width: 84,
                            height: 112,
                            child: SmartArtwork(taste: taste, item: item),
                          ),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (why != null) ...[
                                Row(
                                  children: [
                                    Icon(TastePresentation.icon(why.icon), size: 17, color: accent),
                                    const SizedBox(width: 6),
                                    Flexible(
                                      child: Text(
                                        why.label,
                                        style: TegnalType.style(17, weight: FontWeight.w600, color: accent),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                              ],
                              Text(
                                why?.sentence ?? L10n.text('Matches your saved works.'),
                                style: TegnalType.style(15, color: TegnalColors.label.resolveFrom(context)),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 28),
            FormSection(
              children: [
                FormRow(
                  onTap: () {
                    Navigator.of(context).pop();
                    moreLikeThis();
                  },
                  child: Row(
                    children: [
                      Icon(CupertinoIcons.square_on_square, size: 20, color: accent),
                      const SizedBox(width: 12),
                      Text(L10n.text('More like this'), style: TegnalType.style(17, color: accent)),
                    ],
                  ),
                ),
                FormRow(
                  onTap: () {
                    feed.dismiss(item, mode);
                    Navigator.of(context).pop();
                  },
                  child: Row(
                    children: [
                      Icon(CupertinoIcons.hand_thumbsdown, size: 20, color: red),
                      const SizedBox(width: 12),
                      Text(L10n.text('Not interested'), style: TegnalType.style(17, color: red)),
                    ],
                  ),
                ),
              ],
            ),
            if (item.factors.isNotEmpty) ...[
              const SizedBox(height: 28),
              FormSection(
                header: Text(L10n.text('What counted')),
                children: [
                  for (final factor in item.factors)
                    FormRow(
                      child: _StrengthRow(taste: taste, name: factor.name, boostKey: factor.key, strength: factor.strength.clamp(0, 1).toDouble()),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// A tag's name over a strength bar, with the more and less controls.
class _StrengthRow extends StatelessWidget {
  const _StrengthRow({required this.taste, required this.name, required this.boostKey, required this.strength, this.rising = false});
  final TasteContext taste;
  final String name;
  final String boostKey;
  final double strength;
  final bool rising;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Text(
                      RecapText.tag(name),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TegnalType.style(15, weight: FontWeight.w500, color: TegnalColors.label.resolveFrom(context)),
                    ),
                  ),
                  if (rising) ...[
                    const SizedBox(width: 4),
                    Semantics(
                      label: L10n.text('Rising lately'),
                      child: Icon(CupertinoIcons.flame_fill, size: 11, color: SystemColors.orange.resolveFrom(context)),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 6),
              _StrengthBar(value: strength),
            ],
          ),
        ),
        const SizedBox(width: 12),
        SmartBoostControl(taste: taste, boostKey: boostKey, name: name),
      ],
    ),
  );
}

class _StrengthBar extends StatelessWidget {
  const _StrengthBar({required this.value});
  final double value;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => Container(
      height: 4,
      decoration: ShapeDecoration(color: TegnalColors.secondaryLabel.resolveFrom(context).withValues(alpha: 0.15), shape: const StadiumBorder()),
      alignment: Alignment.centerLeft,
      child: Container(
        width: (constraints.maxWidth * value).clamp(4, constraints.maxWidth),
        decoration: ShapeDecoration(color: TastePresentation.accent(context), shape: const StadiumBorder()),
      ),
    ),
  );
}

/// `SmartBoostControl`: show less or more of one tag or artist.
class SmartBoostControl extends StatelessWidget {
  const SmartBoostControl({super.key, required this.taste, required this.boostKey, required this.name});
  final TasteContext taste;
  final String boostKey;
  final String name;

  @override
  Widget build(BuildContext context) {
    final value = taste.controller.control.boost(boostKey);
    Widget button(int target, IconData icon, String label) {
      final selected = value == target;
      return Semantics(
        button: true,
        selected: selected,
        label: label,
        child: GestureDetector(
          onTap: () => taste.controller.change((control) => control.setBoost(selected ? 0 : target, boostKey)),
          child: Container(
            width: 36,
            height: 36,
            decoration: ShapeDecoration(
              color: selected ? TastePresentation.accent(context) : TegnalColors.secondaryLabel.resolveFrom(context).withValues(alpha: 0.12),
              shape: const CircleBorder(),
            ),
            child: Icon(icon, size: 14, color: selected ? const Color(0xFFFFFFFF) : TegnalColors.label.resolveFrom(context)),
          ),
        ),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        button(-1, CupertinoIcons.minus, L10n.text('Show less of %@', [RecapText.tag(name)])),
        const SizedBox(width: 2),
        button(1, CupertinoIcons.plus, L10n.text('Show more of %@', [RecapText.tag(name)])),
      ],
    );
  }
}

/// `TasteTunerView`: everything the feed believes, and the means to correct it.
class TasteTunerView extends StatefulWidget {
  const TasteTunerView({super.key, required this.taste, required this.mode, required this.feed, required this.source});
  final TasteContext taste;
  final TasteMode mode;
  final TasteFeedState feed;
  final String source;

  @override
  State<TasteTunerView> createState() => _TasteTunerViewState();
}

class _TasteTunerViewState extends State<TasteTunerView> {
  TasteLearning? _learning;

  TasteContext get _taste => widget.taste;

  @override
  void initState() {
    super.initState();
    _learning = widget.feed.learning;
    if (_learning == null) {
      try {
        _learning = _taste.controller.learning(widget.mode);
      } on Object {
        _learning = null;
      }
    }
    _taste.controller.addListener(_changed);
  }

  @override
  void dispose() {
    _taste.controller.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final control = _taste.controller.control;
    final strongest = [
      for (final tag in _learning?.ranked() ?? const <TasteLearnedTag>[])
        if (control.allows(tag.name, source: tag.source, mode: widget.mode)) tag,
    ].take(24).toList();
    final peak = strongest.isEmpty ? 1.0 : (strongest.first.weight <= 0.001 ? 0.001 : strongest.first.weight);
    final steered = (control.tasteBoosts?.keys.toList() ?? <String>[])..sort();
    final people = (_learning?.people ?? const <TasteLearnedPerson>[]).take(8).toList();
    final row = FormColors.listRow.resolveFrom(context);
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final accent = TastePresentation.accent(context);
    return TasteListPage(
      title: L10n.text('Tune your taste'),
      headerFirst: true,
      trailing: GlassTextButton(
        label: L10n.text('Apply'),
        prominent: true,
        elevated: false,
        onPressed: () {
          widget.feed.refresh(widget.mode);
          Navigator.of(context).pop();
        },
      ),
      children: [
        if (steered.isNotEmpty) ...[
          FormSection(
            rowColor: row,
            header: Text(L10n.text('Your adjustments')),
            children: [
              for (final key in steered)
                FormRow(
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          RecapText.tag(key.split('\n').last),
                          maxLines: 1,
                          style: TegnalType.style(15, weight: FontWeight.w500, color: TegnalColors.label.resolveFrom(context)),
                        ),
                      ),
                      SmartBoostControl(taste: _taste, boostKey: key, name: key.split('\n').last),
                    ],
                  ),
                ),
            ],
          ),
          const SizedBox(height: 28),
        ],
        if (people.isNotEmpty) ...[
          FormSection(
            rowColor: row,
            header: Text(L10n.text('Artists you return to')),
            children: [
              for (final person in people)
                FormRow(
                  minHeight: 66,
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              RecapText.capitalized(RecapText.tag(person.name)),
                              maxLines: 1,
                              style: TegnalType.style(15, weight: FontWeight.w500, color: TegnalColors.label.resolveFrom(context)),
                            ),
                            const SizedBox(height: 2),
                            Text(L10n.text('%@ saved works', ['${person.saves}']), style: TegnalType.style(12, color: secondary)),
                          ],
                        ),
                      ),
                      SmartBoostControl(taste: _taste, boostKey: person.key, name: person.name),
                    ],
                  ),
                ),
            ],
          ),
          const SizedBox(height: 28),
        ],
        FormSection(
          rowColor: row,
          header: Text(L10n.text('What your feed has learned')),
          children: [
            if (strongest.isEmpty)
              FormRow(
                child: Text(L10n.text('Save a few works and your taste will appear here.'), style: TegnalType.style(17, color: secondary)),
              ),
            for (final tag in strongest)
              FormRow(
                minHeight: 70,
                child: _StrengthRow(
                  taste: _taste,
                  name: tag.name,
                  boostKey: tag.id,
                  strength: (tag.weight / peak).clamp(0, 1).toDouble(),
                  rising: tag.recent >= 2,
                ),
              ),
          ],
        ),
        const SizedBox(height: 35),
        FormSection(
          rowColor: row,
          footer: Text(L10n.text('Recommendation searches send the selected tags to your connected websites. Your taste profile is not sent.')),
          children: [
            _LinkRow(
              title: L10n.text('Recommendation evidence'),
              icon: CupertinoIcons.list_bullet_below_rectangle,
              color: accent,
              onTap: () => Navigator.of(context).push(
                CupertinoPageRoute<void>(
                  builder: (_) => TasteTagListPage(
                    taste: _taste,
                    mode: widget.mode,
                    tags: widget.feed.snapshot?.tags ?? _taste.controller.snapshot(widget.mode, period: TastePeriod.recommendations, offset: 0).tags,
                  ),
                ),
              ),
            ),
            _LinkRow(
              title: L10n.text('Recommendation filters'),
              icon: CupertinoIcons.line_horizontal_3_decrease,
              color: accent,
              onTap: () => Navigator.of(context).push(
                CupertinoPageRoute<void>(
                  builder: (_) => RecommendationSettingsView(taste: _taste, mode: widget.mode, initialSource: widget.source),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _LinkRow extends StatelessWidget {
  const _LinkRow({required this.title, required this.icon, required this.color, required this.onTap});
  final String title;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => FormRow(
    onTap: onTap,
    separatorInset: 56,
    child: Row(
      children: [
        SizedBox(width: 24, child: Icon(icon, size: 22, color: color)),
        const SizedBox(width: 16),
        Expanded(child: Text(title)),
        Icon(CupertinoIcons.chevron_right, size: 15, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
      ],
    ),
  );
}
