// Ported from native-ios/TEGNALTests/PagedCatalogTests.swift.
// Not ported here:
// - testConfiguredLivePagedCatalog: opt-in test against a live site.
// - The iOS test checks the token cookie's expiry; Android keeps only cookies the browser still
//   sends, so an expired one never reaches the sign-in.
//
// A catalog whose front page is a script bundle's shell: discovery reads the bundle for its
// interface, lists come a numbered page at a time, searches are posted as term lists.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/booru/booru_support.dart';
import 'package:tegnal/core/content/content_errors.dart';
import 'package:tegnal/core/content/content_transport.dart';
import 'package:tegnal/core/content/gallery_content.dart';
import 'package:tegnal/core/content/manga_content_source.dart';
import 'package:tegnal/core/content/manga_urls.dart';
import 'package:tegnal/core/content/paged_catalog_source.dart';
import 'package:tegnal/core/content/site_account.dart';
import 'package:tegnal/core/storage/app_database.dart';

import 'content_test_support.dart';

class PagedFixture {
  static const shell =
      '<!doctype html><html><head><link rel="preconnect" href="https://api.shelf.example:8443"></head><body><div id="root"></div>'
      '<script>!function(e){f.e=function(e){u.src=function(e){return f.p+"static/js/"+({}[e]||e)+"."+{0:"aaa111",10:"def456"}[e]+".chunk.js"}(e)}}([])</script>'
      '<script src="/static/js/0.aaa111.chunk.js"></script><script src="/static/js/main.abc123.chunk.js"></script></body></html>';
  final requests = <Uri>[];
  final searches = <Map<String, Object?>>[];
  final authorizations = <String>{};
  final changes = <(String, Map<String, Object?>)>[];
  final image = List.filled(64, 0x42);

  int count(String path, {String? host}) => requests.where((url) => url.path == path && (host == null || url.host == host)).length;
  ContentTransport transport() => ContentTransport(fetcher: FixtureFetcher(reply));

  Map<String, Object?> _row(int id) => {
    'id': id,
    'title': 'Sample $id',
    'artists': [
      {'value': 'sample artist', 'display': 'sample artist'},
    ],
    'groups': <Object?>[],
    'parodys': [
      {'value': 'sample series', 'display': 'sample series'},
    ],
    'characters': <Object?>[],
    'tags': [
      {'value': 'tag:color', 'display': 'color'},
      if (id.isEven) {'value': 'female:big eyes', 'display': 'big eyes'},
    ],
    'language': 'korean',
    'type': 2,
    'category': 0,
    'filecount': 3,
  };

  FixtureReply _json(Object? object) => FixtureReply.text(200, jsonEncode(object), {'Content-Type': 'application/json'});

  FixtureReply _list(int page) {
    final start = 3000 - (page - 1) * 15;
    final end = start - 15 > 2960 ? start - 15 : 2960;
    return _json({
      'list': [for (var id = start; id > end; id--) _row(id)],
      'count': 40,
    });
  }

  FixtureReply reply(HttpExchange request) {
    final url = request.url;
    requests.add(url);
    final host = url.host, path = url.path;
    if (host == 'shelf.example') {
      return switch (path) {
        '/' => FixtureReply.text(200, shell, {'Content-Type': 'text/html'}),
        '/static/js/0.aaa111.chunk.js' => FixtureReply.text(200, 'var vendor=1;'),
        '/static/js/main.abc123.chunk.js' => FixtureReply.text(
          200,
          'var n="https://user.shelf.example",a="https://api.shelf.example",b="https://pages.shelf.example",c="https://covers.media.example";',
        ),
        '/static/js/10.def456.chunk.js' => FixtureReply.text(200, 'get({url:o.b+"/v1/list?id="+e})'),
        _ => FixtureReply(404),
      };
    }
    if (host == 'api.shelf.example') {
      if (path.startsWith('/list/')) return _list(int.tryParse(path.substring(6)) ?? 1);
      if (path == '/search') {
        final object = (jsonDecode(utf8.decode(request.body ?? const [])) as Map).cast<String, Object?>();
        searches.add(object);
        return _list(object['paging'] as int? ?? 1);
      }
      if (path == '/notice') {
        return _json({
          'result': 'ok',
          'data': {'title': 'Notice', 'memo': '<p>Go <a href="https://next.example/">next.example</a></p>'},
        });
      }
      if (path.startsWith('/bookmark')) {
        final token = request.headers['authorization'];
        if (token == null) return _json({'errorMsg': 'sign in'});
        authorizations.add(token);
        if (path == '/bookmark/add' || request.method == 'DELETE') {
          final body = request.body == null || request.body!.isEmpty ? const <String, Object?>{} : (jsonDecode(utf8.decode(request.body!)) as Map).cast<String, Object?>();
          changes.add(('${request.method} $path', body));
          return _json({'result': 'ok'});
        }
        final page = int.tryParse(path.substring(10)) ?? 1;
        // 15 works and 2 searches, one of them twice.
        final rows = <Map<String, Object?>>[
          for (var index = 0; index < 15; index++) {'id': 500 + index, 'galleryid': 3000 - index, 'search': null},
          {'id': 600, 'galleryid': null, 'search': 'artist:sample artist'},
          {'id': 601, 'galleryid': null, 'search': 'female:big eyes|parody:sample series'},
          {'id': 602, 'galleryid': null, 'search': 'artist:sample artist'},
        ];
        return _json({'list': rows.skip((page - 1) * 15).take(15).toList(), 'count': rows.length});
      }
      if (path.startsWith('/gallery/')) {
        final id = int.tryParse(path.substring(9)) ?? 0;
        return _json(id == 4000 ? {'id': 0, 'title': '', 'artists': <Object?>[], 'tags': <Object?>[]} : _row(id));
      }
    }
    if (host == 'pages.shelf.example' && path == '/v1/list') {
      final id = url.queryParameters['id'] ?? '';
      if (id == '4000') return _json(<Object?>[]);
      return _json([
        for (var index = 1; index <= 3; index++)
          {'url': 'https://img-$index.media.example/$id/$index.webp?expires=4102444800', 'name': '$index.png', 'width': 100, 'height': 150},
      ]);
    }
    if (host.endsWith('media.example')) return FixtureReply(200, image, {'Content-Type': 'image/webp'});
    return FixtureReply(404);
  }
}

void _signIn() {
  final cookies = [SiteCookie(name: 'token', value: 'sample-token', expires: DateTime.now().add(const Duration(days: 1)))];
  expect(SiteAccount.signInSession(cookies, host: 'shelf.example'), isTrue);
}

void main() {
  setUp(() => resetContent(site: 'shelf.example'));

  test('bookmarks come in as one list and searches as saved searches', () async {
    final fixture = PagedFixture();
    final source = MangaContentSource(transport: fixture.transport());
    await source.list(const GalleryQuery(language: 'all'), offset: 0, count: 3);
    expect(MangaUrls.usesSiteSession, isTrue);
    expect(MangaUrls.sessionCookie, 'token');
    expect(MangaUrls.signInURL.toString(), 'https://shelf.example/bookmark');
    expect(MangaUrls.backend.keepsFavorites, isTrue);
    // Signed out, the account's bookmarks ask for a sign-in and nothing is sent without a token.
    await expectLater(source.accountFavoriteLists(), throwsA(ContentError.signInRequired));
    expect(fixture.count('/bookmark/1'), 0);

    _signIn();
    final favorites = await source.accountFavoriteLists();
    expect(favorites.categories.length, 1);
    expect(favorites.categories.first.count, 15);
    expect(favorites.members.keys.toSet(), {for (var id = 2986; id <= 3000; id++) id});
    expect(favorites.exclusive, isFalse);
    expect(favorites.searches, ['artist:sample_artist', 'female:big_eyes series:sample_series']);
    expect(fixture.count('/bookmark/1'), 1);
    expect(fixture.count('/bookmark/2'), 1);
    expect(fixture.count('/bookmark/3'), 0, reason: "Paging stops at the website's count");
    expect(fixture.authorizations, {'Bearer sample-token'});

    await source.changeAccountFavorite(2900, category: 1, adds: true);
    await source.changeAccountFavorite(2990, category: 1, adds: false);
    expect(fixture.changes.map((change) => change.$1), ['POST /bookmark/add', 'DELETE /bookmark/510']);
    expect(fixture.changes.first.$2['galleryid'], 2900);

    final database = AppDatabase.inMemory();
    expect(database.addSavedSearches([...favorites.searches, 'artist:sample_artist']), 2);
    expect(database.addSavedSearches(favorites.searches), 0);
    expect(database.savedSearches(), ['artist:sample_artist', 'female:big_eyes series:sample_series']);
  });

  test('an expired account asks for sign-in again', () {
    expect(() => PagedCatalogSource.parseBookmarks(utf8.encode('{"errorMsg":"sign in"}')), throwsA(ContentError.signInRequired));
    final (rows, count) = PagedCatalogSource.parseBookmarks(
      utf8.encode('{"list":[{"id":3,"galleryid":"12","search":null},{"id":4,"galleryid":null,"search":" "}],"count":2}'),
    );
    expect(rows, [const PagedBookmark(id: 3, work: 12)]);
    expect(count, 2);
  });

  test('the notice names the website it points to', () async {
    const memo =
        '<p>Moving.</p><p>Old link <a href="https://shelf.example/x">here</a></p><p><strong>Go : <a href="https://next.example/?search=language%3Akorean" target="_blank"><strong>next.example</strong></a></strong>&nbsp;&amp; more</p>';
    final reply = utf8.encode(jsonEncode({'result': 'ok', 'data': {'title': 'Please use the new website', 'memo': memo}}));
    final notice = PagedCatalogSource.parseNotice(reply, besides: 'shelf.example')!;
    expect(notice.title, 'Please use the new website');
    expect(notice.link.toString(), 'https://next.example/');
    expect(notice.host, 'next.example');
    expect(notice.text, 'Moving.\nOld link here\nGo : next.example & more');
    // A notice that changed shape, or links nowhere else, shows nothing.
    for (final broken in <Map<String, Object?>>[
      {'result': 'fail'},
      {'result': 'ok', 'data': {'title': 'T', 'memo': '<p>no link</p>'}},
      {'result': 'ok', 'data': {'title': '', 'memo': memo}},
      {'result': 'ok', 'data': {'title': 'T', 'memo': '<a href="http://plain.example/">x</a>'}},
    ]) {
      expect(PagedCatalogSource.parseNotice(utf8.encode(jsonEncode(broken)), besides: 'shelf.example'), isNull);
    }

    final fixture = PagedFixture();
    final source = MangaContentSource(transport: fixture.transport());
    await source.list(const GalleryQuery(language: 'all'), offset: 0, count: 3);
    final read = await source.siteNotice();
    expect(read?.host, 'next.example');
    await source.siteNotice();
    expect(fixture.count('/notice'), 1, reason: 'Read once per website');
  });

  test('discovery reads the bundle and links follow the website', () async {
    final fixture = PagedFixture();
    final source = MangaContentSource(transport: fixture.transport());
    final batch = await source.list(const GalleryQuery(language: 'all'), offset: 0, count: 3);
    expect(MangaUrls.backend, MangaBackend.paged);
    expect(batch.ids, [3000, 2999, 2998]);
    expect(batch.total, 40);
    expect(MangaUrls.dataHost, 'api.shelf.example');
    expect(MangaUrls.preferences.string('manga.resolved_api'), 'https://pages.shelf.example/v1/list?id=');
    expect(MangaUrls.preferences.string('manga.resolved_preview_base'), 'https://covers.media.example');
    // The lazily loaded part is found through the loader's map; the account host is never taken for the interface.
    expect(fixture.count('/static/js/10.def456.chunk.js'), 1);
    expect(MangaUrls.galleryUrl(3000), 'https://shelf.example/reader/3000');
    expect(MangaUrls.readerUrl(3000, page: 2), 'https://shelf.example/reader/3000#2');
    expect(ContentRoute.initial(MangaUrls.artistAllUrl('sample_artist')), const QueryRoute('artist:sample_artist'));
    expect(ContentRoute.initial('https://shelf.example/search/female:big%20eyes|tag:color'), const QueryRoute('female:big_eyes tag:color'));
    expect(ContentTransport.allows(Uri.parse('https://img-2.media.example/a.webp')), isTrue);
    expect(ContentTransport.allows(Uri.parse('https://covers.media.example/0/3/0')), isTrue);
    expect(ContentTransport.allows(Uri.parse('https://elsewhere.example/a.webp')), isFalse);
    expect(GallerySort.available, [GallerySort.popular, GallerySort.latest]);
  });

  test("lists ask for the website's own pages and show covers", () async {
    final fixture = PagedFixture();
    final source = MangaContentSource(transport: fixture.transport());
    final second = await source.list(const GalleryQuery(language: 'all'), offset: 15, count: 15);
    expect(second.ids.first, 2985);
    expect(fixture.count('/list/2', host: 'api.shelf.example'), 1);
    expect(fixture.count('/list/1', host: 'api.shelf.example'), 1, reason: 'Only discovery reads the first page');
    final preview = source.cachedPreview(2985)!;
    expect(preview.pages.first.thumbnailURL.toString(), 'https://covers.media.example/0/2/985');
    expect(preview.displayedPageCount, 3);
    expect(preview.type, 'manga');
    expect(preview.artists, ['sample artist']);
    expect(preview.tags, contains('series:sample series'));
    expect(source.cachedPreview(2984)!.tags, contains('female:big eyes'));
    expect(preview.tags, contains('tag:color'));
    expect(await source.pageJump(const GalleryQuery(language: 'all'), pageSize: 15), const PageJump.numbered());
  });

  // Explore's opening, recommended + popular: the website lists newest first in its one language, so the opening
  // reads its own list once, page by page, and the sort menu says Latest.
  test('the opening reads the one list newest first', () async {
    final fixture = PagedFixture();
    final source = MangaContentSource(transport: fixture.transport());
    const opening = GalleryQuery(language: GalleryQuery.recommended, sort: GallerySort.popular);
    final first = await source.list(opening, offset: 0, count: 15);
    expect(first.ids.first, 3000);
    expect(first.ids.length, 15, reason: "Every row: the website's one language is the one worth reading here");
    final second = await source.list(opening, offset: 15, count: 15);
    expect(second.ids.first, 2985);
    expect(fixture.count('/list/2', host: 'api.shelf.example'), 1, reason: 'Read once, not once a language');
    expect(GallerySort.today.resolvedFor(GalleryQuery.recommended), GallerySort.latest);
    expect(GallerySort.orderFor(GallerySort.popular, MangaBackend.paged, language: GalleryQuery.recommended), GallerySort.latest,
        reason: 'Popular on this website is its own list, newest first');
    expect(await source.pageJump(opening, pageSize: 15), const PageJump.numbered());
  });

  test("searches post terms in the website's words and filter the rest", () async {
    final fixture = PagedFixture();
    final source = MangaContentSource(transport: fixture.transport());
    const query = GalleryQuery(language: 'all', text: 'artist:sample_artist parody:sample_series type:manga -female:big_eyes');
    final batch = await source.list(query, offset: 0, count: 5);
    final body = fixture.searches.first;
    expect(body['search'], ['artist:sample artist', 'series:sample series', 'type:manga']);
    expect(body['paging'], 1);
    // Even numbers carry the excluded tag.
    expect(batch.ids.every((id) => id.isOdd), isTrue);
    expect(batch.total, isNull, reason: "Rows filtered here make the website's count wrong");

    final request = PagedCatalogSource.request(const GalleryQuery(language: 'all', text: 'type:manga type:doujinshi -type:photo tag:a'));
    expect(request.terms, ['tag:a']);
    expect(request.types, {'manga', 'doujinshi'});
  });

  test("works read their pages from the bundle's endpoint", () async {
    final fixture = PagedFixture();
    final source = MangaContentSource(transport: fixture.transport());
    final gallery = await source.gallery(3000);
    expect(gallery.title, 'Sample 3000');
    expect(gallery.pages.length, 3);
    expect(gallery.pages[0].thumbnailURL.toString(), 'https://covers.media.example/0/3/0');
    expect(gallery.pages[1].imageURL?.host, 'img-2.media.example');
    final data = await source.image(gallery.pages[1], galleryID: 3000, thumbnail: false);
    expect(data, fixture.image);
    await expectLater(
      source.gallery(4000),
      throwsA(isA<ContentError>().having((error) => error.isUnavailable(404), 'unavailable 404', isTrue)),
      reason: 'A number the website lacks is not a work',
    );
  });

  test('recognition and a picked kind', () async {
    expect(ServerType.recognizing(PagedFixture.shell), ServerType.comics);
    expect(ServerType.comicsKind(PagedFixture.shell), MangaBackend.paged);
    expect(ServerType.recognizing('<script src="/static/js/main.abc123.chunk.js"></script>'), isNull, reason: 'A bundle shell alone is any web app');
    final detected = await ServerType.detectKind(Uri.parse('https://shelf.example'), wait: Duration.zero, loadHTML: (_) async => PagedFixture.shell);
    expect(detected?.type, ServerType.comics);
    expect(detected?.kind, MangaBackend.paged);
    // A kind picked by hand is the only one looked for.
    final fixture = PagedFixture();
    ComicSites.setExpectedKind(MangaBackend.keyed, site: 'shelf.example');
    expect(ComicSites.expectedKind('shelf.example'), MangaBackend.keyed);
    await MangaUrls.resolveBackend(transport: fixture.transport(), force: true);
    expect(MangaUrls.hasResolvedBackend, isFalse);
    ComicSites.setExpectedKind(MangaBackend.paged, site: 'shelf.example');
    await MangaUrls.resolveBackend(transport: fixture.transport(), force: true);
    expect(MangaUrls.backend, MangaBackend.paged);
    ComicSites.setExpectedKind(null, site: 'shelf.example');
    expect(ComicSites.expectedKind('shelf.example'), isNull);
  });

  test('a picked kind forgets what was learned of another kind', () {
    final preferences = resetContent(site: 'shelf.example');
    preferences.set('manga.resolved_data_host', 'shelf.example');
    preferences.set('manga.resolved_cdn_host', 'shelf.example');
    preferences.set('manga.resolved_protocol', MangaBackend.keyed.name);
    preferences.set('manga.resolved_backend_site', 'https://shelf.example/');
    ComicSites.add('other.example');
    ComicSites.switchSite(from: 'shelf.example', to: 'other.example');
    preferences.set('manga.site_address', 'other.example');
    expect(ComicSites.backendOf('shelf.example'), MangaBackend.keyed);
    ComicSites.setExpectedKind(MangaBackend.keyed, site: 'shelf.example');
    expect(ComicSites.backendOf('shelf.example'), MangaBackend.keyed, reason: 'The same kind keeps what was learned');
    ComicSites.setExpectedKind(MangaBackend.paged, site: 'shelf.example');
    expect(ComicSites.backendOf('shelf.example'), isNull);
    expect(ComicSites.expectedKind('shelf.example'), MangaBackend.paged);
  });
}
