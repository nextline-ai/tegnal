import 'dart:async';
import 'dart:io';

import 'package:cronet_http/cronet_http.dart' as cronet;
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../content/content_errors.dart';
import '../content/content_transport.dart';
import '../content/site_account.dart' show SiteClearance;
import 'privacy_settings.dart';

/// Which kind of page a website gets: the comics and image readers parse the mobile pages, as the
/// iPhone app gets them; the video reader parses the desktop pages, which carry the most per video.
enum WebLayout { mobile, desktop }

/// What a request is for, as a browser tells the website in its `Accept` and `Sec-Fetch-*` headers.
enum WebRequestKind {
  /// A page opened in the browser.
  document,

  /// A script's request: JSON, data files, an interface.
  fetch,

  /// A picture in a page.
  image,

  /// A video or its pieces.
  media;

  static const _images = {'jpg', 'jpeg', 'png', 'gif', 'webp', 'avif', 'bmp', 'svg', 'jxl'};
  static const _media = {'mp4', 'webm', 'm4v', 'mov', 'm3u8', 'ts', 'm4s', 'mpd', 'mp3', 'm4a'};
  static const _data = {'json', 'js', 'xml', 'nozomi', 'txt', 'css'};

  /// The kind a request names itself, or the one its `Accept` header or address points to.
  static WebRequestKind of(Uri url, Map<String, String> headers) {
    switch (headers['sec-fetch-dest']) {
      case 'document' || 'iframe':
        return document;
      case 'image':
        return image;
      case 'video' || 'audio' || 'track':
        return media;
      case final String _:
        return fetch;
    }
    final accept = headers['accept']?.trim().toLowerCase();
    if (accept != null && accept.isNotEmpty) {
      if (accept.startsWith('text/html') || accept.startsWith('application/xhtml')) return document;
      if (accept.startsWith('image/')) return image;
      if (accept.startsWith('video/') || accept.startsWith('audio/')) return media;
      return fetch;
    }
    final last = url.pathSegments.isEmpty ? '' : url.pathSegments.last;
    final dot = last.lastIndexOf('.');
    final extension = dot < 0 ? '' : last.substring(dot + 1).toLowerCase();
    if (_images.contains(extension)) return image;
    if (_media.contains(extension)) return media;
    if (_data.contains(extension)) return fetch;
    return document;
  }
}

/// The browser a request claims to be: its user agent and the client hints Chromium sends with it.
/// Requests run on Chromium's network stack (Cronet), so they claim Chrome of that Chromium's major
/// version; a website's bot check compares the claim with the connection's TLS and HTTP/2 shape.
class WebIdentity {
  const WebIdentity(this.userAgent);

  /// Chrome as it names itself since its user-agent reduction: a fixed device and minor version.
  factory WebIdentity.chrome(int major, WebLayout layout) => WebIdentity(switch (layout) {
    WebLayout.mobile => 'Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/$major.0.0.0 Mobile Safari/537.36',
    WebLayout.desktop => 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/$major.0.0.0 Safari/537.36',
  });

  final String userAgent;

  static final _chromeTemplate = RegExp(
    r'^Mozilla/5\.0 \((Linux; Android 10; K|Windows NT 10\.0; Win64; x64)\) AppleWebKit/537\.36 \(KHTML, like Gecko\) Chrome/\d+\.0\.0\.0 (Mobile )?Safari/537\.36$',
  );

  /// One of the app's own Chrome identities (not a web view's), so it may be renamed to the current version.
  bool get isAppChrome => _chromeTemplate.hasMatch(userAgent);

  WebLayout get layout => userAgent.contains(' Mobile') || userAgent.contains('Android') ? WebLayout.mobile : WebLayout.desktop;

  int? get chromeMajor => int.tryParse(RegExp(r'Chrome/(\d+)').firstMatch(userAgent)?.group(1) ?? '');

  /// Android's web view marks itself with `wv`; its client hints name it, not Chrome.
  bool get isWebView => userAgent.contains('; wv)');

  String? get platform {
    if (userAgent.contains('Android')) return 'Android';
    if (userAgent.contains('CrOS')) return 'Chrome OS';
    if (userAgent.contains('Windows')) return 'Windows';
    if (userAgent.contains('Macintosh')) return 'macOS';
    if (userAgent.contains('Linux') || userAgent.contains('X11')) return 'Linux';
    return null;
  }

  /// The low-entropy client hints Chromium sends with every secure request; none for another browser.
  Map<String, String> get clientHints {
    final major = chromeMajor;
    final platform = this.platform;
    // Edge, Opera and other Chromium browsers name their own brand; only Chrome and the web view are claimed here.
    if (major == null || platform == null || RegExp(r'\b(Edg|OPR|SamsungBrowser|YaBrowser)/').hasMatch(userAgent)) return const {};
    return {
      'sec-ch-ua': brands(major, isWebView ? 'Android WebView' : 'Google Chrome'),
      'sec-ch-ua-mobile': userAgent.contains(' Mobile') ? '?1' : '?0',
      'sec-ch-ua-platform': '"$platform"',
    };
  }

  /// `sec-ch-ua` as Chromium builds it: its brand, Chromium, and a made-up brand that keeps servers
  /// from matching the list exactly, each shuffled and chosen by the major version.
  static String brands(int major, String brand) {
    const characters = [' ', '(', ':', '-', '.', '/', ')', ';', '=', '?', '_'];
    const versions = ['8', '99', '24'];
    const orders = [
      [0, 1, 2],
      [0, 2, 1],
      [1, 0, 2],
      [1, 2, 0],
      [2, 0, 1],
      [2, 1, 0],
    ];
    final grease = 'Not${characters[major % characters.length]}A${characters[(major + 1) % characters.length]}Brand';
    final order = orders[major % orders.length];
    final list = List<String>.filled(3, '');
    list[order[0]] = '"$grease";v="${versions[major % versions.length]}"';
    list[order[1]] = '"Chromium";v="$major"';
    list[order[2]] = '"$brand";v="$major"';
    return list.join(', ');
  }

  /// The headers this browser sends for [kind] to [url], in Chrome's order, with [given] keeping
  /// whatever the caller set itself. Header names come back lower case.
  Map<String, String> headers(Uri url, WebRequestKind kind, Map<String, String> given, {required String acceptLanguage}) {
    final site = given['sec-fetch-site'] ?? fetchSite(url, given['referer']);
    final defaults = <String, String?>{
      ...clientHints,
      if (kind == WebRequestKind.document) 'upgrade-insecure-requests': '1',
      'user-agent': userAgent,
      'accept': switch (kind) {
        WebRequestKind.document => 'text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,image/apng,*/*;q=0.8',
        // Chrome offers AVIF too, but Flutter cannot draw it, and picture hosts that see it offered
        // answer with it (a video website's thumbnails came back as AVIF and showed nothing). WebP is
        // the best both can do.
        WebRequestKind.image => 'image/webp,image/apng,image/svg+xml,image/*,*/*;q=0.8',
        WebRequestKind.fetch || WebRequestKind.media => '*/*',
      },
      'sec-fetch-site': site,
      'sec-fetch-mode': switch (kind) {
        WebRequestKind.document => 'navigate',
        WebRequestKind.fetch => 'cors',
        WebRequestKind.image || WebRequestKind.media => 'no-cors',
      },
      if (kind == WebRequestKind.document) 'sec-fetch-user': '?1',
      'sec-fetch-dest': switch (kind) {
        WebRequestKind.document => 'document',
        WebRequestKind.fetch => 'empty',
        WebRequestKind.image => 'image',
        WebRequestKind.media => 'video',
      },
      'referer': null,
      'accept-encoding': null,
      'accept-language': acceptLanguage,
    };
    final result = <String, String>{};
    for (final MapEntry(:key, :value) in defaults.entries) {
      final chosen = key == 'user-agent' ? value : (given[key] ?? value);
      if (chosen != null) result[key] = chosen;
    }
    for (final MapEntry(:key, :value) in given.entries) {
      result.putIfAbsent(key, () => value);
    }
    return result;
  }

  /// `Sec-Fetch-Site`: where the request comes from, judged by its referrer.
  static String fetchSite(Uri url, String? referer) {
    final from = referer == null ? null : Uri.tryParse(referer);
    if (from == null || from.host.isEmpty) return 'none';
    if (from.scheme == url.scheme && from.host == url.host && from.port == url.port) return 'same-origin';
    if (SiteClearance.domain(from.host) == SiteClearance.domain(url.host)) return 'same-site';
    return 'cross-site';
  }
}

/// Requests on Chromium's network stack (Cronet, through `cronet_http`). Redirects come back
/// unfollowed, as every [HttpFetcher] hands them, so the caller's redirect policy holds.
class CronetFetcher implements HttpFetcher {
  CronetFetcher(this.client);
  final http.Client client;

  @override
  Future<HttpReply> send(HttpExchange request) async {
    final abort = Completer<void>();
    void cancel() {
      if (!abort.isCompleted) abort.complete();
    }

    final outgoing = http.AbortableRequest(request.method, request.url, abortTrigger: abort.future)
      ..followRedirects = false
      ..headers.addAll(request.headers);
    final body = request.body;
    if (body != null) outgoing.bodyBytes = body;
    final http.StreamedResponse response;
    try {
      response = await client.send(outgoing).timeout(request.timeout);
    } on TimeoutException {
      cancel();
      throw const NetworkError(NetworkErrorCode.timedOut);
    } on http.ClientException catch (error) {
      throw networkError(error);
    }
    final headers = <String, List<String>>{
      for (final MapEntry(:key, :value) in response.headers.entries)
        // Only cookies are split: other joined values read the same either way.
        key: key == 'set-cookie' ? (response.headersSplitValues[key] ?? [value]) : [value],
    };
    final stream = response.stream.handleError(
      (Object error) => throw (error is http.ClientException ? networkError(error) : error),
      test: (error) => error is http.ClientException,
    );
    return HttpReply(statusCode: response.statusCode, headers: headers, body: stream, abort: cancel);
  }

  /// The `URLError` code a Cronet failure corresponds to. Name filters reset the connection or break the
  /// handshake, which the routed fetcher reads as a cut connection and answers with the next route.
  static Object networkError(http.ClientException error) {
    if (error is http.RequestAbortedException) return const NetworkError(NetworkErrorCode.cancelled);
    if (error is! cronet.NetworkException) return const NetworkError(NetworkErrorCode.unknown);
    return NetworkError(code(error.errorCode, error.cronetInternalErrorCode));
  }

  /// [errorCode] is `NetworkException.ERROR_*`; [internal] is Chromium's own `net::Error`.
  static NetworkErrorCode code(int errorCode, int internal) {
    switch (errorCode) {
      case 1: // ERROR_HOSTNAME_NOT_RESOLVED
        return NetworkErrorCode.cannotFindHost;
      case 2: // ERROR_INTERNET_DISCONNECTED
        return NetworkErrorCode.notConnectedToInternet;
      case 4 || 6: // ERROR_TIMED_OUT, ERROR_CONNECTION_TIMED_OUT
        return NetworkErrorCode.timedOut;
      case 7 || 9: // ERROR_CONNECTION_REFUSED, ERROR_ADDRESS_UNREACHABLE
        return NetworkErrorCode.cannotConnectToHost;
      case 3 || 5 || 8 || 10: // NETWORK_CHANGED, CONNECTION_CLOSED, CONNECTION_RESET, QUIC_PROTOCOL_FAILED
        return NetworkErrorCode.networkConnectionLost;
    }
    // ERROR_OTHER: Chromium's own code says more.
    if (internal <= -200 && internal > -300) return NetworkErrorCode.serverCertificateUntrusted;
    return switch (internal) {
      -7 || -118 => NetworkErrorCode.timedOut,
      -100 || -101 || -103 => NetworkErrorCode.networkConnectionLost,
      -102 || -104 || -109 => NetworkErrorCode.cannotConnectToHost,
      -105 || -137 => NetworkErrorCode.cannotFindHost,
      -106 => NetworkErrorCode.notConnectedToInternet,
      <= -107 && > -200 => NetworkErrorCode.secureConnectionFailed,
      _ => NetworkErrorCode.unknown,
    };
  }
}

/// The plain route to a website: Cronet where the device has it, `dart:io` otherwise. `dart:io` also
/// carries the requests while the person chose an encrypted DNS resolver of their own, which Cronet
/// cannot be pointed at.
class PlainWebFetcher implements HttpFetcher {
  PlainWebFetcher({required this.io, HttpFetcher? Function()? cronet, bool Function()? ownResolver})
    : _cronet = cronet ?? (() => null),
      _ownResolver = ownResolver ?? (() => EncryptedDNS.current.endpoint != null);

  final HttpFetcher io;
  final HttpFetcher? Function() _cronet;
  final bool Function() _ownResolver;

  /// Set when Cronet failed in a way no network explains; the rest of the session uses `dart:io`.
  bool cronetBroken = false;

  /// The stack this request goes out on, for tests and the doc.
  HttpFetcher route() {
    final engine = _cronet();
    return engine == null || cronetBroken || _ownResolver() ? io : engine;
  }

  @override
  Future<HttpReply> send(HttpExchange request) async {
    final chosen = route();
    if (identical(chosen, io)) return io.send(request);
    try {
      return await chosen.send(request);
    } on NetworkError catch (error) {
      if (error.code != NetworkErrorCode.unknown) rethrow;
      // Not a network's answer: the engine itself failed. The request goes again on dart:io.
      cronetBroken = true;
      return io.send(request);
    }
  }
}

/// Fills in the browser a request claims to be, so every website request says the same thing:
/// one identity per layout, the web view's own agent where a passed bot check needs it, and
/// Chrome's request headers for the kind of request.
class WebIdentityFetcher implements HttpFetcher {
  WebIdentityFetcher(this.inner, {this.layout = WebLayout.desktop});
  final HttpFetcher inner;

  /// The identity for a request that names none: desktop, the pages `dart:io`'s own agent got before.
  final WebLayout layout;

  @override
  Future<HttpReply> send(HttpExchange request) async {
    await WebClient.ready;
    return inner.send(
      HttpExchange(method: request.method, url: request.url, headers: WebClient.headersFor(request.url, request.headers, layout: layout), body: request.body, timeout: request.timeout),
    );
  }
}

/// `WebClient`: the one place that decides how the app's website requests look and travel.
/// It owns the Cronet engine, the identity each request claims (user agent, client hints and
/// `Sec-Fetch-*` headers per kind), the plain route's choice of stack, and the clearance override:
/// a website whose bot check a web view passed hears that web view's exact agent.
///
/// Requests to TEGNAL's own servers, Google Drive and the DNS resolvers don't go through here:
/// they claim no browser.
abstract final class WebClient {
  static const _channel = MethodChannel('work.nextline.tegnal/web_stack');

  /// Chrome's major version when nothing on the device says better: the Cronet API the app ships with.
  static const fallbackMajor = 143;

  /// The Cronet implementation in use, as `141.0.7340.3`, or null on `dart:io`.
  static String? cronetVersion;

  /// The system web view's own agent.
  static String? webViewUserAgent;

  static HttpFetcher? _cronet;
  static Future<void>? _starting;

  /// Done once the stack is chosen; immediately while nothing started it (tests, other platforms).
  static Future<void> get ready => _starting ?? Future<void>.value();

  /// The Chromium major version the requests run on: Cronet's, else the web view's.
  static int get chromeMajor =>
      int.tryParse(cronetVersion?.split('.').first ?? '') ?? WebIdentity(webViewUserAgent ?? '').chromeMajor ?? fallbackMajor;

  static WebIdentity identity(WebLayout layout) => WebIdentity.chrome(chromeMajor, layout);

  /// The plain route: Cronet when started, `dart:io` otherwise.
  static final plain = PlainWebFetcher(io: IoHttpFetcher(), cronet: () => _cronet);

  /// [route] with every request's identity filled in.
  static HttpFetcher website(HttpFetcher route, {WebLayout layout = WebLayout.desktop}) => WebIdentityFetcher(route, layout: layout);

  /// Reads the device's stacks and starts Cronet. Android only; the launch doesn't wait for it,
  /// website requests do (at most a few seconds, then they go out on `dart:io`).
  static Future<void> start({MethodChannel? channel, http.Client? Function(String userAgent)? engine}) =>
      _starting ??= _start(channel ?? _channel, engine ?? _engine).timeout(const Duration(seconds: 4), onTimeout: () {});

  static Future<void> _start(MethodChannel channel, http.Client? Function(String userAgent) engine) async {
    if (!Platform.isAndroid && channel == _channel) return;
    Map<Object?, Object?>? info;
    try {
      info = await channel.invokeMapMethod<Object?, Object?>('info');
    } on Object {
      info = null;
    }
    final agent = info?['webViewUserAgent'];
    if (agent is String && agent.isNotEmpty) webViewUserAgent = agent;
    final version = info?['cronetVersion'];
    if (version is! String || version.isEmpty) return;
    cronetVersion = version;
    final client = engine(identity(WebLayout.mobile).userAgent);
    if (client == null) {
      cronetVersion = null;
      return;
    }
    _cronet = CronetFetcher(client);
  }

  static http.Client? _engine(String userAgent) {
    try {
      final engine = cronet.CronetEngine.build(
        // The app keeps its own caches and cookies; Cronet's would answer from a different session.
        cacheMode: cronet.CacheMode.disabled,
        enableBrotli: true,
        enableHttp2: true,
        enableQuic: true,
        userAgent: userAgent,
      );
      return cronet.CronetClient.fromCronetEngine(engine, closeEngine: true);
    } on Object {
      // No Google Play services, or its Cronet module is missing: the app keeps dart:io.
      return null;
    }
  }

  /// For tests: back to `dart:io` and the fallback version.
  static void reset() {
    _cronet = null;
    _starting = null;
    cronetVersion = null;
    webViewUserAgent = null;
    plain.cronetBroken = false;
  }

  /// The device's languages as Chrome sends them, the person's first.
  static String get acceptLanguage {
    final locale = Platform.localeName.split('.').first.split('@').first;
    final parts = locale.split(RegExp('[_-]'));
    final language = parts.first.toLowerCase();
    if (language.isEmpty || language == 'c' || language == 'posix') return 'en-US,en;q=0.9';
    final tag = parts.length > 1 && parts[1].isNotEmpty ? '$language-${parts[1].toUpperCase()}' : language;
    final own = tag == language ? language : '$tag,$language;q=0.9';
    return language == 'en' ? own : '$own,en-US;q=0.8,en;q=0.7';
  }

  /// The headers [given] becomes for [url]: the claimed browser decided here, Chrome's defaults for
  /// the request's kind filled in around what the caller set.
  static Map<String, String> headersFor(Uri url, Map<String, String> given, {WebLayout layout = WebLayout.desktop}) {
    final lower = <String, String>{for (final MapEntry(:key, :value) in given.entries) key.toLowerCase(): value};
    final named = lower['user-agent'];
    final clearance = SiteClearance.entryFor(url)?.userAgent;
    final WebIdentity identity;
    if (clearance != null && clearance.isNotEmpty) {
      // A passed bot check counts only for the browser that passed it.
      identity = WebIdentity(clearance);
    } else if (named == null || named.isEmpty) {
      identity = WebClient.identity(layout);
    } else {
      final given = WebIdentity(named);
      // The app's own identities follow the stack's version, even when read before the stack was known.
      identity = given.isAppChrome ? WebClient.identity(given.layout) : given;
    }
    if (!url.isScheme('https') && !url.isScheme('http')) return {...lower, 'user-agent': identity.userAgent};
    return identity.headers(url, WebRequestKind.of(url, lower), lower, acceptLanguage: acceptLanguage);
  }

  /// One request on the plain route with the identity filled in and redirects followed, for files
  /// read in one stream (video downloads, archives). The reply's `abort` cancels it.
  static Future<HttpReply> open(
    Uri url, {
    Map<String, String> headers = const {},
    WebLayout layout = WebLayout.desktop,
    Duration timeout = const Duration(seconds: 30),
    HttpFetcher? fetcher,
  }) async {
    final route = website(fetcher ?? plain, layout: layout);
    var current = url;
    for (var redirects = 0; ; redirects++) {
      final reply = await route.send(HttpExchange(method: 'GET', url: current, headers: headers, timeout: timeout));
      final location = reply.headers.entries.where((entry) => entry.key.toLowerCase() == 'location').firstOrNull?.value.firstOrNull?.trim();
      if (reply.statusCode >= 300 && reply.statusCode < 400 && location != null && location.isNotEmpty && redirects < 10) {
        final target = current.resolve(location);
        if (target.isScheme('https') || target.isScheme('http')) {
          reply.abort?.call();
          current = target;
          continue;
        }
      }
      return reply;
    }
  }
}
