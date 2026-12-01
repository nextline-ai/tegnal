// `SiteCooldownTests` from native-ios/TEGNALTests/NetworkBypassTests.swift.

import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/content/content_transport.dart';
import 'package:tegnal/core/content/encrypted_hello_fetcher.dart';
import 'package:tegnal/core/support/network_bypass.dart';

/// A website that answers with [status] (and [headers]) until told otherwise.
class _Site implements HttpFetcher {
  _Site(this.status);
  int status;
  var requests = 0;
  var aborted = 0;

  @override
  Future<HttpReply> send(HttpExchange request) async {
    requests++;
    return HttpReply(statusCode: status, headers: const {}, body: Stream.value(const [1]), abort: () => aborted++);
  }
}

HttpExchange _get(String host) => HttpExchange(method: 'GET', url: Uri.parse('https://$host/a.jpg'), headers: const {}, timeout: const Duration(seconds: 1));

void main() {
  ({Duration? retryAfter})? refusal(int status, [Map<String, String> headers = const {}]) => SiteCooldown.refusal(status, {
    for (final MapEntry(:key, :value) in headers.entries) key: [value],
  });

  test('refusals are too many requests or a bot shield, not a private image', () {
    expect(refusal(429), isNotNull);
    expect(refusal(429, {'Retry-After': '40'})?.retryAfter, const Duration(seconds: 40));
    expect(refusal(503), isNotNull);
    expect(refusal(403, {'cf-mitigated': 'challenge'}), isNotNull);
    expect(refusal(403, {'Server': 'cloudflare', 'Content-Type': 'text/html; charset=UTF-8'}), isNotNull);
    expect(refusal(403, {'Content-Type': 'image/jpeg'}), isNull, reason: 'One private image is not a block');
    expect(refusal(200), isNull);
    expect(refusal(404), isNull);
  });

  test('each refusal in a row pauses the whole site longer until it answers', () {
    var clock = DateTime.fromMillisecondsSinceEpoch(1000000);
    final cooldown = SiteCooldown(now: () => clock, notifies: false);
    expect(cooldown.cooling('cdn.example.test'), isNull);
    cooldown.refused('cdn.example.test');
    expect(cooldown.cooling('api.example.test'), clock.add(const Duration(seconds: 15)), reason: 'A refusal pauses every address of the site');
    clock = clock.add(const Duration(seconds: 16));
    expect(cooldown.cooling('cdn.example.test'), isNull);
    cooldown.refused('cdn.example.test');
    expect(cooldown.cooling('cdn.example.test'), clock.add(const Duration(seconds: 60)), reason: 'The next refusal in a row waits longer');
    clock = clock.add(const Duration(seconds: 61));
    cooldown.refused('cdn.example.test', retryAfter: const Duration(seconds: 900));
    expect(cooldown.cooling('cdn.example.test'), clock.add(const Duration(seconds: 900)), reason: "The website's own wait wins when longer");
    clock = clock.add(const Duration(seconds: 901));
    cooldown.answered('cdn.example.test');
    cooldown.refused('cdn.example.test');
    expect(cooldown.cooling('cdn.example.test'), clock.add(const Duration(seconds: 15)), reason: 'An answer starts the count again');
    expect(cooldown.refusing.single.site, 'example.test');
    cooldown.clear('example.test');
    expect(cooldown.cooling('cdn.example.test'), isNull, reason: 'Try Again ends the pause');

    cooldown.refused('cdn.example.test', retryAfter: const Duration(hours: 5));
    expect(cooldown.cooling('cdn.example.test'), clock.add(const Duration(minutes: 30)), reason: 'No pause is longer than half an hour');
    cooldown.clearAll();
    expect(cooldown.refusing, isEmpty);
  });

  test('requests to one site start together, then at sixteen a second', () async {
    final cooldown = SiteCooldown(notifies: false);
    final burst = Stopwatch()..start();
    for (var index = 0; index < SiteCooldown.burst; index++) {
      await cooldown.pace('img.example.test');
    }
    expect(burst.elapsedMilliseconds, lessThan(100), reason: 'A screen of thumbnails starts at once');
    final watch = Stopwatch()..start();
    for (var index = 0; index < 8; index++) {
      await cooldown.pace('img.example.test');
    }
    expect(watch.elapsedMilliseconds, greaterThanOrEqualTo(400), reason: 'Then sixteen a second');
    final other = Stopwatch()..start();
    await cooldown.pace('other.test');
    expect(other.elapsedMilliseconds, lessThan(100), reason: 'Another website has its own pace');
  });

  test('a paused site is not asked, and answering sites are', () async {
    final cooldown = SiteCooldown(notifies: false);
    final site = _Site(429);
    final guarded = SiteGuardedFetcher(site, cooldownOverride: cooldown);
    expect((await guarded.send(_get('refuses.example.test'))).statusCode, 429);
    expect(cooldown.cooling('refuses.example.test'), isNotNull);
    await expectLater(guarded.send(_get('refuses.example.test')), throwsA(isA<SiteRefusing>()), reason: 'A paused website is not asked');
    expect(site.requests, 1);
    cooldown.clear('example.test');
    site.status = 200;
    expect((await guarded.send(_get('refuses.example.test'))).statusCode, 200);
  });

  test('a refusal on one route is asked once on the other, and the route that answers is kept', () async {
    final plain = _Site(429), bypass = _Site(200);
    final fetcher = FilteredNetworkFetcher(primary: plain, fallback: bypass);
    expect((await fetcher.send(_get('cdn.blocked.test'))).statusCode, 200);
    expect(plain.aborted, 1, reason: 'The refused answer is let go');
    expect(fetcher.prefersFallback('cdn.blocked.test'), isTrue);

    // The block moves to the bypass route: the plain one is asked and kept again.
    bypass.status = 429;
    plain.status = 200;
    expect((await fetcher.send(_get('cdn.blocked.test'))).statusCode, 200);
    expect(fetcher.prefersFallback('cdn.blocked.test'), isFalse);

    // Both refuse: the first answer stands, once each.
    plain.status = 503;
    final before = (plain.requests, bypass.requests);
    expect((await fetcher.send(_get('cdn.blocked.test'))).statusCode, 503);
    expect((plain.requests - before.$1, bypass.requests - before.$2), (1, 1));
  });

  test('try again sends the site back to its usual route', () async {
    final plain = _Site(429), bypass = _Site(200);
    final fetcher = FilteredNetworkFetcher(primary: plain, fallback: bypass);
    await fetcher.send(_get('cdn.blocked.test'));
    fetcher.forgetSite('blocked.test');
    expect(fetcher.prefersFallback('cdn.blocked.test'), isFalse);
    await fetcher.send(_get('cdn.blocked.test'));
    fetcher.forgetAll();
    expect(fetcher.prefersFallback('cdn.blocked.test'), isFalse);
  });
}
