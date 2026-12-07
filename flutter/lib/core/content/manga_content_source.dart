import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../support/swift_json.dart';
import 'cdn_routing.dart';
import 'content_errors.dart';
import 'content_transport.dart';
import 'content_url.dart';
import 'document_catalog_source.dart';
import 'gallery_content.dart';
import 'gallery_list_math.dart';
import 'keyed_catalog_source.dart';
import 'keyed_work_extras.dart';
import 'manga_urls.dart';
import 'paged_catalog_source.dart';
import 'site_account.dart';
import '../support/perf_trace.dart';

class _IndexPrefix {
  final List<int> ids = [];
  bool more = true;
  final created = DateTime.now();
}

class _GalleryFlight {
  _GalleryFlight(this.future);
  final Future<NativeGallery> future;
  int consumers = 0;
}

/// Works, lists, suggestions and images of the connected comics site, whichever of the
/// four protocols it turned out to speak.
class MangaContentSource extends ContentProviding implements WorkExtrasProviding {
  MangaContentSource({ContentTransport? transport})
    : transport = transport ?? ContentTransport.shared,
      documents = DocumentCatalogSource(transport ?? ContentTransport.shared),
      keyed = KeyedCatalogSource(transport ?? ContentTransport.shared),
      paged = PagedCatalogSource(transport ?? ContentTransport.shared);

  static MangaContentSource shared = MangaContentSource();

  final ContentTransport transport;
  final DocumentCatalogSource documents;
  final KeyedCatalogSource keyed;
  final PagedCatalogSource paged;
  String _activeSite = '';
  (CDNRouting, DateTime)? _routing;
  Future<CDNRouting>? _routingTask;
  final _suggestionCache = <String, (List<TagSuggestion>, DateTime)>{};
  /// The works of the last few searches, in their order: a recommended list reads one search for each language, and
  /// every page of it would run both again if only the last were kept.
  final _searchCache = <GalleryQuery, (List<int>, DateTime)>{};
  final _wholeLists = <String, (Uint8List, DateTime)>{};
  static const _keptSearches = 4;
  final _indexPrefixes = <String, _IndexPrefix>{};
  static const _visualTypes = ['artistcg', 'gamecg', 'imageset'];
  final _galleryFlights = <int, _GalleryFlight>{};
  final _galleryCache = BoundedCache<int, (NativeGallery, String)>(512);

  @override
  NativeGallery? cachedGallery(int id) {
    final cached = _galleryCache[id];
    return cached != null && cached.$2 == MangaUrls.home ? cached.$1 : null;
  }

  @override
  NativeGallery? cachedPreview(int id) =>
      cachedGallery(id) ??
      switch (MangaUrls.backend) {
        MangaBackend.document => documents.cachedPreview(id),
        MangaBackend.keyed => keyed.cachedPreview(id),
        MangaBackend.paged => paged.cachedPreview(id),
        MangaBackend.indexed => null,
      };

  String _prepareSite() {
    final site = MangaUrls.home;
    if (site.isEmpty) throw const NetworkError(NetworkErrorCode.unsupportedURL);
    if (_activeSite != site) {
      _activeSite = site;
      _galleryFlights.clear();
      _galleryCache.clear();
      _routingTask = null;
      _routing = null;
      _suggestionCache.clear();
      _searchCache.clear();
      _wholeLists.clear();
      _indexPrefixes.clear();
    }
    return site;
  }

  Future<MangaBackend> _resolve(String site) async {
    await MangaUrls.resolveBackend(transport: transport);
    if (MangaUrls.home != site) throw const CancellationError();
    if (MangaUrls.requiresSignIn) {
      throw SiteAccount.refusesAccess(MangaUrls.configuredHost) ? ContentError.accessDenied : ContentError.signInRequired;
    }
    // A bot check that stopped the first look at the site has to be passed before anything else.
    final host = ContentURL.parse(site)?.host;
    if (!MangaUrls.hasResolvedBackend && host != null && ContentTransport.challengedPage(host) != null) throw ContentError.verificationRequired;
    return MangaUrls.backend;
  }

  @override
  Future<List<TagSuggestion>> suggestions(String token) async {
    final context = TagCompletionContext.parse(token);
    if (context == null) return [];
    final site = _prepareSite();
    switch (await _resolve(site)) {
      case MangaBackend.document:
        return documents.suggestions(token, site: site);
      case MangaBackend.keyed:
        return keyed.suggestions(token, site: site);
      // The website suggests tags from a file its own pages keep; none to ask here.
      case MangaBackend.paged:
        return [];
      case MangaBackend.indexed:
        break;
    }
    final key = context.token;
    final cached = _suggestionCache[key];
    if (cached != null && DateTime.now().difference(cached.$2) < const Duration(seconds: 900)) return cached.$1;
    final target = suggestionURL(key);
    List<TagSuggestion> items;
    try {
      final result = await transport.get(target, limit: 64000);
      if (result.response.statusCode != 200) throw ContentError.invalidResponse;
      items = TagSuggestion.parse(result.data);
    } on ContentError catch (error) {
      if (!error.isUnavailable(404)) rethrow;
      items = [];
    }
    if (MangaUrls.home != site) throw const CancellationError();
    if (_suggestionCache.length >= 64) {
      _suggestionCache.remove(_suggestionCache.entries.reduce((a, b) => a.value.$2.isBefore(b.value.$2) ? a : b).key);
    }
    _suggestionCache[key] = (items, DateTime.now());
    return items;
  }

  static Uri suggestionURL(String token) {
    final context = TagCompletionContext.parse(token);
    if (context == null) throw ContentError.invalidQuery;
    final parts = swiftSplit(context.token, (character) => character == ':', maxSplits: 1);
    final field = parts.length == 2 ? parts[0] : 'global';
    final term = parts.last.replaceAll('_', ' ');
    final chars = [
      for (final rune in term.runes)
        ContentURL.alphanumerics(switch (String.fromCharCode(rune)) {
          ' ' => '_',
          '.' => 'dot',
          final character => character,
        }),
    ].join('/');
    final url = MangaUrls.configuredHost.isEmpty ? null : Uri.tryParse('https://tagindex.${MangaUrls.configuredHost}/$field/$chars.json');
    if (url == null) throw ContentError.invalidQuery;
    return url;
  }

  @override
  Future<NativeGallery> gallery(int id) => PerfTrace.span('manga gallery', () => _gallery(id), detail: '#$id');

  Future<NativeGallery> _gallery(int id) async {
    if (id <= 0) throw ContentError.invalidQuery;
    final site = _prepareSite();
    final backend = await _resolve(site);
    final cached = _galleryCache[id];
    if (cached != null) return cached.$1;
    var flight = _galleryFlights[id];
    if (flight == null) {
      flight = _GalleryFlight(_loadGallery(id, site: site, backend: backend));
      _galleryFlights[id] = flight;
      final current = flight;
      unawaited(
        current.future.then(
          (gallery) {
            if (_galleryFlights[id] == current) _galleryFlights.remove(id);
            if (MangaUrls.home == site && _activeSite == site) _galleryCache[id] = (gallery, site);
          },
          onError: (Object _) {
            if (_galleryFlights[id] == current) _galleryFlights.remove(id);
          },
        ),
      );
    }
    flight.consumers += 1;
    try {
      final gallery = await flight.future;
      if (MangaUrls.home != site) throw const CancellationError();
      return gallery;
    } finally {
      flight.consumers -= 1;
    }
  }

  Future<NativeGallery> _loadGallery(int id, {required String site, required MangaBackend backend}) async {
    if (backend != MangaBackend.indexed) {
      final document = switch (backend) {
        MangaBackend.keyed => await keyed.gallery(id, site: site),
        MangaBackend.paged => await paged.gallery(id, site: site),
        _ => await documents.gallery(id, site: site),
      };
      if (MangaUrls.home != site) throw const CancellationError();
      return document;
    }
    final result = await transport.getData('galleries/$id.js', limit: 4000000, galleryID: id);
    final document = NativeGallery.parse(result.data, id);
    if (MangaUrls.home != site) throw const CancellationError();
    return document;
  }

  /// A card's work. A keyed catalog answers it from its details endpoint, a request per 25 works,
  /// instead of loading each work's page.
  @override
  Future<NativeGallery> preview(int id) async {
    if (id <= 0) throw ContentError.invalidQuery;
    final site = _prepareSite();
    final cached = cachedPreview(id);
    if (cached != null) return cached;
    if (await _resolve(site) != MangaBackend.keyed) return gallery(id);
    final preview = await keyed.preview(id, site: site);
    if (MangaUrls.home != site) throw const CancellationError();
    return preview;
  }

  /// Used by tests to wait for consumers, not wall-clock delays.
  int galleryConsumerCount(int id) => _galleryFlights[id]?.consumers ?? 0;

  /// The signed-in account's favorites, a page at a time, on catalogs that keep them.
  Future<(List<int>, String?)> accountFavorites({String? after, int? category}) async {
    final site = _prepareSite();
    if (await _resolve(site) != MangaBackend.keyed) throw ContentError.unsupportedFormat;
    return keyed.favorites(after: after, category: category, site: site);
  }

  Future<List<FavoriteCategory>> favoriteCategories() async {
    final site = _prepareSite();
    return switch (await _resolve(site)) {
      MangaBackend.keyed => keyed.favoriteCategories(site: site),
      MangaBackend.document => (await documents.favoriteLists(site: site)).categories,
      MangaBackend.paged => (await paged.favoriteLists(site: site)).categories,
      _ => throw ContentError.unsupportedFormat,
    };
  }

  /// Every favorite the signed-in account keeps, with the categories or lists holding it.
  Future<AccountFavorites> accountFavoriteLists() async {
    final site = _prepareSite();
    switch (await _resolve(site)) {
      case MangaBackend.keyed:
        final categories = await keyed.favoriteCategories(site: site);
        final members = <int, Set<int>>{};
        var complete = true;
        // A category whose count wasn't readable is read too, and then counted.
        for (final category in categories.where((category) => category.count != 0)) {
          String? next;
          var pages = 0;
          do {
            final (ids, cursor) = await keyed.favorites(after: next, category: category.id, site: site);
            for (final id in ids) {
              (members[id] ??= {}).add(category.id);
            }
            next = cursor;
            pages += 1;
          } while (next != null && pages < 500);
          // Stopped at the page limit: the rest of the category wasn't read.
          if (next != null) complete = false;
        }
        return AccountFavorites(
          categories: [
            for (final category in categories)
              category.count == FavoriteCategory.unknownCount
                  ? FavoriteCategory(id: category.id, name: category.name, count: members.values.where((held) => held.contains(category.id)).length)
                  : category,
          ],
          members: members,
          exclusive: true,
          complete: complete,
        );
      case MangaBackend.document:
        return documents.favoriteLists(site: site);
      case MangaBackend.paged:
        return paged.favoriteLists(site: site);
      default:
        throw ContentError.unsupportedFormat;
    }
  }

  /// Adds a work to one of the account's categories or lists, or takes it out. Where a favorite
  /// sits in one category, adding moves it there and taking it out removes the favorite.
  Future<void> changeAccountFavorite(int id, {required int category, required bool adds}) async {
    final site = _prepareSite();
    switch (await _resolve(site)) {
      case MangaBackend.keyed:
        await keyed.setFavorite(id, saved: adds, category: category, site: site);
      case MangaBackend.document:
        await documents.setFavorite(id, list: category, adds: adds, site: site);
      case MangaBackend.paged:
        await paged.setFavorite(id, adds: adds, site: site);
      default:
        throw ContentError.unsupportedFormat;
    }
  }

  /// The notice the connected website pins above its pages, where its kind keeps one.
  Future<PagedNotice?> siteNotice() async {
    final String site;
    try {
      site = _prepareSite();
      if (await _resolve(site) != MangaBackend.paged) return null;
    } catch (_) {
      return null;
    }
    return paged.notice(site: site);
  }

  Future<(int, int)?> imageAllowance() async {
    final site = _prepareSite();
    if (await _resolve(site) != MangaBackend.keyed) return null;
    return keyed.imageAllowance(site: site);
  }

  Future<void> setAccountFavorite(int id, {required bool saved, int category = 0}) async {
    final site = _prepareSite();
    if (await _resolve(site) != MangaBackend.keyed) return;
    await keyed.setFavorite(id, saved: saved, category: category, site: site);
  }

  // MARK: Ratings and comments

  @override
  Future<WorkExtras?> extras(int id) async {
    final site = _prepareSite();
    if (await _resolve(site) != MangaBackend.keyed) return null;
    return keyed.extras(id, site: site);
  }

  @override
  Future<List<WorkComment>> allComments(int id) async {
    final site = _prepareSite();
    if (await _resolve(site) != MangaBackend.keyed) return [];
    return keyed.allComments(id, site: site);
  }

  @override
  Future<(double, int)> rate(int id, int halfStars) async {
    final site = _prepareSite();
    if (await _resolve(site) != MangaBackend.keyed) throw ContentError.unsupportedFormat;
    return keyed.rate(id, halfStars, site: site);
  }

  @override
  Future<List<WorkTagVote>> voteTag(int id, {required String tag, required int vote}) async {
    final site = _prepareSite();
    if (await _resolve(site) != MangaBackend.keyed) throw ContentError.unsupportedFormat;
    return keyed.voteTag(id, tag: tag, vote: vote, site: site);
  }

  @override
  Future<List<WorkComment>> postComment(int id, String text) async {
    final site = _prepareSite();
    if (await _resolve(site) != MangaBackend.keyed) throw ContentError.unsupportedFormat;
    return keyed.postComment(id, text, site: site);
  }

  @override
  Future<WorkArchiveOffer> archiveOffer(int id) async {
    final site = _prepareSite();
    if (await _resolve(site) != MangaBackend.keyed) throw ContentError.unsupportedFormat;
    return keyed.archiveOffer(id, site: site);
  }

  @override
  Future<Uri> archiveDownloadURL(int id, WorkArchiveOption option) async {
    final site = _prepareSite();
    if (await _resolve(site) != MangaBackend.keyed) throw ContentError.unsupportedFormat;
    return keyed.archiveDownloadURL(id, option, site: site);
  }

  /// The account's settings profiles on the checked website, when it keeps several.
  Future<List<SiteSettingsProfile>> settingsProfiles() async {
    final site = _prepareSite();
    if (await _resolve(site) != MangaBackend.keyed) return [];
    return keyed.settingsProfiles(site: site);
  }

  Future<void> useSettingsProfile(int profile) async {
    final site = _prepareSite();
    if (await _resolve(site) != MangaBackend.keyed) return;
    keyed.useSettingsProfile(profile, site: site);
    _galleryCache.clear();
  }

  @override
  Future<GalleryBatch> list(GalleryQuery query, {required int offset, required int count}) => PerfTrace.span(
    'manga list',
    () => _list(query, offset: offset, count: count),
    detail: 'offset $offset count $count',
  );

  Future<GalleryBatch> _list(GalleryQuery query, {required int offset, required int count}) async {
    if (!RegExp(r'^[a-z]{2,24}$').hasMatch(query.language) || offset < 0 || offset >= 10000000 || count < 1 || count > 100) throw ContentError.invalidQuery;
    final site = _prepareSite();
    final backend = await _resolve(site);
    // A paged catalog carries one language, so recommended is its one list (`PagedCatalogSource.request`); elsewhere
    // each recommended language is a list of its own. They are read side by side, except from a website that blocks
    // a device asking it for much at once.
    if (query.language == GalleryQuery.recommended && backend != MangaBackend.paged) {
      return GalleryQuery.recommendedPage(
        query,
        offset: offset,
        count: count,
        together: backend != MangaBackend.keyed,
        list: (query, offset, count) => _list(query, offset: offset, count: count),
      );
    }
    // Default and excluded tags are kept for every website; this one gets them in its own words, and an order it
    // lacks in this language (a combined list, a taste row) becomes its nearest one, as the sort menu shows, and
    // Popular what it means on this website, in each call, so every website of a combined list gives its own best.
    query = query.adaptedTo(backend);
    query = query.copyWith(sort: GallerySort.orderFor(query.sort, backend, language: query.language));
    switch (backend) {
      case MangaBackend.document:
        return documents.list(query, offset: offset, count: count, site: site);
      case MangaBackend.keyed:
        return keyed.list(query, offset: offset, count: count, site: site);
      case MangaBackend.paged:
        return paged.list(query, offset: offset, count: count, site: site);
      case MangaBackend.indexed:
        // Covers need the image routing right after the list arrives; loading it alongside
        // the list keeps the first covers from waiting another round trip.
        _currentRouting(force: false).ignore();
    }
    final emptyText = query.text.trim().isEmpty;
    if (query.language != 'all' && query.allowsLanguageExceptions && query.sort == GallerySort.latest && query.artist == null && emptyText) {
      final target = ((offset + count + 128) ~/ 128) * 128;
      final ids = {...await _indexPrefix('index-${query.language}.nozomi', target)};
      var more = _indexPrefixes['index-${query.language}.nozomi']?.more ?? false;
      for (final type in _visualTypes) {
        final path = 'type/$type-all.nozomi';
        ids.addAll(await _indexPrefix(path, target, optional: true));
        more = more || (_indexPrefixes[path]?.more ?? false);
      }
      if (MangaUrls.home != site) throw const CancellationError();
      final sorted = ids.toList()..sort((a, b) => b.compareTo(a));
      return GalleryBatch(ids: sorted.skip(offset).take(count).toList(), hasMore: sorted.length > offset + count || more);
    }
    // A language's ranking is a list file of its own, so a page of it is one small read. Only a search, an artist or
    // the other categories shown beside the language need the whole lists put together.
    final ranksLanguage = query.language != 'all' && query.sort != GallerySort.latest;
    if (emptyText && query.artist == null && !(ranksLanguage && query.allowsLanguageExceptions)) {
      try {
        return await _listPage(query, offset: offset, count: count, site: site);
      } on ContentError catch (error) {
        // A language without a ranking of its own is ranked from the whole lists below.
        if (!ranksLanguage || !error.isUnavailable(404)) rethrow;
      }
    }
    final List<int> ids;
    final cached = _searchCache.remove(query);
    if (cached != null && DateTime.now().difference(cached.$2) < const Duration(seconds: 300)) {
      ids = cached.$1;
      _searchCache[query] = cached;
    } else {
      // In a ranking's order when one is asked for; the lists are put together off the screen's thread.
      ids = await _search(query, ranking: query.sort != GallerySort.latest ? 'popular/${query.sort.rawValue}-all.nozomi' : null);
      if (MangaUrls.home != site) throw const CancellationError();
      _searchCache[query] = (ids, DateTime.now());
      while (_searchCache.length > _keptSearches) {
        _searchCache.remove(_searchCache.keys.first);
      }
    }
    return GalleryBatch(ids: ids.skip(offset).take(count).toList(), hasMore: ids.length > offset + count, total: ids.length);
  }

  /// One page of a list file, read by its own range.
  Future<GalleryBatch> _listPage(GalleryQuery query, {required int offset, required int count, required String site}) async {
    final path = query.sort != GallerySort.latest ? 'popular/${query.sort.rawValue}-${query.language}.nozomi' : 'index-${query.language}.nozomi';
    final range = indexRange(offset: offset, count: count);
    final result = await transport.getData(path, limit: count * 4, range: range);
    if (MangaUrls.home != site) throw const CancellationError();
    if (result.response.statusCode == 416) return const GalleryBatch(ids: [], hasMore: false);
    final total = validateRange(result.response, start: range.$1, received: result.data.length);
    return GalleryBatch(ids: BinaryCursor.ids(result.data), hasMore: range.$1 + result.data.length < total, total: total ~/ 4);
  }

  /// The bytes of a list file that hold [count] works from [offset]: four bytes a work, so any page
  /// is one request for its own range, as the website's own pager asks for it.
  static (int, int) indexRange({required int offset, required int count}) => (offset * 4, (offset + count) * 4);

  @override
  Future<PageJump> pageJump(GalleryQuery query, {required int pageSize}) async {
    try {
      final site = _prepareSite();
      final backend = await _resolve(site);
      // Two languages read side by side have no shared page count to jump by; a paged catalog reads one list for them.
      if (query.language == GalleryQuery.recommended && backend != MangaBackend.paged) return const PageJump.unavailable();
      // Popular jumps as the order it reads here does; a document catalog's runs several rankings one after another.
      final order = GallerySort.orderFor(query.sort, backend, language: query.language);
      if (order == GallerySort.popular) return const PageJump.unavailable();
      return PageJump.comics(backend: backend, query: query.copyWith(sort: order), pageSize: pageSize);
    } on Object {
      return const PageJump.unavailable();
    }
  }

  @override
  Future<Uint8List> image(GalleryPage page, {required int galleryID, required bool thumbnail}) =>
      PerfTrace.span(thumbnail ? 'manga thumbnail' : 'manga page', () => _image(page, galleryID: galleryID, thumbnail: thumbnail));

  Future<Uint8List> _image(GalleryPage page, {required int galleryID, required bool thumbnail}) async {
    final site = _prepareSite();
    final backend = await _resolve(site);
    final previousSite = page.sourceSite, index = page.index;
    if (previousSite != null && previousSite != site && index != null) {
      final updated = await gallery(galleryID);
      if (index < 0 || index >= updated.pages.length) throw ContentError.invalidResponse;
      return image(updated.pages[index], galleryID: galleryID, thumbnail: thumbnail);
    }
    if (backend == MangaBackend.document) return documents.image(page, galleryID: galleryID, thumbnail: thumbnail, site: site);
    if (backend == MangaBackend.keyed) return keyed.image(page, galleryID: galleryID, thumbnail: thumbnail, site: site);
    if (backend == MangaBackend.paged) return paged.image(page, galleryID: galleryID, thumbnail: thumbnail, site: site);
    final formats = page.hasAVIF ? ['webp', 'avif'] : ['webp'];
    Object lastError = ContentError.unsupportedFormat;
    for (final refresh in [false, true]) {
      final configuration = await _currentRouting(force: refresh);
      for (final format in formats) {
        try {
          final imageURL = configuration.url(hash: page.hash, format: format, thumbnail: thumbnail);
          final result = await transport.get(imageURL, limit: thumbnail ? 2000000 : 24000000, galleryID: galleryID);
          if (MangaUrls.home != site) throw const CancellationError();
          final valid = result.response.statusCode == 200 && result.response.mimeType == 'image/$format' && result.data.length > 32;
          if (!valid) throw ContentError.unsupportedFormat;
          return result.data;
        } catch (error) {
          if (error is CancellationError) rethrow;
          lastError = error;
          if (ContentTransport.backendConnectionFailed(error) && !refresh) {
            // A cached CDN may move independently of its data server.
            await MangaUrls.resolveBackend(transport: transport, force: true);
            break;
          }
          // Only stale routing / missing representation merits a format or routing retry.
          if (!(error is ContentError && (error.isUnavailable(403) || error.isUnavailable(404)))) rethrow;
        }
      }
    }
    throw lastError;
  }

  Future<CDNRouting> _currentRouting({required bool force}) async {
    final routing = _routing;
    if (!force && routing != null && DateTime.now().difference(routing.$2) < const Duration(seconds: 300)) return routing.$1;
    final running = _routingTask;
    if (running != null) return running;
    final task = () async {
      final result = await transport.getData('gg.js', limit: 100000);
      final String text;
      try {
        text = utf8.decode(result.data);
      } on FormatException {
        throw ContentError.invalidResponse;
      }
      return CDNRouting(text);
    }();
    _routingTask = task;
    try {
      final value = await task;
      _routing = (value, DateTime.now());
      return value;
    } finally {
      if (_routingTask == task) _routingTask = null;
    }
  }

  Future<List<int>> _search(GalleryQuery query, {String? ranking}) async {
    final tokens = splitWhitespace(query.text.toLowerCase());
    if (tokens.length > GalleryQuery.maximumSearchTerms) throw const ContentError.tooManySearchTerms(GalleryQuery.maximumSearchTerms);
    if (!(tokens.isNotEmpty || query.artist != null || query.language != 'all') || !tokens.every((token) => token.length <= 120 && !token.contains('"'))) {
      throw ContentError.invalidQuery;
    }
    final versionData = await transport.getData('galleriesindex/version', limit: 64);
    final version = utf8.decode(versionData.data, allowMalformed: true).trim();
    if (!RegExp(r'^[0-9]{1,20}$').hasMatch(version)) throw ContentError.unsupportedFormat;
    // Each term is the lists that hold it, as the bytes that came; [GalleryListMath] puts them together.
    final included = <List<Uint8List>>[];
    final excluded = <Uint8List>[];
    for (final token in tokens) {
      final isExcluded = token.startsWith('-');
      final term = (isExcluded ? token.substring(1) : token).replaceAll('_', ' ');
      if (term.isEmpty) throw ContentError.invalidQuery;
      final Uint8List ids;
      final colon = term.indexOf(':');
      if (colon >= 0) {
        final value = term.substring(colon + 1);
        if (value.isEmpty) throw ContentError.invalidQuery;
        // `list` already put the terms in this website's words.
        final field = SiteTerms.field(term.substring(0, colon), MangaBackend.indexed);
        if (field == null) throw ContentError.invalidQuery;
        final String path;
        if (field == 'language') {
          path = 'index-${_segment(value)}.nozomi';
        } else if (field == 'female' || field == 'male') {
          path = 'tag/${_segment('$field:$value')}-all.nozomi';
        } else {
          path = '$field/${_segment(value)}-all.nozomi';
        }
        ids = await _fullList(path);
      } else {
        ids = await _keyword(term, version);
      }
      if (isExcluded) {
        excluded.add(ids);
      } else {
        included.add([ids]);
      }
    }
    final artist = query.artist;
    if (artist != null) included.add([await _fullList('artist/${_segment(artist)}-all.nozomi')]);
    if (query.language != 'all' || included.isEmpty) {
      included.add([
        await _fullList('index-${query.language}.nozomi'),
        if (query.language != 'all' && query.allowsLanguageExceptions)
          for (final type in _visualTypes) await _fullList('type/$type-all.nozomi'),
      ]);
    }
    final order = ranking == null ? null : await _fullList(ranking);
    final site = MangaUrls.home;
    final result = await PerfTrace.span('list search', () => GalleryListMath.combine(included: included, excluded: excluded, ranking: order));
    if (MangaUrls.home != site) throw const CancellationError();
    if (result == null) throw ContentError.invalidResponse;
    return result;
  }

  Future<List<int>> _indexPrefix(String path, int count, {bool optional = false}) async {
    final site = MangaUrls.home;
    var prefix = _indexPrefixes[path] ?? _IndexPrefix();
    if (DateTime.now().difference(prefix.created) > const Duration(seconds: 300)) prefix = _IndexPrefix();
    if (!prefix.more || prefix.ids.length >= count) return prefix.ids;
    final range = (prefix.ids.length * 4, count * 4);
    try {
      final result = await transport.getData(path, limit: range.$2 - range.$1, range: range);
      if (result.response.statusCode == 416) {
        prefix.more = false;
      } else {
        final total = validateRange(result.response, start: range.$1, received: result.data.length);
        prefix.ids.addAll(BinaryCursor.ids(result.data));
        prefix.more = prefix.ids.length * 4 < total;
      }
    } on ContentError catch (error) {
      if (!(optional && error.isUnavailable(404))) rethrow;
      prefix.more = false;
    }
    if (MangaUrls.home != site) throw const CancellationError();
    _storeIndex(prefix, path);
    return prefix.ids;
  }

  void _storeIndex(_IndexPrefix prefix, String path) {
    _indexPrefixes[path] = prefix;
    while (_indexPrefixes.length > 16 || _indexPrefixes.values.fold(0, (sum, value) => sum + value.ids.length) > 2000000) {
      final others = _indexPrefixes.entries.where((entry) => entry.key != path).toList();
      if (others.isEmpty) break;
      _indexPrefixes.remove(others.reduce((a, b) => a.value.created.isBefore(b.value.created) ? a : b).key);
    }
  }

  /// A whole list file, as the bytes that came: four for each work. Kept for five minutes, a few files at a time.
  Future<Uint8List> _fullList(String path) async {
    final site = MangaUrls.home;
    final kept = _wholeLists.remove(path);
    if (kept != null && DateTime.now().difference(kept.$2) < const Duration(seconds: 300)) {
      _wholeLists[path] = kept;
      return kept.$1;
    }
    try {
      final result = await transport.getData(path, limit: 8000000);
      if (MangaUrls.home != site) throw const CancellationError();
      if (result.response.statusCode != 200 || result.data.length % 4 != 0) throw ContentError.invalidResponse;
      _wholeLists[path] = (result.data, DateTime.now());
      while (_wholeLists.length > 12 || _wholeLists.values.fold(0, (sum, value) => sum + value.$1.length) > 24000000) {
        if (_wholeLists.length == 1) break;
        _wholeLists.remove(_wholeLists.keys.first);
      }
      return result.data;
    } on ContentError catch (error) {
      if (error.isUnavailable(404)) return Uint8List(0);
      rethrow;
    }
  }

  Future<Uint8List> _keyword(String term, String version) async {
    final key = sha256.convert(utf8.encode(term)).bytes.sublist(0, 4);
    var address = 0;
    final visited = <int>{};
    for (var step = 0; step < 32; step++) {
      if (!visited.add(address) || address > (1 << 62) - 464) throw ContentError.invalidResponse;
      final node = SearchIndexNode(await _readRange('galleriesindex/galleries.$version.index', (address, address + 464)));
      if (node.keys.isEmpty) return Uint8List(0);
      var position = 0;
      while (position < node.keys.length && _precedes(node.keys[position], key)) {
        position += 1;
      }
      if (position < node.keys.length && _equal(node.keys[position], key)) {
        final location = node.locations[position];
        if (location.$2 < 4 || location.$2 > 8000000 || location.$1 > (1 << 62) - location.$2) throw ContentError.tooLarge;
        final data = await _readRange('galleriesindex/galleries.$version.data', (location.$1, location.$1 + location.$2));
        final reader = BinaryCursor(data);
        final count = reader.u32();
        if (count > 2000000 || data.length != 4 + count * 4) throw ContentError.invalidResponse;
        return Uint8List.sublistView(data, 4);
      }
      if (position >= node.children.length) throw ContentError.invalidResponse;
      address = node.children[position];
      if (address == 0) return Uint8List(0);
    }
    throw ContentError.invalidResponse;
  }

  static bool _precedes(List<int> a, List<int> b) {
    for (var index = 0; index < a.length && index < b.length; index++) {
      if (a[index] != b[index]) return a[index] < b[index];
    }
    return a.length < b.length;
  }

  static bool _equal(List<int> a, List<int> b) => a.length == b.length && !_precedes(a, b) && !_precedes(b, a);

  Future<Uint8List> _readRange(String path, (int, int) range) async {
    final result = await transport.getData(path, limit: range.$2 - range.$1, range: range);
    validateRange(result.response, start: range.$1, received: result.data.length);
    if (result.data.length != range.$2 - range.$1) throw ContentError.invalidResponse;
    return result.data;
  }

  static int validateRange(ContentResponse response, {required int start, required int received}) {
    final header = response.header('content-range');
    if (response.statusCode != 206 || received <= 0 || header == null || !RegExp(r'^bytes [0-9]+-[0-9]+/[0-9]+$').hasMatch(header)) {
      throw ContentError.invalidResponse;
    }
    final parts = header.substring(6).split(RegExp('[-/]')).map(int.tryParse).nonNulls.toList();
    if (parts.length != 3 || parts[0] != start || parts[1] < start || parts[1] >= parts[2] || parts[1] - start + 1 != received) {
      throw ContentError.invalidResponse;
    }
    return parts[2];
  }

  static String _segment(String value) => ContentURL.alphanumerics(value, extra: '-_');
}

class BinaryCursor {
  BinaryCursor(this.data);
  final Uint8List data;
  int offset = 0;

  Uint8List bytes(int count) {
    if (count < 0 || offset > data.length || count > data.length - offset) throw ContentError.invalidResponse;
    final result = Uint8List.sublistView(data, offset, offset + count);
    offset += count;
    return result;
  }

  int u32() => bytes(4).fold(0, (value, byte) => (value << 8) | byte);

  int u64() {
    final value = bytes(8);
    // A value past the signed range would not fit an address.
    if (value[0] >= 0x80) throw ContentError.invalidResponse;
    return value.fold(0, (result, byte) => (result << 8) | byte);
  }

  static List<int> ids(Uint8List data) {
    if (data.length % 4 != 0) throw ContentError.invalidResponse;
    final view = ByteData.sublistView(data);
    final result = List<int>.filled(data.length ~/ 4, 0);
    for (var index = 0; index < result.length; index++) {
      final value = view.getUint32(index * 4);
      if (value == 0) throw ContentError.invalidResponse;
      result[index] = value;
    }
    return result;
  }
}

class SearchIndexNode {
  SearchIndexNode._(this.keys, this.locations, this.children);

  final List<Uint8List> keys;
  final List<(int, int)> locations;
  final List<int> children;

  factory SearchIndexNode(Uint8List data) {
    final reader = BinaryCursor(data);
    final count = reader.u32();
    if (count > 16) throw ContentError.invalidResponse;
    final keys = [
      for (var index = 0; index < count; index++)
        () {
          final length = reader.u32();
          if (length != 4) throw ContentError.unsupportedFormat;
          return reader.bytes(length);
        }(),
    ];
    if (reader.u32() != count) throw ContentError.invalidResponse;
    final locations = [for (var index = 0; index < count; index++) (reader.u64(), reader.u32())];
    final children = [for (var index = 0; index < 17; index++) reader.u64()];
    return SearchIndexNode._(keys, locations, children);
  }
}
