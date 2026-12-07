import 'dart:async';
import 'dart:typed_data';

import '../local_folders/local_folders.dart';
import 'gallery_content.dart';
import 'keyed_work_extras.dart';
import 'manga_content_source.dart';
import 'manga_urls.dart';

/// `SiteContent`: one connected website's works, read inside its scope with caches of its
/// own, whichever website is checked.
class SiteContent extends ContentProviding implements WorkExtrasProviding {
  SiteContent(this.site, {MangaContentSource? inner}) : _inner = inner ?? MangaContentSource();
  final String site;
  final MangaContentSource _inner;

  @override
  Future<List<TagSuggestion>> suggestions(String token) => SiteScope.run(site, () => _inner.suggestions(token));
  @override
  Future<NativeGallery> gallery(int id) => SiteScope.run(site, () => _inner.gallery(id));
  @override
  Future<NativeGallery> preview(int id) => SiteScope.run(site, () => _inner.preview(id));
  @override
  Future<GalleryBatch> list(GalleryQuery query, {required int offset, required int count}) =>
      SiteScope.run(site, () => _inner.list(query, offset: offset, count: count));
  @override
  Future<PageJump> pageJump(GalleryQuery query, {required int pageSize}) => SiteScope.run(site, () => _inner.pageJump(query, pageSize: pageSize));
  @override
  Future<Uint8List> image(GalleryPage page, {required int galleryID, required bool thumbnail}) =>
      SiteScope.run(site, () => _inner.image(page, galleryID: galleryID, thumbnail: thumbnail));
  @override
  NativeGallery? cachedGallery(int id) => SiteScope.run(site, () => _inner.cachedGallery(id));
  @override
  NativeGallery? cachedPreview(int id) => SiteScope.run(site, () => _inner.cachedPreview(id));
  @override
  Future<WorkExtras?> extras(int id) => SiteScope.run(site, () => _inner.extras(id));
  @override
  Future<List<WorkComment>> allComments(int id) => SiteScope.run(site, () => _inner.allComments(id));
  @override
  Future<(double, int)> rate(int id, int halfStars) => SiteScope.run(site, () => _inner.rate(id, halfStars));
  @override
  Future<List<WorkTagVote>> voteTag(int id, {required String tag, required int vote}) => SiteScope.run(site, () => _inner.voteTag(id, tag: tag, vote: vote));
  @override
  Future<List<WorkComment>> postComment(int id, String text) => SiteScope.run(site, () => _inner.postComment(id, text));
  @override
  Future<WorkArchiveOffer> archiveOffer(int id) => SiteScope.run(site, () => _inner.archiveOffer(id));
  @override
  Future<Uri> archiveDownloadURL(int id, WorkArchiveOption option) => SiteScope.run(site, () => _inner.archiveDownloadURL(id, option));

  /// The website's account favorites, to check that a sign-in made for it works there.
  Future<(List<int>, String?)> accountFavorites({String? after, int? category}) =>
      SiteScope.run(site, () => _inner.accountFavorites(after: after, category: category));

  Future<void> setAccountFavorite(int id, {required bool saved, int category = 0}) =>
      SiteScope.run(site, () => _inner.setAccountFavorite(id, saved: saved, category: category));

  Future<List<FavoriteCategory>> favoriteCategories() => SiteScope.run(site, _inner.favoriteCategories);

  Future<AccountFavorites> accountFavoriteLists() => SiteScope.run(site, _inner.accountFavoriteLists);

  Future<void> changeAccountFavorite(int id, {required int category, required bool adds}) =>
      SiteScope.run(site, () => _inner.changeAccountFavorite(id, category: category, adds: adds));

  static final _sources = <String, SiteContent>{};

  /// The shared reader of a connected website.
  static SiteContent of(String site) => _sources.putIfAbsent(site, () => SiteContent(site));
}

/// `ComicSource`: the reader of a connected site: a connected folder's own, or the website's.
abstract final class ComicSource {
  static ContentProviding of(String site) => LocalFolderContent.forSite(site) ?? SiteContent.of(site);
}

/// `FeedItem`: a work in a list that shows several websites: its number means something only
/// together with the website it came from.
class FeedItem {
  const FeedItem(this.id, this.site);
  final int id;
  final String site;

  @override
  bool operator ==(Object other) => other is FeedItem && other.id == id && other.site == site;
  @override
  int get hashCode => Object.hash(id, site);
  @override
  String toString() => 'FeedItem($id, $site)';
}

class CombinedBatch {
  const CombinedBatch({required this.items, required this.hasMore});
  final List<FeedItem> items;
  final bool hasMore;
}

class _Lane {
  int offset = 0;
  bool more = true;
  final pending = <int>[];
  final seen = <int>{};
  Object? error;
}

/// `CombinedCatalog`: lists every connected website at once. Each website keeps its own page
/// position; their works are taken in turn. Every website numbers its works the same way, so
/// a number another website already showed is left out before it is shown, and nothing
/// disappears on screen.
class CombinedCatalog {
  CombinedCatalog({this.pageSize = 24, ContentProviding Function(String site)? sourceFor}) : _sourceFor = sourceFor ?? ComicSource.of;

  final int pageSize;
  final ContentProviding Function(String site) _sourceFor;

  GalleryQuery? _query;
  List<String> _sites = const [];
  var _lanes = <String, _Lane>{};
  final _emitted = <FeedItem>[];
  final _shown = <int>{};

  /// Works left out because another website already showed them.
  int leftOut = 0;

  Future<void> _tail = Future.value();

  /// [offset] 0 starts over; later offsets continue, and one already answered is answered
  /// again the same way, so a page whose answer was dropped is not lost. Requests run one at
  /// a time, as on the native actor.
  Future<CombinedBatch> list(GalleryQuery query, {required List<String> sites, required int offset, required int count}) {
    final run = _tail.then((_) => _list(query, sites: sites, offset: offset, count: count));
    _tail = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  Future<CombinedBatch> _list(GalleryQuery query, {required List<String> sites, required int offset, required int count}) async {
    if (offset == 0 || query != _query || !_sameSites(sites)) _reset(query, sites);
    while (_emitted.length < offset + count && _lanes.values.any((lane) => lane.pending.isNotEmpty || lane.more)) {
      await _fill();
      if (!_takeRound() && !_lanes.values.any((lane) => lane.more)) break;
    }
    if (_emitted.length <= offset) {
      final failures = [for (final site in sites) _lanes[site]?.error].nonNulls.toList();
      final allDone = sites.every((site) => _lanes[site]?.error != null || (_lanes[site]!.pending.isEmpty && !_lanes[site]!.more));
      if (failures.isNotEmpty && allDone) throw failures.first;
    }
    final more = _lanes.values.any((lane) => lane.pending.isNotEmpty || lane.more);
    return CombinedBatch(items: _emitted.skip(offset).take(count).toList(), hasMore: more || _emitted.length > offset + count);
  }

  bool _sameSites(List<String> sites) => sites.length == _sites.length && Iterable.generate(sites.length).every((index) => sites[index] == _sites[index]);

  void _reset(GalleryQuery query, List<String> sites) {
    _query = query;
    _sites = [...sites];
    _lanes = {for (final site in sites) site: _Lane()};
    _emitted.clear();
    _shown.clear();
    leftOut = 0;
  }

  /// Reads the next page of every website that has run out of works to give.
  Future<void> _fill() async {
    final query = _query;
    if (query == null) return;
    final needed = _sites.where((site) => _lanes[site]!.pending.isEmpty && _lanes[site]!.more).toList();
    if (needed.isEmpty) return;
    final pages = await Future.wait([
      for (final site in needed)
        _sourceFor(site)
            .list(query, offset: _lanes[site]!.offset, count: pageSize)
            .then<(String, GalleryBatch?, Object?)>((batch) => (site, batch, null), onError: (Object error) => (site, null, error)),
    ]);
    for (final (site, batch, error) in pages) {
      final lane = _lanes[site]!;
      if (batch != null) {
        lane.offset += batch.ids.length;
        lane.more = batch.hasMore && batch.ids.isNotEmpty;
        for (final id in batch.ids) {
          if (lane.seen.add(id)) lane.pending.add(id);
        }
      } else {
        // One website failing leaves the others showing.
        lane.error = error;
        lane.more = false;
      }
    }
  }

  /// Takes one work from each website in turn, in order of priority. Returns whether any was taken.
  /// A work a higher website has read but not shown yet is left to that website, so a shared
  /// work shows from the website people prefer.
  bool _takeRound() {
    var took = false;
    for (final (rank, site) in _sites.indexed) {
      final lane = _lanes[site]!;
      while (lane.pending.isNotEmpty) {
        final item = FeedItem(lane.pending.removeAt(0), site);
        final preferred = _sites.take(rank).any((higher) => _lanes[higher]?.pending.contains(item.id) ?? false);
        if (preferred || !_shown.add(item.id)) {
          leftOut += 1;
          continue;
        }
        _emitted.add(item);
        took = true;
        break;
      }
    }
    return took;
  }
}
