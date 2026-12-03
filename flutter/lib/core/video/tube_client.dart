import 'dart:async';
import 'dart:convert';

import '../content/content_errors.dart';
import '../content/content_transport.dart';
import '../support/web_client.dart';
import 'tube_parser.dart';
import 'video_account.dart';
import 'video_models.dart';

/// One answer of the website: its status, the cookies it set and its body.
typedef VideoTransport = Future<({int status, List<String> cookies, List<int> body})> Function(Uri url, Map<String, String> headers);

/// Reads a tube website's public pages, ported from `TubeClient.swift`. The website has no list interface of its
/// own for apps, so lists and videos are read from the same pages a browser gets; [TubeParser] turns them
/// into models. Nothing is sent but page requests: no account, no votes, no viewing reports.
///
/// Page requests take the app's own route past name filtering, as `RoutedSessions` does on iOS: the
/// default fetcher tries the direct connection and moves to the split-hello route once a connection is cut.
class TubeClient extends VideoProviding {
  TubeClient({
    VideoTransport? transport,
    this.challengeDelay = const Duration(milliseconds: 1500),
    DateTime Function()? now,
    Map<String, String> Function()? account,
  }) : _transport = transport ?? _routed(),
       _now = now ?? DateTime.now,
       _account = account ?? (() => VideoAccount.cookies);

  /// The signed-in account's cookies, read for every request so signing in or out takes effect at once.
  final Map<String, String> Function() _account;

  static const _visitCookies = [
    'platform',
    'accessAgeDisclaimerPH',
    'accessAgeDisclaimerUK',
    'accessPH',
    'age_verified',
    'cookiesBannerSeen',
    'hasVisited',
    'lang',
  ];

  /// Signing in or out changes what every page says: nothing read before is kept.
  void accountChanged() {
    _details.clear();
    _categoryList = null;
    _searchToken = null;
    _cookies.removeWhere((key, _) => !_visitCookies.contains(key));
  }

  static TubeClient shared = TubeClient();

  /// The desktop pages carry the most for each video, so that is the layout asked for: desktop
  /// Chrome of the Chromium the requests run on (`WebClient`).
  static String get userAgent => WebClient.identity(WebLayout.desktop).userAgent;

  @override
  Map<String, String> get playbackHeaders => TubeParser.playbackHeaders;

  final VideoTransport _transport;
  final DateTime Function() _now;

  /// How long to wait before asking again after the website's browser check; tests wait no time.
  final Duration challengeDelay;

  /// Kept by hand: the website's search needs the same visit's cookies as the page that carried its token.
  final Map<String, String> _cookies = {
    'platform': 'pc',
    'accessAgeDisclaimerPH': '1',
    'accessAgeDisclaimerUK': '1',
    'accessPH': '1',
    'age_verified': '1',
    'cookiesBannerSeen': '1',
    'hasVisited': '1',
    'lang': 'en',
  };
  String? _searchToken;
  List<String> _trendingSearches = [];
  ({List<VideoCategory> value, DateTime at})? _categoryList;
  final _details = <String, ({VideoDetail value, DateTime at})>{};
  final _pendingDetails = <String, Future<VideoDetail>>{};

  /// Stream addresses last two hours from an hour before the page was made; a page is reused for less.
  static const detailLife = Duration(minutes: 20);

  /// The device's routes to the website: the same fetcher every other site's pages go through.
  static VideoTransport _routed() => routed(ContentTransport.defaultFetcher());

  /// Pages over [fetcher], following redirects as `URLSession` does on iOS. The fetcher hands a
  /// redirect back unfollowed, and a website typed without "www." (or sent on to a country's own
  /// address) answers every page with one. Cookies set along the way come back with the final answer's.
  static VideoTransport routed(HttpFetcher fetcher) {
    return (url, headers) async {
      final cookies = <String>[];
      var current = url;
      for (var redirects = 0; ; redirects++) {
        final reply = await fetcher.send(HttpExchange(method: 'GET', url: current, headers: headers, timeout: const Duration(seconds: 25)));
        for (final MapEntry(:key, :value) in reply.headers.entries) {
          if (key.toLowerCase() == 'set-cookie') cookies.addAll(value);
        }
        final location = reply.headers.entries.where((entry) => entry.key.toLowerCase() == 'location').firstOrNull?.value.firstOrNull?.trim();
        if (reply.statusCode >= 300 && reply.statusCode < 400 && location != null && location.isNotEmpty && redirects < 10) {
          final target = current.resolve(location);
          if (target.scheme == 'https' || target.scheme == 'http') {
            reply.abort?.call();
            current = target;
            continue;
          }
        }
        final body = <int>[];
        await for (final chunk in reply.body) {
          body.addAll(chunk);
          if (body.length > 16 * 1024 * 1024) throw VideoError.unreadable;
        }
        return (status: reply.statusCode, cookies: cookies, body: body);
      }
    };
  }

  // MARK: Lists

  @override
  Future<VideoPage> feed(VideoFeedRequest request, int page) async => TubeParser.page(await _html(TubeParser.feedURL(request, page)), request.scope);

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
  Future<String> accountName() async {
    final known = VideoAccount.name;
    if (known != null) return known;
    if (!VideoAccount.isSignedIn) throw VideoError.membersOnly;
    final name = TubeParser.accountName(await _html(TubeParser.base));
    if (name == null) throw VideoError.unreadable;
    VideoAccount.setName(name);
    return name;
  }

  /// One page of the videos the account marked as favorites on the website.
  Future<VideoPage> accountFavorites(int page) async {
    final name = await accountName();
    return TubeParser.page(
      await _html(TubeParser.favoritesURL(name, page)),
      VideoPersonScope(VideoPerson(kind: VideoPersonKind.user, slug: name, name: name)),
    );
  }

  /// Everyone the account subscribes to.
  Future<List<VideoPerson>> accountSubscriptions() async {
    final name = await accountName();
    return TubeParser.subscriptions(await _html(TubeParser.subscriptionsURL(name)), name);
  }

  // MARK: Transport

  /// A page of the website, past its browser check when it asks for one.
  Future<String> _html(String url) async {
    for (var attempt = 0; attempt < 4; attempt++) {
      final html = utf8.decode(await _data(url, accept: 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8'), allowMalformed: true);
      final cookie = TubeParser.challengeCookie(html);
      if (cookie != null) {
        // The website sends a small sum for a browser to work out; its answer is a cookie.
        _cookies[cookie.name] = cookie.value;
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

  Future<List<int>> _data(String url, {required String accept}) async {
    // The account's cookies go with the visit's own; the website's newer answers to the same names win.
    final sent = {..._account(), ..._cookies};
    final keys = sent.keys.toList()..sort();
    final headers = {
      'User-Agent': userAgent,
      'Accept': accept,
      'Accept-Language': 'en-US,en;q=0.9',
      'Referer': playbackHeaders['Referer']!,
      'Cookie': [for (final key in keys) '$key=${sent[key]}'].join('; '),
    };
    final ({int status, List<String> cookies, List<int> body}) reply;
    try {
      reply = await _transport(Uri.parse(url), headers);
    } on VideoError {
      rethrow;
    } on NetworkError {
      // A connection the network cut, or no connection at all.
      throw VideoError.blocked;
    }
    _store(reply.cookies);
    final status = reply.status;
    if (status >= 200 && status < 300) return reply.body;
    if (status == 404) throw VideoError.removed;
    if (status == 403 || status == 410 || status == 429) throw VideoError.blocked;
    throw VideoError(VideoErrorKind.http, status);
  }

  void _store(List<String> headers) {
    for (final header in headers) {
      // Several cookies may share one header, split by commas between attributes and the next name.
      for (final line in header.split(RegExp(r',(?=\s*[A-Za-z0-9_\-]+=)'))) {
        final pair = line.split(';').first.trim();
        final equals = pair.indexOf('=');
        if (equals <= 0) continue;
        final name = pair.substring(0, equals).trim(), value = pair.substring(equals + 1).trim();
        // The website clears its age cookie on every page; the app keeps answering it.
        if (value == 'deleted' || value.isEmpty) continue;
        _cookies[name] = value;
      }
    }
  }
}
