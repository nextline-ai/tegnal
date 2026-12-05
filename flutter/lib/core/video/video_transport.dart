import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpDate;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../content/content_errors.dart';
import '../content/content_transport.dart';
import '../content/site_account.dart' show SiteClearance;
import '../support/network_bypass.dart' show BypassMode, SiteCooldown, SiteRefusing;
import '../support/web_client.dart';
import 'video_models.dart';

/// One answer of a website: its status, headers (names in lower case), body and the address that
/// answered once redirects were followed.
class VideoReply {
  VideoReply({required this.status, Map<String, List<String>> headers = const {}, required this.body, required this.url})
    : headers = {for (final MapEntry(:key, :value) in headers.entries) key.toLowerCase(): value};

  final int status;
  final Map<String, List<String>> headers;
  final List<int> body;
  final Uri url;

  String? header(String name) => headers[name.toLowerCase()]?.firstOrNull;
  List<String> get cookies => headers['set-cookie'] ?? const [];
}

/// Sends one request (redirects followed) and answers what came back.
typedef VideoSend = Future<VideoReply> Function(Uri url, Map<String, String> headers);

/// The shape the tube reader's tests hand in: status, the cookies set and the body.
typedef VideoPageSend = Future<({int status, List<String> cookies, List<int> body})> Function(Uri url, Map<String, String> headers);

/// Passes a bot check in a hidden browser for an address, claiming [userAgent]; true when a new clearance was kept.
typedef VideoSolve = Future<bool> Function(Uri url, String userAgent);

/// What a request is, as a browser marks it.
sealed class VideoRequestKind {
  const VideoRequestKind();

  /// A page the reader reads as a browser opens it.
  static const document = VideoDocumentRequest();

  /// A request a page's own script would make (`X-Requested-With` only when the website's script sends it).
  static VideoRequestKind xhr({required bool requestedWith}) => VideoScriptRequest(requestedWith: requestedWith);
}

class VideoDocumentRequest extends VideoRequestKind {
  const VideoDocumentRequest();
}

class VideoScriptRequest extends VideoRequestKind {
  const VideoScriptRequest({required this.requestedWith});
  final bool requestedWith;
}

/// How patiently a website is asked.
class VideoPoliteness {
  const VideoPoliteness({required this.concurrent, required this.gapLow, required this.gapHigh, required this.retries, required this.retryBase});

  final int concurrent;

  /// The jittered gap between two starts, in seconds.
  final double gapLow;
  final double gapHigh;
  final int retries;

  /// The first retry's wait in seconds, doubled for each one after.
  final double retryBase;

  /// The pace of a person browsing.
  static const browser = VideoPoliteness(concurrent: 2, gapLow: 0.6, gapHigh: 1.4, retries: 2, retryBase: 1);

  /// Tests: no waiting, no retries.
  static const immediate = VideoPoliteness(concurrent: 8, gapLow: 0, gapHigh: 0, retries: 0, retryBase: 0);
}

/// Everything a video website's page request carries, kept in one place per connected website so the
/// readers never build requests themselves (`VideoTransport.swift`). It is one person browsing, and it
/// behaves like one browser doing so:
///
/// - **One identity.** Desktop Chrome of the Chromium the requests run on (`WebClient`, Cronet where
///   the device has it); a passed bot check's own browser identity replaces it for that website.
/// - **Paced.** At most two page requests at once per website, their starts spaced by a jittered
///   0.6–1.4 s. Answers from the short cache and requests joined to one already on the way take no turn.
/// - **Retries that listen.** Only timeouts, 429 and 502–504 are asked again, at most twice, after the
///   website's `Retry-After` or 1 s, 2 s (+ jitter); a 403 is never repeated blind.
/// - **A pause that holds for everything.** A website that keeps refusing is paused in [SiteCooldown],
///   which also holds back its thumbnails, previews and imports until the pause ends.
/// - **Bot checks are passed, not dodged.** A Cloudflare check is passed once in a hidden web view with
///   the same identity, one at a time per website, and the request is asked again once.
class VideoTransport {
  VideoTransport({
    required this.base,
    VideoSend? send,
    VideoPoliteness? politeness,
    SiteCooldown? cooldown,
    Map<String, String> cookies = const {},
    required this.account,
    VideoSolve? solve,
    math.Random? random,
  }) : _seeds = Map.of(cookies),
       _cookies = Map.of(cookies),
       _send = send ?? routed(ContentTransport.defaultFetcher(BypassMode.video)),
       politeness = politeness ?? (send == null ? VideoPoliteness.browser : VideoPoliteness.immediate),
       cooldown = cooldown ?? (send == null ? SiteCooldown.shared : SiteCooldown(notifies: false)),
       _solve = send == null ? (solve ?? ((url, agent) => solver?.call(url, agent) ?? Future.value(false))) : solve,
       _random = random ?? math.Random();

  /// Passes a Cloudflare check in a hidden web view; set at launch where the device has one.
  static VideoSolve? solver;

  /// The website's home address, read for every request.
  final String Function() base;

  /// The signed-in account's cookies, read for every request so signing in or out takes effect at once.
  final Map<String, String> Function() account;
  final VideoSend _send;
  final VideoPoliteness politeness;
  final SiteCooldown cooldown;
  final VideoSolve? _solve;
  final math.Random _random;

  /// The cookies a fresh visit starts with (consents and the like the reader always answers).
  final Map<String, String> _seeds;

  /// Kept by hand: nothing else shares the session, and some answers need the same visit's cookies.
  final Map<String, String> _cookies;
  final _cache = <String, ({VideoReply value, DateTime until})>{};
  final _pending = <String, Future<VideoReply>>{};
  int _active = 0;
  final _waiting = <Completer<void>>[];
  DateTime _nextStart = DateTime.fromMillisecondsSinceEpoch(0);
  Future<bool>? _solving;

  // MARK: Identity

  /// The desktop layout carries the most for each video, so it is the layout asked for.
  static String get userAgent => WebClient.identity(WebLayout.desktop).userAgent;

  /// The browser the website is told it is talking to.
  static String userAgentFor(Uri url) {
    final passed = SiteClearance.entryFor(url)?.userAgent;
    return passed != null && passed.isNotEmpty ? passed : userAgent;
  }

  void setCookie(String name, String value) => _cookies[name] = value;
  String? cookie(String name) => _cookies[name];

  /// Starts the visit over: signing in or out changes what every page says.
  void reset() {
    _cookies
      ..clear()
      ..addAll(_seeds);
    _cache.clear();
  }

  void forget(String url) => _cache.remove(url);

  /// Everything remembered for a while (lists, suggestions, profiles), for a pull to refresh.
  void forgetAll() => _cache.clear();

  // MARK: Requests

  /// A page's text. [cacheFor] keeps the answer that long; requests for the same address on the way are joined.
  Future<String> text(
    String url, {
    VideoRequestKind kind = VideoRequestKind.document,
    String? referer,
    Map<String, String> headers = const {},
    Duration cacheFor = Duration.zero,
  }) async => utf8.decode((await data(url, kind: kind, referer: referer, headers: headers, cacheFor: cacheFor)).body, allowMalformed: true);

  Future<VideoReply> data(
    String url, {
    VideoRequestKind kind = VideoRequestKind.document,
    String? referer,
    Map<String, String> headers = const {},
    Duration cacheFor = Duration.zero,
  }) async {
    if (cacheFor > Duration.zero) {
      final hit = _cache[url];
      if (hit != null && hit.until.isAfter(DateTime.now())) return hit.value;
    }
    final pending = _pending[url];
    if (pending != null) return pending;
    final task = _fetch(Uri.parse(url), kind, referer, headers);
    _pending[url] = task;
    try {
      final result = await task;
      if (cacheFor > Duration.zero) {
        final now = DateTime.now();
        _cache[url] = (value: result, until: now.add(cacheFor));
        if (_cache.length > 60) _cache.removeWhere((_, entry) => !entry.until.isAfter(now));
      }
      return result;
    } finally {
      if (identical(_pending[url], task)) _pending.remove(url);
    }
  }

  Future<VideoReply> _fetch(Uri url, VideoRequestKind kind, String? referer, Map<String, String> headers) async {
    var solved = false;
    var attempt = 0;
    while (true) {
      final until = cooldown.cooling(url.host);
      if (until != null) throw SiteRefusing(url.host, until);
      final VideoReply reply;
      await _acquire();
      try {
        reply = await _send(url, request(url, kind: kind, referer: referer, headers: headers));
      } on NetworkError catch (error) {
        if (retriable(error) && attempt < politeness.retries) {
          attempt++;
          await Future<void>.delayed(_backoff(attempt, null));
          continue;
        }
        // A connection the network cut, or no connection at all.
        throw VideoError.blocked;
      } finally {
        _release();
      }
      _store(reply.cookies);
      if (isBotCheck(reply)) {
        // A check that comes back right after it was passed is not passed by passing it again.
        VideoChallenges.record(url);
        final solve = _solve;
        if (!solved && solve != null) {
          solved = true;
          if (await _solveOnce(url, solve)) {
            VideoChallenges.clear(url.host);
            continue;
          }
        }
        throw VideoError.blocked;
      }
      final status = reply.status;
      if (status >= 200 && status < 300) {
        cooldown.answered(url.host);
        return reply;
      }
      if (status == 404) throw VideoError.removed;
      if (status == 429 || (status >= 502 && status <= 504)) {
        final wait = retryAfter(reply);
        if (attempt < politeness.retries && (wait ?? Duration.zero) <= const Duration(seconds: 30)) {
          attempt++;
          await Future<void>.delayed(_backoff(attempt, wait));
          continue;
        }
        if (status == 429 || status == 503) cooldown.refused(url.host, retryAfter: wait);
        throw status == 429 ? VideoError.blocked : VideoError(VideoErrorKind.http, status);
      }
      if (status == 403 || status == 410) throw VideoError.blocked;
      throw VideoError(VideoErrorKind.http, status);
    }
  }

  /// The headers a request goes out with. The route's own identity layer (`WebClient`) fills in the rest of
  /// what Chrome sends for the kind of request, in Chrome's order.
  Map<String, String> request(Uri url, {VideoRequestKind kind = VideoRequestKind.document, String? referer, Map<String, String> headers = const {}}) {
    final home = Uri.tryParse(base());
    final result = <String, String>{'User-Agent': userAgentFor(url)};
    switch (kind) {
      case VideoDocumentRequest():
        result['Accept'] = 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8';
        result['Sec-Fetch-Dest'] = 'document';
        result['Sec-Fetch-Mode'] = 'navigate';
      case VideoScriptRequest(:final requestedWith):
        result['Accept'] = 'application/json, text/plain, */*';
        result['Sec-Fetch-Dest'] = 'empty';
        result['Sec-Fetch-Mode'] = 'cors';
        if (requestedWith) result['X-Requested-With'] = 'XMLHttpRequest';
    }
    final sameSite = home != null && SiteClearance.domain(url.host) == SiteClearance.domain(home.host);
    result['Sec-Fetch-Site'] = sameSite ? 'same-origin' : 'cross-site';
    result['Accept-Language'] = 'en-US,en;q=0.9';
    final origin = home == null || home.host.isEmpty ? base() : '${home.scheme}://${home.authority}';
    result['Referer'] = referer ?? '$origin/';
    // The account's cookies go with the visit's own; the website's newer answers to the same names win,
    // and a passed bot check's over both.
    final sent = {...account(), ..._cookies, ...?SiteClearance.entryFor(url)?.cookies};
    if (sent.isNotEmpty) {
      final keys = sent.keys.toList()..sort();
      result['Cookie'] = [for (final key in keys) '$key=${sent[key]}'].join('; ');
    }
    result.addAll(headers);
    return result;
  }

  void _store(List<String> headers) {
    for (final header in headers) {
      // Several cookies may share one header, split by commas between attributes and the next name.
      for (final line in header.split(RegExp(r',(?=\s*[A-Za-z0-9_\-]+=)'))) {
        final pair = line.split(';').first.trim();
        final equals = pair.indexOf('=');
        if (equals <= 0) continue;
        final name = pair.substring(0, equals).trim(), value = pair.substring(equals + 1).trim();
        // Some websites clear their age cookie on every page; the reader keeps answering it.
        if (value == 'deleted' || value.isEmpty) continue;
        if (SiteClearance.isClearanceCookie(name)) continue;
        _cookies[name] = value;
      }
    }
  }

  // MARK: Pace

  Future<void> _acquire() async {
    if (_active >= politeness.concurrent) {
      final turn = Completer<void>();
      _waiting.add(turn);
      await turn.future;
    }
    _active++;
    final now = DateTime.now();
    final start = _nextStart.isAfter(now) ? _nextStart : now;
    final gap = politeness.gapLow + _random.nextDouble() * (politeness.gapHigh - politeness.gapLow);
    _nextStart = start.add(Duration(microseconds: (gap * 1e6).round()));
    final wait = start.difference(now);
    if (wait > Duration.zero) await Future<void>.delayed(wait);
  }

  void _release() {
    _active--;
    if (_waiting.isNotEmpty) _waiting.removeAt(0).complete();
  }

  Duration _backoff(int attempt, Duration? retryAfter) {
    if (retryAfter != null) return retryAfter;
    if (politeness.retryBase <= 0) return Duration.zero;
    final seconds = politeness.retryBase * math.pow(2, attempt - 1) + _random.nextDouble() * 0.5;
    return Duration(microseconds: (seconds * 1e6).round());
  }

  /// One check passed at a time: a request that finds a pass under way waits for it.
  Future<bool> _solveOnce(Uri url, VideoSolve solve) async {
    final running = _solving;
    if (running != null) return running;
    final task = solve(url, userAgentFor(url));
    _solving = task;
    try {
      return await task;
    } on Object {
      return false;
    } finally {
      _solving = null;
    }
  }

  // MARK: Reading answers

  static bool retriable(NetworkError error) =>
      const [NetworkErrorCode.timedOut, NetworkErrorCode.networkConnectionLost, NetworkErrorCode.cannotConnectToHost].contains(error.code);

  /// `Retry-After` in seconds or as a date.
  static Duration? retryAfter(VideoReply reply, {DateTime? now}) {
    final value = reply.header('retry-after')?.trim();
    if (value == null || value.isEmpty) return null;
    final seconds = double.tryParse(value);
    if (seconds != null) return Duration(milliseconds: (math.max(0, seconds) * 1000).round());
    try {
      final date = HttpDate.parse(value);
      final left = date.difference(now ?? DateTime.now());
      return left.isNegative ? Duration.zero : left;
    } on Object {
      return null;
    }
  }

  /// A website's bot check answered instead of the page: the header Cloudflare puts on every check
  /// first, then the marks its check pages carry.
  static bool isBotCheck(VideoReply reply) {
    if (ContentTransport.isBotCheck(ContentResponse(url: reply.url, statusCode: reply.status, headers: reply.headers))) return true;
    if (![403, 429, 503].contains(reply.status) && reply.body.length >= 60000) return false;
    final head = utf8.decode(reply.body.length > 60000 ? reply.body.sublist(0, 60000) : reply.body, allowMalformed: true);
    const marks = ['<title>Just a moment...</title>', 'Attention Required! | Cloudflare', '/cdn-cgi/challenge-platform/', '__cf_chl', 'cf_chl_opt'];
    return marks.any(head.contains);
  }

  /// Pages over [fetcher], following redirects as `URLSession` does on iOS. The fetcher hands a
  /// redirect back unfollowed, and a website typed without "www." (or sent on to a country's own
  /// address) answers every page with one. Cookies set along the way come back with the final answer's.
  static VideoSend routed(HttpFetcher fetcher) {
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
        final answered = <String, List<String>>{
          for (final MapEntry(:key, :value) in reply.headers.entries)
            if (key.toLowerCase() != 'set-cookie') key.toLowerCase(): value,
          'set-cookie': cookies,
        };
        return VideoReply(status: reply.statusCode, headers: answered, body: body, url: current);
      }
    };
  }

  /// A send in the shape the tube reader's tests hand in.
  static VideoSend fromPages(VideoPageSend send) => (url, headers) async {
    final reply = await send(url, headers);
    return VideoReply(status: reply.status, headers: {'set-cookie': reply.cookies}, body: reply.body, url: url);
  };
}

/// The page each video website's bot check stopped last, so the person can pass it there.
abstract final class VideoChallenges {
  static final _pages = <String, Uri>{};

  /// Counts recorded and cleared checks, so a screen can offer the check's page.
  static final changes = ValueNotifier<int>(0);

  static void record(Uri url) {
    if (url.host.isEmpty) return;
    _pages[SiteClearance.domain(url.host)] = url;
    changes.value++;
  }

  static Uri? page(String host) => _pages[SiteClearance.domain(host)];

  static void clear(String host) {
    if (_pages.remove(SiteClearance.domain(host)) != null) changes.value++;
  }
}
