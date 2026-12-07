import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../support/l10n.dart';
import '../support/swift_json.dart';
import 'content_errors.dart';
import 'content_transport.dart';
import 'content_url.dart';
import 'document_catalog_source.dart';
import 'gallery_content.dart';
import 'keyed_work_extras.dart';
import 'manga_urls.dart';
import 'site_account.dart';

class _PagedFeed {
  _PagedFeed({required this.nextPage, required this.skip, required this.offset});
  final ids = <int>[];
  int nextPage;
  int skip;
  bool more = true;
  int? total;
  final int offset;
  final created = DateTime.now();
}

/// What is asked of the website, and what is checked on the rows it returns: the website reads
/// every term as required, so exclusions, several categories at once and languages stay here.
class PagedRequest {
  final terms = <String>[];
  String excluded = '';
  Set<String>? types;
  String? language;
  bool allowsVisualLanguages = false;

  /// Whether rows are left out here, so the website's count and page numbers no longer hold.
  /// A language is not counted: these catalogs carry one, and checking it rarely leaves a row out.
  bool get filters => excluded.isNotEmpty || types != null;

  bool excludes(NativeGallery work) {
    if (excluded.isNotEmpty && work.isExcluded(excluded)) return true;
    final types = this.types;
    if (types != null && !types.contains(work.type)) return true;
    final language = this.language;
    if (language != null && work.language.isNotEmpty && work.language != language) {
      return !(allowsVisualLanguages && PagedCatalogSource.visualTypes.contains(work.type));
    }
    return false;
  }
}

/// One saved entry of the account: a work, or a search the website keeps for it.
class PagedBookmark {
  const PagedBookmark({required this.id, this.work, this.search});
  final int id;
  final int? work;
  final String? search;

  @override
  bool operator ==(Object other) => other is PagedBookmark && other.id == id && other.work == work && other.search == search;
  @override
  int get hashCode => Object.hash(id, work, search);
}

/// The notice a paged catalog pins above its pages, where it points visitors to another website.
class PagedNotice {
  const PagedNotice({required this.title, required this.text, required this.link});
  final String title;
  final String text;

  /// The website the notice points to: its first link, as an address the app can connect.
  final Uri link;
  String get host => link.host.isEmpty ? link.toString() : link.host;

  @override
  bool operator ==(Object other) => other is PagedNotice && other.title == title && other.text == text && other.link == link;
  @override
  int get hashCode => Object.hash(title, text, link);
}

/// A numbered catalog behind a script-built website: its interface lists works a page at a time
/// (`list/N`), takes a search as a posted list of terms, and describes one work (`gallery/N`); a
/// second endpoint the website's bundle names gives a work's page images. Only endpoint shapes and
/// response fields identify this protocol.
class PagedCatalogSource {
  PagedCatalogSource(this.transport);

  /// Works on one page of the website's lists.
  static const pageSize = 15;
  final ContentTransport transport;
  String _site = '';
  final _feeds = <GalleryQuery, _PagedFeed>{};
  final _documents = <int, (NativeGallery, DateTime)>{};
  final _previews = BoundedCache<String, NativeGallery>(512);

  NativeGallery? cachedPreview(int id) => _previews['${MangaUrls.home}#$id'];

  void _prepare(String requestedSite) {
    if (requestedSite != MangaUrls.home) throw const CancellationError();
    if (_site != requestedSite) {
      _site = requestedSite;
      _feeds.clear();
      _documents.clear();
      _previews.clear();
    }
  }

  static Uri? get _interface {
    final host = MangaUrls.dataHost;
    return host.isEmpty ? null : ContentURL.parse('https://$host/');
  }

  static int? _int(Object? value) => value is num ? value.toInt() : null;

  // MARK: Lists

  Future<GalleryBatch> list(GalleryQuery query, {required int offset, required int count, required String site}) async {
    _prepare(site);
    final request = PagedCatalogSource.request(query);
    var feed = _feeds[query] ?? _feed(offset);
    if (offset < feed.offset || offset > feed.offset + feed.ids.length || DateTime.now().difference(feed.created) > const Duration(seconds: 300)) {
      feed = _feed(offset);
    }
    final target = offset - feed.offset + count;
    var requests = 0;
    while (feed.ids.length < target && feed.more) {
      // Heavy local filters show what was found rather than reading on and on.
      if (requests >= 8) break;
      final (rows, total) = await _page(request.terms, feed.nextPage);
      _prepare(site);
      if (!request.filters) feed.total = total;
      final seen = feed.ids.toSet();
      for (final (index, row) in rows.indexed) {
        final id = _int(row['id']);
        if (id == null || id <= 0) throw ContentError.invalidResponse;
        if (index < feed.skip) continue;
        final preview = PagedCatalogSource.preview(row, site: site);
        if (preview != null) {
          _previews['$site#$id'] = preview;
          if (request.excludes(preview)) continue;
        }
        if (seen.add(id)) feed.ids.add(id);
      }
      feed.skip = 0;
      feed.nextPage += 1;
      feed.more = rows.isNotEmpty && (feed.nextPage - 1) * pageSize < (total ?? 1 << 62);
      requests += 1;
    }
    _prepare(site);
    if (_feeds.length >= 16 && !_feeds.containsKey(query)) {
      _feeds.remove(_feeds.entries.reduce((a, b) => a.value.created.isBefore(b.value.created) ? a : b).key);
    }
    _feeds[query] = feed;
    final start = offset - feed.offset;
    return GalleryBatch(ids: feed.ids.skip(start).take(count).toList(), hasMore: feed.more || feed.ids.length > start + count, total: feed.total);
  }

  static _PagedFeed _feed(int offset) => _PagedFeed(nextPage: offset ~/ pageSize + 1, skip: offset % pageSize, offset: offset);

  /// One page of the website's list, or of a search when there are terms.
  Future<(List<Map<String, Object?>>, int?)> _page(List<String> terms, int page) async {
    final base = _interface;
    if (base == null) throw ContentError.invalidResponse;
    final ContentResult result;
    if (terms.isEmpty) {
      result = await transport.get(base.resolve('list/$page'), limit: 2000000);
    } else {
      final body = utf8.encode(jsonEncode({'search': terms, 'paging': page}));
      result = await transport.post(base.resolve('search'), body: body, contentType: 'application/json', limit: 2000000);
    }
    return parseList(result.data);
  }

  static (List<Map<String, Object?>>, int?) parseList(List<int> data) {
    final Object? object;
    try {
      object = jsonDecode(utf8.decode(data));
    } on FormatException {
      throw ContentError.invalidResponse;
    }
    final rows = object is Map ? object['list'] : null;
    if (rows is! List || rows.length > 100 || rows.any((row) => row is! Map)) throw ContentError.invalidResponse;
    return ([for (final row in rows) (row as Map).cast<String, Object?>()], _int((object as Map)['count']));
  }

  static const visualTypes = {'artistcg', 'gamecg', 'imageset'};

  static PagedRequest request(GalleryQuery query) {
    final request = PagedRequest();
    final tokens = splitWhitespace(query.text);
    if (tokens.length > GalleryQuery.maximumSearchTerms) throw const ContentError.tooManySearchTerms(GalleryQuery.maximumSearchTerms);
    final included = <String>[], removed = <String>{}, excluded = <String>[];
    for (final token in tokens) {
      if (token.startsWith('-type:')) {
        removed.add(_remoteType(token.substring(6)));
      } else if (token.startsWith('-')) {
        excluded.add(token);
      } else if (token.startsWith('type:')) {
        included.add(_remoteType(token.substring(5)));
      } else {
        request.terms.add(remoteTerm(token));
      }
    }
    final artist = query.artist;
    if (artist != null) request.terms.add('artist:${artist.replaceAll('_', ' ')}');
    request.excluded = excluded.join(' ');
    // One category is asked of the website; several, or some left out, are checked on the rows.
    if (included.length == 1 && removed.isEmpty) {
      request.terms.add('type:${included[0]}');
    } else if (included.isNotEmpty || removed.isNotEmpty) {
      final base = included.isEmpty ? categoryNames.values.toSet() : included.toSet();
      request.types = base.difference(removed).map(_localType).toSet();
    }
    // Recommended reads the whole list: these catalogs carry one language, so it is the one worth reading here, and
    // asking for another would leave the list empty.
    if (query.language != 'all' && query.language != GalleryQuery.recommended) {
      request.language = query.language;
      request.allowsVisualLanguages = query.allowsLanguageExceptions;
    }
    return request;
  }

  /// The website writes values with spaces, as tags read; searches in the app join words with `_`.
  static String remoteTerm(String term) {
    final value = term.replaceAll('_', ' ');
    if (value.startsWith('parody:')) return 'series:${value.substring(7)}';
    if (value.startsWith('other:')) return 'tag:${value.substring(6)}';
    return value;
  }

  static const categoryNames = {
    1: 'doujinshi',
    2: 'manga',
    3: 'artistcg',
    4: 'gamecg',
    5: 'western',
    6: 'imageset',
    7: 'nonh',
    8: 'cosplay',
    9: 'asianporn',
    10: 'misc',
    11: 'private',
  };

  static String _remoteType(String name) => switch (GalleryCategory.key(name)) {
    'non-h' || 'nonh' => 'nonh',
    'photo' => 'asianporn',
    final key => key,
  };

  static String _localType(String name) => switch (name) {
    'nonh' => 'non-h',
    'asianporn' => 'photo',
    _ => name,
  };

  // MARK: Works

  Future<NativeGallery> gallery(int id, {required String site, bool force = false}) async {
    _prepare(site);
    final cached = _documents[id];
    if (!force && cached != null && DateTime.now().difference(cached.$2) < const Duration(seconds: 180)) return cached.$1;
    final base = _interface;
    final pages = pagesURL(id);
    if (id <= 0 || base == null || pages == null) throw ContentError.invalidQuery;
    final results = await Future.wait([transport.get(base.resolve('gallery/$id'), limit: 400000), transport.get(pages, limit: 4000000, galleryID: id)]);
    _prepare(site);
    final gallery = parseGallery(info: results[0].data, files: results[1].data, id: id, site: site);
    MangaUrls.registerMedia([
      for (final page in gallery.pages) ...[?page.imageURL, ?page.thumbnailURL],
    ], site: site);
    if (_documents.length >= 128) {
      _documents.remove(_documents.entries.reduce((a, b) => a.value.$2.isBefore(b.value.$2) ? a : b).key);
    }
    _documents[id] = (gallery, DateTime.now());
    return gallery;
  }

  /// The address of a work's page list: what the website's bundle names, followed by the number.
  static Uri? pagesURL(int id) {
    final prefix = MangaUrls.preferences.string('manga.resolved_api');
    if (prefix == null || prefix.isEmpty) return null;
    return ContentURL.parse('$prefix$id');
  }

  static NativeGallery parseGallery({required List<int> info, required List<int> files, required int id, required String site, String? previewBase}) {
    final Object? object, rows;
    try {
      object = jsonDecode(utf8.decode(info));
      rows = jsonDecode(utf8.decode(files));
    } on FormatException {
      throw ContentError.invalidResponse;
    }
    if (object is! Map) throw ContentError.invalidResponse;
    // A number the website lacks comes back as an empty work numbered 0.
    if (_int(object['id']) != id) throw const ContentError.unavailable(404);
    if (rows is! List || rows.isEmpty || rows.length > 10000 || rows.any((row) => row is! Map)) throw const ContentError.unavailable(404);
    final base = previewBase ?? PagedCatalogSource.previewBase;
    final cover = base == null ? null : coverURL(id, base: base);
    final pages = <GalleryPage>[];
    for (final (index, file) in rows.cast<Map>().indexed) {
      final value = file['url'];
      final url = value is String ? ContentURL.parse(value) : null;
      if (url == null || !DocumentCatalogSource.safeMediaURL(url)) throw ContentError.unsupportedFormat;
      final name = file['name'] is String ? file['name'] as String : '${index + 1}';
      pages.add(
        GalleryPage(
          hash: sha256.convert(utf8.encode('$site#$id:$index:$name')).toString(),
          name: name,
          width: _int(file['width']) ?? 0,
          height: _int(file['height']) ?? 0,
          hasAVIF: false,
          imageURL: url,
          // The website keeps a small picture of the cover only; other pages show at reading size.
          thumbnailURL: index == 0 ? (cover ?? url) : url,
          index: index,
          sourceSite: site,
        ),
      );
    }
    return metadata(object.cast<String, Object?>(), id, pages);
  }

  Future<Uint8List> image(GalleryPage page, {required int galleryID, required bool thumbnail, required String site}) async {
    _prepare(site);
    var current = page;
    final cached = _documents[galleryID]?.$1;
    final index = page.index;
    if (cached != null && index != null && index >= 0 && index < cached.pages.length) current = cached.pages[index];
    for (var attempt = 0; attempt < 2; attempt++) {
      final candidate = thumbnail ? current.thumbnailURL : current.imageURL;
      // A list's cover needs no work page; a page whose signed address ran out is asked for again.
      final isCover = current.name == 'preview';
      if (!isCover && (attempt > 0 || current.sourceSite != site || candidate == null || DocumentCatalogSource.expired(candidate))) {
        final document = await gallery(galleryID, site: site, force: true);
        if (index == null || index < 0 || index >= document.pages.length) throw ContentError.invalidResponse;
        current = document.pages[index];
      }
      final url = thumbnail ? current.thumbnailURL : current.imageURL;
      if (url == null) throw ContentError.invalidResponse;
      try {
        final result = await transport.get(url, limit: thumbnail ? 4000000 : 24000000, galleryID: galleryID);
        _prepare(site);
        if (!(result.response.mimeType?.startsWith('image/') ?? false) || result.data.length <= 32) throw ContentError.unsupportedFormat;
        return result.data;
      } on ContentError catch (error) {
        if (attempt == 0 && !isCover && (error.isUnavailable(403) || error.isUnavailable(404) || error.isUnavailable(410))) continue;
        rethrow;
      }
    }
    throw ContentError.invalidResponse;
  }

  // MARK: Account

  /// The cookie the website's pages keep the signed-in account's token in.
  static const tokenCookie = 'token';

  /// The token to send to a paged catalog's interface, for the account signed in on its pages.
  static String? accountToken(Uri url) {
    if (!MangaUrls.hasResolvedBackend || MangaUrls.backend != MangaBackend.paged) return null;
    final host = url.host.toLowerCase();
    if (host.isEmpty || host != MangaUrls.dataHost.toLowerCase()) return null;
    final raw = SiteAccount.cookies(MangaUrls.configuredHost)[tokenCookie] ?? '';
    String token;
    try {
      token = Uri.decodeComponent(raw);
    } on ArgumentError {
      token = '';
    }
    return token.isEmpty ? null : token;
  }

  /// The account's bookmarks by work, to take one out again by its own number.
  var _bookmarkIDs = <int, int>{};

  /// Every bookmark of the signed-in account, page by page as the website lists them.
  Future<List<PagedBookmark>> bookmarks({required String site}) async => (await _readBookmarks(site: site)).bookmarks;

  /// The bookmarks, and whether every page was read: an empty page before the website's count, or
  /// the page limit, leaves the rest unread.
  Future<({List<PagedBookmark> bookmarks, bool complete})> _readBookmarks({required String site}) async {
    _prepare(site);
    final base = _interface;
    if (base == null || accountToken(base) == null) throw ContentError.signInRequired;
    final all = <PagedBookmark>[];
    var page = 1, total = 1 << 62;
    var complete = true;
    while ((page - 1) * pageSize < total) {
      if (page > 2000) {
        complete = false;
        break;
      }
      final body = utf8.encode(jsonEncode({'paging': page}));
      final result = await transport.post(base.resolve('bookmark/$page'), body: body, contentType: 'application/json', limit: 2000000);
      _prepare(site);
      final (rows, count) = parseBookmarks(result.data);
      all.addAll(rows);
      total = count ?? (rows.isEmpty ? 0 : 1 << 62);
      if (rows.isEmpty) {
        // An empty page before the count the website gave stops the read short of it.
        if (count != null && (page - 1) * pageSize < count) complete = false;
        break;
      }
      page += 1;
    }
    final ids = <int, int>{};
    for (final bookmark in all) {
      final work = bookmark.work;
      if (work != null) ids.putIfAbsent(work, () => bookmark.id);
    }
    _bookmarkIDs = ids;
    return (bookmarks: all, complete: complete);
  }

  /// A page of bookmarks. A reply with only a message means the website no longer knows the account.
  static (List<PagedBookmark>, int?) parseBookmarks(List<int> data) {
    final Object? object;
    try {
      object = jsonDecode(utf8.decode(data));
    } on FormatException {
      throw ContentError.invalidResponse;
    }
    if (object is! Map) throw ContentError.invalidResponse;
    final rows = object['list'];
    if (rows is! List) {
      if (object['errorMsg'] != null) throw ContentError.signInRequired;
      throw ContentError.invalidResponse;
    }
    final bookmarks = <PagedBookmark>[];
    for (final row in rows) {
      if (row is! Map) continue;
      final id = _int(row['id']);
      if (id == null) continue;
      final value = row['galleryid'];
      final work = _int(value) ?? (value is String ? int.tryParse(value) : null);
      final search = row['search'] is String ? (row['search'] as String).trim() : null;
      if (work != null && work > 0) {
        bookmarks.add(PagedBookmark(id: id, work: work));
      } else if (search != null && search.isNotEmpty) {
        bookmarks.add(PagedBookmark(id: id, search: search));
      }
    }
    return (bookmarks, _int(object['count']));
  }

  /// A bookmarked search in the app's spelling: terms joined by spaces, words inside a term by `_`.
  static String localSearch(String search) => search
      .split('|')
      .map((term) {
        var value = term.trim().replaceAll(' ', '_');
        if (value.startsWith('parody:')) value = 'series:${value.substring(7)}';
        return value;
      })
      .where((term) => term.isNotEmpty)
      .join(' ');

  /// The account's bookmarks as one list of favorites.
  Future<AccountFavorites> favoriteLists({required String site}) async {
    final (bookmarks: all, :complete) = await _readBookmarks(site: site);
    final seen = <String>{};
    final searches = [
      for (final bookmark in all)
        if (bookmark.search case final search?)
          if (localSearch(search) case final local when local.isNotEmpty && seen.add(local)) local,
    ];
    return favorites([for (final bookmark in all) ?bookmark.work], searches: searches).withComplete(complete);
  }

  /// The single list a paged catalog keeps; its number names it in the app's folders.
  static const bookmarkList = 1;

  static AccountFavorites favorites(List<int> works, {List<String> searches = const []}) => AccountFavorites(
    categories: [FavoriteCategory(id: bookmarkList, name: L10n.text('Bookmarks'), count: works.toSet().length)],
    members: {for (final work in works) work: {bookmarkList}},
    exclusive: false,
    searches: searches,
  );

  /// Bookmarks a work, or takes its bookmark out, as the website's own buttons do.
  Future<void> setFavorite(int id, {required bool adds, required String site}) async {
    _prepare(site);
    final base = _interface;
    if (id <= 0 || base == null) throw ContentError.invalidQuery;
    if (accountToken(base) == null) throw ContentError.signInRequired;
    final Uri url;
    final List<int> body;
    final String method;
    if (adds) {
      url = base.resolve('bookmark/add');
      body = utf8.encode(jsonEncode({'galleryid': id}));
      method = 'POST';
    } else {
      if (_bookmarkIDs[id] == null) await bookmarks(site: site);
      // Nothing to take out: the website no longer has it bookmarked.
      final bookmark = _bookmarkIDs[id];
      if (bookmark == null) return;
      url = base.resolve('bookmark/$bookmark');
      body = utf8.encode('{}');
      method = 'DELETE';
    }
    final result = await transport.post(url, body: body, contentType: 'application/json', limit: 200000, method: method);
    _prepare(site);
    Object? answer;
    try {
      answer = jsonDecode(utf8.decode(result.data, allowMalformed: true));
    } on FormatException {
      throw ContentError.invalidResponse;
    }
    if (answer is! Map) throw ContentError.invalidResponse;
    if (answer['result'] == 'ok') {
      if (!adds) _bookmarkIDs.remove(id);
      return;
    }
    // Adding a work already bookmarked is refused with a message; the work is bookmarked either way.
    if (adds && answer['errorMsg'] != null && accountToken(base) != null) {
      List<PagedBookmark>? current;
      try {
        current = await bookmarks(site: site);
      } catch (_) {}
      if (current != null && current.any((bookmark) => bookmark.work == id)) return;
    }
    throw answer['errorMsg'] != null && !adds ? const ContentError.unavailable(422) : ContentError.signInRequired;
  }

  // MARK: Notice

  final _notices = <String, PagedNotice?>{};

  /// The pinned notice, read once per website. Nothing when it can't be read as one, so a
  /// changed notice simply shows nothing.
  Future<PagedNotice?> notice({required String site}) async {
    if (_notices.containsKey(site)) return _notices[site];
    try {
      _prepare(site);
    } catch (_) {
      return null;
    }
    final base = _interface;
    if (base == null) return null;
    final ContentResult result;
    try {
      result = await transport.get(base.resolve('notice'), limit: 500000);
    } catch (_) {
      return null;
    }
    final notice = parseNotice(result.data, besides: ContentURL.parse(site)?.host);
    _notices[site] = notice;
    return notice;
  }

  /// A notice reply: `result` "ok" and `data` with a `title` and an HTML `memo` that links,
  /// over https, to a website other than [besides].
  static PagedNotice? parseNotice(List<int> data, {String? besides}) {
    final Object? object;
    try {
      object = jsonDecode(utf8.decode(data, allowMalformed: true));
    } on FormatException {
      return null;
    }
    if (object is! Map || object['result'] != 'ok') return null;
    final body = object['data'];
    if (body is! Map) return null;
    final title = body['title'] is String ? (body['title'] as String).trim() : '';
    final memo = body['memo'];
    if (title.isEmpty || memo is! String) return null;
    final text = plainText(memo);
    final link = firstLink(memo, besides: besides);
    if (text.isEmpty || link == null) return null;
    return PagedNotice(title: title, text: text, link: link);
  }

  /// The first https link of an HTML fragment, as the website's home address.
  static Uri? firstLink(String html, {String? besides}) {
    final own = besides == null ? null : SiteClearance.domain(besides.toLowerCase());
    for (final match in RegExp(r'''<a\b[^>]*\bhref\s*=\s*["']([^"']+)["']''', caseSensitive: false).allMatches(html)) {
      final value = _decodeEntities(match.group(1)!).trim();
      final url = Uri.tryParse(value);
      if (url == null || url.scheme.toLowerCase() != 'https') continue;
      final host = url.host.toLowerCase();
      if (!host.contains('.') || RegExp(r'^[0-9.]+$').hasMatch(host)) continue;
      if (own != null && SiteClearance.domain(host) == own) continue;
      return Uri.parse('https://$host/');
    }
    return null;
  }

  /// An HTML fragment as text: paragraphs and line breaks kept, tags dropped.
  static String plainText(String html) {
    var text = html.replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n');
    text = text.replaceAll(RegExp(r'</(p|div|li|h[1-6])>', caseSensitive: false), '\n');
    text = text.replaceAll(RegExp(r'<[^>]+>'), '');
    text = _decodeEntities(text);
    final kept = <String>[];
    for (final line in text.split('\n').map((line) => line.trim())) {
      if (line.isEmpty && (kept.isEmpty || kept.last.isEmpty)) continue;
      kept.add(line);
    }
    return kept.join('\n').trim();
  }

  static String _decodeEntities(String text) {
    var value = text;
    for (final (entity, character) in const [('&nbsp;', ' '), ('&lt;', '<'), ('&gt;', '>'), ('&quot;', '"'), ('&#39;', "'"), ('&apos;', "'")]) {
      value = value.replaceAll(entity, character);
    }
    value = value.replaceAllMapped(RegExp('&#(x?)([0-9a-fA-F]+);'), (match) {
      final code = int.tryParse(match.group(2)!, radix: match.group(1)!.isNotEmpty ? 16 : 10);
      if (code == null || code > 0x10FFFF || (code >= 0xD800 && code <= 0xDFFF)) return match.group(0)!;
      return String.fromCharCode(code);
    });
    return value.replaceAll('&amp;', '&');
  }

  // MARK: Rows

  static String? get previewBase => MangaUrls.preferences.string('manga.resolved_preview_base');

  /// A cover lives at the number split in thousands: 4374246 is 4/374/246.
  static Uri? coverURL(int id, {required String base}) {
    if (id <= 0) return null;
    final url = ContentURL.parse('$base/${id ~/ 1000000}/${(id % 1000000) ~/ 1000}/${id % 1000}');
    return url != null && DocumentCatalogSource.safeMediaURL(url) ? url : null;
  }

  static NativeGallery? preview(Map<String, Object?> object, {required String site, String? base}) {
    final id = _int(object['id']);
    if (id == null || id <= 0) return null;
    final coverBase = base ?? previewBase;
    final url = coverBase == null ? null : coverURL(id, base: coverBase);
    final pages = [
      if (url != null)
        GalleryPage(
          hash: sha256.convert(utf8.encode('$site#preview:$id')).toString(),
          name: 'preview',
          width: 0,
          height: 0,
          hasAVIF: false,
          imageURL: url,
          thumbnailURL: url,
          index: 0,
          sourceSite: site,
        ),
    ];
    return metadata(object, id, pages).copyWith(pageCount: (_int(object['filecount']) ?? 0).clamp(0, 10000));
  }

  static NativeGallery metadata(Map<String, Object?> object, int id, List<GalleryPage> pages) {
    List<String> values(String key) => [
      for (final item in (object[key] is List ? object[key] as List : const []))
        if (item is Map && item['value'] is String && (item['value'] as String).trim().isNotEmpty) (item['value'] as String).trim(),
    ];
    final credits = [
      for (final value in values('groups')) 'group:$value',
      for (final value in values('parodys')) 'series:$value',
      for (final value in values('characters')) 'character:$value',
    ];
    final tags = [
      for (final value in values('tags'))
        switch (swiftSplit(value, (character) => character == ':', maxSplits: 1)) {
          [final field, final name] when const ['female', 'male', 'tag', 'other'].contains(field) => '${field == 'other' ? 'tag' : field}:$name',
          _ => 'tag:$value',
        },
    ];
    final title = (object['title'] is String ? object['title'] as String : '').trim();
    final uploader = object['uploadername'] is String ? NativeGallery.decodeEntities(object['uploadername'] as String) : null;
    final type = categoryNames[_int(object['type']) ?? 0];
    return NativeGallery(
      id: id,
      title: NativeGallery.decodeEntities(title.isEmpty ? '$id' : title),
      artists: values('artists'),
      language: object['language'] is String ? (object['language'] as String).toLowerCase() : '',
      type: type == null ? '' : _localType(type),
      tags: [...credits, ...tags],
      pages: pages,
      uploader: uploader == null || uploader.isEmpty ? null : uploader,
    );
  }
}
