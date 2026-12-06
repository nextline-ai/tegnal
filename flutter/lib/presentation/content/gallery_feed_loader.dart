import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../../core/content/combined_catalog.dart';
import '../../core/content/content_errors.dart';
import '../../core/content/cover_queue.dart';
import '../../core/content/gallery_content.dart';
import 'page_image_store.dart';

/// The text a feed card shows, kept even when its cover is released.
@immutable
class GalleryDisplay {
  GalleryDisplay(NativeGallery gallery)
    : title = gallery.title,
      artistNames = List.unmodifiable(gallery.artists),
      artists = gallery.artists.join(', '),
      language = gallery.language,
      type = gallery.type,
      pages = gallery.displayedPageCount;

  final String title;

  /// Each artist on their own, for telling works by one artist apart.
  final List<String> artistNames;
  final String artists;
  final String language;
  final String type;
  final int? pages;

  @override
  bool operator ==(Object other) =>
      other is GalleryDisplay && other.title == title && other.artists == artists && other.language == language && other.type == type && other.pages == pages;
  @override
  int get hashCode => Object.hash(title, artists, language, type, pages);
}

/// One card's metadata and cover, loaded once and shared by the cell and prefetch.
class GalleryFeedPreview extends ChangeNotifier {
  GalleryFeedPreview({required this.id, required this.source, required this.images}) {
    final cached = source.cachedPreview(id);
    if (cached != null) _setGallery(cached);
    image = _coverHash == null ? null : images.cachedImage(_coverHash!, thumbnail: true);
  }

  final int id;
  final ContentProviding source;
  final PageImageStore images;
  NativeGallery? gallery;
  GalleryDisplay? display;
  ui.Image? image;
  String? _coverHash;
  Future<void>? _request;
  bool _cancelled = false;

  /// The feed this card belongs to, which decides the order cards on screen load in.
  GalleryFeedLoader? _feed;
  FeedItem? _item;

  /// A card showing this work came on screen: its details and cover load, the latest card to appear first.
  void appear() {
    final feed = _feed, item = _item;
    if (feed == null || item == null) {
      load();
    } else {
      feed._appeared(item);
    }
  }

  /// The card left the screen: a load that has not started waits for the work to be shown again.
  void disappear() {
    final feed = _feed, item = _item;
    if (feed != null && item != null) feed._disappeared(item);
  }

  ui.Image? get displayImage {
    if (_cancelled) return null;
    return image ?? (_coverHash == null ? null : images.cachedImage(_coverHash!, thumbnail: true));
  }

  /// Reappearing rows can show an already decoded cover before a load runs.
  void restoreCachedContent() {
    if (_cancelled) return;
    var changed = false;
    if (gallery == null) {
      final cached = source.cachedPreview(id);
      if (cached != null) {
        _setGallery(cached);
        changed = true;
      }
    }
    if (image == null && _coverHash != null) {
      image = images.cachedImage(_coverHash!, thumbnail: true);
      changed |= image != null;
    }
    if (changed) notifyListeners();
  }

  void _setGallery(NativeGallery value) {
    gallery = value;
    display = GalleryDisplay(value);
    _coverHash = value.pages.firstOrNull?.hash;
  }

  Future<void> load() {
    if (_cancelled) return Future.value();
    restoreCachedContent();
    if (image != null && gallery != null) return Future.value();
    return _request ??= _fetch().whenComplete(() => _request = null);
  }

  Future<void> _fetch() async {
    try {
      final value = gallery ?? await source.preview(id);
      if (_cancelled) return;
      _setGallery(value);
      notifyListeners();
      final page = value.pages.firstOrNull;
      if (page != null) {
        final cover = await images.load(page, galleryID: id, thumbnail: true);
        if (_cancelled) return;
        image = cover;
        notifyListeners();
      }
    } on Object {
      // Keep metadata usable when a cover fails; the detail screen offers a retry.
    }
  }

  /// Releases the cover but keeps the text, so a row above the viewport never collapses.
  void discardDisplayContent() {
    image = null;
    gallery = null;
  }

  void cancel() => _cancelled = true;
}

/// Pagination completes as soon as IDs arrive; covers load around what is visible.
class GalleryFeedLoader extends ChangeNotifier {
  GalleryFeedLoader({required this.source, required this.images, this.pageSize = 24, CombinedCatalog? combined})
    : _combined = combined ?? CombinedCatalog(pageSize: pageSize);

  final ContentProviding source;
  final PageImageStore images;
  final int pageSize;
  final CombinedCatalog _combined;

  final Map<FeedItem, GalleryFeedPreview> previews = {};
  List<FeedItem> items = [];
  List<int> get ids => [for (final item in items) item.id];
  bool didLoad = false;
  bool loading = false;
  bool hasMore = false;
  String? error;

  /// The page the list starts on: 1, or the page a jump went to.
  int get firstPage => _firstPage;
  int _firstPage = 1;

  /// Whether works of [firstPage] before the first one shown were let go of (see [trimLeading]).
  bool get startsMidPage => _startsMidPage;
  bool _startsMidPage = false;

  /// A long list keeps this many works at most. Every work kept costs each layout of the list, so
  /// a list scrolled through tens of thousands of works stalled the scroll; beyond this the works
  /// at the top are let go of a stretch at a time, and the list starts on a later page.
  static int keptWorks = 480;

  /// The works a trim leaves above the screen, to scroll back through.
  static int get keptAbove => keptWorks ~/ 2;

  /// Where each loaded page starts in [items], and its offset in the website's list.
  List<(int, int)> _pageStarts = [];

  /// Whether the list can go straight to a page, and how far.
  PageJump get pageJump => _pageJump;
  PageJump _pageJump = const PageJump.unavailable();

  /// The last page shown so far.
  int get lastLoadedPage => math.max(_firstPage, PageJump.pageAt(offset: _nextOffset - 1, pageSize: pageSize));

  Object _generation = Object();
  int _nextOffset = 0;
  GalleryQuery? _currentQuery;
  String? _currentSite;
  bool _lastReset = true;
  bool _suspended = false;
  Future<void>? _task;
  Set<FeedItem> _retained = {};
  final Set<FeedItem> _prefetching = {};
  List<FeedItem> _prefetchQueue = [];
  List<FeedItem> _prefetchWindow = [];
  int? _previousCoverIndex;

  /// Whether backfill is allowed now; tests replace it.
  @visibleForTesting
  bool Function() allowsBackfill = () => CoverQueuePolicy.allowsBackfill;

  /// The websites a combined list shows; null while it shows the checked one.
  List<String>? combinedSites;

  GalleryQuery? get currentQuery => _currentQuery;

  static final _siteImages = <String, PageImageStore>{};

  /// The reader of a work's website: in a combined list, that website's own.
  ContentProviding sourceFor(FeedItem item) => combinedSites == null ? source : SiteContent.of(item.site);

  PageImageStore imagesFor(FeedItem item) =>
      combinedSites == null ? images : _siteImages.putIfAbsent(item.site, () => PageImageStore(source: SiteContent.of(item.site)));

  /// The preview of a number in a list of one website, where a number names one work.
  GalleryFeedPreview? preview(int id) => previews.entries.where((entry) => entry.key.id == id).firstOrNull?.value;

  /// [combinedSites] lists those websites together instead of the checked one, whose
  /// address is [site]. Without either, the list goes on as it is.
  ///
  /// [startPage] opens the list on that page with the one request its page takes; a changed
  /// search or website starts from page 1, a refresh stays on the page it started on.
  Future<void> load(GalleryQuery query, {required bool reset, String? site, List<String>? combinedSites, int? startPage}) {
    if (_suspended) return Future.value();
    final chosen = combinedSites == null && site == null ? this.combinedSites : combinedSites;
    final combined = chosen != null && chosen.length > 1 ? List<String>.of(chosen) : null;
    final listSite = combined != null ? '*${combined.join(',')}' : site ?? _currentSite ?? '';
    if (!reset && loading && _currentQuery == query && _task != null) return _task!;
    final changedQuery = _currentQuery != query || _currentSite != listSite;
    if (changedQuery) {
      for (final preview in previews.values) {
        preview.cancel();
      }
      previews.clear();
      _retained = {};
      _keptAsCards.clear();
      _stopPrefetch();
      items = [];
      _nextOffset = 0;
      hasMore = false;
      didLoad = false;
      if (startPage == null) {
        _firstPage = 1;
        _startsMidPage = false;
      }
    }
    if (startPage != null) {
      // A jump replaces what the list shows with the page it went to.
      if (!changedQuery) {
        for (final preview in previews.values) {
          preview.cancel();
        }
        previews.clear();
        _retained = {};
        _keptAsCards.clear();
        _stopPrefetch();
        items = [];
        hasMore = false;
      }
      _firstPage = math.max(1, startPage);
      _startsMidPage = false;
      _nextOffset = PageJump.offset(page: _firstPage, pageSize: pageSize);
    }
    _currentQuery = query;
    _currentSite = listSite;
    this.combinedSites = combined;
    final resetting = reset || changedQuery;
    _lastReset = resetting;
    final token = Object();
    _generation = token;
    loading = true;
    error = null;
    notifyListeners();
    final offset = resetting ? PageJump.offset(page: _firstPage, pageSize: pageSize) : _nextOffset;
    return _task = () async {
      try {
        final CombinedBatch batch;
        // Several websites merged into one list have no shared page numbers.
        var jump = const PageJump.unavailable();
        if (combined != null) {
          batch = await _combined.list(query, sites: combined, offset: offset, count: pageSize);
        } else {
          final single = await source.list(query, offset: offset, count: pageSize);
          batch = CombinedBatch(items: [for (final id in single.ids) FeedItem(id, listSite)], hasMore: single.hasMore);
          if (resetting) jump = (await source.pageJump(query, pageSize: pageSize)).limited(total: single.total, pageSize: pageSize);
        }
        if (!identical(_generation, token)) return;
        final seen = resetting ? <FeedItem>{} : items.toSet();
        final incoming = batch.items.where(seen.add).toList();
        final updated = [...(resetting ? const <FeedItem>[] : items), ...incoming];
        if (resetting) {
          previews.clear();
          _keptAsCards.clear();
          _stopPrefetch();
        }
        for (final item in incoming) {
          previews[item] = _watchArtists(
            GalleryFeedPreview(id: item.id, source: sourceFor(item), images: imagesFor(item))
              .._feed = this
              .._item = item,
          );
        }
        if (resetting) {
          _pageStarts = [(0, offset)];
          _startsMidPage = false;
        } else {
          _pageStarts.add((items.length, offset));
        }
        items = updated;
        didLoad = true;
        if (resetting) _pageJump = jump;
        _nextOffset = offset + batch.items.length;
        hasMore = batch.hasMore && batch.items.isNotEmpty && (resetting || incoming.isNotEmpty);
      } on Object catch (caught) {
        if (identical(_generation, token)) error = ContentError.message(caught);
      }
      if (identical(_generation, token)) {
        loading = false;
        notifyListeners();
      }
    }();
  }

  /// Called when works' artists arrive, which may change the feed's author runs; the feed lays its
  /// lines out again only if they change. Without it the loader tells its listeners, and the
  /// whole feed is built again for every work's details.
  void Function()? artistsArrived;

  /// A feed groups works by artist, so it lays out again when a work's artists become known.
  GalleryFeedPreview _watchArtists(GalleryFeedPreview preview) {
    var known = preview.display?.artistNames;
    preview.addListener(() {
      final now = preview.display?.artistNames;
      if (listEquals(now, known)) return;
      known = now;
      if (_artistsChanged || _disposed) return;
      _artistsChanged = true;
      // Covers arriving together lay the feed out once.
      scheduleMicrotask(() {
        _artistsChanged = false;
        if (_disposed) return;
        final arrived = artistsArrived;
        if (arrived != null) {
          arrived();
        } else {
          notifyListeners();
        }
      });
    });
    return preview;
  }

  bool _artistsChanged = false;
  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// `keptAsCards`: works shown as cards in a row the list has been scrolled with. A work's artists
  /// are often known only after its row is on screen; pulling it into an artist's run then changed
  /// the rows on and above the screen while it was scrolled, so it stays a card
  /// ([AuthorRuns.keepingCards]). Not announced: the list's next layout reads it. A new list
  /// starts without any.
  Set<FeedItem> get keptAsCards => _keptAsCards;
  final Set<FeedItem> _keptAsCards = {};

  void keepAsCards(Iterable<FeedItem> works) => _keptAsCards.addAll(works);

  /// Whether the list has grown past what it keeps and can start on a later page instead: only a
  /// list of one website whose pages can be gone to, so the works let go of stay reachable.
  bool get canTrim => combinedSites == null && _pageJump.isAvailable && !loading && items.length > keptWorks;

  /// The page "Previous Page" goes to: the start of the first page, when part of it was let go of.
  int get previousPage => _startsMidPage ? _firstPage : _firstPage - 1;

  /// Lets go of the first [count] works. The list then starts on the page of the first work left.
  void trimLeading(int count) {
    if (count <= 0 || count >= items.length) return;
    final page = _pageStarts.lastIndexWhere((start) => start.$1 <= count);
    if (page < 0) return;
    final removed = items.sublist(0, count).toSet();
    for (final item in removed) {
      previews.remove(item)?.cancel();
    }
    final (index, offset) = _pageStarts[page];
    _startsMidPage = index < count;
    _firstPage = PageJump.pageAt(offset: offset, pageSize: pageSize);
    _pageStarts = [(0, offset), for (final (start, at) in _pageStarts.skip(page + 1)) (start - count, at)];
    _retained = _retained.difference(removed);
    _keptAsCards.removeAll(removed);
    _shown.removeWhere(removed.contains);
    _prefetchWindow = [
      for (final item in _prefetchWindow)
        if (!removed.contains(item)) item,
    ];
    _prefetchQueue = [
      for (final item in _prefetchQueue)
        if (!removed.contains(item)) item,
    ];
    if (_previousCoverIndex case final index?) _previousCoverIndex = math.max(0, index - count);
    items = items.sublist(count);
    notifyListeners();
  }

  /// The first work of the line that last came into view, as an index of [items].
  int? get appearedIndex => _previousCoverIndex;

  Future<void> retry(GalleryQuery query) => load(query, reset: _lastReset, combinedSites: combinedSites);

  /// Keeps covers for a bounded neighborhood of the viewport and releases the rest.
  void retainCovers(int index) {
    if (items.isEmpty) return;
    final start = (index - 36).clamp(0, (items.length - 72).clamp(0, items.length));
    final end = (start + 72).clamp(0, items.length);
    final retained = items.sublist(start, end).toSet();
    for (final item in _retained.difference(retained)) {
      previews[item]?.discardDisplayContent();
    }
    _retained = retained;
  }

  /// The works whose cards are on screen and still wait to load, the latest to appear last.
  final _shown = <FeedItem>[];
  final _showing = <FeedItem>{};

  /// How many cards on screen load at once. A list flung through used to start every card it passed, none of them
  /// ever given up, so the cards it stopped on waited behind all of those.
  static const shownLoads = 6;

  void _appeared(FeedItem item) {
    _shown
      ..remove(item)
      ..add(item);
    // What is decoded already shows at once, whatever else is loading.
    previews[item]?.restoreCachedContent();
    _loadShown();
  }

  void _disappeared(FeedItem item) => _shown.remove(item);

  void _loadShown() {
    if (_suspended || _disposed) return;
    while (_showing.length < shownLoads && _shown.isNotEmpty) {
      final item = _shown.removeLast();
      final preview = previews[item];
      if (preview == null || _showing.contains(item) || (preview.image != null && preview.display != null)) continue;
      _showing.add(item);
      preview.load().whenComplete(() {
        _showing.remove(item);
        _loadShown();
      });
    }
  }

  /// Hidden tabs keep their results but stop starting new requests.
  void suspend() {
    _suspended = true;
    _generation = Object();
    _prefetchQueue = [];
    if (loading) {
      loading = false;
      notifyListeners();
    }
  }

  void resume() {
    if (!_suspended) return;
    _suspended = false;
    // Restore the small viewport window, never all retained pages.
    _prefetchQueue = _waiting(_prefetchWindow);
    _loadShown();
    _startPrefetch();
  }

  /// `prioritizeCovers(startingAt:count:columns:)`: only the rows near the viewport merit
  /// speculation, so their works' details and covers load before they are seen, never a whole
  /// page just because its numbers arrived. Scrolling back up prepares one row at a time.
  void prioritizeCovers(int index, {required int count, int columns = 1}) {
    if (_suspended || index < 0 || index >= items.length || count <= 0) return;
    final returning = _previousCoverIndex != null && index < _previousCoverIndex!;
    _previousCoverIndex = index;
    retainCovers(index);
    final int end = index + math.min<int>(returning ? math.max(1, math.min(columns, count)) : count, items.length - index);
    final int start = returning ? math.max(0, end - count) : index;
    final window = items.sublist(start, end);
    _prefetchWindow = returning ? window.reversed.toList() : window;
    for (final item in _prefetchWindow) {
      previews[item]?.restoreCachedContent();
    }
    _prefetchQueue = _waiting(_prefetchWindow);
    _startPrefetch();
  }

  List<FeedItem> _waiting(List<FeedItem> window) => [
    for (final item in window)
      if (previews[item] case final preview? when preview.image == null || preview.display == null) item,
  ];

  /// Two works at a time, as on iOS.
  void _startPrefetch() {
    if (_suspended || _disposed || !allowsBackfill()) return;
    while (_prefetching.length < 2 && _prefetchQueue.isNotEmpty) {
      final item = _prefetchQueue.removeAt(0);
      final preview = previews[item];
      if (preview == null || _prefetching.contains(item) || (preview.image != null && preview.display != null)) continue;
      _prefetching.add(item);
      preview.load().whenComplete(() {
        _prefetching.remove(item);
        _startPrefetch();
      });
    }
  }

  void _stopPrefetch() {
    _shown.clear();
    _prefetchQueue = [];
    _prefetchWindow = [];
    _previousCoverIndex = null;
  }
}
