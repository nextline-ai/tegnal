import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../support/swift_json.dart';
import 'content_errors.dart';
import 'content_transport.dart';
import 'content_url.dart';
import 'gallery_content.dart';
import 'keyed_catalog_source.dart';
import 'keyed_work_extras.dart';
import 'manga_urls.dart';
import 'site_account.dart';

/// A bounded cache that forgets its oldest entry first, like `NSCache` with a count limit.
class BoundedCache<K, V> {
  BoundedCache(this.limit);
  final int limit;
  final _values = <K, V>{};

  V? operator [](K key) => _values[key];

  void operator []=(K key, V value) {
    _values.remove(key);
    _values[key] = value;
    while (_values.length > limit) {
      _values.remove(_values.keys.first);
    }
  }

  void remove(K key) => _values.remove(key);
  void clear() => _values.clear();
}

class _ResultRow {
  const _ResultRow(this.id, this.views);
  final int id;
  final int views;
}

class _FilterLane {
  _FilterLane({required this.visual});
  final bool visual;
  final pending = <_ResultRow>[];
  int? nextID;
  int? nextViews;
  bool more = true;
}

/// Popular: the rankings read one after another, and where it is in them.
class _PopularRun {
  int stage = 0;
  int stageOffset = 0;
  final ids = <int>[];
  final created = DateTime.now();
}

class _Feed {
  _Feed({required this.offset});
  final lanes = <_FilterLane>[];
  final ids = <int>[];
  int? nextID;
  int? nextViews;
  bool more = true;
  bool started = false;
  final int offset;
  final created = DateTime.now();
}

/// A numeric catalog with JSON search results and an embedded page manifest.
/// Only endpoint shapes and response fields identify this protocol.
class DocumentCatalogSource {
  DocumentCatalogSource(this.transport);

  final ContentTransport transport;
  String _site = '';
  final _feeds = <GalleryQuery, _Feed>{};
  final _popularRuns = <GalleryQuery, _PopularRun>{};
  final _documents = <int, (NativeGallery, DateTime)>{};

  /// The rankings Popular reads in turn: what is read most among the works posted today, then this
  /// week, month and year, then of all time, so a language with few works posted today (Korean: 23
  /// on 2026-12-06) goes on with the week's instead of ending.
  static const popularStages = [GallerySort.today, GallerySort.week, GallerySort.month, GallerySort.year, GallerySort.allTime];
  final _previews = BoundedCache<String, NativeGallery>(512);
  static const _visualCategories = {3, 4, 6};

  NativeGallery? cachedPreview(int id) => _previews['${MangaUrls.home}#$id'];

  void _prepare(String requestedSite) {
    if (requestedSite != MangaUrls.home) throw const CancellationError();
    if (_site != requestedSite) {
      _site = requestedSite;
      _feeds.clear();
      _popularRuns.clear();
      _documents.clear();
      _previews.clear();
    }
  }

  Future<NativeGallery> gallery(int id, {required String site, bool force = false}) async {
    _prepare(site);
    final cached = _documents[id];
    if (!force && cached != null && DateTime.now().difference(cached.$2) < const Duration(seconds: 180)) return cached.$1;
    final url = id > 0 ? ContentURL.parse('${site}r/$id') : null;
    if (url == null) throw ContentError.invalidQuery;
    final result = await transport.get(url, limit: 4000000);
    _prepare(site);
    // A members-only host sends a signed-out visitor to its sign-in page instead of the work.
    final head = result.data.length > 200000 ? result.data.sublist(0, 200000) : result.data;
    if (KeyedCatalogSource.asksForSignIn(utf8.decode(head, allowMalformed: true))) throw ContentError.signInRequired;
    final gallery = parseGallery(result.data, id, site: site);
    MangaUrls.registerMedia([
      for (final page in gallery.pages) ...[?page.imageURL, ?page.thumbnailURL],
    ], site: site);
    if (_documents.length >= 128) {
      final oldest = _documents.entries.reduce((a, b) => a.value.$2.isBefore(b.value.$2) ? a : b).key;
      _documents.remove(oldest);
    }
    _documents[id] = (gallery, DateTime.now());
    _previews['$site#$id'] = gallery;
    return gallery;
  }

  Future<Uint8List> image(GalleryPage page, {required int galleryID, required bool thumbnail, required String site}) async {
    _prepare(site);
    var current = page;
    final cached = _documents[galleryID]?.$1;
    final index = page.index;
    if (cached != null && index != null && index >= 0 && index < cached.pages.length) current = cached.pages[index];
    for (var attempt = 0; attempt < 2; attempt++) {
      // A missing thumbnail must never silently download a reader-sized image.
      final candidate = thumbnail ? current.thumbnailURL : current.imageURL;
      if (attempt > 0 || current.sourceSite != site || candidate == null || expired(candidate)) {
        final document = await gallery(galleryID, site: site, force: true);
        if (index == null || index < 0 || index >= document.pages.length) throw ContentError.invalidResponse;
        current = document.pages[index];
      }
      final url = thumbnail ? current.thumbnailURL : current.imageURL;
      if (url == null) throw ContentError.invalidResponse;
      try {
        final result = await transport.get(url, limit: thumbnail ? 2000000 : 24000000, galleryID: galleryID);
        _prepare(site);
        if (!(result.response.mimeType?.startsWith('image/') ?? false) || result.data.length <= 32) throw ContentError.unsupportedFormat;
        return result.data;
      } on ContentError catch (error) {
        if (attempt == 0 && (error.isUnavailable(403) || error.isUnavailable(404) || error.isUnavailable(410))) continue;
        rethrow;
      }
    }
    throw ContentError.invalidResponse;
  }

  static List<Map<String, Object?>> _rows(List<int> data) {
    final Object? rows;
    try {
      rows = jsonDecode(utf8.decode(data));
    } on FormatException {
      throw ContentError.invalidResponse;
    }
    if (rows is! List || rows.length > 100 || rows.any((row) => row is! Map)) throw ContentError.invalidResponse;
    return [for (final row in rows) (row as Map).cast<String, Object?>()];
  }

  static int? _int(Object? value) => value is num
      ? value.toInt()
      : value is bool
      ? (value ? 1 : 0)
      : null;

  Future<GalleryBatch> list(GalleryQuery query, {required int offset, required int count, required String site}) async {
    _prepare(site);
    if (query.sort == GallerySort.popular) return _popularList(query, offset: offset, count: count, site: site);
    if (query.language != 'all' && query.allowsLanguageExceptions) return _listIncludingVisualCollections(query, offset: offset, count: count, site: site);
    var feed = _feeds[query] ?? _Feed(offset: offset);
    if (offset < feed.offset || offset > feed.offset + feed.ids.length || DateTime.now().difference(feed.created) > const Duration(seconds: 300)) {
      feed = _Feed(offset: offset);
    }
    final target = offset - feed.offset + count;
    final excluded = exclusions(query);
    var requests = 0;
    while (feed.ids.length < target && feed.more) {
      if (requests >= 8) {
        // Heavy exclusions show what was found rather than an error.
        if (feed.ids.length > offset - feed.offset) break;
        throw ContentError.invalidResponse;
      }
      final url = searchURL(query, site: site, offset: feed.started ? null : offset, nextID: feed.nextID, nextViews: feed.nextViews);
      final result = await transport.get(url, limit: 2000000);
      _prepare(site);
      final rows = _rows(result.data);
      rememberKeys(rows);
      final oldCursor = feed.nextID;
      final seen = feed.ids.toSet();
      for (final row in rows) {
        final id = _int(row['id']);
        if (id == null || id <= 0) throw ContentError.invalidResponse;
        if ((_int(row['blocked']) ?? 0) != 0 || _excludes(row, id, excluded)) continue;
        if (seen.add(id)) feed.ids.add(id);
        final preview = _preview(row, site);
        if (preview != null) _previews['$site#$id'] = preview;
      }
      feed.nextID = rows.isEmpty ? null : _int(rows.last['id']);
      feed.nextViews = query.sort == GallerySort.latest || rows.isEmpty ? null : _int(rows.last['views']);
      // Whatever its page size, the list goes on while a page has rows and moves the cursor.
      feed.more = rows.isNotEmpty && feed.nextID != oldCursor;
      feed.started = true;
      requests += 1;
    }
    _prepare(site);
    _storeFeed(query, feed);
    final start = offset - feed.offset;
    return GalleryBatch(ids: feed.ids.skip(start).take(count).toList(), hasMore: feed.more || feed.ids.length > start + count);
  }

  void _storeFeed(GalleryQuery query, _Feed feed) {
    if (_feeds.length >= 16 && !_feeds.containsKey(query)) {
      final oldest = _feeds.entries.reduce((a, b) => a.value.created.isBefore(b.value.created) ? a : b).key;
      _feeds.remove(oldest);
    }
    _feeds[query] = feed;
  }

  /// Popular: each ranking of [popularStages] in turn, read a page at a time as the list scrolls,
  /// leaving out works an earlier ranking showed. Only the next ranking's first page is read when one
  /// runs out, so it costs what scrolling on would.
  Future<GalleryBatch> _popularList(GalleryQuery query, {required int offset, required int count, required String site}) async {
    var run = _popularRuns[query] ?? _PopularRun();
    if (offset == 0 || DateTime.now().difference(run.created) > const Duration(seconds: 300)) run = _PopularRun();
    final seen = run.ids.toSet();
    var reads = 0;
    while (run.ids.length < offset + count && run.stage < popularStages.length && reads < 6) {
      final batch = await list(query.copyWith(sort: popularStages[run.stage]), offset: run.stageOffset, count: 50, site: site);
      run.stageOffset += batch.ids.length;
      for (final id in batch.ids) {
        if (seen.add(id)) run.ids.add(id);
      }
      if (!batch.hasMore || batch.ids.isEmpty) {
        run.stage += 1;
        run.stageOffset = 0;
      }
      reads += 1;
    }
    _prepare(site);
    if (_popularRuns.length >= 8 && !_popularRuns.containsKey(query)) {
      final oldest = _popularRuns.entries.reduce((a, b) => a.value.created.isBefore(b.value.created) ? a : b).key;
      _popularRuns.remove(oldest);
    }
    _popularRuns[query] = run;
    final more = run.stage < popularStages.length;
    return GalleryBatch(ids: run.ids.skip(offset).take(count).toList(), hasMore: more || run.ids.length > offset + count);
  }

  Future<GalleryBatch> _listIncludingVisualCollections(GalleryQuery query, {required int offset, required int count, required String site}) async {
    var feed = _feeds[query] ?? _Feed(offset: 0);
    if (offset < feed.offset || DateTime.now().difference(feed.created) > const Duration(seconds: 300)) feed = _Feed(offset: 0);
    if (feed.lanes.isEmpty) feed.lanes.addAll([_FilterLane(visual: false), _FilterLane(visual: true)]);
    final target = offset + count;
    final selected = selectedCategories(query);
    final excluded = exclusions(query);
    final seen = feed.ids.toSet();
    var requests = 0;
    while (feed.ids.length < target) {
      for (final lane in feed.lanes) {
        if (lane.pending.isNotEmpty || !lane.more) continue;
        final categories = lane.visual ? selected.intersection(_visualCategories) : selected.difference(_visualCategories);
        if (categories.isEmpty) {
          lane.more = false;
          continue;
        }
        if (requests >= 20) break;
        final remote = lane.visual ? query.copyWith(language: 'all') : query;
        final oldCursor = lane.nextID;
        final url = searchURL(remote, site: site, nextID: oldCursor, nextViews: lane.nextViews, restrictCategories: categories);
        final result = await transport.get(url, limit: 2000000);
        _prepare(site);
        final rows = _rows(result.data);
        rememberKeys(rows);
        for (final row in rows) {
          final id = _int(row['id']);
          if (id == null || id <= 0) throw ContentError.invalidResponse;
          if ((_int(row['blocked']) ?? 0) != 0) continue;
          final category = _int(row['category']) ?? 0;
          if (!categories.contains(category) || _excludes(row, id, excluded)) continue;
          lane.pending.add(_ResultRow(id, _int(row['views']) ?? 0));
          final preview = _preview(row, site);
          if (preview != null) _previews['$site#$id'] = preview;
        }
        lane.nextID = rows.isEmpty ? null : _int(rows.last['id']);
        lane.nextViews = query.sort == GallerySort.latest || rows.isEmpty ? null : _int(rows.last['views']);
        lane.more = rows.isNotEmpty && lane.nextID != oldCursor;
        requests += 1;
      }
      // A lane must have a head or be exhausted before merging the next rank.
      if (feed.lanes.any((lane) => lane.pending.isEmpty && lane.more)) {
        if (requests >= 20) break;
        continue;
      }
      final available = feed.lanes.where((lane) => lane.pending.isNotEmpty).toList();
      if (available.isEmpty) break;
      var chosen = available.first;
      for (final lane in available.skip(1)) {
        final first = chosen.pending.first, second = lane.pending.first;
        final ascending = query.sort == GallerySort.latest || first.views == second.views ? first.id < second.id : first.views < second.views;
        if (ascending) chosen = lane;
      }
      final next = chosen.pending.removeAt(0);
      if (seen.add(next.id)) feed.ids.add(next.id);
    }
    _prepare(site);
    feed.more = feed.lanes.any((lane) => lane.more || lane.pending.isNotEmpty);
    _storeFeed(query, feed);
    return GalleryBatch(ids: feed.ids.skip(offset).take(count).toList(), hasMore: feed.more || feed.ids.length > target);
  }

  Future<List<TagSuggestion>> suggestions(String token, {required String site}) async {
    _prepare(site);
    final context = TagCompletionContext.parse(token);
    if (context == null) return [];
    final url = ContentURL.withQueryItems('${site}ajax/search-tags', [('search', _remoteTerm(context.token))]);
    final result = await transport.get(url, limit: 64000);
    _prepare(site);
    final Object? values;
    try {
      values = jsonDecode(utf8.decode(result.data));
    } on FormatException {
      throw ContentError.invalidResponse;
    }
    if (values is! List || values.length > 100 || values.any((value) => value is! String)) throw ContentError.invalidResponse;
    return [
      for (final value in values.cast<String>())
        if (swiftSplit(value, (character) => character == ':', maxSplits: 1) case [final namespace, final name]
            when TagSuggestion.namespaces.contains(_localNamespace(namespace)))
          TagSuggestion(namespace: _localNamespace(namespace), name: name),
    ];
  }

  /// The furthest a list request may start; a page jump goes no further.
  static const maximumOffset = 5000;

  /// How far back a ranking counts posted works; null for all time.
  static int? postedWithinDays(GallerySort sort) => switch (sort) {
    GallerySort.today => 1,
    GallerySort.week => 7,
    GallerySort.month => 30,
    GallerySort.year => 365,
    GallerySort.latest || GallerySort.allTime || GallerySort.watched || GallerySort.rated || GallerySort.popular => null,
  };

  static Uri searchURL(GalleryQuery query, {required String site, int? offset, int? nextID, int? nextViews, DateTime? now, Set<int>? restrictCategories}) {
    final terms = splitWhitespace(query.text).where((term) => !term.startsWith('-')).map(_remoteTerm).toList();
    if (query.language != 'all') terms.add('language:${query.language}');
    final artist = query.artist;
    if (artist != null) terms.add('artist:${artist.replaceAll(' ', '_')}');
    var categories = selectedCategories(query);
    if (restrictCategories != null) categories = categories.intersection(restrictCategories);
    terms.removeWhere((term) => term.startsWith('type:'));
    final items = <(String, String?)>[('search', terms.join(' ')), ('sort', query.sort == GallerySort.latest ? 'id_desc' : 'popular')];
    if (categories.length != 11) items.add(('categories', (categories.toList()..sort()).join(',')));
    // A ranking counts the works posted since a time, in whole seconds since 1970 as the site's own date filter sends
    // it (a written date is ignored, which ranked every time period as all time); all time sends none.
    final days = postedWithinDays(query.sort);
    if (query.sort != GallerySort.latest && days != null) {
      final seconds = (now ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000;
      items.add(('start-date', '${seconds - days * 86400}'));
    }
    if (nextID != null) {
      items.add((nextViews == null ? 'next-id' : 'next-views-id', '$nextID'));
      if (nextViews != null) items.add(('next-views', '$nextViews'));
    } else if (offset != null && offset > 0) {
      if (offset > maximumOffset) throw ContentError.invalidQuery;
      items.add(('offset', '$offset'));
    }
    return ContentURL.withQueryItems('${site}ajax/search', items);
  }

  static Set<int> selectedCategories(GalleryQuery query) {
    final terms = splitWhitespace(query.text);
    final categories = terms.any((term) => term.startsWith('type:')) ? <int>{} : {for (var category = 1; category <= 11; category++) category};
    for (final term in terms.where((term) => term.startsWith('type:') || term.startsWith('-type:'))) {
      final name = swiftSplit(term, (character) => character == ':', maxSplits: 1).lastOrNull ?? '';
      final category = _categoryNames.entries.where((entry) => entry.value == name).firstOrNull?.key;
      if (category == null) throw ContentError.invalidQuery;
      if (term.startsWith('-')) {
        categories.remove(category);
      } else {
        categories.add(category);
      }
    }
    return categories;
  }

  /// Rows carry the key the account-based catalog opens the same work with. Every connected
  /// catalog numbers works the same way, so the key spares that catalog a search for the number;
  /// one it doesn't accept is looked up again there.
  static void rememberKeys(List<Map<String, Object?>> rows) {
    GalleryKeys.shared.rememberAll([
      for (final row in rows)
        if ((_int(row['id']), row['token']) case (final id?, final String token) when id > 0) (id, token),
    ]);
  }

  static NativeGallery parseGallery(List<int> data, int id, {required String site}) {
    final object = embeddedObject(data, 'gallery');
    rememberKeys([object]);
    final files = object['files'];
    if (_int(object['id']) != id || files is! List || files.isEmpty || files.length > 10000 || files.any((file) => file is! Map)) {
      throw ContentError.invalidResponse;
    }
    if ((_int(object['blocked']) ?? 0) != 0) throw const ContentError.unavailable(403);
    final pages = <GalleryPage>[];
    for (final (index, file) in files.cast<Map>().indexed) {
      final image = file['image'];
      final value = image is Map ? image['url'] : null;
      final url = value is String ? ContentURL.parse(value) : null;
      final name = file['name'];
      if (image is! Map || url == null || !safeMediaURL(url) || name is! String) throw ContentError.unsupportedFormat;
      final thumbnail = file['thumbnail'];
      final preview = thumbnail is Map && thumbnail['url'] is String ? ContentURL.parse(thumbnail['url'] as String) : null;
      final identity = file['id'] is String ? file['id'] as String : '$id:$index:$name';
      pages.add(
        GalleryPage(
          hash: sha256.convert(utf8.encode('$site#$identity')).toString(),
          name: name,
          width: _int(image['width']) ?? 0,
          height: _int(image['height']) ?? 0,
          hasAVIF: false,
          imageURL: url,
          thumbnailURL: preview != null && safeMediaURL(preview) ? preview : null,
          index: index,
          sourceSite: site,
        ),
      );
    }
    return _metadata(object, id, pages);
  }

  // MARK: Account lists

  /// The signed-in account's favorite lists, from its favorites page: each list's name and the
  /// works it holds. One work can be in several lists.
  Future<AccountFavorites> favoriteLists({required String site}) async {
    _prepare(site);
    // Without the account the website shows a guest's page, whose empty lists say nothing.
    final host = ContentURL.parse(site)?.host.toLowerCase();
    if (host == null || host.isEmpty || !SiteAccount.isSignedInAt(host)) throw ContentError.signInRequired;
    final url = ContentURL.parse('${site}favorites');
    if (url == null) throw ContentError.invalidQuery;
    final result = await transport.get(url, limit: 8000000);
    _prepare(site);
    final head = result.data.length > 200000 ? result.data.sublist(0, 200000) : result.data;
    if (KeyedCatalogSource.asksForSignIn(utf8.decode(head, allowMalformed: true))) throw ContentError.signInRequired;
    final favorites = favoriteListsIn(result.data);
    // A page with no list at all is a guest's or a broken one: an account keeps at least its own.
    return favorites.categories.isEmpty ? favorites.withComplete(false) : favorites;
  }

  static AccountFavorites favoriteListsIn(List<int> data) {
    final rows = embeddedValue(data, 'favorites', opening: '[');
    if (rows is! List) throw ContentError.invalidResponse;
    final categories = <FavoriteCategory>[];
    final members = <int, Set<int>>{};
    for (final row in rows.whereType<Map<String, Object?>>()) {
      final id = _int(row['id']);
      if (id == null || id <= 0) continue;
      final works = <int>[
        for (final entry in (row['galleries'] is List ? row['galleries'] as List : const []))
          if (_int(entry is Map ? entry['id'] : entry) case final work? when work > 0) work,
      ];
      final name = (row['name'] is String ? row['name'] as String : '').trim();
      categories.add(FavoriteCategory(id: id, name: name.isEmpty ? 'fav:$id' : name, count: works.length));
      for (final work in works) {
        (members[work] ??= {}).add(id);
      }
    }
    categories.sort((a, b) => a.id.compareTo(b.id));
    return AccountFavorites(categories: categories, members: members, exclusive: false);
  }

  /// Adds a work to one of the account's lists, or takes it out, as the list checkboxes on the
  /// website's pages do.
  Future<void> setFavorite(int id, {required int list, required bool adds, required String site}) async {
    _prepare(site);
    final host = ContentURL.parse(site)?.host.toLowerCase();
    final url = ContentURL.parse(site + (adds ? 'ajax/favorite-add-gallery' : 'ajax/favorite-remove-gallery'));
    if (id <= 0 || list <= 0 || host == null || url == null) throw ContentError.invalidQuery;
    if (!SiteAccount.isSignedInAt(host)) throw ContentError.signInRequired;
    // The pages send back the token the website keeps in a cookie; a page visit sets it again.
    var token = _formToken(host);
    if (token == null) {
      await favoriteLists(site: site);
      token = _formToken(host);
    }
    if (token == null) throw ContentError.signInRequired;
    final form = 'csrf=${Uri.encodeQueryComponent(token)}&favoriteId=$list&galleryId=$id';
    final result = await transport.post(url, body: utf8.encode(form), contentType: 'application/x-www-form-urlencoded; charset=UTF-8', limit: 200000);
    _prepare(site);
    Object? answer;
    try {
      answer = jsonDecode(utf8.decode(result.data, allowMalformed: true));
    } on FormatException {
      final head = result.data.length > 200000 ? result.data.sublist(0, 200000) : result.data;
      if (KeyedCatalogSource.asksForSignIn(utf8.decode(head, allowMalformed: true))) throw ContentError.signInRequired;
      throw ContentError.invalidResponse;
    }
    if (answer is! Map || _int(answer['success']) != 1) throw const ContentError.unavailable(422);
  }

  static String? _formToken(String host) {
    for (final MapEntry(:key, :value) in SiteAccount.cookies(host).entries) {
      if (key.toLowerCase().endsWith('csrf_token') && value.isNotEmpty) return value;
    }
    return null;
  }

  /// Extract one JSON object, respecting quoted braces and escaped quotes.
  static Map<String, Object?> embeddedObject(List<int> data, String name) {
    final object = embeddedValue(data, name, opening: '{');
    if (object is Map<String, Object?>) return object;
    throw ContentError.invalidResponse;
  }

  /// Extract one JSON object or array a page assigns to a variable, respecting quoted brackets and
  /// escaped quotes.
  static Object? embeddedValue(List<int> data, String name, {required String opening}) {
    final closing = opening == '[' ? ']' : '}';
    if (data.length > 8000000) throw ContentError.unsupportedFormat;
    final String text;
    try {
      text = utf8.decode(data);
    } on FormatException {
      throw ContentError.unsupportedFormat;
    }
    final assignment = RegExp('\\b(?:const|let|var)\\s+${RegExp.escape(name)}\\s*=\\s*${RegExp.escape(opening)}').firstMatch(text);
    if (assignment == null) throw ContentError.unsupportedFormat;
    final start = assignment.end - 1;
    var depth = 0;
    var quoted = false, escaped = false;
    for (var index = start; index < text.length; index++) {
      final character = text[index];
      if (quoted) {
        if (escaped) {
          escaped = false;
        } else if (character == r'\') {
          escaped = true;
        } else if (character == '"') {
          quoted = false;
        }
      } else if (character == '"') {
        quoted = true;
      } else if (character == opening) {
        depth += 1;
      } else if (character == closing) {
        depth -= 1;
        if (depth == 0) {
          try {
            return jsonDecode(text.substring(start, index + 1));
          } on FormatException {
            // Reported below.
          }
          throw ContentError.invalidResponse;
        }
      }
    }
    throw ContentError.invalidResponse;
  }

  static NativeGallery? _preview(Map<String, Object?> object, String site) {
    final id = _int(object['id']);
    final base = MangaUrls.preferences.string('manga.resolved_preview_base');
    final ext = object['thumb_extension'];
    if (id == null || id <= 0 || base == null || ext is! String || !['jpg', 'jpeg', 'png', 'webp', 'avif'].contains(ext)) return null;
    final url = ContentURL.parse('$base/${id ~/ 1000000}/${(id % 1000000) ~/ 1000}/${id % 1000}.$ext');
    if (url == null || !safeMediaURL(url)) return null;
    final page = GalleryPage(
      hash: sha256.convert(utf8.encode('$site#preview:$id')).toString(),
      name: 'preview',
      width: 0,
      height: 0,
      hasAVIF: false,
      imageURL: url,
      thumbnailURL: url,
      index: 0,
      sourceSite: site,
    );
    final filecount = _int(object['filecount']) ?? 0;
    return _metadata(object, id, [page]).copyWith(pageCount: filecount.clamp(0, 10000));
  }

  static const _categoryNames = {
    1: 'doujinshi',
    2: 'manga',
    3: 'artistcg',
    4: 'gamecg',
    5: 'western',
    6: 'imageset',
    7: 'non-h',
    8: 'cosplay',
    9: 'photo',
    10: 'misc',
    11: 'private',
  };

  static NativeGallery _metadata(Map<String, Object?> object, int id, List<GalleryPage> pages) {
    final tags = object['tags'];
    final pairs = <List<String>>[
      if (tags is List)
        for (final item in tags)
          if (item is Map && item['tag'] is List && (item['tag'] as List).length == 2 && (item['tag'] as List).every((part) => part is String))
            (item['tag'] as List).cast<String>(),
    ];
    final languages = [
      for (final pair in pairs)
        if (pair[0] == 'language') pair[1],
    ];
    final language = languages.where((value) => !_languageQualifiers.contains(value)).firstOrNull ?? '';
    final category = _int(object['category']) ?? 0;
    return NativeGallery(
      id: id,
      title: NativeGallery.decodeEntities(title(object, id, language: language, translated: languages.contains('translated'))),
      artists: [
        for (final pair in pairs)
          if (pair[0] == 'artist') pair[1],
      ],
      language: language,
      type: _categoryNames[category] ?? '',
      tags: [
        for (final pair in pairs)
          if (pair[0] != 'language' && pair[0] != 'artist') '${_localNamespace(pair[0])}:${pair[1]}',
      ],
      pages: pages,
      uploader: NativeGallery.uploaderFrom(object['uploader']),
    );
  }

  static const _languageQualifiers = {'translated', 'rewrite'};

  /// The original-script title is kept even on translations, so it only leads for works still in Japanese.
  static String title(Map<String, Object?> object, int id, {required String language, required bool translated}) {
    final main = (object['title'] is String ? object['title'] as String : '').trim();
    final original = (object['title_jpn'] is String ? object['title_jpn'] as String : '').trim();
    final prefersOriginal = !translated && ['', 'japanese', 'speechless'].contains(language);
    return [prefersOriginal ? original : main, main, original].where((value) => value.isNotEmpty).firstOrNull ?? '$id';
  }

  static bool safeMediaURL(Uri url) {
    if (url.scheme != 'https' || !ContentURL.hasNoCredentials(url) || !ContentURL.usesDefaultPort(url)) return false;
    return _safeHost(url.host.toLowerCase());
  }

  /// Never an address inside the device's network.
  static bool _safeHost(String host) {
    if (!host.contains('.') || host.contains(':') || host == 'localhost') return false;
    if (host.endsWith('.local') || host.endsWith('.localhost') || host.endsWith('.internal')) return false;
    return host.split('.').where((label) => label.isNotEmpty).map(int.tryParse).nonNulls.length != 4;
  }

  static bool safeHostForKeyed(String host) => _safeHost(host);

  static bool expired(Uri url) {
    final value = ContentURL.queryValue(url, 'expires');
    final timestamp = value == null ? null : double.tryParse(value);
    if (timestamp == null) return false;
    return timestamp < DateTime.now().millisecondsSinceEpoch / 1000 + 30;
  }

  static String _localNamespace(String namespace) => switch (namespace) {
    'parody' => 'series',
    'other' => 'tag',
    _ => namespace,
  };

  static String _remoteTerm(String term) {
    if (term.startsWith('series:')) return 'parody:${term.substring(7)}';
    if (term.startsWith('tag:')) return 'other:${term.substring(4)}';
    return term;
  }

  /// The remote search reads a leading minus as part of an ordinary word, so
  /// exclusions stay out of the request and are checked on the returned rows.
  /// Categories are excluded in the request itself.
  static String exclusions(GalleryQuery query) => splitWhitespace(query.text).where((term) => term.startsWith('-') && !term.startsWith('-type:')).join(' ');

  static bool _excludes(Map<String, Object?> row, int id, String exclusions) => exclusions.isNotEmpty && _metadata(row, id, const []).isExcluded(exclusions);
}
