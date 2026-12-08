import 'dart:async';

import '../../core/local_folders/local_folders.dart';
import '../local_folders/local_folder_views.dart' show LocalFolderConnect;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart' show Uint8List, listEquals;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart' show HapticFeedback;

import '../../core/content/manga_content_source.dart';
import '../../core/content/manga_urls.dart';
import '../../core/content/paged_catalog_source.dart';
import '../../core/content/site_fallback_content.dart';
import '../../core/content/reading_queue.dart';
import 'reading_queue_views.dart';

import '../../core/addons/addon_models.dart';
import '../../core/addons/addon_store.dart';
import '../../core/content/combined_catalog.dart';
import '../../core/content/gallery_content.dart';
import '../../core/storage/app_database.dart';
import '../../core/support/l10n.dart';
import '../../core/content/content_environment.dart';
import '../design/context_menu.dart';
import '../design/symbols.dart';
import '../design/tegnal_theme.dart';
import '../design/on_screen_spinner.dart';
import '../navigation/app_header.dart';
import '../navigation/app_state.dart';
import '../navigation/root_tab_view.dart';
import '../works/artwork_grid.dart';
import '../works/comics_tag_row.dart';
import '../works/library_site_menu.dart';
import '../works/search_controls.dart';
import 'author_runs.dart';
import 'gallery_feed_loader.dart';
import 'gallery_preview_models.dart' show GalleryDetailMetadata;
import 'page_image_store.dart';
import 'reader_models.dart';
import 'site_notice_banner.dart';
import '../booru/censor_settings_view.dart';
import '../../core/usage/usage_ledger.dart';
import '../../core/usage/usage_recorder.dart';
import '../navigation/app_commands.dart';
import '../design/pointer_hover.dart';

/// Explore: the connected site's latest works with language, category and sort
/// filters, and the shared search field above them (`GalleryFeedView`).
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

class _ExploreViewState extends State<ExploreView> with ComicsListLayout {
  @override
  ContentEnvironment get layoutContent => widget.content;
  @override
  AppDatabase get layoutDatabase => widget.database;

  late final GalleryFeedLoader _loader = GalleryFeedLoader(source: widget.source, images: widget.images);
  late final bool _browsesArtist = ArtistBrowsing.matches(widget.initialQuery);
  late final bool _browsesTag = !_browsesArtist && TagBrowsing.matches(widget.initialQuery);
  /// An artist's feed, or a search for one artist, lists their works as cards, not as one run;
  /// so does every feed with Group Works by Artist off.
  bool _groupsRuns(List<List<String>?> artists) => AuthorRuns.groups(
    enabled: widget.content.groupsArtists,
    oneArtist: _browsesArtist || _query.artist != null,
    query: _query.text,
    artists: artists,
  );

  /// Group Works by Artist and Group Unknown Artists Together as the feed was last built with.
  late (bool, bool) _groupsArtists = (widget.content.groupsArtists, widget.content.groupsUnknownArtists);

  // The main feed opens on the reader's language and Japanese, Popular (iOS does the same): the list most readers
  // share, so AI translations made for one reach the next. With Claude AI Translation off it opens as the reader last
  // left it. A website without the sort shows the latest.
  late final _opening = ExploreOpening.current();
  late GalleryQuery _query = GalleryQuery(
    language: _browsesArtist
        ? ArtistBrowsing.language
        : _browsesTag
        ? TagBrowsing.language
        : (widget.initialQuery.isEmpty ? _opening.language : 'all'),
    text: widget.initialQuery,
    sort: widget.initialQuery.isEmpty && !_browsesArtist ? _opening.sort : GallerySort.latest,
  );
  late String _openedCategory = '';
  late final _search = TextEditingController(text: widget.initialQuery);
  final _searchFocus = FocusNode();

  /// Ctrl+F puts the keyboard in the search field while this Explore shows.
  late final VoidCallback _stopWatchingSearch;
  final _scroll = ScrollController();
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
        // An order this website lacks in this language (chosen on another website, or before signing out) becomes its
        // nearest one, as the sort menu shows.
        .copyWith(allowsLanguageExceptions: content.allowsMangaLanguageExceptions, sort: _availableSort);
  }

  GallerySort get _availableSort => _query.sort.resolvedFor(_query.language);

  GalleryQuery get _effectiveQuery => _effective(_category);

  Set<int> get _hidden => widget.content.hiddenMangaGalleryIDs;

  @override
  void initState() {
    super.initState();
    _stopWatchingSearch = watchSearchCommand(this, _searchFocus);
    _scroll.addListener(_onScroll);
    _searchFocus.addListener(() {
      if (_searchFocus.hasFocus) _reloadSearches();
      setState(() {});
    });
    _search.addListener(_textChanged);
    _loader.artistsArrived = _relayOutForArtists;
    _loader.addListener(() {
      // A page starting, failing or ending changes only the footer, which follows the loader on
      // its own; the feed builds again when its works change (iOS: the footer's `ObservingView`).
      if (!identical(_loader.items, _builtItems)) setState(() {});
      _checkNotice();
      if (_loader.items.length != _trimmedAt) {
        _trimmedAt = _loader.items.length;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _trim();
        });
      }
    });
    widget.content.addListener(_contentChanged);
    _reloadBookmarks();
    // Saved marks follow the works table, as the native view observes it.
    _libraryChanges = widget.database.changes.listen((_) {
      if (mounted) setState(_reloadBookmarks);
    });
    if (widget.isActive) _reload();
  }

  StreamSubscription<int>? _libraryChanges;

  /// The works the feed was last built with.
  List<FeedItem>? _builtItems;

  /// The list's length when a trim was last considered, and the columns its lines were laid in.
  int _trimmedAt = 0;
  int _columns = 0;

  /// The lines as last laid out, and their columns.
  (int, List<AuthorRunLine>)? _laidOut;

  /// Works' artists arrived: the feed is built again only if its lines change, as when a run
  /// forms. Every work's details arriving used to build the whole feed again (iOS:
  /// `relayOutForArtists`).
  void _relayOutForArtists() {
    final laidOut = _laidOut;
    // Without runs, artists never change the lines.
    if (!mounted || !widget.content.groupsArtists) return;
    if (laidOut == null) return setState(() {});
    final hidden = _hidden;
    final entries = [
      if (!_picksNoSite)
        for (final item in _loader.items)
          if (!hidden.contains(item.id)) item,
    ];
    final named = [for (final item in entries) _loader.previews[item]?.display?.artistNames];
    final cards = _loader.keptAsCards;
    final artists = AuthorRuns.keepingCards(named, (position) => cards.contains(entries[position]));
    final columns = laidOut.$1;
    final lines = AuthorRuns.lines(entries.length, _groupsRuns(named) ? AuthorRuns.runs(artists, columns: columns, unknown: widget.content.groupsUnknownArtists) : const [], columns);
    if (!listEquals(lines, laidOut.$2)) setState(() {});
  }
  final _linesInPlace = LinesInPlace();

  /// The rows of cards laid out now, on screen or just beyond it.
  final _shownLines = <_LineAppearanceState>{};

  /// A list grown past what it keeps lets go of its first works, where every line after stays as
  /// it is. Lines are found by their keys, so the ones on screen stay where they are.
  void _trim() {
    if (!_loader.canTrim || _picksNoSite || _columns == 0) return;
    final appeared = _loader.appearedIndex;
    if (appeared == null) return;
    final hidden = _hidden;
    final entries = <int>[
      for (var index = 0; index < _loader.items.length; index++)
        if (!hidden.contains(_loader.items[index].id)) index,
    ];
    // Half of what the list keeps stays above the line that came into view last.
    final kept = entries.indexWhere((index) => index >= appeared);
    if (kept < 0 || kept - GalleryFeedLoader.keptAbove < _loader.pageSize) return;
    final named = [for (final index in entries) _loader.previews[_loader.items[index]]?.display?.artistNames];
    final cards = _loader.keptAsCards;
    final artists = AuthorRuns.keepingCards(named, (position) => cards.contains(_loader.items[entries[position]]));
    final groups = _groupsRuns(named);
    final unknown = widget.content.groupsUnknownArtists;
    final lines = AuthorRuns.lines(entries.length, groups ? AuthorRuns.runs(artists, columns: _columns, unknown: unknown) : const [], _columns);
    final cut = AuthorRuns.cut(lines, artists, columns: _columns, groups: groups, unknown: unknown, atLeast: kept - GalleryFeedLoader.keptAbove);
    if (cut == null || cut > kept) return;
    _linesInPlace.hold();
    _loader.trimLeading(entries[cut]);
  }

  /// What the list shows: the checked website, the picked ones together, or none.
  String get _feedSite =>
      _picksNoSite || widget.content.listsSeveralComicSites ? '*${widget.content.listedComicSites.join(',')}' : widget.content.mangaSiteAddress;

  /// Every connected website unpicked in the website menu.
  /// Every listed site is a connected folder.
  bool get _listsOnlyFolders => widget.content.listedComicSites.isNotEmpty && widget.content.listedComicSites.every(LocalFolders.isSite);

  bool get _picksNoSite => widget.content.listedComicSites.isEmpty && widget.content.comicSites.isNotEmpty;
  String? _loadedSite;

  Future<void> _reload() {
    _loadedSite = _feedSite;
    final content = widget.content;
    if (_picksNoSite) return Future.value();
    if (content.listsSeveralComicSites) return _loader.load(_effectiveQuery, reset: true, combinedSites: content.listedComicSites);
    return _loader.load(_effectiveQuery, reset: true, site: content.mangaSiteAddress);
  }

  /// The notice the connected website pins above its pages, pointing to another website.
  PagedNotice? _siteNotice;
  String? _noticeKey;

  /// Whether the list reads the app's own connected websites, not a stand-in.
  bool get _readsConnectedSites {
    final source = widget.source;
    return identical(source, MangaContentSource.shared) || (source is SiteFallbackContent && identical(source.primary, MangaContentSource.shared));
  }

  /// Only the main feed showing the connected website, once reading it has learned its kind.
  void _checkNotice() {
    final site = widget.content.mangaSiteAddress;
    final key = '$_feedSite|$site|${_loader.didLoad}';
    if (key == _noticeKey) return;
    _noticeKey = key;
    if (!_loader.didLoad ||
        _browsesArtist ||
        _browsesTag ||
        site.isEmpty ||
        LocalFolders.isSite(site) ||
        !widget.content.listedComicSites.contains(site) ||
        !_readsConnectedSites) {
      if (_siteNotice != null) setState(() => _siteNotice = null);
      return;
    }
    MangaContentSource.shared.siteNotice().then((notice) {
      if (mounted && _noticeKey == key) setState(() => _siteNotice = notice);
    });
  }

  /// Picking websites lists again; opening a work from another website in a
  /// combined list checks that website and leaves the list as it is.
  void _contentChanged() {
    if (!mounted) return;
    final groups = (widget.content.groupsArtists, widget.content.groupsUnknownArtists);
    if (_groupsArtists != groups) {
      // Group Works by Artist or Group Unknown Artists Together was switched: the lines are laid
      // out again with or without runs, the lines on screen that stay kept where they are (iOS:
      // `keepTopWork`).
      _groupsArtists = groups;
      _linesInPlace.hold();
      setState(() {});
    }
    _checkNotice();
    if (!widget.isActive || _loadedSite == null || _loadedSite == _feedSite) return;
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
    _stopWatchingSearch();
    _searchFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    // The rows laid out while the list moves keep their works as cards (`GalleryFeedLoader.keptAsCards`).
    for (final line in _shownLines) {
      _loader.keepAsCards(line.widget.works);
    }
    final position = _scroll.position;
    // The next page is asked for three screens before the end, so a fling does not run into the end of the list
    // and stop there until it arrives.
    if (position.extentAfter < math.max(1800, position.viewportDimension * 3) && !_picksNoSite && _loader.hasMore && !_loader.loading && _loader.error == null) {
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
      } else if (_isMainFeed) {
        ExploreOpening.language = query.language;
      }
    }
    if (query.sort != _query.sort && _isMainFeed) ExploreOpening.sort = query.sort;
    setState(() => _query = query);
    _reload();
  }

  void _submitSearch([String? value]) {
    _searchFocus.unfocus();
    // Names typed in a translation add-on's words are searched as their tags, and the field shows the tags searched.
    final typed = (value ?? _search.text).trim();
    final text = AddonRuntime.shared.effects.searchQuery(typed, AddonMode.comics);
    if (text.isNotEmpty) UsageRecorder.shared.add(UsageKind.searches, UsageArea.comics);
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

  /// Whether this list can go straight to a page: one website's list, as it pages it.
  PageJump get _pageJump => _picksNoSite || widget.content.listsSeveralComicSites ? const PageJump.unavailable() : _loader.pageJump;

  /// Goes straight to a page with the one request that page takes.
  void _jump(int page) {
    final target = _pageJump.page(page);
    if (target == null) return;
    _loadedSite = _feedSite;
    _loader.load(_effectiveQuery, reset: true, site: widget.content.mangaSiteAddress, startPage: target);
    if (_scroll.hasClients) _scroll.jumpTo(SearchScrollView.contentOffset(showsField: true).clamp(0.0, _scroll.position.maxScrollExtent));
  }

  Future<void> _choosePage() async {
    _searchFocus.unfocus();
    final page = await showPageJumpPrompt(context, jump: _pageJump, suggested: _loader.lastLoadedPage + 1);
    if (page != null && mounted) _jump(page);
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
    _builtItems = _loader.items;
    final entries = [
      if (!_picksNoSite)
        for (final item in _loader.items)
          if (!hidden.contains(item.id)) item,
    ];
    // A feed of one artist's works, or a search for one artist, lists them all as cards.
    final named = [for (final item in entries) _loader.previews[item]?.display?.artistNames];
    final cards = _loader.keptAsCards;
    final artists = AuthorRuns.keepingCards(named, (position) => cards.contains(entries[position]));
    final groups = _groupsRuns(named);
    final linesByColumns = <int, List<AuthorRunLine>>{};
    List<AuthorRunLine> lines(int columns) => linesByColumns.putIfAbsent(columns, () {
      final laid = AuthorRuns.lines(entries.length, groups ? AuthorRuns.runs(artists, columns: columns, unknown: widget.content.groupsUnknownArtists) : const [], columns);
      _laidOut = (columns, laid);
      return laid;
    });
    final lineIndicesByColumns = <int, Map<Key, int>>{};
    Map<Key, int> lineIndices(int columns) => lineIndicesByColumns.putIfAbsent(columns, () {
      final all = lines(columns);
      return {
        for (var index = 0; index < all.length; index++)
          all[index].run == null ? ValueKey(entries[all[index].first]) : ValueKey(('run', entries[all[index].first])): index,
      };
    });
    Map<FeedItem, int>? itemIndices;
    int itemIndex(FeedItem item) => (itemIndices ??= {for (var index = 0; index < _loader.items.length; index++) _loader.items[index]: index})[item] ?? 0;
    final title = _query.text.isEmpty ? L10n.text('Explore') : L10n.text('Search Results');
    return ColoredBox(
      color: TegnalColors.background.resolveFrom(context),
      child: Stack(
        children: [
          SearchScrollView(
            controller: _scroll,
            top: barBottom,
            text: _search,
            focusNode: _searchFocus,
            prompt: L10n.text('Search, number, or link'),
            onSubmitted: _submitSearch,
            onRefresh: _refresh,
            physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
            panel: _searchPanel(media),
            // Under the field, hiding and showing with it.
            controls: Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0), child: _filters()),
            slivers: [
              if (_siteNotice != null && !_picksNoSite)
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  sliver: SliverToBoxAdapter(
                    child: SiteNoticeBanner(notice: _siteNotice!, content: widget.content, state: widget.state),
                  ),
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
                  listsTags: listsTags,
                  savedTags: savedTagKeys,
                ),
                // Part of the grid, so it coming with a trim leaves the lines on screen where they are.
                leading: (_loader.firstPage > 1 || _loader.startsMidPage) && !_picksNoSite
                    ? ExplorePageHeader(page: _loader.firstPage, previous: () => _jump(_loader.previousPage), first: () => _jump(1))
                    : null,
                findLine: (key, style) => lineIndices(style.columns)[key],
                anchor: _linesInPlace,
                lineCount: (style) {
                  _columns = style.columns;
                  return lines(style.columns).length;
                },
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
                        openArtist: widget.search == null || run.unknown ? null : () => widget.search!(GalleryDetailMetadata.artistSearch(run.artist)),
                        card: (member, strip) => _card(entries[run.members[member]], strip),
                      ),
                    );
                  }
                  return _LineAppearance(
                    key: ValueKey(entries[line.first]),
                    onAppear: appeared,
                    lines: _shownLines,
                    works: [for (final position in line.positions) entries[position]],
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
                sliver: SliverToBoxAdapter(child: ListenableBuilder(listenable: _loader, builder: (context, _) => _footer(context))),
              ),
            ],
          ),
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: RootHeader(
              title: title,
              state: widget.state,
              onBack: widget.onBack,
              trailing: ToolbarGroup(
                children: [
                  ExploreJumpMenu(
                    jump: _pageJump,
                    firstPage: _loader.startsMidPage ? math.max(2, _loader.firstPage) : _loader.firstPage,
                    top: () {
                      _searchFocus.unfocus();
                      SearchScrollView.scrollToContent(_scroll);
                    },
                    choosePage: _choosePage,
                    first: () => _jump(1),
                  ),
                  ComicSiteMenu(content: widget.content, grouped: true),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// What shows under the search field while it has focus: history, or tags matching what is typed.
  Widget? _searchPanel(MediaQueryData media) {
    final available = media.size.height - media.padding.top - rootBarHeight - media.viewInsets.bottom;
    if (!_searchFocus.hasFocus) return null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_search.text.isEmpty)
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
        else if (_suggestions.isNotEmpty)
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
        else if (_suggesting)
          Semantics(
            label: L10n.text('Finding tags'),
            child: const SearchResultsPanel(height: 60, child: Center(child: CupertinoActivityIndicator())),
          ),
      ],
    );
  }

  Widget _filters() {
    final language = BrowseFilterMenu<String>(
      title: _query.language == GalleryQuery.recommended ? L10n.text('language.recommended') : L10n.text(_capitalized(_query.language)),
      icon: Symbols.globe,
      options: [(GalleryQuery.recommended, L10n.text('language.recommended')), ('korean', L10n.text('Korean')), ('japanese', L10n.text('Japanese')), ('english', L10n.text('English')), ('all', L10n.text('All'))],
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
      options: [for (final value in GallerySort.availableIn(_query.language)) (value, value.title)],
      selected: _availableSort,
      onSelected: (value) => _changeQuery(_query.copyWith(sort: value)),
    );
    final layout = GridColumnsButton.comics(content: widget.content);
    // A connected folder has no languages, categories or website orders: its works are newest first.
    if (_listsOnlyFolders) return Row(children: [const Spacer(), layout]);
    // `ViewThatFits`: one row when it fits, otherwise category moves below.
    return LayoutBuilder(
      builder: (context, constraints) => _FitsInRow(
        width: constraints.maxWidth,
        wide: Row(children: [language, const SizedBox(width: 8), category, const Spacer(), sort, const SizedBox(width: 8), layout]),
        narrow: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [language, const Spacer(), sort, const SizedBox(width: 8), layout]),
            const SizedBox(height: 8),
            category,
          ],
        ),
        measure: Row(
          mainAxisSize: MainAxisSize.min,
          children: [language, const SizedBox(width: 8), category, const SizedBox(width: 8), sort, const SizedBox(width: 48)],
        ),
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
            const OnScreenSpinner(),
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

  @override
  Widget build(BuildContext context) {
    final listed = content.listedComicSites;
    final addWork = this.addWork;
    // Image mode's server menu, listing the connected comics websites.
    return LibrarySiteMenu(
      sites: [for (final site in content.comicSites) LibrarySite(id: site, name: LocalFolders.displayName(site))],
      picking: LibrarySitesSeveral(isOn: content.listedComicSites.contains, toggle: content.toggleListedComicSite),
      label: '${L10n.text('Website')}: ${listed.isEmpty ? L10n.text('No websites selected') : listed.map(LocalFolders.displayName).join(', ')}',
      connectFolder: (context) => LocalFolderConnect.comics(context, content),
      extra: [if (addWork != null) ContextMenuAction(title: L10n.text('Add Work Number'), icon: CupertinoIcons.number, onSelected: addWork)],
      style: grouped ? LibrarySiteMenuStyle.grouped : LibrarySiteMenuStyle.alone,
    );
  }
}

/// `ContentUnavailableView`: a centered symbol, title, message and optional action.
class ContentUnavailable extends StatelessWidget {
  const ContentUnavailable({super.key, required this.icon, required this.title, this.message, this.action, this.messageAction});
  final IconData icon;
  final String title;
  final String? message;
  final (String, VoidCallback)? action;

  /// A bordered button right under the message, above [action], for what the message itself suggests.
  final (String, VoidCallback)? messageAction;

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
          if (messageAction case (final label, final onPressed)) ...[
            const SizedBox(height: 16),
            CupertinoButton.tinted(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
              borderRadius: const BorderRadius.all(Radius.circular(999)),
              onPressed: onPressed,
              child: Text(label, textAlign: TextAlign.center, style: TegnalType.style(15, weight: FontWeight.w600, color: TegnalColors.tint.resolveFrom(context))),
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
  const _LineAppearance({super.key, required this.onAppear, required this.child, this.lines, this.works = const []});
  final VoidCallback onAppear;
  final Widget child;

  /// Where a row of cards counts itself while it is laid out, with its [works].
  final Set<_LineAppearanceState>? lines;
  final List<FeedItem> works;

  @override
  State<_LineAppearance> createState() => _LineAppearanceState();
}

class _LineAppearanceState extends State<_LineAppearance> {
  @override
  void initState() {
    super.initState();
    widget.lines?.add(this);
    widget.onAppear();
  }

  @override
  void didUpdateWidget(_LineAppearance oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.lines, widget.lines)) {
      oldWidget.lines?.remove(this);
      widget.lines?.add(this);
    }
  }

  @override
  void dispose() {
    widget.lines?.remove(this);
    super.dispose();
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
    widget.preview?.appear();
  }

  @override
  void didUpdateWidget(_GalleryGridCard old) {
    super.didUpdateWidget(old);
    if (old.preview != widget.preview) {
      old.preview?.removeListener(_changed);
      old.preview?.disappear();
      widget.preview?.addListener(_changed);
      widget.preview?.appear();
    }
  }

  @override
  void dispose() {
    widget.preview?.removeListener(_changed);
    widget.preview?.disappear();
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
          tags: widget.preview?.gallery?.tags ?? const [],
          marked: queued,
          category: type.isEmpty ? '' : GalleryCategory.title(type),
          categoryColor: galleryCategoryColor(type),
          cover: image != null
              ? CensorVeiled(RawImage(image: image, fit: BoxFit.cover, filterQuality: ui.FilterQuality.medium))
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
    if (hold == null) return GestureDetector(behavior: HitTestBehavior.opaque, onTap: widget.open, child: HoverHighlight(radius: style.radius(12), child: card));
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
          child: HoverHighlight(radius: style.radius(12), child: card),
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
