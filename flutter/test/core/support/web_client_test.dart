import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tegnal/core/content/content_errors.dart';
import 'package:tegnal/core/content/content_transport.dart';
import 'package:tegnal/core/content/manga_urls.dart';
import 'package:tegnal/core/content/site_account.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/core/support/web_client.dart';

/// A route that records what it was sent and answers with [answer].
class _Recording implements HttpFetcher {
  _Recording([HttpReply Function(HttpExchange request)? answer]) : _answer = answer ?? ((_) => HttpReply(statusCode: 200, headers: const {}, body: Stream.value(utf8.encode('ok'))));
  final HttpReply Function(HttpExchange request) _answer;
  final requests = <HttpExchange>[];

  @override
  Future<HttpReply> send(HttpExchange request) async {
    requests.add(request);
    return _answer(request);
  }
}

class _Failing implements HttpFetcher {
  _Failing(this.error);
  final Object error;
  var calls = 0;

  @override
  Future<HttpReply> send(HttpExchange request) async {
    calls += 1;
    throw error;
  }
}

HttpExchange _get(String url, [Map<String, String> headers = const {}]) =>
    HttpExchange(method: 'GET', url: Uri.parse(url), headers: headers, timeout: const Duration(seconds: 5));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    ContentPreferences.defaults = MemoryPreferences();
    WebClient.reset();
  });

  group('identity', () {
    test('client hint brands follow Chromium for each major version', () {
      expect(WebIdentity.brands(120, 'Google Chrome'), '"Not_A Brand";v="8", "Chromium";v="120", "Google Chrome";v="120"');
      expect(WebIdentity.brands(124, 'Google Chrome'), '"Chromium";v="124", "Google Chrome";v="124", "Not-A.Brand";v="99"');
      expect(WebIdentity.brands(131, 'Google Chrome'), '"Google Chrome";v="131", "Chromium";v="131", "Not_A Brand";v="24"');
      expect(WebIdentity.brands(136, 'Google Chrome'), '"Chromium";v="136", "Google Chrome";v="136", "Not.A/Brand";v="99"');
    });

    test('mobile and desktop Chrome name themselves as reduced Chrome does', () {
      final mobile = WebIdentity.chrome(141, WebLayout.mobile);
      expect(mobile.userAgent, 'Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Mobile Safari/537.36');
      expect(mobile.clientHints['sec-ch-ua-mobile'], '?1');
      expect(mobile.clientHints['sec-ch-ua-platform'], '"Android"');
      expect(mobile.clientHints['sec-ch-ua'], contains('"Google Chrome";v="141"'));
      expect(mobile.isAppChrome, isTrue);

      final desktop = WebIdentity.chrome(141, WebLayout.desktop);
      expect(desktop.userAgent, contains('Windows NT 10.0; Win64; x64'));
      expect(desktop.userAgent, isNot(contains('Mobile')));
      expect(desktop.clientHints['sec-ch-ua-mobile'], '?0');
      expect(desktop.clientHints['sec-ch-ua-platform'], '"Windows"');
      expect(desktop.layout, WebLayout.desktop);
    });

    test('a web view names itself, and a browser that is not Chromium sends no client hints', () {
      const webView =
          WebIdentity('Mozilla/5.0 (Linux; Android 14; Pixel 7 Build/UQ1A; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/139.0.7258.94 Mobile Safari/537.36');
      expect(webView.isWebView, isTrue);
      expect(webView.isAppChrome, isFalse);
      expect(webView.chromeMajor, 139);
      expect(webView.clientHints['sec-ch-ua'], contains('"Android WebView";v="139"'));
      expect(webView.clientHints['sec-ch-ua-mobile'], '?1');
      const safari = WebIdentity('Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1');
      expect(safari.clientHints, isEmpty);
    });

    test('the requested kind is read from the caller, its Accept header or the address', () {
      expect(WebRequestKind.of(Uri.parse('https://a.example/x'), const {'sec-fetch-dest': 'video'}), WebRequestKind.media);
      expect(WebRequestKind.of(Uri.parse('https://a.example/x'), const {'accept': 'text/html'}), WebRequestKind.document);
      expect(WebRequestKind.of(Uri.parse('https://a.example/x'), const {'accept': 'application/json, application/xml;q=0.9, text/html;q=0.8'}), WebRequestKind.fetch);
      expect(WebRequestKind.of(Uri.parse('https://a.example/x.webp'), const {}), WebRequestKind.image);
      expect(WebRequestKind.of(Uri.parse('https://a.example/x.mp4'), const {}), WebRequestKind.media);
      expect(WebRequestKind.of(Uri.parse('https://a.example/index.nozomi'), const {}), WebRequestKind.fetch);
      expect(WebRequestKind.of(Uri.parse('https://a.example/works/12'), const {}), WebRequestKind.document);
    });

    test('Sec-Fetch-Site compares the referrer with the target', () {
      final url = Uri.parse('https://img.site.example/a.webp');
      expect(WebIdentity.fetchSite(url, null), 'none');
      expect(WebIdentity.fetchSite(url, 'https://img.site.example/page'), 'same-origin');
      expect(WebIdentity.fetchSite(url, 'https://site.example/'), 'same-site');
      expect(WebIdentity.fetchSite(url, 'https://other.example/'), 'cross-site');
    });
  });

  group('headers', () {
    test('a page gets Chrome navigation headers in Chrome order, the caller keeping its own', () {
      final headers = WebClient.headersFor(Uri.parse('https://site.example/list'), {
        'User-Agent': WebClient.identity(WebLayout.mobile).userAgent,
        'Accept-Language': 'en-US,en;q=0.9',
        'Cookie': 'a=1',
        'Referer': 'https://site.example/',
      });
      expect(headers.keys.take(5), ['sec-ch-ua', 'sec-ch-ua-mobile', 'sec-ch-ua-platform', 'upgrade-insecure-requests', 'user-agent']);
      expect(headers['accept'], startsWith('text/html'));
      expect(headers['sec-fetch-mode'], 'navigate');
      expect(headers['sec-fetch-dest'], 'document');
      expect(headers['sec-fetch-user'], '?1');
      expect(headers['sec-fetch-site'], 'same-origin');
      expect(headers['accept-language'], 'en-US,en;q=0.9');
      expect(headers['cookie'], 'a=1');
      expect(headers['sec-ch-ua-mobile'], '?1');
      expect(headers.keys.every((name) => name == name.toLowerCase()), isTrue);
    });

    test('pictures, script requests and video ask the way a browser does', () {
      final image = WebClient.headersFor(Uri.parse('https://cdn.site.example/a.webp'), const {'Referer': 'https://site.example/'});
      // No AVIF: Flutter cannot draw it, and hosts send it to anyone who offers to take it.
      expect(image['accept'], startsWith('image/webp'));
      expect(image['accept'], isNot(contains('avif')));
      // A picture address that ends in resize steps rather than a file name is a picture when it says so.
      final resized = WebClient.headersFor(Uri.parse('https://pix.site.example/v/1.mp4/plain/rs:fit:320:180'), const {'Sec-Fetch-Dest': 'image'});
      expect(resized['accept'], isNot(contains('avif')));
      expect(resized['sec-fetch-dest'], 'image');
      expect(image['sec-fetch-mode'], 'no-cors');
      expect(image['sec-fetch-dest'], 'image');
      expect(image['sec-fetch-site'], 'same-site');
      expect(image.containsKey('upgrade-insecure-requests'), isFalse);

      final data = WebClient.headersFor(Uri.parse('https://site.example/api'), const {'Accept': 'application/json'});
      expect(data['accept'], 'application/json');
      expect(data['sec-fetch-mode'], 'cors');
      expect(data['sec-fetch-dest'], 'empty');

      final video = WebClient.headersFor(Uri.parse('https://media.example/v.mp4'), const {});
      expect(video['sec-fetch-dest'], 'video');
      expect(video['accept'], '*/*');
    });

    test('a request naming no browser gets the desktop identity', () {
      final headers = WebClient.headersFor(Uri.parse('https://site.example/'), const {});
      expect(headers['user-agent'], WebClient.identity(WebLayout.desktop).userAgent);
    });

    test("the app's identities follow the stack's version, even when read before it was known", () {
      final early = WebClient.identity(WebLayout.mobile).userAgent;
      expect(early, contains('Chrome/${WebClient.fallbackMajor}.0.0.0'));
      WebClient.cronetVersion = '141.0.7340.3';
      expect(WebClient.chromeMajor, 141);
      final headers = WebClient.headersFor(Uri.parse('https://site.example/'), {'User-Agent': early});
      expect(headers['user-agent'], WebIdentity.chrome(141, WebLayout.mobile).userAgent);
      expect(headers['sec-ch-ua'], contains('v="141"'));
    });

    test("a web view's own agent is kept as it is", () {
      const agent = 'Mozilla/5.0 (Linux; Android 14; Pixel 7; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/139.0.0.0 Mobile Safari/537.36';
      final headers = WebClient.headersFor(Uri.parse('https://booru.example/posts.json'), const {'User-Agent': agent});
      expect(headers['user-agent'], agent);
      expect(headers['sec-ch-ua'], contains('Android WebView'));
    });

    test('a passed bot check makes every request to its site name the browser that passed it', () {
      const agent = 'Mozilla/5.0 (Linux; Android 14; Pixel 7; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/139.0.0.0 Mobile Safari/537.36';
      expect(SiteClearance.save(const [SiteCookie(name: 'cf_clearance', value: 'passed')], userAgent: agent, host: 'checked.example'), isTrue);
      final headers = WebClient.headersFor(Uri.parse('https://img.checked.example/a.webp'), {'User-Agent': WebClient.identity(WebLayout.mobile).userAgent});
      expect(headers['user-agent'], agent);
      expect(headers['sec-ch-ua'], contains('"Android WebView";v="139"'));
      final other = WebClient.headersFor(Uri.parse('https://other.example/'), {'User-Agent': WebClient.identity(WebLayout.mobile).userAgent});
      expect(other['user-agent'], WebClient.identity(WebLayout.mobile).userAgent);
    });

    test('the identity fetcher fills in requests on their way to the route', () async {
      final route = _Recording();
      await WebClient.website(route).send(_get('https://site.example/a.jpg', const {'referer': 'https://site.example/'}));
      final sent = route.requests.single.headers;
      expect(sent['user-agent'], WebClient.identity(WebLayout.desktop).userAgent);
      expect(sent['sec-fetch-dest'], 'image');
      expect(sent['referer'], 'https://site.example/');
    });
  });

  group('route', () {
    test('without Cronet every request takes dart:io', () async {
      final io = _Recording();
      final plain = PlainWebFetcher(io: io, ownResolver: () => false);
      await plain.send(_get('https://site.example/'));
      expect(io.requests, hasLength(1));
      expect(identical(plain.route(), io), isTrue);
    });

    test('with Cronet requests take it, unless the person chose their own DNS resolver', () async {
      final io = _Recording(), engine = _Recording();
      var ownResolver = false;
      final plain = PlainWebFetcher(io: io, cronet: () => engine, ownResolver: () => ownResolver);
      await plain.send(_get('https://site.example/'));
      expect(engine.requests, hasLength(1));
      ownResolver = true;
      await plain.send(_get('https://site.example/'));
      expect(io.requests, hasLength(1));
      expect(engine.requests, hasLength(1));
    });

    test("a cut connection stays Cronet's answer, so the bypass routes take over", () async {
      final io = _Recording();
      final engine = _Failing(const NetworkError(NetworkErrorCode.networkConnectionLost));
      final plain = PlainWebFetcher(io: io, cronet: () => engine, ownResolver: () => false);
      await expectLater(plain.send(_get('https://site.example/')), throwsA(const NetworkError(NetworkErrorCode.networkConnectionLost)));
      expect(io.requests, isEmpty);
      expect(plain.cronetBroken, isFalse);
    });

    test('an engine failing for no network reason hands this and later requests to dart:io', () async {
      final io = _Recording();
      final engine = _Failing(const NetworkError(NetworkErrorCode.unknown));
      final plain = PlainWebFetcher(io: io, cronet: () => engine, ownResolver: () => false);
      final reply = await plain.send(_get('https://site.example/'));
      expect(reply.statusCode, 200);
      expect(plain.cronetBroken, isTrue);
      await plain.send(_get('https://site.example/'));
      expect(engine.calls, 1);
      expect(io.requests, hasLength(2));
    });
  });

  group('Cronet fetcher', () {
    test('sends the headers as given, leaves redirects unfollowed and splits cookies', () async {
      late http.BaseRequest seen;
      final client = MockClient((request) async {
        seen = request;
        return http.Response('', 302, headers: {'location': '/next', 'set-cookie': 'a=1; Path=/,b=2; Expires=Sun, 06 Nov 2044 08:49:37 GMT'});
      });
      final reply = await CronetFetcher(client).send(_get('https://site.example/', const {'user-agent': 'Agent', 'cookie': 'x=1'}));
      expect(seen.followRedirects, isFalse);
      expect(seen.headers['user-agent'], 'Agent');
      expect(seen.headers['cookie'], 'x=1');
      expect(reply.statusCode, 302);
      expect(reply.headers['location'], ['/next']);
      expect(reply.headers['set-cookie'], ['a=1; Path=/', 'b=2; Expires=Sun, 06 Nov 2044 08:49:37 GMT']);
    });

    test('a request with a body sends it', () async {
      late http.Request seen;
      final client = MockClient((request) async {
        seen = request;
        return http.Response('done', 200);
      });
      final reply = await CronetFetcher(client).send(
        HttpExchange(method: 'POST', url: Uri.parse('https://site.example/form'), headers: const {'content-type': 'application/json'}, body: utf8.encode('{}'), timeout: const Duration(seconds: 5)),
      );
      expect(seen.method, 'POST');
      expect(seen.body, '{}');
      expect(utf8.decode(await reply.body.expand((chunk) => chunk).toList()), 'done');
    });

    test('no head in time is a timeout', () async {
      final client = MockClient((request) => Completer<http.Response>().future);
      await expectLater(
        CronetFetcher(client).send(HttpExchange(method: 'GET', url: Uri.parse('https://site.example/'), headers: const {}, timeout: const Duration(milliseconds: 20))),
        throwsA(const NetworkError(NetworkErrorCode.timedOut)),
      );
    });

    test("Cronet's failures read as the transport's own", () {
      expect(CronetFetcher.code(1, -105), NetworkErrorCode.cannotFindHost);
      expect(CronetFetcher.code(8, -101), NetworkErrorCode.networkConnectionLost);
      expect(CronetFetcher.code(6, -118), NetworkErrorCode.timedOut);
      expect(CronetFetcher.code(7, -102), NetworkErrorCode.cannotConnectToHost);
      expect(CronetFetcher.code(11, -107), NetworkErrorCode.secureConnectionFailed);
      expect(CronetFetcher.code(11, -202), NetworkErrorCode.serverCertificateUntrusted);
      expect(CronetFetcher.code(11, -1), NetworkErrorCode.unknown);
      expect(CronetFetcher.networkError(http.ClientException('closed')), const NetworkError(NetworkErrorCode.unknown));
    });
  });

  group('start', () {
    const channel = MethodChannel('test/web_stack');
    void answer(Map<String, Object?>? info) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async => info);
    }

    tearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));

    test("Cronet's version names the browser and its engine carries the requests", () async {
      answer({'cronetVersion': '141.0.7340.3', 'webViewUserAgent': 'Mozilla/5.0 (Linux; Android 14; K; wv) Chrome/139.0.0.0 Mobile Safari/537.36'});
      String? engineAgent;
      final client = MockClient((request) async => http.Response('cronet', 200));
      await WebClient.start(
        channel: channel,
        engine: (agent) {
          engineAgent = agent;
          return client;
        },
      );
      expect(WebClient.chromeMajor, 141);
      expect(engineAgent, contains('Chrome/141.0.0.0'));
      expect(WebClient.plain.route(), isA<CronetFetcher>());
    });

    test("without Cronet the web view's version names the browser and dart:io carries the requests", () async {
      answer({'cronetVersion': null, 'webViewUserAgent': 'Mozilla/5.0 (Linux; Android 14; K; wv) Chrome/139.0.0.0 Mobile Safari/537.36'});
      await WebClient.start(channel: channel, engine: (_) => fail('no engine without a provider'));
      expect(WebClient.chromeMajor, 139);
      expect(WebClient.plain.route(), isA<IoHttpFetcher>());
    });

    test('an engine that cannot be built leaves dart:io', () async {
      answer({'cronetVersion': '141.0.7340.3'});
      await WebClient.start(channel: channel, engine: (_) => null);
      expect(WebClient.cronetVersion, isNull);
      expect(WebClient.chromeMajor, WebClient.fallbackMajor);
      expect(WebClient.plain.route(), isA<IoHttpFetcher>());
    });
  });

  test('open follows redirects with the identity on every hop', () async {
    final route = _Recording((request) {
      if (request.url.path == '/file') return HttpReply(statusCode: 302, headers: const {'Location': ['https://cdn.example/real.mp4']}, body: const Stream.empty());
      return HttpReply(statusCode: 200, headers: const {'content-length': ['2']}, body: Stream.value([1, 2]));
    });
    final reply = await WebClient.open(Uri.parse('https://site.example/file'), headers: const {'Referer': 'https://site.example/'}, fetcher: route);
    expect(reply.statusCode, 200);
    expect(route.requests.map((request) => request.url.host), ['site.example', 'cdn.example']);
    expect(route.requests.last.headers['sec-fetch-dest'], 'video');
    expect(route.requests.last.headers['user-agent'], WebClient.identity(WebLayout.desktop).userAgent);
  });
}
