import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart' show Uint8List;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart' show HapticFeedback;

import '../../core/content/manga_urls.dart';
import '../../core/content/reading_queue.dart';
import 'reading_queue_views.dart';

import '../../core/addons/addon_models.dart';
import '../../core/addons/addon_store.dart';
import '../../core/content/combined_catalog.dart';
import '../../core/content/gallery_content.dart';
import '../../core/storage/app_database.dart';
import '../../core/support/l10n.dart';
import '../../core/content/content_environment.dart';
import '../design/symbols.dart';
import '../settings/website_setup.dart' show WebsiteConnect;
import '../design/tegnal_theme.dart';
import '../navigation/app_header.dart';
import '../navigation/app_state.dart';
import '../navigation/root_tab_view.dart';
import '../works/artwork_grid.dart';
import '../works/search_controls.dart';
import 'author_runs.dart';
import 'gallery_feed_loader.dart';
import 'gallery_preview_models.dart' show GalleryDetailMetadata;
import 'page_image_store.dart';
import 'reader_models.dart';
import '../design/pull_down_menu.dart';

/// Accumulates scroll travel so slow drags behave like fast swipes (`ScrollSearchVisibility`).
class ScrollSearchVisibility {
  double _travel = 0;

  bool? update(double oldY, double newY, {required bool focused}) {
    if (focused || newY <= 15) {
      _travel = 0;
      return true;
    }
    final delta = newY - oldY;
    if (delta.abs() <= 0.1) return null;
    if (_travel * delta < 0) {
      _travel = delta;
    } else {
      _travel += delta;
    }
    if (_travel >= 32) {
      _travel = 0;
      return false;
    }
    if (_travel <= -24) {
      _travel = 0;
      return true;
    }
    return null;
  }
}

/// Explore: the connected site's latest works with language, category and sort
/// filters, and a search field that hides while scrolling down (`GalleryFeedView`).
class ExploreView extends StatefulWidget {
  const ExploreView({
    super.key,
    required this.state,
    required this.source,
    required this.images,
    required this.database,
    required this.content,
    required this.openGallery,
    this.details,
    this.bookmark,
    this.isActive = true,
    this.initialQuery = '',
    this.onBack,
    this.search,
  });

  final AppState state;
  final ContentProviding source;
  final PageImageStore images;
  final AppDatabase database;
  final ContentEnvironment content;
  final void Function(int id) openGallery;

  /// Work information, for a thumbnail gesture set to show it; opening is the fallback.
  final void Function(int id)? details;

  /// Holding a card toggles its bookmark.
  final void Function(int id, NativeGallery? gallery, {String? site, PageImageStore? images})? bookmark;
  final bool isActive;

  /// A feed opened from a tag or search starts with that query and offers a way back.
  final String initialQuery;
  final VoidCallback? onBack;

  /// Opens a feed of a search, as an artist's run does for the artist.
  final void Function(String text)? search;

  @override
  State<ExploreView> createState() => _ExploreViewState();
}

class _ExploreViewState extends State<ExploreView> {
  late final GalleryFeedLoader _loader = GalleryFeedLoader(source: widget.source, images: widget.images);
  late final bool _browsesArtist = ArtistBrowsing.matches(widget.initialQuery);
  late final bool _browsesTag = !_browsesArtist && TagBrowsing.matches(widget.initialQuery);
  late GalleryQuery _query = GalleryQuery(
    language: _browsesArtist
        ? ArtistBrowsing.language
        : _browsesTag
        ? TagBrowsing.language
        : (widget.initialQuery.isEmpty ? L10n.contentLanguage : 'all'),
    text: widget.initialQuery,
  );
  late String _openedCategory = '';
  late final _search = TextEditingController(text: widget.initialQuery);
  final _searchFocus = FocusNode();
  final _scroll = ScrollController();
  final _visibility = ScrollSearchVisibility();
  double _lastOffset = 0;
  bool _searchBarVisible = true;
  List<String> _history = [];
  List<String> _saved = [];
  Set<int> _bookmarked = {};
  List<TagSuggestion> _suggestions = [];
  bool _suggesting = false;
  Timer? _suggestionTimer;
  int _suggestionGeneration = 0;

  /// Suggests a tag for the word being typed, 300 ms after typing stops.
  void _textChanged() {
    _suggestionTimer?.cancel();
    final generation = ++_suggestionGeneration;
    final focused = _searchFocus.hasFocus;
    // Names from a translation add-on are suggested at once, so a tag can be searched by the words it is shown in.
    final translated = [
      if (focused)
        for (final match in AddonSearchCompletion.parse(_search.text)?.suggestions(AddonMode.comics) ?? const <({String tag, String words})>[])
          _translatedSuggestion(match.tag, match.words),
    ];
    final context = focused ? TagCompletionContext.parse(_search.text) : null;
    setState(() {
      _suggestions = translated;
      _suggesting = false;
    });
    if (context == null || !context.token.runes.every((rune) => rune < 128)) return;
    _suggestionTimer = Timer(const Duration(milliseconds: 300), () async {
      if (!mounted || generation != _suggestionGeneration) return;
      if (translated.isEmpty) setState(() => _suggesting = true);
      try {
        final result = await widget.source.suggestions(context.token);
        if (!mounted || generation != _suggestionGeneration) return;
        final seen = {for (final item in translated) item.token};
        setState(() {
          _suggestions = [...translated, ...result.where((item) => seen.add(item.token))].take(8).toList();
          _suggesting = false;
        });
      } on Object {
        if (mounted && generation == _suggestionGeneration) setState(() => _suggesting = false);
      }
    });
  }

  static TagSuggestion _translatedSuggestion(String tag, String words) {
    final colon = tag.indexOf(':');
    return TagSuggestion(
      namespace: colon >= 0 ? tag.substring(0, colon) : 'tag',
      name: (colon >= 0 ? tag.substring(colon + 1) : tag).replaceAll('_', ' '),
      words: words,
    );
  }

  /// The main feed remembers its category; a feed opened from a tag or artist starts with all.
  bool get _isMainFeed => widget.onBack == null;
  String get _category => _isMainFeed ? widget.content.mangaBrowseCategory : _openedCategory;
  set _category(String value) => setState(() => _isMainFeed ? widget.content.mangaBrowseCategory = value : _openedCategory = value);

  GalleryQuery _effective(String category) {
    final content = widget.content;
    return _query
        .filteredTo(category)
        .applyingDefaults(tags: content.searchDefaultTags, excluded: content.searchExcludedTags)
        // A ranking chosen on another website, or before signing out, falls back to the latest works.
        .copyWith(allowsLanguageExceptions: content.allowsMangaLanguageExceptions, sort: _availableSort);
  }

  GallerySort get _availableSort => GallerySort.available.contains(_query.sort) ? _query.sort : GallerySort.latest;

  GalleryQuery get _effectiveQuery => _effective(_category);

  Set<int> get _hidden => widget.content.hiddenMangaGalleryIDs;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _searchFocus.addListener(() {
      if (_searchFocus.hasFocus) {
        _reloadSearches();
        setState(() => _searchBarVisible = true);
      } else {
        setState(() {});
      }
    });
    _search.addListener(_textChanged);
    _loader.addListener(() => setState(() {}));
    widget.content.addListener(_contentChanged);
    _reloadBookmarks();
    // Saved marks follow the works table, as the native view observes it.
    _libraryChanges = widget.database.changes.listen((_) {
      if (mounted) setState(_reloadBookmarks);
    });
    if (widget.isActive) _reload();
  }

  StreamSubscription<int>? _libraryChanges;

  /// What the list shows: the checked website, the picked ones together, or none.
  String get _feedSite =>
      _picksNoSite || widget.content.listsSeveralComicSites ? '*${widget.content.listedComicSites.join(',')}' : widget.content.mangaSiteAddress;

  /// Every connected website unpicked in the website menu.
  bool get _picksNoSite => widget.content.listedComicSites.isEmpty && widget.content.comicSites.isNotEmpty;
  String? _loadedSite;

  Future<void> _reload() {
    _loadedSite = _feedSite;
    final content = widget.content;
    if (_picksNoSite) return Future.value();
    if (content.listsSeveralComicSites) return _loader.load(_effectiveQuery, reset: true, combinedSites: content.listedComicSites);
    return _loader.load(_effectiveQuery, reset: true, site: content.mangaSiteAddress);
  }

  /// Picking websites lists again; opening a work from another website in a
  /// combined list checks that website and leaves the list as it is.
  void _contentChanged() {
    if (!mounted || !widget.isActive || _loadedSite == null || _loadedSite == _feedSite) return;
    _reload();
  }

  /// A work from another website in a combined list opens with that website checked.
  void _showing(FeedItem item) {
    if (widget.content.listsSeveralComicSites && item.site != widget.content.mangaSiteAddress) widget.content.switchComicsSite(item.site);
  }

  @override
  void didUpdateWidget(ExploreView old) {
    super.didUpdateWidget(old);
    if (widget.isActive && !old.isActive) {
      _loader.resume();
      _reloadBookmarks();
      if (!_loader.didLoad || _loader.currentQuery != _effectiveQuery || _loadedSite != _feedSite) _reload();
    } else if (!widget.isActive && old.isActive) {
      _loader.suspend();
    }
  }

  @override
  void dispose() {
    _libraryChanges?.cancel();
    widget.content.removeListener(_contentChanged);
    _loader.dispose();
    _suggestionTimer?.cancel();
    _search.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    final offset = _scroll.offset;
    final visible = _visibility.update(_lastOffset, offset, focused: _searchFocus.hasFocus);
    _lastOffset = offset;
    if (visible != null && visible != _searchBarVisible) setState(() => _searchBarVisible = visible);
    final position = _scroll.position;
    if (position.extentAfter < 600 && !_picksNoSite && _loader.hasMore && !_loader.loading && _loader.error == null) {
      _loader.load(_effectiveQuery, reset: false);
    }
  }

  void _reloadSearches() {
    _history = widget.database.searchHistory();
    _saved = widget.database.savedSearches();
  }

  void _reloadBookmarks() => _bookmarked = widget.database.savedGalleryIDs().toSet();

  void _changeQuery(GalleryQuery query) {
    // An artist's feed remembers the language picked for it, and a tag's feed does while it
    // still shows that tag.
    if (query.language != _query.language) {
      if (_browsesArtist) {
        ArtistBrowsing.language = query.language;
      } else if (_browsesTag && query.text == widget.initialQuery) {
        TagBrowsing.language = query.language;
      }
    }
    setState(() => _query = query);
    _reload();
  }

  void _submitSearch([String? value]) {
    _searchFocus.unfocus();
    // Names typed in a translation add-on's words are searched as their tags, and the field shows the tags searched.
    final typed = (value ?? _search.text).trim();
    final text = AddonRuntime.shared.effects.searchQuery(typed, AddonMode.comics);
    if (text != typed) {
      final selection = TextSelection.collapsed(offset: text.length);
      _search.value = TextEditingValue(text: text, selection: selection);
    }
    if (widget.content.browserPreferences.boolean('search.rememberHistory') ?? true) widget.database.recordSearch(text);
    _reloadSearches();
    final route = ContentRoute.initial(text);
    if (route case GalleryRoute(:final id) || ReaderRoute(:final id)) return widget.openGallery(id);
    final number = RegExp(r'^[0-9]+$').hasMatch(text) ? int.tryParse(text) : null;
    if (number != null && number > 0) return widget.openGallery(number);
    if (_query.text == text) {
      _reload();
    } else {
      _changeQuery(_query.copyWith(text: text));
    }
  }

  Future<void> _refresh() async {
    final text = _search.text.trim();
    if (_query.text != text) {
      _changeQuery(_query.copyWith(text: text));
    } else {
      await _reload();
    }
  }

  Widget _card(FeedItem item, ArtworkCellStyle style) {
    final id = item.id;
    final preview = _loader.previews[item];
    final images = _loader.imagesFor(item);
    return _GalleryGridCard(
      key: ValueKey(item),
      id: id,
      site: _loader.combinedSites == null ? null : item.site,
      marksSite: _loader.combinedSites != null && item.site != widget.content.mangaSiteAddress,
      preview: preview,
      style: style,
      bookmarked: _bookmarked.contains(id),
      open: () {
        _showing(item);
        widget.openGallery(id);
      },
      details: widget.details == null
          ? null
          : () {
              _showing(item);
              widget.details!(id);
            },
      hold: widget.bookmark == null ? null : () => widget.bookmark!(id, preview?.gallery, site: item.site, images: images),
      images: images,
    );
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final barBottom = rootContentTop(context, pushed: widget.onBack != null);
    final hidden = _hidden;
    final entries = [
      if (!_picksNoSite)
        for (final item in _loader.items)
          if (!hidden.contains(item.id)) item,
    ];
    // A feed of one artist's works lists them all as cards.
    final artists = [for (final item in entries) _loader.previews[item]?.display?.artistNames];
    final linesByColumns = <int, List<AuthorRunLine>>{};
    List<AuthorRunLine> lines(int columns) => linesByColumns.putIfAbsent(
      columns,
      () => AuthorRuns.lines(entries.length, _browsesArtist ? const [] : AuthorRuns.runs(artists, columns: columns), columns),
    );
    Map<FeedItem, int>? itemIndices;
    int itemIndex(FeedItem item) => (itemIndices ??= {for (var index = 0; index < _loader.items.length; index++) _loader.items[index]: index})[item] ?? 0;
    final title = _query.text.isEmpty ? L10n.text('Explore') : L10n.text('Search Results');
    return ColoredBox(
      color: TegnalColors.background.resolveFrom(context),
      child: Stack(
        children: [
          CustomScrollView(
            controller: _scroll,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
            slivers: [
              CupertinoSliverRefreshControl(onRefresh: _refresh),
              SliverPadding(
                padding: EdgeInsets.fromLTRB(16, barBottom + 8 + 56, 16, 0),
                sliver: SliverToBoxAdapter(child: _filters()),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 8)),
              ArtworkGridSliver.lines(
                topMarginScale: 0.5,
                preferences: ArtworkGridPreferences(
                  columns: widget.content.mangaColumns,
                  removesPadding: widget.content.mangaRemovesGridPadding,
                  showsTitles: widget.content.showsMangaTitles,
                  showsArtists: widget.content.showsMangaArtists,
                  showsCategories: widget.content.showsMangaCategories,
                ),
                lineCount: (style) => lines(style.columns).length,
                lineBuilder: (context, index, style) {
                  final line = lines(style.columns)[index];
                  final run = line.run;
                  // `onAppear` of a line: its works and the next six rows' details load ahead.
                  void appeared() {
                    final first = line.positions.map((position) => itemIndex(entries[position])).reduce(math.min);
                    _loader.prioritizeCovers(first, count: style.columns * 6, columns: style.columns);
                  }

                  if (run != null) {
                    final first = entries[run.members.first];
                    return _LineAppearance(
                      key: ValueKey(('run', first)),
                      onAppear: appeared,
                      child: AuthorRunCard(
                        artist: run.artist,
                        count: run.members.length,
                        style: style,
                        openArtist: widget.search == null ? null : () => widget.search!(GalleryDetailMetadata.artistSearch(run.artist)),
                        card: (member, strip) => _card(entries[run.members[member]], strip),
                      ),
                    );
                  }
                  return _LineAppearance(
                    key: ValueKey(entries[line.first]),
                    onAppear: appeared,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (var column = 0; column < style.columns; column++) ...[
                          if (column > 0) SizedBox(width: style.spacing),
                          Expanded(child: column < line.positions.length ? _card(entries[line.positions[column]], style) : const SizedBox.shrink()),
                        ],
                      ],
                    ),
                  );
                },
              ),
              SliverPadding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + tabBarClearance(context)),
                sliver: SliverToBoxAdapter(child: _footer(context)),
              ),
            ],
          ),
          Positioned(
            left: 0,
            right: 0,
            top: barBottom,
            child: AnimatedSlide(
              offset: Offset(0, _searchBarVisible ? 0 : -60 / 56),
              duration: Duration(milliseconds: _searchBarVisible ? 350 : 320),
              curve: _searchBarVisible ? Curves.easeOutBack : Curves.easeInOut,
              child: AnimatedOpacity(
                opacity: _searchBarVisible ? 1 : 0,
                duration: const Duration(milliseconds: 250),
                child: IgnorePointer(ignoring: !_searchBarVisible, child: _searchArea(media)),
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: RootHeader(
              title: title,
              state: widget.state,
              onBack: widget.onBack,
              trailing: ComicSiteMenu(content: widget.content),
            ),
          ),
        ],
      ),
    );
  }

  Widget _searchArea(MediaQueryData media) {
    final available = media.size.height - media.padding.top - rootBarHeight - media.viewInsets.bottom;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ScrollSearchBar(controller: _search, focusNode: _searchFocus, prompt: L10n.text('Search, number, or link'), onSubmitted: _submitSearch),
        if (_searchFocus.hasFocus && _search.text.isEmpty)
          SearchResultsPanel(
            height: SearchHistoryPanel.height(available),
            child: SearchHistoryPanel(
              history: _history,
              saved: _saved,
              open: (query) {
                _search.text = query;
                _submitSearch(query);
              },
              star: (query) => setState(() {
                widget.database.toggleSavedSearch(query);
                _reloadSearches();
              }),
              remove: (query) => setState(() {
                widget.database.deleteSearch(query);
                _reloadSearches();
              }),
              clear: () => setState(() {
                widget.database.clearSearchHistory();
                _reloadSearches();
              }),
            ),
          )
        else if (_searchFocus.hasFocus && _suggestions.isNotEmpty)
          SearchResultsPanel(
            height: (_suggestions.length * 47.0).clamp(0, 280),
            child: ListView.separated(
              padding: EdgeInsets.zero,
              itemCount: _suggestions.length,
              separatorBuilder: (context, _) => Container(height: 0.5, color: TegnalColors.separator.resolveFrom(context)),
              itemBuilder: (context, index) => _SuggestionRow(
                suggestion: _suggestions[index],
                onTap: () {
                  final suggestion = _suggestions[index];
                  final String inserted;
                  if (TagCompletionContext.parse(_search.text) case final completion?) {
                    inserted = completion.inserting(suggestion);
                  } else if (AddonSearchCompletion.parse(_search.text) case final completion?) {
                    inserted = completion.inserting(suggestion.token);
                  } else {
                    return;
                  }
                  _search.value = TextEditingValue(
                    text: inserted,
                    selection: TextSelection.collapsed(offset: inserted.length),
                  );
                  setState(() => _suggestions = []);
                },
              ),
            ),
          )
        else if (_searchFocus.hasFocus && _suggesting)
          Semantics(
            label: L10n.text('Finding tags'),
            child: const SearchResultsPanel(height: 60, child: Center(child: CupertinoActivityIndicator())),
          ),
      ],
    );
  }

  Widget _filters() {
    final language = BrowseFilterMenu<String>(
      title: L10n.text(_capitalized(_query.language)),
      icon: Symbols.globe,
      options: [('korean', L10n.text('Korean')), ('japanese', L10n.text('Japanese')), ('english', L10n.text('English')), ('all', L10n.text('All'))],
      selected: _query.language,
      onSelected: (value) => _changeQuery(_query.copyWith(language: value)),
    );
    final available = GalleryCategory.available;
    final selectedCategory = available.contains(_category) ? _category : '';
    final category = BrowseFilterMenu<String>(
      title: selectedCategory.isEmpty ? L10n.text('Category') : GalleryCategory.title(selectedCategory),
      icon: Symbols.squareStack,
      options: [('', L10n.text('All Categories')), for (final value in available) (value, GalleryCategory.title(value))],
      selected: selectedCategory,
      onSelected: (value) {
        _category = value;
        _reload();
      },
    );
    final sort = BrowseFilterMenu<GallerySort>(
      title: _availableSort.title,
      icon: Symbols.arrowUpArrowDown,
      options: [for (final value in GallerySort.available) (value, value.title)],
      selected: _availableSort,
      onSelected: (value) => _changeQuery(_query.copyWith(sort: value)),
    );
    // `ViewThatFits`: one row when it fits, otherwise category moves below.
    return LayoutBuilder(
      builder: (context, constraints) => _FitsInRow(
        width: constraints.maxWidth,
        wide: Row(children: [language, const SizedBox(width: 8), category, const Spacer(), sort]),
        narrow: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [language, const Spacer(), sort]),
            const SizedBox(height: 8),
            category,
          ],
        ),
        measure: Row(mainAxisSize: MainAxisSize.min, children: [language, const SizedBox(width: 8), category, const SizedBox(width: 8), sort]),
      ),
    );
  }

  Widget _footer(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    if (_picksNoSite) {
      return ContentUnavailable(
        icon: Symbols.globe,
        title: L10n.text('No websites selected'),
        message: L10n.text('Choose websites using the website button above. Your saved works are kept.'),
      );
    }
    if (_loader.loading) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Column(
          children: [
            const CupertinoActivityIndicator(),
            const SizedBox(height: 8),
            Text(L10n.text('Loading'), style: TegnalType.style(15, color: secondary)),
          ],
        ),
      );
    }
    if (_loader.error != null) {
      return ContentUnavailable(
        icon: Symbols.wifiExclamationmark,
        title: L10n.text('Unable to Load'),
        message: _loader.error,
        action: (L10n.text('Try Again'), () => _loader.retry(_effectiveQuery)),
      );
    }
    if (_loader.ids.isEmpty && _loader.didLoad) {
      if (_effectiveQuery != _effective('')) {
        return ContentUnavailable(
          icon: Symbols.squareStack,
          title: L10n.text('No Works in This Category'),
          action: (
            L10n.text('Show All Categories'),
            () {
              _category = '';
              _reload();
            },
          ),
        );
      }
      return ContentUnavailable(
        icon: Symbols.magnifyingglass,
        title: _query.text.isEmpty ? L10n.text('No Results') : L10n.text('No Results for “%@”', [_query.text]),
        message: L10n.text('Check the spelling or try a new search.'),
      );
    }
    if (_loader.hasMore) {
      return CupertinoButton(onPressed: () => _loader.load(_effectiveQuery, reset: false), child: Text(L10n.text('Load More')));
    }
    return const SizedBox.shrink();
  }

  static String _capitalized(String value) => value.isEmpty ? value : value[0].toUpperCase() + value.substring(1);
}

/// Picks the wide layout when its natural width fits.
class _FitsInRow extends StatelessWidget {
  const _FitsInRow({required this.width, required this.wide, required this.narrow, required this.measure});
  final double width;
  final Widget wide;
  final Widget narrow;
  final Widget measure;

  @override
  Widget build(BuildContext context) {
    final painter = _MeasuredWidth.of(measure, context);
    return painter <= width ? wide : narrow;
  }
}

abstract final class _MeasuredWidth {
  /// Filter capsules are text plus fixed chrome, so their width is measured from the text.
  static double of(Widget row, BuildContext context) {
    double total = 0;
    void visit(Widget widget) {
      if (widget is Row) {
        widget.children.forEach(visit);
      } else if (widget is SizedBox) {
        total += widget.width ?? 0;
      } else if (widget is BrowseFilterMenu) {
        final painter = TextPainter(
          text: TextSpan(
            text: widget.title,
            style: TegnalType.style(15, weight: FontWeight.w500),
          ),
          textDirection: TextDirection.ltr,
          textScaler: MediaQuery.textScalerOf(context),
        )..layout();
        total += painter.width + 12 * 2 + 19 + 6;
      }
    }

    visit(row);
    return total;
  }
}

/// `ComicSiteMenu`: picks the connected comics websites Explore lists together, as image
/// mode picks servers.
class ComicSiteMenu extends StatelessWidget {
  const ComicSiteMenu({super.key, required this.content, this.grouped = false, this.addWork});
  final ContentEnvironment content;

  /// Inside a capsule beside the tab's own action, rather than in one of its own.
  final bool grouped;

  /// Saved offers adding a work by its number here, so its bar keeps two icons as the other libraries' do.
  final VoidCallback? addWork;

  static const _addWork = '\u0000addWork';

  @override
  Widget build(BuildContext context) {
    final listed = content.listedComicSites;
    final button = Builder(
      builder: (context) => ToolbarIconButton(
        label: '${L10n.text('Website')}: ${listed.isEmpty ? L10n.text('No websites selected') : listed.join(', ')}',
        // The same mark in every library: which websites this screen shows.
        symbol: (color) => ServerRackSymbol(size: 22, color: color),
        onPressed: () async {
          final site = await showPullDownMenu<String>(
            context,
            anchor: anchorRectOf(context),
            items: [
              for (final site in content.comicSites) PullDownMenuItem(value: site, title: site, checked: listed.contains(site)),
              if (addWork != null) PullDownMenuItem(value: _addWork, title: L10n.text('Add Work Number')),
              PullDownMenuItem(value: WebsiteConnect.menuValue, title: L10n.text('Connect a Website')),
            ],
          );
          if (site == null || !context.mounted) return;
          if (site == _addWork) return addWork?.call();
          if (site == WebsiteConnect.menuValue) return WebsiteConnect.open?.call(context);
          content.toggleListedComicSite(site);
        },
      ),
    );
    return grouped ? button : ToolbarGroup(children: [button]);
  }
}

/// `ContentUnavailableView`: a centered symbol, title, message and optional action.
class ContentUnavailable extends StatelessWidget {
  const ContentUnavailable({super.key, required this.icon, required this.title, this.message, this.action});
  final IconData icon;
  final String title;
  final String? message;
  final (String, VoidCallback)? action;

  @override
  Widget build(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 16),
      child: Column(
        children: [
          Icon(icon, size: 44, color: secondary),
          const SizedBox(height: 12),
          Text(
            title,
            textAlign: TextAlign.center,
            style: TegnalType.style(22, weight: FontWeight.w700, color: TegnalColors.label.resolveFrom(context)),
          ),
          if (message != null) ...[
            const SizedBox(height: 8),
            Text(
              message!,
              textAlign: TextAlign.center,
              style: TegnalType.style(15, color: secondary),
            ),
          ],
          if (action != null) ...[
            const SizedBox(height: 16),
            CupertinoButton.filled(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
              borderRadius: const BorderRadius.all(Radius.circular(999)),
              onPressed: action!.$2,
              child: Text(
                action!.$1,
                style: TegnalType.style(15, weight: FontWeight.w600, color: const Color(0xFFFFFFFF)),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Runs [onAppear] once when a line of the feed is first laid out, as SwiftUI's `onAppear`
/// does for a lazy row, rather than on every rebuild.
class _LineAppearance extends StatefulWidget {
  const _LineAppearance({super.key, required this.onAppear, required this.child});
  final VoidCallback onAppear;
  final Widget child;

  @override
  State<_LineAppearance> createState() => _LineAppearanceState();
}

class _LineAppearanceState extends State<_LineAppearance> {
  @override
  void initState() {
    super.initState();
    widget.onAppear();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _GalleryGridCard extends StatefulWidget {
  const _GalleryGridCard({
    super.key,
    required this.id,
    this.site,
    this.marksSite = false,
    required this.preview,
    required this.style,
    required this.bookmarked,
    required this.open,
    this.details,
    this.hold,
    this.images,
  });
  final int id;

  /// The website the work is listed from, when a list shows several.
  final String? site;

  /// Whether the card names its website: in a list of several, for works from a website other
  /// than the checked one.
  final bool marksSite;
  final GalleryFeedPreview? preview;
  final ArtworkCellStyle style;
  final bool bookmarked;
  final VoidCallback open;
  final VoidCallback? details;

  /// Bookmarks the work.
  final VoidCallback? hold;

  /// Where a carried work's cover comes from.
  final PageImageStore? images;

  @override
  State<_GalleryGridCard> createState() => _GalleryGridCardState();
}

class _GalleryGridCardState extends State<_GalleryGridCard> {
  @override
  void initState() {
    super.initState();
    widget.preview?.addListener(_changed);
    widget.preview?.load();
  }

  @override
  void didUpdateWidget(_GalleryGridCard old) {
    super.didUpdateWidget(old);
    if (old.preview != widget.preview) {
      old.preview?.removeListener(_changed);
      widget.preview?.addListener(_changed);
      widget.preview?.load();
    }
  }

  @override
  void dispose() {
    widget.preview?.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final style = widget.style;
    final display = widget.preview?.display;
    final image = widget.preview?.displayImage;
    final type = display?.type ?? '';
    final queue = ReadingQueueScope.of(context);
    final queued = queue?.contains(widget.id) ?? false;
    final hold = widget.hold;
    final card = Stack(
      children: [
        GalleryCardLayout(
          style: style,
          title: display?.title ?? L10n.text('Work %@', ['${widget.id}']),
          artists: display?.artists ?? '',
          language: display?.language ?? '',
          pages: display?.pages,
          category: type.isEmpty ? '' : GalleryCategory.title(type),
          categoryColor: galleryCategoryColor(type),
          cover: image != null
              ? RawImage(image: image, fit: BoxFit.cover, filterQuality: ui.FilterQuality.medium)
              : ColoredBox(
                  color: TegnalColors.coverPlaceholder.resolveFrom(context),
                  child: Center(child: Icon(Symbols.book, color: TegnalColors.secondaryLabel.resolveFrom(context))),
                ),
        ),
        if (widget.bookmarked || (widget.marksSite && widget.site != null))
          Positioned(
            left: style.inset(7),
            top: style.inset(7),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.bookmarked)
                  Container(
                    padding: EdgeInsets.all(style.inset(8)),
                    decoration: const ShapeDecoration(color: Color(0xB8000000), shape: CircleBorder()),
                    child: Icon(Symbols.bookmarkFill, size: style.fontSize(14), color: CupertinoColors.systemYellow),
                  ),
                if (widget.bookmarked && widget.marksSite && widget.site != null) SizedBox(width: style.inset(4)),
                if (widget.marksSite && widget.site != null)
                  Container(
                    padding: EdgeInsets.symmetric(horizontal: style.inset(8), vertical: style.inset(5)),
                    decoration: const ShapeDecoration(color: Color(0xB8000000), shape: StadiumBorder()),
                    child: Text(
                      shortSiteName(widget.site!),
                      maxLines: 1,
                      style: TegnalType.style(style.fontSize(11), weight: FontWeight.w600, color: const Color(0xFFFFFFFF)),
                      textScaler: TextScaler.noScaling,
                    ),
                  ),
              ],
            ),
          ),
        Positioned(
          right: style.inset(7),
          top: style.inset(7),
          child: AnimatedScale(
            scale: queued ? 1 : 0,
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOutBack,
            child: Container(
              padding: EdgeInsets.all(style.inset(8)),
              decoration: const ShapeDecoration(color: Color(0xB8000000), shape: CircleBorder()),
              child: Icon(CupertinoIcons.text_badge_plus, size: style.fontSize(12), color: const Color(0xFFFFFFFF)),
            ),
          ),
        ),
      ],
    );
    if (hold == null) return GestureDetector(behavior: HitTestBehavior.opaque, onTap: widget.open, child: card);
    // Each gesture does what Settings chose; moved after the hold, a work is still carried down
    // to Up Next.
    return ValueListenableBuilder<int>(
      valueListenable: ThumbnailGesture.changes,
      builder: (context, _, _) => Semantics(
        customSemanticsActions: {CustomSemanticsAction(label: ThumbnailGesture.hold.action().title): () => _perform(ThumbnailGesture.hold)},
        child: WorkHold(
          onTap: () => _perform(ThumbnailGesture.tap),
          onDoubleTap: ThumbnailGesture.doubleTap.action() == ThumbnailAction.none ? null : () => _perform(ThumbnailGesture.doubleTap),
          bookmark: () => _perform(ThumbnailGesture.hold),
          queue: queue,
          item: _item,
          image: () => widget.preview?.displayImage,
          cover: () => _cover(),
          child: card,
        ),
      ),
    );
  }

  ReadingQueueItem _item() {
    final display = widget.preview?.display;
    return ReadingQueueItem.fromGallery(
      id: widget.id,
      gallery: widget.preview?.gallery,
      title: display?.title,
      artists: display?.artists,
      language: display?.language,
      type: display?.type,
      site: widget.site ?? ComicSites.active,
      pages: display?.pages,
    );
  }

  void _perform(ThumbnailGesture gesture) {
    switch (gesture.action()) {
      case ThumbnailAction.open:
        widget.open();
      case ThumbnailAction.details:
        (widget.details ?? widget.open)();
      case ThumbnailAction.bookmark:
        widget.hold?.call();
      case ThumbnailAction.upNext:
        final queue = ReadingQueueScope.read(context);
        if (queue == null) return;
        if (queue.contains(widget.id)) {
          queue.remove(widget.id);
          HapticFeedback.selectionClick();
        } else if (queue.add(_item(), cover: _cover())) {
          HapticFeedback.mediumImpact();
        }
      case ThumbnailAction.favorite || ThumbnailAction.folder || ThumbnailAction.none:
        break;
    }
  }

  Future<Uint8List?> _cover() async {
    final page = widget.preview?.gallery?.pages.firstOrNull;
    final images = widget.images;
    if (page == null || images == null) return null;
    try {
      return await images.data(page, galleryID: widget.id, thumbnail: true);
    } on Object {
      return null;
    }
  }
}

/// One tag completion: namespace, name and how many works use it.
class _SuggestionRow extends StatelessWidget {
  const _SuggestionRow({required this.suggestion, required this.onTap});
  final TagSuggestion suggestion;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final count = suggestion.count;
    final words = suggestion.words ?? AddonRuntime.shared.translation(suggestion.token, AddonMode.comics);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 46),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: [
            Text(suggestion.namespace, style: TegnalType.style(12, color: secondary)),
            const SizedBox(width: 8),
            // A translation add-on's words come first, with the tag itself beside them.
            if (words != null) ...[
              Flexible(
                child: Text(
                  words,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TegnalType.style(15, color: TegnalColors.label.resolveFrom(context)),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  suggestion.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TegnalType.style(12, color: secondary),
                ),
              ),
              const Spacer(),
            ] else
              Expanded(
                child: Text(
                  suggestion.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TegnalType.style(15, color: TegnalColors.label.resolveFrom(context)),
                ),
              ),
            if (count != null) ...[const SizedBox(width: 4), Text(_grouped(count), style: TegnalType.style(12, color: secondary))],
          ],
        ),
      ),
    );
  }

  /// `Int.formatted()`: digits grouped by thousands.
  static String _grouped(int value) => value.toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');
}

/// A website's address without its leading `www.` and its last label, short enough for a card.
String shortSiteName(String site) {
  final labels = site.toLowerCase().split('.');
  if (labels.firstOrNull == 'www') labels.removeAt(0);
  if (labels.length > 1) labels.removeLast();
  return labels.join('.');
}
