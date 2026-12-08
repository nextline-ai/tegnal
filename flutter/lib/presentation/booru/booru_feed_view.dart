import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';

import '../works/comics_tag_row.dart' show GridColumnsButton;
import '../../core/addons/addon_models.dart';
import '../../core/addons/addon_store.dart';
import '../../core/booru/booru_browser.dart';
import '../../core/booru/booru_client.dart';
import '../../core/booru/booru_models.dart';
import '../../core/booru/booru_support.dart';
import '../../core/challenge/challenge_engine.dart';
import '../../core/chat/chat_capabilities.dart' show ChatTags;
import '../../core/chat/chat_store.dart';
import '../../core/content/gallery_content.dart' show PageJump;
import '../../core/support/l10n.dart';
import '../../core/support/swift_json.dart' show uuidString;
import '../../core/taste/taste_models.dart';
import '../content/explore_view.dart' show ContentUnavailable;
import '../content/work_save_feedback.dart';
import '../design/app_sheet.dart';
import '../design/grouped_form.dart' show GlassTextButton, SheetNavigationBar;
import '../design/symbols.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import '../design/on_screen_spinner.dart';
import '../library/library_routes.dart' show showTransientMessage;
import '../navigation/app_header.dart';
import '../navigation/app_state.dart';
import '../navigation/root_tab_view.dart';
import '../works/search_controls.dart';
import '../works/works_models.dart' show ScrollSearchVisibility;
import '../../core/local_folders/local_folder_images.dart';
import '../local_folders/local_folder_views.dart';
import 'booru_common.dart';
import 'booru_embedded_browser_view.dart';
import 'booru_post_view.dart';
import 'booru_settings_views.dart';
import 'booru_favorites_view.dart';
import '../../core/support/app_platform.dart';
import '../content/author_runs.dart';
import '../../core/usage/usage_ledger.dart';
import '../../core/usage/usage_recorder.dart';
import '../navigation/app_commands.dart';

/// `BooruFeedView`: the selected servers' posts merged into one grid, with tag search,
/// suggestions from every server, a sort menu and each server's failure on its own card.
class BooruFeedView extends StatefulWidget {
  const BooruFeedView({
    super.key,
    required this.booru,
    required this.servers,
    this.initialQuery = '',
    this.pool,
    this.isActive = true,
    this.onBack,
    this.showsServerMenu = false,
    this.source,
    this.challenge,
    this.header,
    this.bar,
    this.followsChat = false,
  });

  final BooruContext booru;
  final List<BooruServer> servers;
  final String initialQuery;
  final BooruPool? pool;
  final bool isActive;
  final VoidCallback? onBack;
  final bool showsServerMenu;

  /// Where posts come from, when not the image servers themselves (a challenge's saved folder).
  final BooruProviding? source;

  /// The challenge a reference feed belongs to: its searches are not history or taste
  /// evidence, and the chosen image becomes the challenge's reference.
  final ChallengeSessionController? challenge;

  /// Content above the search field that scrolls with the feed; the field pins under the
  /// bar once it reaches it.
  final Widget? header;

  /// Replaces the root header, for a feed shown inside another screen.
  final Widget? bar;

  /// Explore's own list: a character's task searches her tags here and opens the first picture (`ChatStore.handoff`).
  final bool followsChat;

  /// Pushes a feed for a tag or pool inside the current tab.
  static Future<void> push(BuildContext context, {required BooruContext booru, required BooruServer server, String query = '', BooruPool? pool}) =>
      Navigator.of(context).push(
        CupertinoPageRoute<void>(
          builder: (context) => BooruFeedView(booru: booru, servers: [server], initialQuery: query, pool: pool, onBack: () => Navigator.of(context).pop()),
        ),
      );

  @override
  State<BooruFeedView> createState() => _BooruFeedViewState();
}

class _BooruFeedViewState extends State<BooruFeedView> {
  late final BooruFeedLoader _loader = BooruFeedLoader();
  late final _search = TextEditingController(text: widget.initialQuery);
  final _searchFocus = FocusNode();

  /// Ctrl+F puts the keyboard in the search field while this Explore shows.
  late final VoidCallback _stopWatchingSearch;
  final _scroll = ScrollController();

  /// A challenge's feed pins its search field under the bar once scrolled past its introduction.
  final _visibility = ScrollSearchVisibility();
  final _keys = <String, GlobalKey>{};
  double _lastOffset = 0;
  bool _searchBarVisible = true;

  /// The page a jump went to, for the list it was made in; any other list starts on page 1.
  ({String key, int page})? _jumped;
  late String _query = widget.initialQuery;
  BooruSort _sort = BooruSort.latest;
  BooruSort _acceptedSort = BooruSort.latest;
  int _retry = 0;
  String? _loadedRequest;
  String _session = uuidString();
  List<BooruTag> _suggestions = [];
  bool _suggesting = false;
  String? _suggestionError;
  Timer? _suggestionTimer;
  int _suggestionGeneration = 0;
  final _expandedQueries = <String>{};

  /// The server the website opens on, chosen from a failure card.
  String? _browserServerID;
  late bool _browsing = _showsBrowser;

  /// `useEmbeddedBrowser && challenge == nil`: the website replaces the grid. A character's task needs the grid's pictures.
  bool get _showsBrowser =>
      _booru.useEmbeddedBrowser &&
      widget.challenge == null &&
      ChatStore.live.value?.run?.resident != true &&
      // A folder on this device has no website to show.
      !(_servers.isNotEmpty && _servers.every((server) => server.isLocalFolder));

  /// Read folders again with the list, so a connected folder's tiles follow a refresh.
  int _folderRevision = 0;

  /// How many folder tiles each connected folder shows above the list, by server.
  final _tileCounts = <String, int>{};

  bool get _showsFolderTiles => _query.isEmpty && widget.header == null && _loader.firstPage <= 1;

  /// The chatbots' store this list follows, once it is made.
  ChatStore? _chat;

  /// The handoff already searched, so the same tags are not searched twice.
  int _appliedHandoff = 0;

  /// A character's task waits for its search to show a picture, then opens the first one; the shorter searches left.
  ({String key, List<String> rest})? _handoffOpening;

  BooruContext get _booru => widget.booru;
  List<BooruServer> get _servers => widget.servers;
  BooruProviding get _source => widget.source ?? _booru.source;
  final _searchSlot = GlobalKey();
  bool _searchSlotPinned = false;

  DiscoveryContext get _discovery {
    final challenge = widget.challenge;
    if (challenge != null) return DiscoveryContext(origin: DiscoveryOrigin.external, session: 'challenge:${challenge.session.definition.id}');
    return DiscoveryContext(origin: _query.isEmpty ? DiscoveryOrigin.feed : DiscoveryOrigin.search, query: _query, session: _session);
  }

  String get _effectiveQuery => _query;

  String get _requestKey =>
      '$_effectiveQuery|${_sort.rawValue}|$_retry|${_servers.map((server) => server.id + server.canonicalAddress + server.engine.rawValue).join(',')}';

  List<BooruSort> get _sortOptions => BooruSort.options(_servers, local: widget.challenge?.session.sourceKind == 'folder');

  @override
  void initState() {
    super.initState();
    _stopWatchingSearch = watchSearchCommand(this, _searchFocus);
    _scroll.addListener(_onScroll);
    _searchFocus.addListener(() {
      if (_searchFocus.hasFocus) _searchBarVisible = true;
      _textChanged();
    });
    _search.addListener(_textChanged);
    _loader.addListener(_changed);
    _booru.store.addListener(_storeChanged);
    booruClientValidated.addListener(_validated);
    _booru.embeddedBrowserChanges.addListener(_browserChanged);
    _booru.groupsArtistsChanges.addListener(_changed);
    // Resetting the mode's settings turns the website off and announces it on the app state.
    _booru.state.addListener(_browserChanged);
    GridColumnsButton.changes.addListener(_changed);
    _updateBlacklists();
    if (widget.followsChat) {
      ChatStore.live.addListener(_chatAppeared);
      _chatAppeared();
    }
    if (widget.isActive) _loadIfNeeded();
  }

  void _chatAppeared() {
    final store = ChatStore.live.value;
    if (store == _chat) return;
    _chat?.removeListener(_applyHandoff);
    _chat = store?..addListener(_applyHandoff);
    _applyHandoff();
  }

  /// A character's task: search the tags she chose and open the first picture found. A search that finds nothing, or fails,
  /// tries one tag fewer from the end, as the chat's own references do (§4).
  void _applyHandoff() {
    final chat = _chat, handoff = _chat?.handoff;
    if (chat == null || handoff == null || handoff.token == _appliedHandoff || chat.run?.resident != true || !mounted) return;
    _appliedHandoff = handoff.token;
    _browserChanged();
    final tags = handoff.query.split(' ').where((tag) => tag.isNotEmpty).toList();
    final queries = [
      for (final attempt in ChatTags.attempts(tags))
        if (attempt.isNotEmpty) attempt.join(' '),
    ];
    _searchHandoff(queries.isEmpty ? [handoff.query] : queries);
  }

  void _searchHandoff(List<String> queries) {
    if (queries.isEmpty) {
      _handoffOpening = null;
      return;
    }
    _search.text = queries.first;
    _submit(queries.first);
    _handoffOpening = (key: _requestKey, rest: queries.sublist(1));
  }

  /// The waited-for search showed its pictures or ended.
  void _openHandoffResult() {
    final opening = _handoffOpening;
    if (opening == null || _loader.contentID != opening.key) return;
    final first = _loader.visiblePosts.firstOrNull;
    if (first != null) {
      _handoffOpening = null;
      // A viewer closed for this search is still leaving; the new one opens once it has gone.
      Future<void>.delayed(const Duration(milliseconds: 350), () {
        final chat = _chat;
        if (!mounted || chat == null || (chat.run?.resident != true && chat.playThread == null)) return;
        _open(first);
      });
    } else if (!_loader.loading) {
      // An error is tried with one tag fewer too: Danbooru refuses more tags than the account allows (two for most).
      _searchHandoff(opening.rest);
    }
  }

  @override
  void didUpdateWidget(BooruFeedView old) {
    super.didUpdateWidget(old);
    final serversChanged = old.servers.map((server) => server.id).join(',') != _servers.map((server) => server.id).join(',');
    if (serversChanged) {
      _updateBlacklists();
      if (!_sortOptions.contains(_sort)) _sort = _acceptedSort = BooruSort.latest;
    }
    if (widget.isActive && (serversChanged || !old.isActive)) _loadIfNeeded();
  }

  @override
  void dispose() {
    ChatStore.live.removeListener(_chatAppeared);
    _chat?.removeListener(_applyHandoff);
    _booru.store.removeListener(_storeChanged);
    booruClientValidated.removeListener(_validated);
    _booru.embeddedBrowserChanges.removeListener(_browserChanged);
    _booru.groupsArtistsChanges.removeListener(_changed);
    _booru.state.removeListener(_browserChanged);
    GridColumnsButton.changes.removeListener(_changed);
    _loader.removeListener(_changed);
    _loader.cancel();
    _loader.dispose();
    _suggestionTimer?.cancel();
    _search.dispose();
    _stopWatchingSearch();
    _searchFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    setState(() {});
    if (_handoffOpening != null) _openHandoffResult();
  }

  /// A server that passed its client check is asked again.
  void _validated() {
    final id = booruClientValidated.value?.$1;
    if (id == null || !_servers.any((server) => server.id == id)) return;
    setState(() => _retry++);
    _loadIfNeeded();
  }

  void _browserChanged() {
    if (!mounted) return;
    final browsing = _showsBrowser;
    if (browsing == _browsing) {
      // The website loads only while image mode shows, so a mode switch reaches it too.
      if (browsing) setState(() {});
      return;
    }
    setState(() => _browsing = browsing);
    if (!browsing && widget.isActive) _loadIfNeeded();
  }

  /// `openBrowser`: the website in place of the grid, or over a challenge's feed in a sheet.
  void _openBrowser([String? serverID]) {
    _browserServerID = serverID;
    if (widget.challenge == null) {
      _booru.useEmbeddedBrowser = true;
      return;
    }
    showAppSheet<void>(
      context,
      builder: (context, controller) => ColoredBox(
        color: TegnalColors.background.resolveFrom(context),
        child: Column(
          children: [
            SheetNavigationBar(
              title: '',
              trailing: GlassTextButton(
                label: L10n.text('Done'),
                prominent: true,
                tint: SystemColors.purple.resolveFrom(context),
                onPressed: () => Navigator.of(context).pop(),
              ),
            ),
            Expanded(child: _browser(MediaQuery.paddingOf(context).bottom)),
          ],
        ),
      ),
    );
  }

  Widget _browser(double bottomInset) => BooruEmbeddedBrowserView(
    booru: _booru,
    servers: _servers,
    query: _effectiveQuery,
    poolID: widget.pool?.id,
    sort: _sort,
    preferredServerID: _browserServerID,
    isActive: widget.isActive && _booru.state.mode == AppMode.booru,
    bottomInset: bottomInset,
  );

  void _storeChanged() {
    _updateBlacklists();
    _changed();
  }

  void _updateBlacklists() {
    _loader.setBlacklists({for (final server in _servers) server.id: _booru.store.filteringBlacklist(server.id)});
    _loader.setExcludedPostIDs(_booru.store.confirmedGoldRestrictedIDs);
  }

  Future<void> _loadIfNeeded() async {
    // A search typed (or handed over by a character) while the list is not on screen loads once it is.
    if (_showsBrowser || !widget.isActive) return;
    // A server that needed the browser last time starts its hidden page before the first
    // request, once image mode is on screen.
    if (!_booru.fixture) _servers.forEach(BooruWebTransport.warm);
    final key = _requestKey;
    if (_loadedRequest == key) return;
    if (_loader.didLoad && _loader.contentID == key) {
      _loadedRequest = key;
      return;
    }
    await _load(reset: true);
    if (mounted && !_loader.unsupportedSort && key == _requestKey) _loadedRequest = key;
  }

  Future<void> _load({required bool reset}) async {
    if (!widget.isActive) return;
    final requested = _sort;
    await _loader.load(
      servers: _servers,
      source: _source,
      query: _effectiveQuery,
      poolID: widget.pool?.id,
      sort: requested,
      reset: reset,
      startPage: _startPage,
      contentID: _requestKey,
      onGoldRestricted: _booru.store.recordGoldRestrictions,
    );
    if (!mounted || _sort != requested) return;
    if (_loader.unsupportedSort) {
      setState(() {
        _sort = _acceptedSort;
        _loadedRequest = _requestKey;
      });
      showTransientMessage(context, L10n.text('This server does not support that sort. Your previous sort has been restored.'));
    } else if (_loader.errors.isEmpty) {
      _acceptedSort = requested;
    }
  }

  void _onScroll() {
    if (widget.header != null) {
      final slot = _searchSlot.currentContext?.findRenderObject() as RenderBox?;
      final barBottom = rootContentTop(context, pushed: widget.onBack != null);
      final pinned = slot != null && slot.attached && slot.localToGlobal(Offset.zero).dy <= barBottom;
      if (pinned != _searchSlotPinned) setState(() => _searchSlotPinned = pinned);
      final offset = _scroll.offset;
      final visible = _visibility.update(oldY: _lastOffset, newY: offset, focused: _searchFocus.hasFocus);
      _lastOffset = offset;
      if (visible != null && visible != _searchBarVisible) setState(() => _searchBarVisible = visible);
    }
    // The Load More footer reaching the screen asks for the next page, as the native footer does.
    if (_scroll.position.extentAfter < 200 && _loader.hasMore && !_loader.loading && _loader.visiblePosts.isNotEmpty) _load(reset: false);
  }

  void _prefetch() {
    if (_loader.hasMore && !_loader.loading) scheduleMicrotask(() => _load(reset: false));
  }

  /// Suggests tags for the word being typed, 300 ms after typing stops.
  void _textChanged() {
    _suggestionTimer?.cancel();
    final generation = ++_suggestionGeneration;
    final focused = _searchFocus.hasFocus;
    // Names from a translation add-on are suggested at once, so a tag can be searched by the words it is shown in.
    final translated = [
      if (focused)
        for (final match in AddonSearchCompletion.parse(_search.text)?.suggestions(AddonMode.images) ?? const <({String tag, String words})>[])
          BooruTag(name: match.tag, count: 0, category: 0),
    ];
    final completion = focused ? BooruCompletion.parse(_search.text) : null;
    final lookup = completion != null && completion.token.runes.every((rune) => rune < 128);
    setState(() {
      _suggestions = translated;
      _suggestionError = null;
      _suggesting = lookup;
    });
    if (completion == null || !lookup) return;
    _suggestionTimer = Timer(const Duration(milliseconds: 300), () async {
      final result = await BooruTagSuggestionSearch.load(servers: _servers, source: _source, token: completion.token);
      if (!mounted || generation != _suggestionGeneration || !_searchFocus.hasFocus) return;
      setState(() {
        final seen = {for (final tag in translated) tag.name};
        _suggestions = [...translated, ...result.tags.where((tag) => seen.add(tag.name))];
        _suggestionError = result.error;
        _suggesting = false;
      });
    });
  }

  void _submit([String? value]) {
    _searchFocus.unfocus();
    // Names typed in a translation add-on's words are searched as their tags.
    final typed = (value ?? _search.text).trim();
    final text = AddonRuntime.shared.effects.searchQuery(typed, AddonMode.images);
    if (widget.challenge == null && text.isNotEmpty) UsageRecorder.shared.add(UsageKind.searches, UsageArea.image);
    if (text != typed) {
      final selection = TextSelection.collapsed(offset: text.length);
      _search.value = TextEditingValue(text: text, selection: selection);
    }
    _session = uuidString();
    if (_booru.remembersHistory && widget.challenge == null) {
      for (final server in _servers) {
        _booru.store.recordSearch(text, serverID: server.id);
      }
      _booru.store.recordTasteSearch(DiscoveryContext(origin: DiscoveryOrigin.search, query: text, session: _session), _servers);
    }
    setState(() {
      _suggestions = [];
      if (_query == text) {
        _retry++;
      } else {
        _query = text;
      }
    });
    _loadIfNeeded();
  }

  Future<void> _refresh() async {
    setState(() => _folderRevision++);
    final text = _search.text.trim();
    if (_query != text) {
      setState(() => _query = text);
      await _loadIfNeeded();
    } else {
      await _load(reset: true);
    }
  }

  /// The list a jump is kept for: what is searched, its order and the servers asked.
  String get _pageKey => '$_effectiveQuery|${_sort.rawValue}|${_servers.map((server) => server.id).join(',')}';
  int get _startPage => _jumped?.key == _pageKey ? _jumped?.page ?? 1 : 1;
  PageJump get _pageJump => widget.challenge == null
      ? booruPageJump(engines: [for (final server in _servers) server.engine], pool: widget.pool != null)
      : const PageJump.unavailable();

  /// Goes straight to a page: each server is asked for that one page.
  void _jump(int page) {
    final target = _pageJump.page(page);
    if (target == null) return;
    setState(() => _jumped = (key: _pageKey, page: target));
    _load(reset: true);
    if (_scroll.hasClients) _scroll.jumpTo(SearchScrollView.contentOffset(showsField: true).clamp(0.0, _scroll.position.maxScrollExtent));
  }

  Future<void> _choosePage() async {
    _searchFocus.unfocus();
    final page = await showPageJumpPrompt(context, jump: _pageJump, suggested: _loader.lastLoadedPage + 1);
    if (page != null && mounted) _jump(page);
  }

  /// Quick Jump, then the server menu on Explore's own list; a pushed list is bound to its
  /// servers, so the menu would not govern it. A pool or a challenge's feed has neither.
  Widget? _trailing() {
    if (widget.pool != null || widget.challenge != null) return null;
    return ToolbarGroup(
      children: [
        ExploreJumpMenu(
          jump: _pageJump,
          firstPage: _loader.firstPage,
          top: () {
            _searchFocus.unfocus();
            SearchScrollView.scrollToContent(_scroll);
          },
          choosePage: _choosePage,
          first: () => _jump(1),
        ),
        if (widget.showsServerMenu) BooruServerMenuButton(store: _booru.store, grouped: true),
      ],
    );
  }

  List<String> get _history {
    final seen = <String>{};
    return [
      for (final server in _servers)
        for (final query in _booru.store.history(server.id))
          if (seen.add(query)) query,
    ];
  }

  List<String> get _savedSearches => [for (final server in _servers) ..._booru.store.savedTags(server.id, kind: 'search')];

  final _gridColumns = GridColumnsMemo();

  /// The viewer steps through the images in the order the list shows them, a strip's images together.
  List<BooruPost> get _viewerPosts {
    final posts = _loader.visiblePosts;
    return _groupsArtists(posts, widget.pool) ? BooruPostGridSliver.displayOrder(posts, _gridColumns.value, unknown: _booru.groupsUnknownArtists) : posts;
  }

  Future<void> _open(BooruPost post) async {
    final posts = _viewerPosts;
    String? viewed;
    widget.challenge?.select(post);
    await BooruPostView.open(
      context,
      booru: _booru,
      post: post,
      posts: posts,
      discovery: _discovery,
      source: widget.source,
      challenge: widget.challenge,
      loadMore: () async {
        for (var attempt = 0; attempt < 3; attempt++) {
          final count = _loader.visiblePosts.length;
          await _load(reset: false);
          if (_loader.visiblePosts.length > count || !_loader.hasMore) break;
        }
        return BooruViewerBatch(posts: _viewerPosts, hasMore: _loader.hasMore, failure: _loader.error);
      },
      willClose: (post) => viewed = post.id,
    );
    final viewedID = viewed;
    if (viewedID != null && mounted) restoreViewerPosition(openedID: post.id, viewedID: viewedID, keys: _keys);
  }

  void _hold(BuildContext context, BooruPost post) {
    showWorkSaveFeedback(
      context,
      _booru.toggleFavorite(post, context: _discovery),
      bottom: tabBarClearance(context) + 8,
      pickFolder: (context) => pickBooruFolder(context, booru: _booru, post: post, discovery: _discovery),
    );
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final barBottom = rootContentTop(context, pushed: widget.onBack != null);
    final pool = widget.pool;
    final posts = _loader.visiblePosts;
    final title = pool?.name.replaceAll('_', ' ') ?? L10n.text('Explore');
    return ColoredBox(
      color: TegnalColors.background.resolveFrom(context),
      child: Stack(
        children: [
          if (_browsing)
            Positioned.fill(top: barBottom, child: _browser(tabBarClearance(context) - 16))
          else if (widget.header == null)
            // The shared search field above the list, as in every library; a pool lists without one.
            SearchScrollView(
              controller: _scroll,
              top: barBottom,
              text: _search,
              focusNode: _searchFocus,
              prompt: L10n.text('Search tags'),
              showsField: pool == null,
              onSubmitted: _submit,
              onRefresh: _refresh,
              physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
              panel: pool == null ? _searchPanel(media) : null,
              // Under the field, hiding and showing with it.
              controls: pool == null ? Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0), child: _filters()) : null,
              slivers: [
                if (pool != null) const SliverToBoxAdapter(child: SizedBox(height: 16)),
                if (_loader.firstPage > 1 && pool == null)
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                    sliver: SliverToBoxAdapter(
                      child: ExplorePageHeader(page: _loader.firstPage, previous: () => _jump(_loader.firstPage - 1), first: () => _jump(1)),
                    ),
                  ),
                // A connected folder's own folders, to step into, above its images.
                if (_showsFolderTiles)
                  for (final server in _servers.where((server) => server.isLocalFolder && (pool == null || _servers.length == 1)))
                    SliverToBoxAdapter(
                      child: LocalFolderTiles(
                        key: ValueKey('folder.tiles.${server.id}'),
                        booru: _booru,
                        server: server,
                        pool: pool,
                        revision: _retry + _folderRevision,
                        open: (context, pool) => BooruFeedView.push(context, booru: _booru, server: server, pool: pool),
                        onCount: (count) {
                          if (_tileCounts[server.id] != count) setState(() => _tileCounts[server.id] = count);
                        },
                      ),
                    ),
                ..._feedSlivers(context, posts, pool),
              ],
            )
          else
            // A challenge's feed: its introduction on top and the search field under it, pinned once scrolled past.
            CustomScrollView(
              controller: _scroll,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
              slivers: [
                CupertinoSliverRefreshControl(onRefresh: _refresh),
                if (widget.header case final header?) ...[
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(16, barBottom + 16, 16, 16),
                    sliver: SliverToBoxAdapter(child: header),
                  ),
                  // The search field scrolls with the header until it reaches the bar.
                  SliverToBoxAdapter(
                    child: SizedBox(key: _searchSlot, height: 56, child: _searchSlotPinned || pool != null ? null : _searchArea(media)),
                  ),
                ],
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  sliver: SliverToBoxAdapter(child: pool == null ? _filters() : const SizedBox.shrink()),
                ),
                ..._feedSlivers(context, posts, pool),
              ],
            ),
          if (!_browsing && pool == null && widget.header != null && _searchSlotPinned)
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
            child: widget.bar ?? RootHeader(title: title, state: _booru.state, onBack: widget.onBack, trailing: _trailing()),
          ),
        ],
      ),
    );
  }

  /// As the comics feed does, one artist's images close together become one strip, except in a
  /// pool, a challenge, or a search for one artist, whose images are all theirs, and with Group
  /// Works by Artist off.
  bool _groupsArtists(List<BooruPost> posts, BooruPool? pool) => AuthorRuns.groups(
    enabled: _booru.groupsArtists,
    oneArtist: pool != null || widget.challenge != null,
    query: _query,
    artists: [for (final post in posts.take(24)) post.artists],
  );

  /// The grid and its footer, under the filters.
  List<Widget> _feedSlivers(BuildContext context, List<BooruPost> posts, BooruPool? pool) => [
    SliverToBoxAdapter(child: SizedBox(height: pool == null ? 8 : 0)),
    SliverPadding(
      padding: EdgeInsets.zero,
      sliver: BooruPostGridSliver(
        booru: _booru,
        posts: posts,
        showsFavorite: true,
        topMarginScale: pool == null ? 0.5 : 1,
        prefetch: _prefetch,
        itemKey: (id) => _keys.putIfAbsent(id, GlobalKey.new),
        open: _open,
        hold: _hold,
        holdSaves: true,
        fileIntoFolder: (context, post) => showBooruFolderPicker(context, booru: _booru, post: post, discovery: _discovery),
        columnsMemo: _gridColumns,
        openArtist: _groupsArtists(posts, pool)
            ? (artist) {
                _search.text = artist;
                _submit(artist);
              }
            : null,
      ),
    ),
    SliverPadding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + tabBarClearance(context)),
      sliver: SliverToBoxAdapter(child: _footer(context)),
    ),
  ];

  Widget _searchArea(MediaQueryData media) {
    final panel = _searchPanel(media);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ScrollSearchBar(controller: _search, focusNode: _searchFocus, prompt: L10n.text('Search tags'), onSubmitted: _submit),
        ?panel,
      ],
    );
  }

  /// What shows under the search field while it has focus: history, or tags matching what is typed.
  Widget? _searchPanel(MediaQueryData media) {
    final available = media.size.height - media.padding.top - rootBarHeight - media.viewInsets.bottom;
    final focused = _searchFocus.hasFocus;
    final empty = _search.text.isEmpty;
    final history = focused && empty ? _history : const <String>[];
    final saved = focused && empty ? _savedSearches : const <String>[];
    if (focused && empty && (history.isNotEmpty || saved.isNotEmpty)) {
      return SearchResultsPanel(
        height: SearchHistoryPanel.height(available),
        child: SearchHistoryPanel(
          history: history,
          saved: saved,
          open: (query) {
            _search.text = query;
            _submit(query);
          },
          star: (query) => setState(() {
            final store = _booru.store;
            final allSaved = _servers.every((server) => store.savedTags(server.id, kind: 'search').contains(query));
            for (final server in _servers) {
              if (allSaved || !store.savedTags(server.id, kind: 'search').contains(query)) store.toggleTag(query, serverID: server.id, kind: 'search');
            }
          }),
          remove: (query) => setState(() {
            for (final server in _servers) {
              _booru.store.deleteSearch(query, serverID: server.id);
            }
          }),
          clear: () => setState(() {
            for (final server in _servers) {
              _booru.store.clearHistory(server.id);
            }
          }),
        ),
      );
    }
    if (focused && !empty && (_suggestions.isNotEmpty || _suggesting || _suggestionError != null)) {
      return SearchResultsPanel(
        height: (_suggestions.length * 47.0).clamp(60, 280),
        child: ListView(
          padding: EdgeInsets.zero,
          children: [
            for (final (index, tag) in _suggestions.indexed) ...[
              if (index > 0) Container(height: 0.5, color: TegnalColors.separator.resolveFrom(context)),
              _SuggestionRow(
                tag: tag,
                onTap: () {
                  final String text;
                  if (BooruCompletion.parse(_search.text) case final completion?) {
                    text = completion.inserting(tag.name);
                  } else if (AddonSearchCompletion.parse(_search.text) case final completion?) {
                    text = completion.inserting(tag.name);
                  } else {
                    return;
                  }
                  _search.value = TextEditingValue(
                    text: text,
                    selection: TextSelection.collapsed(offset: text.length),
                  );
                },
              ),
            ],
            if (_suggesting)
              Semantics(
                label: L10n.text('Finding tags'),
                child: const Padding(padding: EdgeInsets.all(16), child: CupertinoActivityIndicator()),
              ),
            if (_suggestionError != null)
              Padding(
                padding: const EdgeInsets.all(12),
                child: Text(_suggestionError!, style: TegnalType.style(12, color: TegnalColors.secondaryLabel.resolveFrom(context))),
              ),
          ],
        ),
      );
    }
    return null;
  }

  Widget _filters() => Row(
    children: [
      const Spacer(),
      BrowseFilterMenu<BooruSort>(
        title: _sort.title,
        icon: Symbols.arrowUpArrowDown,
        options: [for (final sort in _sortOptions) (sort, sort.title)],
        selected: _sort,
        onSelected: (sort) {
          setState(() => _sort = sort);
          _loadIfNeeded();
        },
      ),
      const SizedBox(width: 8),
      GridColumnsButton.images(preferences: _booru.preferences),
    ],
  );

  Widget _footer(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final pool = widget.pool;
    final hasAccessible = _loader.posts.any(_booru.store.isVisible);
    final onlyFolders = _servers.isNotEmpty && _servers.every((server) => server.isLocalFolder);
    // Folder tiles above the list leave out "No Posts" under them.
    final showsTiles = _showsFolderTiles && _servers.any((server) => (_tileCounts[server.id] ?? 0) > 0);
    final empty =
        _loader.didLoad && !_loader.loading && _loader.errors.isEmpty && _loader.visiblePosts.isEmpty && (!_loader.hasMore || hasAccessible) && !showsTiles;
    return Column(
      children: [
        if (_loader.loading)
          Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              children: [
                const OnScreenSpinner(),
                const SizedBox(height: 8),
                Text(L10n.text('Loading'), style: TegnalType.style(15, color: secondary)),
              ],
            ),
          ),
        for (final server in _servers)
          if (_loader.errors[server.id] case final error?) ...[
            const SizedBox(height: 8),
            _ServerFailureCard(
              booru: _booru,
              server: server,
              message: error,
              query: _sort.query(_effectiveQuery, server.engine),
              expanded: _expandedQueries.contains(server.id),
              toggleQuery: () => setState(() => _expandedQueries.contains(server.id) ? _expandedQueries.remove(server.id) : _expandedQueries.add(server.id)),
              retry: () => setState(() {
                _retry++;
                _loadIfNeeded();
              }),
              openBrowser: () => _openBrowser(server.id),
            ),
          ],
        if (empty && onlyFolders && _query.isEmpty && !hasAccessible)
          ContentUnavailable(
            icon: CupertinoIcons.folder,
            title: L10n.text('No Images'),
            message: L10n.text('This folder has no images yet. Add some in the Files app, then pull to refresh.'),
          )
        else if (empty)
          ContentUnavailable(
            icon: CupertinoIcons.photo_on_rectangle,
            title: L10n.text(!hasAccessible ? (pool == null ? 'No Posts' : 'No Available Posts') : 'Posts Hidden'),
            message: L10n.text(
              !hasAccessible
                  ? (pool == null
                        ? 'Try different tags or another server.'
                        : 'This website returned no posts for this pool. It may be empty or its posts may no longer be available.')
                  : 'These posts match your blacklist. You can load the next page.',
            ),
          ),
        if (pool != null && empty && !onlyFolders) _BrowserLinkButton(title: L10n.text('Open in Browser'), onPressed: _openBrowser),
        if (_loader.hasMore)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: _BorderedButton(title: L10n.text('Load More'), onPressed: _loader.loading ? null : () => _load(reset: false)),
          ),
      ],
    );
  }
}

/// A server that failed to load, with what it searched and how to recover.
class _ServerFailureCard extends StatelessWidget {
  const _ServerFailureCard({
    required this.booru,
    required this.server,
    required this.message,
    required this.query,
    required this.expanded,
    required this.toggleQuery,
    required this.retry,
    required this.openBrowser,
  });
  final BooruContext booru;
  final BooruServer server;
  final String message;
  final String query;
  final bool expanded;
  final VoidCallback toggleQuery;
  final VoidCallback retry;
  final VoidCallback openBrowser;

  @override
  Widget build(BuildContext context) {
    final label = TegnalColors.label.resolveFrom(context);
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final tint = TegnalColors.tint.resolveFrom(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: ShapeDecoration(
        color: const CupertinoDynamicColor.withBrightness(color: Color(0x2E787880), darkColor: Color(0x2E787880)).resolveFrom(context),
        shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(18)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              ServerRackSymbol(size: 20, color: tint),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  server.displayName,
                  style: TegnalType.style(17, weight: FontWeight.w600, color: label),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(message, style: TegnalType.style(15, color: secondary)),
          const SizedBox(height: 12),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: toggleQuery,
            child: Row(
              children: [
                Expanded(
                  child: Text(L10n.text('Search Tags'), style: TegnalType.style(17, color: label)),
                ),
                AnimatedRotation(
                  turns: expanded ? 0.25 : 0,
                  duration: const Duration(milliseconds: 200),
                  child: Icon(CupertinoIcons.chevron_right, size: 15, color: tint),
                ),
              ],
            ),
          ),
          if (expanded) ...[const SizedBox(height: 8), Text(query, style: TegnalType.style(12, color: label))],
          const SizedBox(height: 12),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            children: [
              if (AppPlatform.hasWebView)
                _BorderedButton(
                  title: L10n.text('Validate Client'),
                  icon: CupertinoIcons.checkmark_shield,
                  prominent: true,
                  onPressed: () => showAppSheet<void>(
                    context,
                    builder: (context, controller) => BooruValidationView(booru: booru, server: server, initialURL: server.browsingURL(query, poolID: null)),
                  ),
                ),
              _BorderedButton(title: L10n.text('Try Again'), onPressed: retry),
            ],
          ),
          const SizedBox(height: 12),
          _BrowserLinkButton(title: L10n.text('Use Embedded Browser'), onPressed: openBrowser),
        ],
      ),
    );
  }
}

/// A borderless tinted button with a globe, as a plain `Button` with a `Label` draws.
class _BrowserLinkButton extends StatelessWidget {
  const _BrowserLinkButton({required this.title, required this.onPressed});
  final String title;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final tint = TegnalColors.tint.resolveFrom(context);
    return Semantics(
      button: true,
      label: title,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onPressed,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Symbols.globe, size: 17, color: tint),
              const SizedBox(width: 6),
              Text(title, style: TegnalType.style(TegnalType.body, color: tint)),
            ],
          ),
        ),
      ),
    );
  }
}

/// `.bordered` / `.borderedProminent` capsules.
class _BorderedButton extends StatelessWidget {
  const _BorderedButton({required this.title, required this.onPressed, this.icon, this.prominent = false});
  final String title;
  final IconData? icon;
  final bool prominent;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final tint = TegnalColors.tint.resolveFrom(context);
    final foreground = prominent ? const Color(0xFFFFFFFF) : tint;
    return Semantics(
      button: true,
      enabled: onPressed != null,
      child: GestureDetector(
        onTap: onPressed,
        child: Opacity(
          opacity: onPressed == null ? 0.4 : 1,
          child: Container(
            height: 34,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: ShapeDecoration(color: prominent ? tint : tint.withValues(alpha: 0.15), shape: const StadiumBorder()),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[Icon(icon, size: 17, color: foreground), const SizedBox(width: 6)],
                Text(
                  title,
                  style: TegnalType.style(15, weight: FontWeight.w500, color: foreground),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One tag suggestion: its kind, name and how many posts use it.
class _SuggestionRow extends StatelessWidget {
  const _SuggestionRow({required this.tag, required this.onTap});
  final BooruTag tag;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final words = AddonRuntime.shared.translation(tag.name, AddonMode.images);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 46),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: [
            Icon(tag.isArtist ? CupertinoIcons.person : CupertinoIcons.number, size: 17, color: secondary),
            const SizedBox(width: 8),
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
                  tag.name.replaceAll('_', ' '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TegnalType.style(12, color: secondary),
                ),
              ),
              const Spacer(),
            ] else
              Expanded(
                child: Text(
                  tag.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TegnalType.style(15, color: TegnalColors.label.resolveFrom(context)),
                ),
              ),
            if (tag.count > 0) ...[
              const SizedBox(width: 4),
              Text(tag.count.toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ','), style: TegnalType.style(12, color: secondary)),
            ],
          ],
        ),
      ),
    );
  }
}

/// The selected servers' feed, or why there is none.
class BooruExploreRoot extends StatelessWidget {
  const BooruExploreRoot({super.key, required this.booru, required this.isActive});
  final BooruContext booru;
  final bool isActive;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: booru.store,
    builder: (context, _) {
      final servers = booru.store.selectedServers;
      if (servers.isEmpty) {
        final top = rootContentTop(context);
        return ColoredBox(
          color: TegnalColors.background.resolveFrom(context),
          child: Stack(
            children: [
              Positioned.fill(
                top: top,
                child: const Center(child: BooruNoSelectionView()),
              ),
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                child: RootHeader(
                  title: L10n.text('Explore'),
                  state: booru.state,
                  trailing: BooruServerMenuButton(store: booru.store),
                ),
              ),
            ],
          ),
        );
      }
      return BooruFeedView(booru: booru, servers: servers, isActive: isActive && booru.state.mode == AppMode.booru, showsServerMenu: true, followsChat: true);
    },
  );
}
