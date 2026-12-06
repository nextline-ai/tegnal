import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import '../content/content_transport.dart';
import '../support/perf_trace.dart';
import 'tube_parser.dart';
import 'video_account.dart';
import 'video_models.dart';
import 'video_sources.dart';
import 'video_transport.dart';

/// Reads a tube website's public pages, ported from `TubeClient.swift`. The website has no list interface of its
/// own for apps, so lists and videos are read from the same pages a browser gets; [TubeParser] turns them
/// into models. Nothing is sent but page requests: no account, no votes, no viewing reports.
///
/// Page requests go through the polite transport ([VideoTransport]: identity, pace, retries, pauses, bot
/// checks), which takes the app's own route past name filtering, as `RoutedSessions` does on iOS.
class TubeClient extends VideoSiteClient {
  TubeClient({
    VideoPageSend? transport,
    VideoSend? send,
    this.challengeDelay = const Duration(milliseconds: 1500),
    DateTime Function()? now,
    Map<String, String> Function()? account,
  }) : _now = now ?? DateTime.now,
       _transport = VideoTransport(
         base: () => TubeParser.base,
         send: send ?? (transport == null ? null : VideoTransport.fromPages(transport)),
         cookies: visitCookies,
         account: account ?? (() => VideoAccount.cookiesFor(TubeParser.domain)),
       );

  /// Answers the website's consent and age questions, on every visit.
  static const visitCookies = {
    'platform': 'pc',
    'accessAgeDisclaimerPH': '1',
    'accessAgeDisclaimerUK': '1',
    'accessPH': '1',
    'age_verified': '1',
    'cookiesBannerSeen': '1',
    'hasVisited': '1',
    'lang': 'en',
  };

  /// Signing in or out changes what every page says: nothing read before is kept.
  @override
  void accountChanged() {
    _details.clear();
    _categoryList = null;
    _searchToken = null;
    _transport.reset();
  }

  static TubeClient shared = TubeClient();

  /// The desktop pages carry the most for each video, so that is the layout asked for: desktop
  /// Chrome of the Chromium the requests run on (`WebClient`).
  static String get userAgent => VideoTransport.userAgent;

  @override
  Map<String, String> get playbackHeaders => TubeParser.playbackHeaders;

  @override
  VideoEngine get engine => VideoEngine.tube;

  @override
  String shareURL(String key) => TubeParser.videoURL(key);
  @override
  String get signInURL => '${TubeParser.base}/login';
  @override
  bool isOwn(String? host) => TubeParser.isOwn(host ?? '');
  @override
  String? accountName(String link) => TubeParser.accountNameFromLink(link);

  /// The polite transport; the visit's cookies live there.
  final VideoTransport _transport;
  final DateTime Function() _now;

  /// How long to wait before asking again after the website's browser check; tests wait no time.
  final Duration challengeDelay;

  String? _searchToken;
  List<String> _trendingSearches = [];
  ({List<VideoCategory> value, DateTime at})? _categoryList;
  final _details = <String, ({VideoDetail value, DateTime at})>{};
  final _pendingDetails = <String, Future<VideoDetail>>{};

  /// Stream addresses last two hours from an hour before the page was made; a page is reused for less.
  static const detailLife = Duration(minutes: 20);

  /// Pages over [fetcher], following redirects, in the shape the tube reader's tests hand in.
  static VideoPageSend routed(HttpFetcher fetcher) {
    final send = VideoTransport.routed(fetcher);
    return (url, headers) async {
      final reply = await send(url, headers);
      return (status: reply.status, cookies: reply.cookies, body: reply.body);
    };
  }

  // MARK: Lists

  @override
  Future<VideoPage> feed(VideoFeedRequest request, int page) async {
    // The main feed starts on the front page, whose list has its own name, and goes on as the featured list.
    final front = TubeParser.isFrontPage(request);
    final scope = front ? (page == 1 ? const VideoHomeScope() : const VideoBrowseScope()) : request.scope;
    return _page(TubeParser.feedURL(request, page), _listOf(scope));
  }

  @override
  Future<List<VideoCategory>> categories() async {
    final cached = _categoryList;
    if (cached != null && _now().difference(cached.at) < const Duration(hours: 24)) return cached.value;
    final value = TubeParser.categories(await _html(TubeParser.categoriesURL));
    _categoryList = (value: value, at: _now());
    return value;
  }

  @override
  Future<VideoPerson> profile(VideoPerson person) async =>
      _page(TubeParser.feedURL(VideoFeedRequest(scope: VideoPersonScope(person)), 1), _profileOf(person));

  // MARK: One video

  @override
  Future<VideoDetail> detail(String key) async {
    final cached = _details[key];
    if (cached != null && _now().difference(cached.at) < detailLife) return cached.value;
    final pending = _pendingDetails[key];
    if (pending != null) return pending;
    final future = _page(TubeParser.videoURL(key), _detailOf(key));
    _pendingDetails[key] = future;
    try {
      final value = await future;
      _details[key] = (value: value, at: _now());
      // A long session never keeps every page it opened.
      if (_details.length > 40) {
        final oldest = _details.entries.reduce((a, b) => a.value.at.isBefore(b.value.at) ? a : b).key;
        _details.remove(oldest);
      }
      return value;
    } finally {
      _pendingDetails.remove(key);
    }
  }

  /// Forgets a page whose stream addresses stopped working, so the next ask reads a fresh one.
  @override
  Future<void> forget(String key) async => _details.remove(key);

  @override
  Future<List<VideoItem>> related(VideoDetail detail) async {
    final url = detail.relatedURL;
    if (url == null) return [];
    return TubeParser.related(await _data(url, accept: 'application/json'));
  }

  @override
  Future<List<VideoStream>> files(VideoDetail detail) async {
    final url = detail.filesURL;
    if (url == null) return [];
    return TubeParser.files(await _data(url, accept: 'application/json'));
  }

  // MARK: Search help

  @override
  Future<VideoSuggestions> suggestions(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return VideoSuggestions();
    for (var attempt = 0; attempt < 2; attempt++) {
      if (_searchToken == null) await _html(TubeParser.base);
      final token = _searchToken;
      if (token == null) throw VideoError.unreadable;
      try {
        return TubeParser.suggestions(await _data(TubeParser.suggestionsURL(trimmed, token), accept: 'application/json'));
      } on VideoError catch (error) {
        // The token is good for a while only.
        if (error != VideoError.blocked || attempt > 0) rethrow;
        _searchToken = null;
      }
    }
    throw VideoError.blocked;
  }

  @override
  Future<List<String>> trending() async {
    if (_trendingSearches.isEmpty) await _html(TubeParser.base);
    return _trendingSearches;
  }

  // MARK: The signed-in account

  /// The account's name: what the sign-in page showed, or what the front page says once signed in.
  Future<String> signedInName() async {
    final known = VideoAccount.name;
    if (known != null) return known;
    if (!VideoAccount.isSignedIn) throw VideoError.membersOnly;
    final name = TubeParser.accountName(await _html(TubeParser.base));
    if (name == null) throw VideoError.unreadable;
    VideoAccount.setName(name);
    return name;
  }

  /// The website keeps one list of favorites per account.
  @override
  Future<List<VideoFavoriteList>> favoriteLists() async {
    final name = await signedInName();
    return [VideoFavoriteList(id: 'favorites', name: '', path: Uri.parse(TubeParser.favoritesURL(name, 1)).path, isDefault: true)];
  }

  @override
  Future<VideoPage> favorites(VideoFavoriteList list, int page) => accountFavorites(page);
  @override
  Future<List<VideoPerson>> subscriptions() => accountSubscriptions();

  /// One page of the videos the account marked as favorites on the website.
  Future<VideoPage> accountFavorites(int page) async {
    final name = await signedInName();
    return _page(TubeParser.favoritesURL(name, page), _listOf(VideoPersonScope(VideoPerson(kind: VideoPersonKind.user, slug: name, name: name))));
  }

  /// Everyone the account subscribes to.
  Future<List<VideoPerson>> accountSubscriptions() async {
    final name = await signedInName();
    return TubeParser.subscriptions(await _html(TubeParser.subscriptionsURL(name)), name);
  }

  // MARK: Transport

  /// A page of the website as text, past its browser check when it asks for one.
  Future<String> _html(String url) => _page(url, _text);

  // What a page is read into. Made here, outside any method, so each holds only what it names and can be
  // handed to another thread.
  static String _text(String html) => html;
  static VideoPage Function(String html) _listOf(VideoScope scope) => (html) => TubeParser.page(html, scope);
  static VideoPerson Function(String html) _profileOf(VideoPerson person) => (html) => TubeParser.profile(html, person);
  static VideoDetail Function(String html) _detailOf(String key) => (html) => TubeParser.detail(html, key);

  /// Pages smaller than this are read where they are: a thread takes longer to start.
  static const _inlinePage = 256 * 1024;

  /// A page of the website, past its browser check when it asks for one, and what [read] makes of it.
  ///
  /// A page of this website is over a megabyte of text. Turning its bytes into text, looking for the check, the
  /// search token and the trending searches, and reading its list took about a tenth of a second on the thread
  /// that draws the screen, each time a list grew by a page: a visible stop while scrolling. All of it is done
  /// on another thread, and only the answer comes back.
  Future<T> _page<T>(String url, T Function(String html) read) async {
    for (var attempt = 0; attempt < 4; attempt++) {
      final bytes = (await _transport.data(url)).body;
      final page = await PerfTrace.span('video page read', () => _readPage(bytes, TubeParser.base, read), detail: '${bytes.length ~/ 1024}KB');
      final cookie = page.cookie;
      if (cookie != null) {
        // The website sends a small sum for a browser to work out; its answer is a cookie.
        _transport.setCookie(cookie.name, cookie.value);
        await Future<void>.delayed(challengeDelay);
        continue;
      }
      if (page.blocked) throw VideoError.blocked;
      if (page.token != null) _searchToken = page.token;
      if (page.trending.isNotEmpty) _trendingSearches = page.trending;
      final error = page.error;
      if (error != null) throw error;
      return page.value as T;
    }
    throw VideoError.blocked;
  }

  static Future<_PageRead<T>> _readPage<T>(List<int> bytes, String base, T Function(String html) read) {
    if (bytes.length < _inlinePage) return Future.value(_readNow(bytes, base, read));
    return Isolate.run(() => _readNow(bytes, base, read), debugName: 'video page');
  }

  static _PageRead<T> _readNow<T>(List<int> bytes, String base, T Function(String html) read) {
    // Another thread starts with the parser's own defaults: it is told which website this is.
    TubeParser.base = base;
    final html = utf8.decode(bytes, allowMalformed: true);
    final cookie = TubeParser.challengeCookie(html);
    if (cookie != null) return (cookie: cookie, blocked: false, token: null, trending: const [], value: null, error: null);
    if (TubeParser.isChallenge(html)) return (cookie: null, blocked: true, token: null, trending: const [], value: null, error: null);
    final token = TubeParser.searchToken(html);
    final trending = TubeParser.trending(html);
    try {
      return (cookie: null, blocked: false, token: token, trending: trending, value: read(html), error: null);
    } on VideoError catch (error) {
      // What the page could not be read as is told after its token and searches are kept, as before.
      return (cookie: null, blocked: false, token: token, trending: trending, value: null, error: error);
    }
  }

  Future<List<int>> _data(String url, {required String accept}) async =>
      (await _transport.data(url, kind: VideoRequestKind.xhr(requestedWith: false), headers: {'Accept': accept})).body;
}

/// What one page gave: the check's cookie or a block, the page's search token and trending searches, and what
/// it was read into, or why it could not be.
typedef _PageRead<T> = ({({String name, String value})? cookie, bool blocked, String? token, List<String> trending, T? value, VideoError? error});
