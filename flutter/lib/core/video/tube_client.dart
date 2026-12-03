import 'dart:async';

import '../content/content_transport.dart';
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
    final html = await _html(TubeParser.feedURL(request, page));
    // The main feed starts on the front page, whose list has its own name, and goes on as the featured list.
    final front = TubeParser.isFrontPage(request);
    final scope = front ? (page == 1 ? const VideoHomeScope() : const VideoBrowseScope()) : request.scope;
    return TubeParser.page(html, scope);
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
      TubeParser.profile(await _html(TubeParser.feedURL(VideoFeedRequest(scope: VideoPersonScope(person)), 1)), person);

  // MARK: One video

  @override
  Future<VideoDetail> detail(String key) async {
    final cached = _details[key];
    if (cached != null && _now().difference(cached.at) < detailLife) return cached.value;
    final pending = _pendingDetails[key];
    if (pending != null) return pending;
    Future<VideoDetail> read() async => TubeParser.detail(await _html(TubeParser.videoURL(key)), key);
    final future = read();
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
    return TubeParser.page(await _html(TubeParser.favoritesURL(name, page)), VideoPersonScope(VideoPerson(kind: VideoPersonKind.user, slug: name, name: name)));
  }

  /// Everyone the account subscribes to.
  Future<List<VideoPerson>> accountSubscriptions() async {
    final name = await signedInName();
    return TubeParser.subscriptions(await _html(TubeParser.subscriptionsURL(name)), name);
  }

  // MARK: Transport

  /// A page of the website, past its browser check when it asks for one.
  Future<String> _html(String url) async {
    for (var attempt = 0; attempt < 4; attempt++) {
      final html = await _transport.text(url);
      final cookie = TubeParser.challengeCookie(html);
      if (cookie != null) {
        // The website sends a small sum for a browser to work out; its answer is a cookie.
        _transport.setCookie(cookie.name, cookie.value);
        await Future<void>.delayed(challengeDelay);
        continue;
      }
      if (TubeParser.isChallenge(html)) throw VideoError.blocked;
      final token = TubeParser.searchToken(html);
      if (token != null) _searchToken = token;
      final trending = TubeParser.trending(html);
      if (trending.isNotEmpty) _trendingSearches = trending;
      return html;
    }
    throw VideoError.blocked;
  }

  Future<List<int>> _data(String url, {required String accept}) async =>
      (await _transport.data(url, kind: VideoRequestKind.xhr(requestedWith: false), headers: {'Accept': accept})).body;
}
